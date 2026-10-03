-- ═══════════════════════════════════════════════════════════════════════════
-- sql/737 — PRUEBAS de sql/736 (slots de servicio)
-- ═══════════════════════════════════════════════════════════════════════════
-- UNA transaccion que termina en ROLLBACK. No deja nada.
--
--   · Datos 100% SINTETICOS: UUID recien generados. Cero datos reales.
--   · Los grupos reales solo se LEEN (ids) para satisfacer la FK; se exigen
--     de Mexico para que `guard_cross_border_quote` no cambie el status.
--   · EFECTO COLATERAL CONOCIDO Y ACOTADO: crear usuarios sinteticos dispara
--     `handle_new_user` (crea el profile) y `create_wallet_for_new_profile`
--     (crea un wallet saldo 0). El ROLLBACK los descarta y la suite verifica
--     que `wallet_transactions` y la cola HTTP no cambian.
--   · Dominios reales de `quotes` (verificados): event_type boda,
--     venue_covered 'si', venue_size 'salon_mediano', needs_sound 'no',
--     duration_hours BETWEEN 3 AND 12.
--
--   · HALLAZGO: la FK diferida de 734 deja eventos de trigger pendientes y
--     PostgreSQL rechaza CREATE INDEX con 55006 mientras existan. Las dos
--     sondas del rollback hacen SET CONSTRAINTS ALL IMMEDIATE antes de
--     crear el indice de prueba. Verificado que el rollback real NO sufre
--     esto cuando se ejecuta en una transaccion limpia.
--
-- Requiere sql/734 y sql/736 aplicadas.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _r (i serial, nombre text, ok boolean, detalle text) ON COMMIT DROP;

CREATE OR REPLACE FUNCTION pg_temp.chk(p_nombre text, p_ok boolean, p_detalle text DEFAULT '')
RETURNS void LANGUAGE sql AS $$
  INSERT INTO _r (nombre, ok, detalle) VALUES (p_nombre, COALESCE(p_ok,false), p_detalle);
$$;

CREATE OR REPLACE FUNCTION pg_temp.intenta(p_sql text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql; RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE;
END $$;

-- igual que intenta() pero conserva el mensaje: se usa en las pruebas del
-- rollback, donde saber POR QUE fallo el CREATE INDEX es el punto.
CREATE OR REPLACE FUNCTION pg_temp.intenta_msg(p_sql text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql; RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE || ' | ' || SQLERRM;
END $$;

DO $suite$
DECLARE
  u_cli   UUID := gen_random_uuid();
  ev      UUID := gen_random_uuid();
  prop    UUID;
  it_s1   UUID;
  it_s2   UUID;
  it_rep  UUID;
  v_nuevo UUID;
  g1 UUID; g2 UUID; g3 UUID; g4 UUID;
  v_grupos UUID[];
  q1 UUID;
  v_rc  TEXT;
  v_n   INT;
  v_def TEXT;
  v_wtx_antes  INT;
  v_cola_antes INT;
  v_row RECORD;
BEGIN
  -- ════════════════ PREFLIGHT ════════════════
  IF to_regclass('public.party_proposal_items') IS NULL THEN
    RAISE EXCEPTION 'sql/734 no esta aplicada.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema='public' AND table_name='party_proposal_items'
                    AND column_name='slot_no') THEN
    RAISE EXCEPTION 'sql/736 no esta aplicada: no existe slot_no. No hay nada que probar.';
  END IF;

  SELECT count(*) INTO v_wtx_antes  FROM public.wallet_transactions;
  SELECT count(*) INTO v_cola_antes FROM net.http_request_queue;

  SELECT array_agg(id ORDER BY id) INTO v_grupos
    FROM (SELECT id FROM public.groups
           WHERE COALESCE(country,'Mexico') IN ('Mexico','México')
           ORDER BY id LIMIT 4) s;
  IF COALESCE(array_length(v_grupos,1),0) < 4 THEN
    RAISE EXCEPTION 'Se necesitan 4 grupos de Mexico; hay %.', COALESCE(array_length(v_grupos,1),0);
  END IF;
  g1 := v_grupos[1]; g2 := v_grupos[2]; g3 := v_grupos[3]; g4 := v_grupos[4];

  INSERT INTO auth.users (id) VALUES (u_cli);
  INSERT INTO public.profiles (id, full_name, role) VALUES (u_cli,'Cli 737','client')
  ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name, role = EXCLUDED.role;
  INSERT INTO public.events (id, client_id, event_date, event_time, address, status,
                             event_type, guest_count, budget_max, budget_currency,
                             event_municipio, event_estado, name)
  VALUES (ev, u_cli, CURRENT_DATE + 30, '20:00', 'Calle 737 #1', 'active',
          'boda', 150, 90000, 'MXN', 'Guadalajara', 'Jalisco', 'Fiesta 737');
  INSERT INTO public.party_proposals (event_id) VALUES (ev) RETURNING id INTO prop;

  -- ════════════════ [1] la columna y su default ═══════════════════════════
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='party_proposal_items'
     AND column_name='slot_no' AND data_type='smallint'
     AND is_nullable='NO' AND column_default='1';
  PERFORM pg_temp.chk('[1] slot_no es smallint NOT NULL DEFAULT 1', v_n = 1, 'columnas coincidentes=' || v_n);

  -- una fila insertada SIN especificar slot_no (equivale a una "fila antigua")
  INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, duration_hours, position)
  VALUES (prop, 'musica', 'Norteño', g1, 5, 0) RETURNING id INTO it_s1;
  PERFORM pg_temp.chk('[1] una fila sin slot_no explicito recibe slot_no = 1',
    (SELECT slot_no = 1 FROM public.party_proposal_items WHERE id = it_s1),
    'es el caso de las filas que ya existieran antes de 736');

  -- ════════════════ [2] dos slots del MISMO servicio conviven ═════════════
  INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, duration_hours, position, slot_no)
  VALUES (prop, 'musica', 'Norteño', g2, 5, 1, 2) RETURNING id INTO it_s2;
  PERFORM pg_temp.chk('[2] dos items ACTIVOS misma categoria/genero con slots 1 y 2: PERMITIDO',
    (SELECT count(*) FROM public.party_proposal_items
      WHERE proposal_id = prop AND category='musica' AND genre='Norteño'
        AND item_status IN ('suggested','requested')) = 2,
    'es lo que el indice de 734 impedia: "Musica 1" y "Musica 2"');

  PERFORM pg_temp.chk('[2] y son proveedores distintos en cada slot',
    (SELECT count(DISTINCT group_id) FROM public.party_proposal_items
      WHERE proposal_id = prop AND category='musica' AND genre='Norteño'
        AND item_status IN ('suggested','requested')) = 2,
    'dos grupos norteños a la vez');

  -- un tercer slot tambien
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, position, slot_no) VALUES (%L,''musica'',''Norteño'',%L,2,3)',
    prop, g3));
  PERFORM pg_temp.chk('[2] un tercer slot del mismo servicio tambien se admite',
    v_rc = 'OK', 'SQLSTATE=' || v_rc);

  -- ════════════════ [3] mismo slot duplicado: RECHAZADO ═══════════════════
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, position, slot_no) VALUES (%L,''musica'',''Norteño'',%L,3,1)',
    prop, g4));
  PERFORM pg_temp.chk('[3] misma categoria/genero/slot ACTIVO duplicado: RECHAZADO',
    v_rc = '23505', 'SQLSTATE=' || v_rc || ' (ux_ppi_servicio_unico con slot_no)');

  -- y el slot 2, que ya existe, tampoco se puede repetir
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, position, slot_no) VALUES (%L,''musica'',''Norteño'',%L,4,2)',
    prop, g4));
  PERFORM pg_temp.chk('[3] repetir el slot 2 tambien se rechaza',
    v_rc = '23505', 'SQLSTATE=' || v_rc);

  -- otra categoria con slot 1 SI cabe (la identidad incluye la categoria)
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, group_id, position, slot_no) VALUES (%L,''comida'',%L,5,1)',
    prop, g4));
  PERFORM pg_temp.chk('[3] otra categoria con slot 1 no choca',
    v_rc = 'OK', 'SQLSTATE=' || v_rc);

  -- ════════════════ [4] slot_no = 0 y negativos ═══════════════════════════
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, group_id, position, slot_no) VALUES (%L,''renta'',%L,6,0)',
    prop, g4));
  PERFORM pg_temp.chk('[4] slot_no = 0 se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_slot_no)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, group_id, position, slot_no) VALUES (%L,''renta'',%L,7,-2)',
    prop, g4));
  PERFORM pg_temp.chk('[4] slot_no negativo se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc);

  v_rc := pg_temp.intenta(format(
    'UPDATE public.party_proposal_items SET slot_no = 0 WHERE id = %L', it_s1));
  PERFORM pg_temp.chk('[4] y tampoco se puede bajar a 0 con un UPDATE',
    v_rc = '23514', 'SQLSTATE=' || v_rc);

  -- ════════════════ [5] el reemplazo CONSERVA el slot_no ══════════════════
  -- se cotiza el slot 2 para que el reemplazo sea realista
  INSERT INTO public.quotes (id, group_id, client_id, event_id, event_date, event_time,
                             event_address, event_municipio, event_estado, duration_hours,
                             event_type, venue_covered, venue_size, needs_sound, status)
  VALUES (gen_random_uuid(), g2, u_cli, ev, CURRENT_DATE+30, '20:00','Calle 737 #1','Guadalajara','Jalisco', 5,
          'boda', 'si', 'salon_mediano', 'no', 'pending')
  RETURNING id INTO q1;
  UPDATE public.quotes SET status='pending' WHERE id = q1;
  UPDATE public.party_proposal_items SET item_status='requested', quote_id=q1 WHERE id = it_s2;

  -- ORDEN OBLIGATORIO de 734: id pregenerado -> UPDATE del viejo -> INSERT
  v_nuevo := gen_random_uuid();
  UPDATE public.party_proposal_items
     SET item_status='replaced', replaced_by_item_id=v_nuevo, updated_at=now()
   WHERE id = it_s2;
  INSERT INTO public.party_proposal_items (id, proposal_id, category, genre, group_id,
                                           duration_hours, position, slot_no)
  VALUES (v_nuevo, prop, 'musica', 'Norteño', g4, 5, 1, 2);
  it_rep := v_nuevo;

  v_rc := pg_temp.intenta('SET CONSTRAINTS ALL IMMEDIATE');
  PERFORM pg_temp.chk('[5] el reemplazo funciona con slot_no (FK diferida satisfecha)',
    v_rc = 'OK', 'SQLSTATE=' || v_rc);
  EXECUTE 'SET CONSTRAINTS ALL DEFERRED';

  PERFORM pg_temp.chk('[5] el sustituto HEREDA el mismo slot_no',
    (SELECT slot_no FROM public.party_proposal_items WHERE id = it_rep) = 2
    AND (SELECT slot_no FROM public.party_proposal_items WHERE id = it_s2) = 2,
    'viejo y nuevo en slot 2');

  PERFORM pg_temp.chk('[5] el viejo conserva su cotizacion y apunta al nuevo',
    (SELECT item_status='replaced' AND quote_id = q1 AND replaced_by_item_id = it_rep
     FROM public.party_proposal_items WHERE id = it_s2),
    'historial intacto');

  -- ════════════════ [6] el historial no rompe el indice ══════════════════
  -- varios 'replaced'/'removed' con el MISMO slot conviven, porque el indice
  -- es parcial y solo cubre suggested/requested
  v_nuevo := gen_random_uuid();
  UPDATE public.party_proposal_items
     SET item_status='replaced', replaced_by_item_id=v_nuevo WHERE id = it_rep;
  INSERT INTO public.party_proposal_items (id, proposal_id, category, genre, group_id, position, slot_no)
  VALUES (v_nuevo, prop, 'musica', 'Norteño', g3, 1, 2);
  v_rc := pg_temp.intenta('SET CONSTRAINTS ALL IMMEDIATE');
  EXECUTE 'SET CONSTRAINTS ALL DEFERRED';

  PERFORM pg_temp.chk('[6] cadena de reemplazos en el mismo slot: historial sin chocar',
    v_rc = 'OK'
    AND (SELECT count(*) FROM public.party_proposal_items
          WHERE proposal_id=prop AND category='musica' AND genre='Norteño'
            AND slot_no=2 AND item_status='replaced') = 2
    AND (SELECT count(*) FROM public.party_proposal_items
          WHERE proposal_id=prop AND category='musica' AND genre='Norteño'
            AND slot_no=2 AND item_status IN ('suggested','requested')) = 1,
    '2 en historial + 1 activo en el slot 2');

  UPDATE public.party_proposal_items SET item_status='removed', removed_at=now() WHERE id = v_nuevo;
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, position, slot_no) VALUES (%L,''musica'',''Norteño'',%L,1,2)',
    prop, g1));
  PERFORM pg_temp.chk('[6] tras quitar el activo, el slot 2 se puede volver a ocupar',
    v_rc = 'OK', 'SQLSTATE=' || v_rc || ' — el indice parcial deja fuera removed/replaced');

  -- ════════════════ [7] el indice y los constraints ══════════════════════
  SELECT indexdef INTO v_def FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico';
  PERFORM pg_temp.chk('[7] ux_ppi_servicio_unico incluye slot_no y sigue parcial',
    v_def LIKE '%slot_no%' AND v_def LIKE '%UNIQUE%'
    AND v_def LIKE '%COALESCE(genre%' AND v_def LIKE '%item_status%',
    COALESCE(v_def,'(ausente)'));

  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid IN ('public.party_proposals'::regclass,'public.party_proposal_items'::regclass)
     AND contype='c';
  PERFORM pg_temp.chk('[7] 14 CHECK (los 13 de 734 + chk_ppi_slot_no)', v_n = 14, 'checks=' || v_n);

  SELECT count(*) INTO v_n FROM pg_indexes WHERE schemaname='public' AND indexname IN
    ('ux_pp_event_viva','ix_pp_event','ix_pp_status','ix_ppi_proposal_pos',
     'ux_ppi_servicio_unico','ux_ppi_quote','ix_ppi_group','ix_ppi_huecos');
  PERFORM pg_temp.chk('[7] siguen siendo 8 indices', v_n = 8, 'indices=' || v_n);

  -- ════════════════ [8] RLS y ACL sin cambios ════════════════════════════
  PERFORM pg_temp.chk('[8] anon sigue sin NINGUN privilegio sobre los 4 objetos',
    (SELECT count(DISTINCT (table_name,privilege_type)) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND grantee='anon'
        AND table_name IN ('party_proposals','party_proposal_items',
                           'v_party_proposal_item_state','v_party_proposal_progress')) = 0,
    'la columna nueva no reabrio nada');

  PERFORM pg_temp.chk('[8] authenticated sigue SOLO con SELECT (ni escritura ni TRUNCATE)',
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND grantee='authenticated' AND privilege_type <> 'SELECT'
        AND table_name IN ('party_proposals','party_proposal_items',
                           'v_party_proposal_item_state','v_party_proposal_progress')) = 0,
    'sin privilegios distintos de SELECT');

  PERFORM pg_temp.chk('[8] RLS activo en las 2 tablas y 6 politicas, todas SELECT',
    (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace
       AND relname IN ('party_proposals','party_proposal_items') AND relrowsecurity) = 2
    AND (SELECT count(*) FROM pg_policies WHERE schemaname='public'
          AND tablename IN ('party_proposals','party_proposal_items')) = 6
    AND (SELECT count(*) FROM pg_policies WHERE schemaname='public'
          AND tablename IN ('party_proposals','party_proposal_items') AND cmd <> 'SELECT') = 0,
    'nada cambio respecto a 734');

  PERFORM pg_temp.chk('[8] las vistas siguen con security_invoker',
    (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='v'
       AND relname IN ('v_party_proposal_item_state','v_party_proposal_progress')
       AND array_to_string(reloptions,',') LIKE '%security_invoker=true%') = 2,
    'el RLS de las tablas base sigue aplicando');

  -- ════════════════ [9] canarios en linea base ═══════════════════════════
  PERFORM pg_temp.chk('[9] TRUNCATE anon/authenticated sigue en 0',
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE'
        AND grantee IN ('anon','authenticated')) = 0, 'canario C5');

  PERFORM pg_temp.chk('[9] escrituras de anon siguen en 363',
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND grantee='anon'
        AND privilege_type IN ('INSERT','UPDATE','DELETE')) = 363, 'canario C6');

  PERFORM pg_temp.chk('[9] 0 tablas publicas sin RLS',
    (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace
       AND relkind='r' AND NOT relrowsecurity) = 0, 'canario C7');

  PERFORM pg_temp.chk('[9] 54 guards fail-closed de 730',
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.prosecdef
        AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
        AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN') = 54,
    'canario X');

  -- ════════════════ [10] el ROLLBACK de 736: caso feliz ══════════════════
  -- Con TODOS los slots en 1 el indice de 3 columnas tiene que caber. Se
  -- comprueba de verdad creandolo con nombre temporal sobre datos reales.
  DECLARE
    v_solo1 BOOLEAN;
  BEGIN
    -- se dejan todos los activos en slot 1 para simular el caso feliz
    UPDATE public.party_proposal_items SET item_status='removed', removed_at=now()
     WHERE proposal_id = prop AND slot_no > 1 AND item_status IN ('suggested','requested');
    SELECT NOT EXISTS (SELECT 1 FROM public.party_proposal_items
                        WHERE item_status IN ('suggested','requested') AND slot_no > 1)
      INTO v_solo1;
    -- La FK diferida de 734 deja EVENTOS DE TRIGGER PENDIENTES, y PostgreSQL
    -- rechaza CREATE INDEX mientras existan:
    --   55006 "cannot CREATE INDEX ... because it has pending trigger events"
    -- Se vacian validandolos ahora. El rollback real no sufre esto porque
    -- corre en una transaccion limpia (verificado), pero la sonda de aqui si.
    EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
    v_rc := pg_temp.intenta_msg(
      'CREATE UNIQUE INDEX _t737_prueba ON public.party_proposal_items '
      '(proposal_id, category, COALESCE(genre, '''')) '
      'WHERE item_status IN (''suggested'',''requested'')');
    PERFORM pg_temp.chk('[10] ROLLBACK caso feliz: sin activos en slot>1, el indice de 734 CABE',
      -- intenta_msg devuelve 'OK' exacto cuando tiene exito
      v_solo1 AND v_rc = 'OK',
      'solo_slot1=' || v_solo1::text || ' SQLSTATE=' || v_rc);
    IF v_rc = 'OK' THEN EXECUTE 'DROP INDEX public._t737_prueba'; END IF;
  END;

  -- ════════════════ [11] el ROLLBACK de 736: debe ABORTAR ════════════════
  -- Se reactiva un segundo slot y se comprueba que el freno lo detecta y que
  -- el indice de 3 columnas YA NO cabe: es la razon de abortar.
  INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, position, slot_no)
  VALUES (prop, 'musica', 'Norteño', g2, 9, 2);

  PERFORM pg_temp.chk('[11] el freno 1 del rollback detecta slot_no > 1',
    (SELECT count(*) FROM public.party_proposal_items WHERE slot_no > 1) > 0,
    'hay ' || (SELECT count(*) FROM public.party_proposal_items WHERE slot_no > 1)::text || ' con slot>1');

  -- mismo motivo que arriba: vaciar los eventos diferidos pendientes
  EXECUTE 'SET CONSTRAINTS ALL IMMEDIATE';
  v_rc := pg_temp.intenta_msg(
    'CREATE UNIQUE INDEX _t737_prueba2 ON public.party_proposal_items '
    '(proposal_id, category, COALESCE(genre, '''')) '
    'WHERE item_status IN (''suggested'',''requested'')');
  -- intenta_msg devuelve 'SQLSTATE | mensaje', asi que se compara el prefijo
  PERFORM pg_temp.chk('[11] el freno 2 se cumple: el indice de 734 NO cabe y el rollback ABORTARIA',
    v_rc LIKE '23505%',
    'SQLSTATE=' || v_rc || ' — revertir destruiria la distincion entre Musica 1 y Musica 2');
  IF v_rc = 'OK' THEN EXECUTE 'DROP INDEX public._t737_prueba2'; END IF;

  -- ════════════════ [12] nada de dinero ni efectos externos ══════════════
  PERFORM pg_temp.chk('[12] wallet_transactions sin cambios',
    (SELECT count(*) FROM public.wallet_transactions) = v_wtx_antes,
    'antes=' || v_wtx_antes);

  PERFORM pg_temp.chk('[12] net.http_request_queue sin cambios',
    (SELECT count(*) FROM net.http_request_queue) = v_cola_antes,
    'antes=' || v_cola_antes);

  PERFORM pg_temp.chk('[12] ninguna reserva y ningun dispatch Express',
    NOT EXISTS (SELECT 1 FROM public.reservations WHERE client_id = u_cli)
    AND NOT EXISTS (SELECT 1 FROM public.express_dispatches ed
                     JOIN public.event_requests er ON er.id = ed.request_id
                     WHERE er.client_id = u_cli),
    'sin pagos, sin Express');

  PERFORM pg_temp.chk('[12] las quotes sinteticas no tocaron el historial de items ajenos',
    (SELECT count(*) FROM public.party_proposal_items WHERE proposal_id <> prop) = 0,
    'la prueba solo escribio en su propia propuesta');

  -- ════════════════════════════ REPORTE ════════════════════════════
  DECLARE
    v_pass INT; v_fail INT; v_rep TEXT := '';
  BEGIN
    SELECT count(*) FILTER (WHERE ok), count(*) FILTER (WHERE NOT ok) INTO v_pass, v_fail FROM _r;
    FOR v_row IN SELECT * FROM _r ORDER BY i LOOP
      v_rep := v_rep || '  ' || CASE WHEN v_row.ok THEN '[OK]  ' ELSE '[FAIL]' END
            || ' ' || v_row.nombre
            || CASE WHEN v_row.ok THEN '' ELSE '  ·  ' || COALESCE(v_row.detalle,'') END
            || E'\n';
    END LOOP;
    RAISE EXCEPTION E'PRUEBAS sql/737\n%\n  PASS: %   FAIL: %\n', v_rep, v_pass, v_fail;
  END;
END
$suite$;

ROLLBACK;
