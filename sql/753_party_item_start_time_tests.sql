-- ═══════════════════════════════════════════════════════════════════════════
-- sql/753 — PRUEBAS de la hora por servicio (sql/752)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR todavia. Entregada para autorizacion.
--
-- REQUISITO: sql/752 aplicado, o ejecutado en la misma transaccion (que es
-- como se usa en el ensayo en seco).
--
-- ── ESTE ARCHIVO NO DEJA NADA ─────────────────────────────────────────────
--   Todo va en UNA transaccion que termina en ROLLBACK.
--
--   QUE ESCRIBE (y se deshace): UN evento de prueba marcado
--   'ZZ-PRUEBA-753', con su propuesta y sus servicios. **NINGUNA cotizacion**,
--   ninguna reserva, ningun pago, ningun aviso.
--
--   El aislamiento ya quedo auditado en sql/749 y aqui es menor, porque no se
--   crea ninguna cotizacion: los unicos triggers implicados son los de
--   `events` (`set_updated_at_events`, que no hace HTTP ni avisa a nadie) y
--   las tablas de propuestas, que NO TIENEN NI UN TRIGGER. No hay secuencias
--   en juego (todos los ids son uuid), asi que el ROLLBACK revierte el 100 %.
--
-- ── LO QUE ESTE ARCHIVO NO PUEDE PROBAR ───────────────────────────────────
--   · Los servicios ya cotizados (item_status='requested') necesitan una
--     cotizacion real por `chk_ppi_requested_tiene_quote`. Ese camino lo
--     cubren las pruebas 21 y 22 de sql/749, que SI crea una; por eso el
--     ensayo en seco debe correr **752 + 753 + 749**, para comprobar de paso
--     que las 39 pruebas anteriores siguen pasando con las funciones nuevas.
--   · La concurrencia real entre dos conexiones (sigue pendiente desde la
--     Fase 2).
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';

CREATE TEMP TABLE _res (n int, caso text, paso boolean, detalle text);

DO $t$
DECLARE
  v_cliente uuid;
  v_g1 uuid; v_g2 uuid;
  v_e1 uuid;
  v_ver timestamptz;
  v_r jsonb; v_get jsonb; v_srv jsonb;
  v_prop uuid; v_item uuid;
  v_n int; v_n2 int;
  v_hora time; v_hora2 time;
  v_h_a text; v_h_b text;   -- huellas del estado, para probar que no se escribio
  -- Fotos de las fiestas REALES, para probar que no se tocan.
  v_reales_items int; v_reales_con_grupo int; v_reales_con_hora int;
  v_reales_items_fin int; v_reales_con_grupo_fin int;
  v_q_a int; v_rv_a int; v_nt_a int;
  v_q_d int; v_rv_d int; v_nt_d int;
BEGIN
  -- ══ FOTO DE LO REAL, ANTES DE TOCAR NADA ══════════════════════════════
  SELECT count(*), count(*) FILTER (WHERE group_id IS NOT NULL),
         count(*) FILTER (WHERE start_time IS NOT NULL)
  INTO v_reales_items, v_reales_con_grupo, v_reales_con_hora
  FROM public.party_proposal_items;

  SELECT count(*) INTO v_q_a  FROM public.quotes;
  SELECT count(*) INTO v_rv_a FROM public.reservations;
  SELECT count(*) INTO v_nt_a FROM public.notifications;

  -- ══ 1. LA COLUMNA ════════════════════════════════════════════════════
  SELECT count(*) INTO v_n
  FROM information_schema.columns
  WHERE table_schema='public' AND table_name='party_proposal_items'
    AND column_name='start_time' AND data_type='time without time zone'
    AND is_nullable='YES' AND column_default IS NULL;
  INSERT INTO _res VALUES (1,'start_time existe: time, nullable, sin default',
    v_n=1, format('coincide=%s', v_n=1));

  -- ══ 2. LAS FIESTAS QUE YA EXISTEN NO RECIBIERON NINGUNA HORA ═════════
  INSERT INTO _res VALUES (2,'Las fiestas existentes no reciben hora inventada',
    v_reales_con_hora = 0,
    format('servicios reales=%s con hora=%s (debe ser 0)',
      v_reales_items, v_reales_con_hora));

  -- ══ DATOS DE PRUEBA ══════════════════════════════════════════════════
  SELECT p.id INTO v_cliente FROM public.profiles p
   WHERE p.role='client' ORDER BY p.id LIMIT 1;
  IF v_cliente IS NULL THEN
    RAISE EXCEPTION 'No hay perfil con role=client. No se puede probar.';
  END IF;

  SELECT g.id INTO v_g1 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' ORDER BY g.id LIMIT 1;
  SELECT g.id INTO v_g2 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' AND g.id <> v_g1
   ORDER BY g.id LIMIT 1;
  IF v_g1 IS NULL OR v_g2 IS NULL THEN
    RAISE EXCEPTION 'Hacen falta 2 proveedores vigentes.';
  END IF;

  INSERT INTO public.events
    (client_id, event_date, event_time, end_time, address,
     event_municipio, event_estado, name, event_type, guest_count)
  VALUES (v_cliente, current_date+90, '20:00', '03:00',
          'ZZ-PRUEBA-753', 'Zapopan', 'Jalisco',
          'ZZ-PRUEBA-753', 'fiesta_privada', 120)
  RETURNING id INTO v_e1;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cliente, 'role','authenticated')::text, true);

  -- ══ 3. GUARDAR CON HORA POR SERVICIO ═════════════════════════════════
  -- Dos grupos SEGUIDOS con media hora de descanso entre ellos, que es el
  -- caso que motivo toda esta etapa.
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',3,'start_time','20:00','group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'start_time','23:30','group_id',v_g2)));
  v_prop := (v_r->>'proposal_id')::uuid;
  v_ver  := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n FROM public.party_proposal_items
   WHERE proposal_id=v_prop AND start_time IS NOT NULL;
  INSERT INTO _res VALUES (3,'Se guarda una hora distinta por servicio',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=2 AND v_n=2,
    format('ok=%s nuevos=%s con_hora=%s', v_r->>'ok', v_r->>'nuevos', v_n));

  -- ══ 4. EL GETTER LA DEVUELVE ═════════════════════════════════════════
  v_get := public.client_get_party_proposal(v_e1);
  INSERT INTO _res VALUES (4,'Recuperar devuelve la hora de cada servicio',
    (v_get->>'ok')::boolean
      AND (v_get#>>'{servicios,0,start_time}') LIKE '20:00%'
      AND (v_get#>>'{servicios,1,start_time}') LIKE '23:30%',
    format('s0=%s s1=%s', v_get#>>'{servicios,0,start_time}',
           v_get#>>'{servicios,1,start_time}'));

  -- ══ 5. DOS SERVICIOS SEGUIDOS CON DESCANSO: PERMITIDO ════════════════
  -- 20:00+3h = 23:00, el siguiente a las 23:30 -> media hora de hueco.
  INSERT INTO _res VALUES (5,'Dos grupos seguidos con descanso de 30 min se permiten',
    (v_r->>'ok')::boolean,
    'no se valida solape entre proveedores distintos, a proposito');

  -- ══ 6. LA CLAVE AUSENTE CONSERVA LA HORA GUARDADA ════════════════════
  -- Es el caso de una app vieja que todavia no manda start_time. Si lo
  -- borrara, el cliente perderia los horarios que acaba de poner.
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      -- SIN la clave start_time, y cambiando otra cosa (la duracion)
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g2)));

  SELECT i.start_time, i.duration_hours INTO v_hora, v_n
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.category='grupo'
    AND coalesce(i.genre,'')='Norteño' AND i.slot_no=1
    AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (6,'Guardar SIN la clave start_time conserva la hora',
    (v_r->>'ok')::boolean AND v_hora = TIME '20:00' AND v_n = 4,
    format('hora_conservada=%s duracion_si_cambio=%s', v_hora, v_n));

  -- ══ 7. UN NULL EXPLICITO SI LA BORRA ═════════════════════════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time',NULL,'group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'start_time','23:30','group_id',v_g2)));

  SELECT i.start_time INTO v_hora
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.slot_no=1
    AND i.item_status IN ('suggested','requested');
  SELECT i.start_time INTO v_hora2
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.slot_no=2
    AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (7,'Un null explicito borra la hora (y solo esa)',
    (v_r->>'ok')::boolean AND v_hora IS NULL AND v_hora2 = TIME '23:30',
    format('slot1=%s slot2=%s', coalesce(v_hora::text,'(null)'), v_hora2));

  -- ══ 8. HORA INVALIDA: SE RECHAZA Y NO ESCRIBE NADA ═══════════════════
  SELECT md5(string_agg(i.id::text||coalesce(i.start_time::text,'-')||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_a FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time','las nueve','group_id',v_g1)));

  SELECT md5(string_agg(i.id::text||coalesce(i.start_time::text,'-')||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (8,'Una hora invalida se rechaza sin escribir nada',
    (v_r->>'error')='hora_invalida' AND v_h_a = v_h_b,
    format('error=%s estado_sin_cambios=%s', v_r->>'error', v_h_a = v_h_b));

  -- ══ 9. SERVICIO SIN HORA: SE GUARDA EN NULL, NO SE INVENTA ═══════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time','20:00','group_id',v_g1),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_get := public.client_get_party_proposal(v_e1);
  SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
   WHERE value->>'categoria'='comida';

  INSERT INTO _res VALUES (9,'Un servicio sin hora queda en null (hereda la del evento)',
    (v_r->>'ok')::boolean AND v_srv->'start_time' = 'null'::jsonb,
    format('start_time=%s', coalesce(v_srv->>'start_time','(null)')));

  -- ══ 10. GUARDAR DE NUEVO NO BORRA NADA DEL CLIENTE ═══════════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time','20:00','group_id',v_g1,
        'category_details', jsonb_build_object('nota','sin picante')),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'start_time','21:00')));
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time','20:00','group_id',v_g1,
        'category_details', jsonb_build_object('nota','sin picante')),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'start_time','21:00')));

  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop
     AND i.item_status IN ('suggested','requested')
     AND i.start_time IS NOT NULL
     AND (i.group_id IS NOT NULL OR i.category='comida')
     AND (i.category <> 'grupo' OR i.category_details->>'nota' = 'sin picante');

  INSERT INTO _res VALUES (10,'Guardar dos veces no borra hora, proveedor ni preferencias',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=0 AND v_n=2,
    format('nuevos=%s servicios_intactos=%s de 2', v_r->>'nuevos', v_n));

  -- ══ 11. DOS SERVICIOS A LA MISMA HORA: PERMITIDO ═════════════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',4,'start_time','21:00','group_id',v_g1),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'start_time','21:00')));
  INSERT INTO _res VALUES (11,'Dos servicios simultaneos se permiten',
    (v_r->>'ok')::boolean,
    format('ok=%s (la comida y el grupo pueden coincidir)', v_r->>'ok'));

  -- ══ 12. EL MISMO PROVEEDOR EN DOS SERVICIOS SIGUE RECHAZADO ══════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',3,'start_time','20:00','group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'start_time','23:30','group_id',v_g1)));
  INSERT INTO _res VALUES (12,'El mismo proveedor en dos horarios sigue rechazado',
    (v_r->>'error')='proveedor_repetido', format('error=%s', v_r->>'error'));

  -- ══ 13. EL CONTROL DE VERSION SIGUE VIVO ═════════════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',3,'start_time','20:00')));
  INSERT INTO _res VALUES (13,'Guardar sin version sigue rechazandose',
    (v_r->>'error')='version_requerida', format('error=%s', v_r->>'error'));

  -- ══ 14. EL SEGURO DE VACIADO SIGUE VIVO ══════════════════════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => (v_get->>'version')::timestamptz,
    p_servicios => '[]'::jsonb);
  INSERT INTO _res VALUES (14,'Vaciar sigue exigiendo confirmacion',
    (v_r->>'error')='vaciado_no_confirmado', format('error=%s', v_r->>'error'));

  -- ══ 15. ORDEN: position y luego la hora ══════════════════════════════
  v_get := public.client_get_party_proposal(v_e1);
  INSERT INTO _res VALUES (15,'Recuperar respeta el orden de la fiesta',
    (v_get->>'total_servicios')::int >= 1
      AND (v_get#>>'{servicios,0,position}') = '0',
    format('total=%s primera_posicion=%s',
      v_get->>'total_servicios', v_get#>>'{servicios,0,position}'));

  -- ══ 16. SEGURIDAD DE LAS DOS RPC ═════════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public'
     AND p.proname IN ('client_save_party_proposal','client_get_party_proposal')
     AND p.prosecdef
     AND p.proconfig @> array['search_path=pg_catalog, public']
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  SELECT count(*) INTO v_n2 FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname='client_get_party_proposal'
     AND p.provolatile='s';
  INSERT INTO _res VALUES (16,'Permisos, search_path y STABLE sin cambios',
    v_n=2 AND v_n2=1, format('seguras=%s de 2, getter_stable=%s', v_n, v_n2=1));

  -- ══ 17. LAS FIESTAS REALES SIGUEN INTACTAS ═══════════════════════════
  SELECT count(*), count(*) FILTER (WHERE group_id IS NOT NULL)
  INTO v_reales_items_fin, v_reales_con_grupo_fin
  FROM public.party_proposal_items
  WHERE proposal_id <> v_prop;

  INSERT INTO _res VALUES (17,'Guardar la fiesta de prueba no toco las fiestas reales',
    v_reales_items_fin = v_reales_items AND v_reales_con_grupo_fin = v_reales_con_grupo,
    format('items %s->%s | con proveedor %s->%s',
      v_reales_items, v_reales_items_fin,
      v_reales_con_grupo, v_reales_con_grupo_fin));

  -- ══ 18. NADA DE COTIZACIONES, RESERVAS NI AVISOS ═════════════════════
  SELECT count(*) INTO v_q_d  FROM public.quotes;
  SELECT count(*) INTO v_rv_d FROM public.reservations;
  SELECT count(*) INTO v_nt_d FROM public.notifications;
  INSERT INTO _res VALUES (18,'No se crearon cotizaciones, reservas ni avisos',
    v_q_d=v_q_a AND v_rv_d=v_rv_a AND v_nt_d=v_nt_a,
    format('quotes %s->%s | reservations %s->%s | notifications %s->%s',
      v_q_a,v_q_d, v_rv_a,v_rv_d, v_nt_a,v_nt_d));

END;
$t$;

SELECT n,
       CASE WHEN paso IS NULL THEN 'NO EVALUABLE'
            WHEN paso THEN 'PASA' ELSE '*** FALLA ***' END AS resultado,
       caso, detalle,
       sum(CASE WHEN paso IS TRUE  THEN 1 ELSE 0 END) OVER () AS pasan,
       sum(CASE WHEN paso IS FALSE THEN 1 ELSE 0 END) OVER () AS fallan,
       sum(CASE WHEN paso IS NULL  THEN 1 ELSE 0 END) OVER () AS no_evaluables
FROM _res ORDER BY n;

-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  NADA SE QUEDA: ni el evento de prueba, ni su propuesta, ni la columna ║
-- ║  si 752 se ejecuto en esta misma transaccion.                          ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
ROLLBACK;
