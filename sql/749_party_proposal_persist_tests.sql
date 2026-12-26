-- ═══════════════════════════════════════════════════════════════════════════
-- sql/749 — PRUEBAS de client_save_party_proposal / client_get_party_proposal
-- ═══════════════════════════════════════════════════════════════════════════
--
-- REQUISITO: sql/748 tiene que estar creado. Si no, falla en la primera
-- llamada con 42883. Para probarlo SIN aplicar nada, usa
-- sql/750_party_proposal_dry_run.sql, que lleva las dos cosas juntas.
--
-- ── ESTE ARCHIVO NO DEJA NADA ─────────────────────────────────────────────
--   Todo va en una transaccion que termina en ROLLBACK.
--
--   El aislamiento esta verificado a DOS niveles de llamada, no solo uno
--   (la primera version de este archivo solo miro los triggers y eso era
--   insuficiente):
--     · Triggers de events, groups, quotes, party_proposals y
--       party_proposal_items: ninguno hace HTTP, pg_notify ni dblink.
--     · Lo que esos triggers LLAMAN: notify_admin_event_review y
--       notify_sound_coordination llaman a queue_push_notification, que solo
--       hace INSERT en `notifications`. Es una tabla-COLA: el envio real lo
--       hace despues otro proceso leyendola. Con el ROLLBACK la fila nunca
--       existe, asi que no se envia ningun push.
--     · guard_quote_spam puede escribir en `fraud_signals`: tambien SQL, y
--       solo si se pasaran 15 cotizaciones en 24 h, que aqui no ocurre.
--     · pg_net y http SI estan instaladas en esta base, asi que un trigger
--       podria hacer HTTP. Las UNICAS dos funciones que las usan son
--       dispatch_express_request y notify_group_on_express_dispatch, ambas de
--       EXPRESS; la segunda es trigger solo de `express_dispatches`. Este
--       archivo no toca esa tabla ni llama a esa RPC.
--     · NO hay secuencias ni columnas identity en ninguna tabla implicada
--       (todos los ids son uuid con gen_random_uuid()). Importa porque una
--       secuencia avanzada NO se deshace con ROLLBACK, y habria sido un
--       efecto permanente.
--     · pg_advisory_xact_lock se libera al terminar la transaccion.
--
-- ── NO SE MODIFICA NINGUN DATO REAL ───────────────────────────────────────
--   · Eventos: se crean DOS nuevos, marcados "ZZ-PRUEBA-749". Ningun evento
--     existente se lee para escribirlo ni se modifica.
--   · Proveedores: CERO UPDATE sobre `groups`. Solo se referencian por id.
--     Para el caso "no disponible" se usa el que YA esta offline en
--     produccion, en vez de apagar uno.
--   · Cotizaciones: se crea UNA, solo porque chk_ppi_requested_tiene_quote
--     obliga a tener quote_id para marcar un item como 'requested'. Se
--     deshace con el ROLLBACK. Ninguna cotizacion existente se toca.
--
-- ── LO QUE ESTE ARCHIVO **NO** PUEDE PROBAR ───────────────────────────────
--   La CONCURRENCIA REAL de dos conexiones simultaneas. Aqui se comprueba que
--   el control de version RECHAZA un guardado con version vieja (que es el
--   mecanismo), y que el lock se toma. El bloqueo entre dos sesiones de
--   verdad esta al final, como procedimiento manual.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

CREATE TEMP TABLE _res (n int, caso text, paso boolean, detalle text);

DO $t$
DECLARE
  v_cliente uuid; v_otro uuid;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_g_off uuid;
  v_e1 uuid; v_e2 uuid;
  v_ver  timestamptz;      -- version viva del evento 1
  v_ver2 timestamptz;      -- version viva del evento 2
  v_ver_vieja timestamptz; -- version caducada a proposito
  v_r jsonb; v_r2 jsonb; v_get jsonb; v_srv jsonb; v_pay jsonb;
  v_prop uuid; v_item1 uuid; v_item_snap uuid; v_quote uuid;
  v_h_a text; v_h_b text;
  v_n int; v_n2 int; v_locks int; v_desacuerdo int;
  v_q_a int; v_q_d int; v_rv_a int; v_rv_d int; v_nt_a int; v_nt_d int;
  v_chk_grp uuid; v_chk_status text; v_chk_dur int; v_chk_quote uuid;
  v_ant_grp uuid; v_ant_dur int;
  v_nombre_g3 text;        -- nombre real del proveedor elegido en la prueba 26
BEGIN
  -- ══ DATOS AISLADOS ════════════════════════════════════════════════════
  SELECT p.id INTO v_cliente FROM public.profiles p
   WHERE p.role = 'client' ORDER BY p.id LIMIT 1;
  IF v_cliente IS NULL THEN
    RAISE EXCEPTION 'No hay perfil con role=client. No se puede probar.';
  END IF;

  SELECT p.id INTO v_otro FROM public.profiles p
   WHERE p.id <> v_cliente ORDER BY p.id LIMIT 1;
  IF v_otro IS NULL THEN
    RAISE EXCEPTION 'Hace falta un segundo usuario para la prueba de propiedad.';
  END IF;

  SELECT g.id INTO v_g1 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' ORDER BY g.id LIMIT 1;
  SELECT g.id INTO v_g2 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' AND g.id <> v_g1
   ORDER BY g.id LIMIT 1;
  SELECT g.id INTO v_g3 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available'
     AND g.id NOT IN (v_g1, v_g2) ORDER BY g.id LIMIT 1;
  IF v_g1 IS NULL OR v_g2 IS NULL OR v_g3 IS NULL THEN
    RAISE EXCEPTION 'Hacen falta 3 proveedores vigentes.';
  END IF;

  SELECT g.id INTO v_g_off FROM public.groups g
   WHERE coalesce(g.availability,'available') <> 'available'
      OR coalesce(g.is_active,false) IS NOT TRUE
      OR g.suspended_at IS NOT NULL
   ORDER BY g.id LIMIT 1;

  INSERT INTO public.events
    (client_id, event_date, event_time, end_time, address,
     event_municipio, event_estado, name, event_type, guest_count, budget_max)
  VALUES (v_cliente, current_date+60, '20:00', '02:00',
          'ZZ-PRUEBA-749 principal', 'Zapopan', 'Jalisco',
          'ZZ-PRUEBA-749', 'fiesta_privada', 80, 50000)
  RETURNING id INTO v_e1;

  INSERT INTO public.events
    (client_id, event_date, event_time, address,
     event_municipio, event_estado, name, event_type, guest_count)
  VALUES (v_cliente, current_date+61, '21:00', 'ZZ-PRUEBA-749 vaciado',
          'Zapopan', 'Jalisco', 'ZZ-PRUEBA-749-B', 'fiesta_privada', 40)
  RETURNING id INTO v_e2;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cliente, 'role','authenticated')::text, true);

  -- ══ 1. GUARDAR POR PRIMERA VEZ ════════════════════════════════════════
  v_pay := jsonb_build_array(
    jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
      'duration_hours',5,'group_id',v_g1,
      'category_details', jsonb_build_object('nota','sin picante')),
    jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
      'duration_hours',4,'group_id',NULL));

  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_pay);
  v_prop := (v_r->>'proposal_id')::uuid;
  v_ver  := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n  FROM public.party_proposals WHERE event_id=v_e1;
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items
   WHERE proposal_id=v_prop AND item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (1,'Guardar la fiesta por primera vez (sin version)',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=2 AND v_n=1 AND v_n2=2
      AND (v_r->>'status')='draft' AND v_ver IS NOT NULL,
    format('ok=%s nuevos=%s propuestas=%s items=%s devuelve_version=%s',
      v_r->>'ok', v_r->>'nuevos', v_n, v_n2, v_ver IS NOT NULL));

  -- ══ 2. SIN VERSION YA NO SE PUEDE GUARDAR ═════════════════════════════
  v_r2 := public.client_save_party_proposal(
            p_event_id => v_e1, p_servicios => v_pay);
  INSERT INTO _res VALUES (2,'Guardar sin version sobre una fiesta existente se rechaza',
    (v_r2->>'ok')::boolean IS FALSE AND (v_r2->>'error')='version_requerida'
      AND (v_r2->>'version_actual')::timestamptz = v_ver,
    format('error=%s dice_la_version_buena=%s',
      v_r2->>'error', (v_r2->>'version_actual')::timestamptz = v_ver));

  -- ══ 3. CON LA VERSION BUENA: NO DUPLICA ═══════════════════════════════
  v_ver_vieja := v_ver;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n  FROM public.party_proposals WHERE event_id=v_e1;
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items
   WHERE proposal_id=v_prop AND item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (3,'Repetir el guardado con su version no duplica nada',
    (v_r->>'proposal_id')::uuid=v_prop AND (v_r->>'nuevos')::int=0
      AND (v_r->>'actualizados')::int=2 AND (v_r->>'retirados')::int=0
      AND v_n=1 AND v_n2=2 AND v_ver > v_ver_vieja,
    format('nuevos=%s actualizados=%s propuestas=%s items=%s version_avanzo=%s',
      v_r->>'nuevos', v_r->>'actualizados', v_n, v_n2, v_ver > v_ver_vieja));

  -- ══ 4. CONFLICTO DE VERSION: EL SEGUNDO DISPOSITIVO NO PISA ═══════════
  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_a FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  v_r2 := public.client_save_party_proposal(
            p_event_id => v_e1,
            p_servicios => jsonb_build_array(jsonb_build_object(
              'categoria','grupo','genero','Norteño','slot_no',1,
              'duration_hours',12,'group_id',v_g3)),
            p_version => v_ver_vieja);          -- version CADUCADA

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (4,'Una version caducada NO pisa el cambio del otro dispositivo',
    (v_r2->>'ok')::boolean IS FALSE AND (v_r2->>'error')='conflicto_de_version'
      AND (v_r2->>'version_actual')::timestamptz = v_ver
      AND v_h_a = v_h_b,
    format('error=%s version_actual_correcta=%s nada_se_escribio=%s',
      v_r2->>'error', (v_r2->>'version_actual')::timestamptz = v_ver,
      v_h_a = v_h_b));

  -- ══ 5. TRAS EL CONFLICTO, RECARGAR Y GUARDAR SI FUNCIONA ══════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1,
           p_servicios => v_pay,
           p_version => (v_get->>'version')::timestamptz);
  v_ver := (v_r->>'version')::timestamptz;

  INSERT INTO _res VALUES (5,'Recargando la version, el guardado vuelve a funcionar',
    (v_get->>'version') IS NOT NULL AND (v_r->>'ok')::boolean IS TRUE,
    format('getter_devuelve_version=%s guardado_ok=%s',
      (v_get->>'version') IS NOT NULL, v_r->>'ok'));

  -- ══ 6. CAMBIAR PROVEEDOR: GANA LA ULTIMA ELECCION ═════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g2),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',NULL)));
  v_ver := (v_r->>'version')::timestamptz;

  SELECT i.group_id, i.id INTO v_chk_grp, v_item1
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.category='grupo'
    AND coalesce(i.genre,'')='Norteño' AND i.slot_no=1
    AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (6,'Cambiar de proveedor conserva la ultima eleccion',
    v_chk_grp = v_g2 AND (v_r->>'nuevos')::int = 0,
    format('proveedor_guardado_es_el_nuevo=%s filas_nuevas=%s',
      v_chk_grp = v_g2, v_r->>'nuevos'));

  -- ══ 7. VARIOS DEL MISMO GENERO ════════════════════════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',NULL)));
  v_ver := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.category='grupo'
     AND coalesce(i.genre,'')='Norteño' AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (7,'Dos servicios del mismo genero conviven (slot 1 y 2)',
    (v_r->>'ok')::boolean AND v_n=2 AND (v_r->>'nuevos')::int=1,
    format('ok=%s nortenos=%s nuevos=%s', v_r->>'ok', v_n, v_r->>'nuevos'));

  -- ══ 8-9. RECUPERAR: ORDEN, EVENTO Y VERSION ═══════════════════════════
  v_get := public.client_get_party_proposal(v_e1);

  INSERT INTO _res VALUES (8,'Recuperar devuelve los 3 servicios en orden',
    (v_get->>'ok')::boolean AND (v_get->>'existe')::boolean
      AND (v_get->>'total_servicios')::int=3
      AND (v_get#>>'{servicios,0,categoria}')='grupo'
      AND (v_get#>>'{servicios,0,slot_no}')='1'
      AND (v_get#>>'{servicios,1,slot_no}')='2'
      AND (v_get#>>'{servicios,2,categoria}')='comida'
      AND (v_get#>>'{servicios,0,position}')='0'
      AND (v_get#>>'{servicios,2,position}')='2',
    format('total=%s orden=[%s/%s, %s/%s, %s/%s]', v_get->>'total_servicios',
      v_get#>>'{servicios,0,categoria}', v_get#>>'{servicios,0,slot_no}',
      v_get#>>'{servicios,1,categoria}', v_get#>>'{servicios,1,slot_no}',
      v_get#>>'{servicios,2,categoria}', v_get#>>'{servicios,2,slot_no}'));

  INSERT INTO _res VALUES (9,'Recuperar trae el evento completo y la version',
    (v_get#>>'{evento,fecha}') IS NOT NULL
      AND (v_get#>>'{evento,hora}') IS NOT NULL
      AND (v_get#>>'{evento,municipio}')='Zapopan'
      AND (v_get#>>'{evento,estado}')='Jalisco'
      AND (v_get#>>'{evento,invitados}')='80'
      AND (v_get#>>'{evento,presupuesto_max}') IS NOT NULL
      AND (v_get->>'version')::timestamptz = v_ver,
    format('%s %s %s/%s invitados=%s version_coincide=%s',
      v_get#>>'{evento,fecha}', v_get#>>'{evento,hora}',
      v_get#>>'{evento,municipio}', v_get#>>'{evento,estado}',
      v_get#>>'{evento,invitados}', (v_get->>'version')::timestamptz = v_ver));

  -- ══ 10. HUECOS ════════════════════════════════════════════════════════
  SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
   WHERE value->>'categoria'='comida' LIMIT 1;

  INSERT INTO _res VALUES (10,'Un servicio sin proveedor se guarda y se marca hueco',
    (v_srv->>'hueco')::boolean IS TRUE AND v_srv->>'group_id' IS NULL
      AND v_srv->'proveedor'='null'::jsonb
      AND (v_srv->>'proveedor_perdido')::boolean IS FALSE
      AND v_srv->'proveedor_snapshot'='null'::jsonb,
    format('hueco=%s perdido=%s snapshot=%s', v_srv->>'hueco',
      v_srv->>'proveedor_perdido', v_srv->>'proveedor_snapshot'));

  -- ══ 11-12. PROPIEDAD DEL EVENTO ═══════════════════════════════════════
  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_a FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_otro, 'role','authenticated')::text, true);
  v_r   := public.client_save_party_proposal(
             p_event_id => v_e1, p_version => v_ver,
             p_servicios => jsonb_build_array(jsonb_build_object(
               'categoria','grupo','genero','Norteño','slot_no',1,
               'duration_hours',12,'group_id',v_g1)));
  v_get := public.client_get_party_proposal(v_e1);

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (11,'Otro cliente no puede guardar ni leer el evento ajeno',
    (v_r->>'error')='not_owner' AND (v_get->>'error')='not_owner' AND v_h_a=v_h_b,
    format('guardar=%s leer=%s datos_intactos=%s',
      v_r->>'error', v_get->>'error', v_h_a=v_h_b));

  PERFORM set_config('request.jwt.claims','',true);
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_version => v_ver,
           p_servicios => jsonb_build_array(jsonb_build_object(
             'categoria','grupo','slot_no',1,'duration_hours',5)));
  INSERT INTO _res VALUES (12,'Sin sesion se niega (fail-closed ante NULL)',
    (v_r->>'error')='not_owner', format('error=%s', v_r->>'error'));

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cliente, 'role','authenticated')::text, true);

  -- ══ 13-14. PROVEEDOR DUPLICADO E INEXISTENTE ══════════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Cumbia','slot_no',1,
        'duration_hours',5,'group_id',v_g1)));

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (13,'El mismo proveedor en dos servicios se rechaza sin escribir',
    (v_r->>'error')='proveedor_repetido' AND v_h_a=v_h_b,
    format('error=%s estado_sin_cambios=%s', v_r->>'error', v_h_a=v_h_b));

  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object(
      'categoria','grupo','genero','Norteño','slot_no',1,'duration_hours',5,
      'group_id','00000000-0000-0000-0000-000000000000')));
  INSERT INTO _res VALUES (14,'Un proveedor inexistente se rechaza antes de escribir',
    (v_r->>'error')='proveedor_inexistente', format('error=%s', v_r->>'error'));

  -- ══ 15-18. LIMITES ════════════════════════════════════════════════════
  SELECT jsonb_agg(jsonb_build_object('categoria','grupo','genero','G'||(i/4)::text,
           'slot_no',(i%4)+1,'duration_hours',3))
  INTO v_srv FROM generate_series(0,12) i;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_srv, p_version => v_ver);
  INSERT INTO _res VALUES (15,'Mas de 12 servicios se rechaza',
    (v_r->>'error')='demasiados_servicios', format('error=%s', v_r->>'error'));

  SELECT jsonb_agg(jsonb_build_object('categoria','grupo','genero','Norteño',
           'slot_no',i,'duration_hours',3))
  INTO v_srv FROM generate_series(1,5) i;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_srv, p_version => v_ver);
  INSERT INTO _res VALUES (16,'Mas de 4 del mismo genero se rechaza',
    (v_r->>'error')='demasiados_slots', format('error=%s', v_r->>'error'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',2)));
  v_r2 := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',13)));
  INSERT INTO _res VALUES (17,'Duracion fuera de 3..12 se rechaza por los dos lados',
    (v_r->>'error')='duracion_fuera_de_rango'
      AND (v_r2->>'error')='duracion_fuera_de_rango',
    format('h2=%s h13=%s', v_r->>'error', v_r2->>'error'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',NULL,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := (v_r->>'version')::timestamptz;
  INSERT INTO _res VALUES (18,'Una duracion nula si se acepta (servicio sin horas aun)',
    (v_r->>'ok')::boolean IS TRUE,
    format('ok=%s %s', v_r->>'ok', coalesce(v_r->>'error','-')));

  -- ══ 19-20. VACIADO (en el evento 2) ═══════════════════════════════════
  v_r := public.client_save_party_proposal(p_event_id => v_e2,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',5,'group_id',v_g1)));
  v_ver2 := (v_r->>'version')::timestamptz;

  v_r2 := public.client_save_party_proposal(p_event_id => v_e2,
            p_servicios => '[]'::jsonb, p_version => v_ver2);
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status IN ('suggested','requested');
  INSERT INTO _res VALUES (19,'Un guardado vacio NO borra la fiesta sin confirmacion',
    (v_r2->>'error')='vaciado_no_confirmado' AND v_n=1,
    format('error=%s items_que_sobreviven=%s', v_r2->>'error', v_n));

  v_r2 := public.client_save_party_proposal(p_event_id => v_e2,
            p_servicios => '[]'::jsonb, p_version => v_ver2,
            p_permitir_vaciar => true);
  v_ver2 := (v_r2->>'version')::timestamptz;
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status IN ('suggested','requested');
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status='removed' AND i.removed_at IS NOT NULL;
  INSERT INTO _res VALUES (20,'Vaciar a proposito si funciona y deja historico',
    (v_r2->>'ok')::boolean AND v_n=0 AND v_n2=1,
    format('ok=%s vivos=%s retirados_con_fecha=%s', v_r2->>'ok', v_n, v_n2));

  -- ══ 21-22. SERVICIOS YA COTIZADOS: INMUTABLES ═════════════════════════
  INSERT INTO public.quotes
    (client_id, group_id, event_id, event_type, event_address, event_municipio,
     event_estado, event_date, event_time, duration_hours, venue_covered,
     venue_size, needs_sound, status)
  VALUES (v_cliente, v_g2, v_e1, 'fiesta_privada', 'ZZ-PRUEBA-749 principal',
          'Zapopan','Jalisco', current_date+60, '20:00', 5,
          'no_se','salon_mediano','si_100','pending')
  RETURNING id INTO v_quote;

  SELECT i.id INTO v_item1 FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.category='grupo'
     AND coalesce(i.genre,'')='Norteño' AND i.slot_no=1
     AND i.item_status IN ('suggested','requested');

  UPDATE public.party_proposal_items
     SET item_status='requested', quote_id=v_quote, updated_at=now()
   WHERE id=v_item1;

  SELECT i.group_id, i.duration_hours INTO v_ant_grp, v_ant_dur
  FROM public.party_proposal_items i WHERE i.id=v_item1;

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',11,'group_id',v_g1),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);

  SELECT i.group_id, i.item_status, i.duration_hours, i.quote_id
  INTO v_chk_grp, v_chk_status, v_chk_dur, v_chk_quote
  FROM public.party_proposal_items i WHERE i.id=v_item1;

  INSERT INTO _res VALUES (21,'Un servicio ya cotizado no se altera ni se retira',
    (v_r->>'ok')::boolean AND (v_r->>'protegidos')::int >= 1
      AND jsonb_array_length(v_r->'protegidos_detalle') >= 1
      AND v_chk_grp IS NOT DISTINCT FROM v_ant_grp
      AND v_chk_dur IS NOT DISTINCT FROM v_ant_dur
      AND v_chk_status='requested' AND v_chk_quote IS NOT NULL,
    format('protegidos=%s proveedor_intacto=%s horas_intactas=%s status=%s',
      v_r->>'protegidos', v_chk_grp IS NOT DISTINCT FROM v_ant_grp,
      v_chk_dur IS NOT DISTINCT FROM v_ant_dur, v_chk_status));

  INSERT INTO _res VALUES (22,'El descarte NO es silencioso: dice cual y por que',
    (v_r#>>'{protegidos_detalle,0,motivo}')='cotizacion_ya_enviada'
      AND (v_r#>>'{protegidos_detalle,0,categoria}')='grupo'
      AND (v_r#>>'{protegidos_detalle,0,slot_no}')='1',
    format('motivo=%s servicio=%s/%s', v_r#>>'{protegidos_detalle,0,motivo}',
      v_r#>>'{protegidos_detalle,0,categoria}',
      v_r#>>'{protegidos_detalle,0,slot_no}'));

  -- ══ 23. HISTORICO ═════════════════════════════════════════════════════
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status='removed'
     AND i.removed_at IS NOT NULL;
  v_get := public.client_get_party_proposal(v_e1);
  INSERT INTO _res VALUES (23,'Los servicios retirados se conservan como historico',
    v_n >= 1 AND (v_get->>'historicos')::int = v_n,
    format('removed=%s historicos_reportados=%s', v_n, v_get->>'historicos'));

  -- ══ 24-25. PROVEEDOR NO DISPONIBLE ════════════════════════════════════
  IF v_g_off IS NULL THEN
    INSERT INTO _res VALUES (24,'Proveedor no disponible: se informa sin borrarlo',
      NULL,'NO EVALUABLE: hoy no hay proveedores no disponibles en produccion '
           'y este archivo no apaga ninguno.');
  ELSE
    v_r := public.client_save_party_proposal(p_event_id => v_e2,
      p_version => v_ver2, p_permitir_vaciar => true,
      p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
        'genero','Norteño','slot_no',1,'duration_hours',5,'group_id',v_g_off)));
    v_ver2 := coalesce((v_r->>'version')::timestamptz, v_ver2);
    v_get := public.client_get_party_proposal(v_e2);
    SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value LIMIT 1;
    INSERT INTO _res VALUES (24,'Proveedor no disponible: se informa sin borrarlo',
      (v_r->>'ok')::boolean
        AND (v_srv->>'group_id')::uuid = v_g_off
        AND (v_srv#>>'{proveedor,vigente}')='false'
        AND (v_srv#>>'{proveedor,motivo_no_vigente}') IS NOT NULL,
      format('eleccion_conservada=%s vigente=%s motivo=%s',
        (v_srv->>'group_id')::uuid = v_g_off, v_srv#>>'{proveedor,vigente}',
        v_srv#>>'{proveedor,motivo_no_vigente}'));
  END IF;

  SELECT count(*) INTO v_desacuerdo FROM public.groups g
   WHERE coalesce(g.is_active AND g.suspended_at IS NULL
                  AND coalesce(g.availability,'available')='available', false)
      <> ((g.is_active AND g.suspended_at IS NULL)
          AND (coalesce(g.availability,'available')='available'));
  INSERT INTO _res VALUES (25,'El criterio de vigencia coincide con el motor (sql/738)',
    v_desacuerdo = 0,
    format('en_desacuerdo=%s de %s', v_desacuerdo,
      (SELECT count(*) FROM public.groups)));

  -- ══ 26-28. EVIDENCIA DEL PROVEEDOR ELEGIDO ════════════════════════════
  -- 26: la copia se captura EN EL MOMENTO DE ELEGIR. Por eso aqui se hace una
  --     eleccion NUEVA y se mira el snapshot que deja ESE guardado, en vez de
  --     buscar un item que ya trajera proveedor de antes.
  --
  --     POR QUE CAMBIO: la version anterior buscaba
  --     (group_id IS NOT NULL AND item_status='suggested') y no encontraba
  --     ninguna fila, porque en este punto el unico item con proveedor es el
  --     'requested' de la prueba 21, y el otro que tenia proveedor lo retiro
  --     —correctamente— ese mismo guardado. Era un defecto de orden de las
  --     pruebas, no de sql/748.
  SELECT g.name INTO v_nombre_g3 FROM public.groups g WHERE g.id = v_g3;

  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      -- El ya cotizado sigue en el envio: es inmutable y no debe estorbar.
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',11,'group_id',v_g1),
      -- LA ELECCION NUEVA: este servicio no tenia proveedor hasta ahora.
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',v_g3)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);

  SELECT i.id, i.group_snapshot INTO v_item_snap, v_srv
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.category='comida'
    AND coalesce(i.genre,'')='Comida' AND i.slot_no=1
    AND i.item_status='suggested';

  -- Se exige que el nombre real exista, para que la comparacion signifique
  -- algo: si g.name fuera NULL, comparar NULL con NULL no probaria nada.
  INSERT INTO _res VALUES (26,'Al elegir un proveedor se guarda copia de sus datos',
    (v_r->>'ok')::boolean
      AND v_srv IS NOT NULL
      AND (v_srv->>'group_id')::uuid = v_g3
      AND v_nombre_g3 IS NOT NULL
      AND (v_srv->>'nombre') IS NOT DISTINCT FROM v_nombre_g3
      AND (v_srv->>'capturado_en') IS NOT NULL,
    format('ok=%s snapshot_es_del_elegido=%s nombre=%s capturado=%s',
      v_r->>'ok', (v_srv->>'group_id')::uuid = v_g3,
      coalesce(v_srv->>'nombre','(null)'),
      coalesce(v_srv->>'capturado_en','(null)')));

  -- 27: si BORRAN al proveedor, la FK pone group_id en NULL. Se simula
  --     exactamente eso (anulando group_id a mano, que es lo unico que hace
  --     ON DELETE SET NULL) SIN borrar ni modificar ningun proveedor real.
  --     Se comprueba que el snapshot ORIGINAL sobrevive y que el getter
  --     devuelve proveedor_perdido=true con el nombre correcto.
  IF v_item_snap IS NULL THEN
    INSERT INTO _res VALUES (27,'Proveedor borrado: no se pierde la evidencia',
      NULL,'NO EVALUABLE: la prueba 26 no dejo ningun item con proveedor elegido.');
  ELSE
    UPDATE public.party_proposal_items SET group_id = NULL WHERE id = v_item_snap;
    v_get := public.client_get_party_proposal(v_e1);
    SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
     WHERE (value->>'item_id')::uuid = v_item_snap;

    INSERT INTO _res VALUES (27,'Proveedor borrado: no se pierde la evidencia',
      (v_srv->>'proveedor_perdido')::boolean IS TRUE
        AND (v_srv->>'group_id') IS NULL
        AND (v_srv#>>'{proveedor_snapshot,group_id}')::uuid = v_g3
        AND v_nombre_g3 IS NOT NULL
        AND (v_srv#>>'{proveedor_snapshot,nombre}') IS NOT DISTINCT FROM v_nombre_g3,
      format('perdido=%s group_id=%s nombre_conservado=%s (esperado=%s)',
        v_srv->>'proveedor_perdido', coalesce(v_srv->>'group_id','(null)'),
        coalesce(v_srv#>>'{proveedor_snapshot,nombre}','(null)'),
        coalesce(v_nombre_g3,'(null)')));
  END IF;

  -- 28: soltar al proveedor A PROPOSITO no deja evidencia, y asi se
  --     distingue de que lo hayan borrado.
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',NULL),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  v_get := public.client_get_party_proposal(v_e1);
  SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
   WHERE value->>'categoria'='grupo' AND value->>'slot_no'='2';

  INSERT INTO _res VALUES (28,'Soltar al proveedor a proposito NO se confunde con perderlo',
    v_srv IS NOT NULL
      AND (v_srv->>'group_id') IS NULL
      AND (v_srv->>'proveedor_perdido')::boolean IS FALSE
      AND v_srv->'proveedor_snapshot'='null'::jsonb,
    format('group_id=%s perdido=%s snapshot=%s',
      coalesce(v_srv->>'group_id','(null)'), v_srv->>'proveedor_perdido',
      v_srv->>'proveedor_snapshot'));

  -- ══ 29-30. IDENTIDAD RESPETADA, CAMBIOS VALIDOS NO SE PIERDEN ═════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      -- misma identidad, cambia duracion Y preferencias
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',6,'category_details',jsonb_build_object('dieta','vegana')),
      -- misma identidad, cambia proveedor
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  v_get := public.client_get_party_proposal(v_e1);

  SELECT count(*) INTO v_n FROM jsonb_array_elements(v_get->'servicios') s
   WHERE (s->>'categoria'='comida' AND s->>'slot_no'='1'
          AND (s->>'duration_hours')='6'
          AND (s#>>'{category_details,dieta}')='vegana')
      OR (s->>'categoria'='grupo' AND s->>'slot_no'='2'
          AND (s->>'group_id')::uuid = v_g3);

  INSERT INTO _res VALUES (29,'Dos cambios validos a la vez se aplican los dos',
    v_n = 2,
    format('cambios_aplicados=%s de 2 (duracion+preferencias y proveedor)', v_n));

  -- El mismo contenido en otro ORDEN no crea filas nuevas: la identidad no
  -- depende de la posicion en el arreglo.
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');
  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',6,'category_details',jsonb_build_object('dieta','vegana'))));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (30,'Reordenar el envio no crea duplicados',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=0 AND v_n=v_n2,
    format('nuevos=%s items antes=%s despues=%s', v_r->>'nuevos', v_n, v_n2));

  -- ══ 31-33. IDEMPOTENCIA, ATOMICIDAD Y EL LOCK ═════════════════════════
  v_pay := jsonb_build_array(
    jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
      'duration_hours',4,'group_id',NULL),
    jsonb_build_object('categoria','comida','genero','Café y postres','slot_no',1,
      'duration_hours',3,'group_id',v_g1));

  v_r := public.client_save_party_proposal(p_event_id => v_e1,
           p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r->>'version')::timestamptz;
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_a FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  v_r2 := public.client_save_party_proposal(p_event_id => v_e1,
            p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r2->>'version')::timestamptz;
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_b FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (31,'Guardar dos veces lo mismo deja el mismo estado',
    v_h_a=v_h_b AND (v_r2->>'nuevos')::int=0,
    format('estado_identico=%s filas_nuevas=%s', v_h_a=v_h_b, v_r2->>'nuevos'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','fotografos','genero','Fotografía',
        'slot_no',1,'duration_hours',6,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Banda','slot_no',1,
        'duration_hours',99)));
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_b FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (32,'Un envio con un error no guarda el resto a medias',
    (v_r->>'ok')::boolean IS FALSE AND v_h_a=v_h_b,
    format('error=%s estado_sin_cambios=%s (no aparecio fotografia)',
      v_r->>'error', v_h_a=v_h_b));

  SELECT count(*) INTO v_locks FROM pg_locks
   WHERE locktype='advisory' AND pid=pg_backend_pid();
  INSERT INTO _res VALUES (33,'El advisory lock se toma de verdad',
    v_locks >= 1,
    format('locks=%s (la concurrencia real necesita dos sesiones: ver el final)',
      v_locks));

  -- ══ 34. SIN COTIZACIONES, RESERVAS NI AVISOS ══════════════════════════
  SELECT count(*) INTO v_q_a  FROM public.quotes;
  SELECT count(*) INTO v_rv_a FROM public.reservations;
  SELECT count(*) INTO v_nt_a FROM public.notifications;

  v_get := public.client_get_party_proposal(v_e1);
  PERFORM public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','comida',
      'genero','Comida','slot_no',1,'duration_hours',6,'group_id',v_g3)));
  PERFORM public.client_get_party_proposal(v_e1);

  SELECT count(*) INTO v_q_d  FROM public.quotes;
  SELECT count(*) INTO v_rv_d FROM public.reservations;
  SELECT count(*) INTO v_nt_d FROM public.notifications;

  INSERT INTO _res VALUES (34,'Guardar y recuperar no crea cotizaciones, reservas ni avisos',
    v_q_d=v_q_a AND v_rv_d=v_rv_a AND v_nt_d=v_nt_a,
    format('quotes %s->%s | reservations %s->%s | notifications %s->%s',
      v_q_a,v_q_d, v_rv_a,v_rv_d, v_nt_a,v_nt_d));

  -- ══ 35-36. SEGURIDAD DE LAS FUNCIONES ═════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public'
     AND p.proname IN ('client_save_party_proposal','client_get_party_proposal')
     AND p.prosecdef
     AND p.proconfig @> array['search_path=pg_catalog, public']
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  INSERT INTO _res VALUES (35,'Permisos minimos y search_path seguro en las dos RPC',
    v_n=2, format('correctas=%s de 2', v_n));

  SELECT count(*) INTO v_n FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname='client_get_party_proposal'
     AND p.provolatile='s';
  INSERT INTO _res VALUES (36,'La RPC de recuperacion es STABLE (solo lectura)',
    v_n=1, format('stable=%s', v_n=1));

  -- ══ 37-39. ESQUEMA DEL QUE DEPENDEMOS ═════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico'
     AND indexdef LIKE '%UNIQUE%' AND indexdef LIKE '%category%'
     AND indexdef LIKE '%COALESCE(genre%' AND indexdef LIKE '%slot_no%'
     AND indexdef LIKE '%suggested%';
  INSERT INTO _res VALUES (37,'ux_ppi_servicio_unico conserva su definicion',
    v_n=1, format('coincide=%s', v_n=1));

  SELECT count(*) INTO v_n FROM pg_constraint con
    JOIN pg_class c ON c.oid=con.conrelid
   WHERE c.relname='party_proposal_items'
     AND con.conname='party_proposal_items_group_id_fkey'
     AND con.confdeltype='n';
  INSERT INTO _res VALUES (38,'La FK de group_id sigue siendo ON DELETE SET NULL',
    v_n=1, format('intacta=%s (de ella depende proveedor_perdido)', v_n=1));

  BEGIN
    INSERT INTO public.party_proposals (event_id, status) VALUES (v_e1,'draft');
    INSERT INTO _res VALUES (39,'Una segunda propuesta viva del mismo evento es imposible',
      false,'FALLO: la base acepto una segunda propuesta viva.');
  EXCEPTION WHEN unique_violation THEN
    INSERT INTO _res VALUES (39,'Una segunda propuesta viva del mismo evento es imposible',
      true,'ux_pp_event_viva la rechazo, como debe.');
  END;

END;
$t$;

SELECT n,
       CASE WHEN paso IS NULL THEN 'NO EVALUABLE'
            WHEN paso THEN 'PASA' ELSE '*** FALLA ***' END AS resultado,
       caso, detalle
FROM _res ORDER BY n;

SELECT count(*) FILTER (WHERE paso IS TRUE)  AS pasan,
       count(*) FILTER (WHERE paso IS FALSE) AS fallan,
       count(*) FILTER (WHERE paso IS NULL)  AS no_evaluables,
       count(*)                              AS total
FROM _res;

ROLLBACK;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DEL ENSAYO: COMPROBAR QUE NO QUEDO NADA
-- ═══════════════════════════════════════════════════════════════════════════
-- Ejecuta esto APARTE, cuando el script de arriba haya terminado. Todo debe
-- salir en cero.
--
--   SELECT
--     (SELECT count(*) FROM public.events
--       WHERE address LIKE 'ZZ-PRUEBA-749%')                AS eventos_de_prueba,
--     (SELECT count(*) FROM public.quotes
--       WHERE event_address LIKE 'ZZ-PRUEBA-749%')          AS cotizaciones_de_prueba,
--     (SELECT count(*) FROM public.party_proposals)          AS propuestas,
--     (SELECT count(*) FROM public.party_proposal_items)     AS items,
--     (SELECT count(*) FROM public.groups
--       WHERE updated_at > now() - interval '10 minutes')    AS proveedores_tocados;
--
-- ═══════════════════════════════════════════════════════════════════════════
-- PENDIENTE: CONCURRENCIA REAL ENTRE DOS CONEXIONES
-- ═══════════════════════════════════════════════════════════════════════════
-- Esto NO lo prueba el script. Hacen falta DOS sesiones simultaneas sobre un
-- evento de prueba, y ahora hay DOS cosas que observar, no una:
--
--   Sesion A                                   Sesion B
--   --------                                   --------
--   BEGIN;
--   SELECT client_get_party_proposal(E);
--     -- guarda la version V
--                                              BEGIN;
--                                              SELECT client_get_party_proposal(E);
--                                                -- tambien lee V
--   SELECT client_save_party_proposal(
--     p_event_id=>E, p_servicios=>P1,
--     p_version=>V);
--   COMMIT;
--                                              SELECT client_save_party_proposal(
--                                                p_event_id=>E, p_servicios=>P2,
--                                                p_version=>V);
--                                              -- 1) se BLOQUEA hasta el COMMIT de A
--                                              -- 2) al avanzar, devuelve
--                                              --    error=conflicto_de_version
--                                              --    y NO escribe P2
--                                              ROLLBACK;
--
-- QUE HAY QUE OBSERVAR
--   1. B se bloquea mientras A no cierra  -> el advisory lock serializa.
--   2. B recibe `conflicto_de_version`     -> el control optimista funciona.
--   3. P2 NO se guardo                     -> no hubo perdida de actualizacion.
--   4. B puede recargar y reintentar        -> y entonces si guarda.
--
-- Si el punto 2 no se cumple, el control de version no esta funcionando y hay
-- que detenerse antes de conectar las pantallas.
-- ═══════════════════════════════════════════════════════════════════════════
