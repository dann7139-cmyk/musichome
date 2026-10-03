-- ═══════════════════════════════════════════════════════════════════════════
-- sql/735 — PRUEBAS de sql/734 (ARMA MI FIESTA · ETAPA 1)
-- ═══════════════════════════════════════════════════════════════════════════
-- UNA transaccion que termina en ROLLBACK. No deja nada.
--
--   · Datos 100% SINTETICOS: UUID recien generados. Cero datos reales.
--   · Cero efectos externos (verificado): ningun trigger de auth.users,
--     profiles, events ni quotes hace net.http, push_tokens, wallet
--     movements, Stripe ni Conekta. `events` solo tiene el trigger
--     `set_updated_at_events` (verificado), que no hace red ni push.
--     `party_proposals` / `party_proposal_items` no tienen triggers.
--     NO se inserta en `express_dispatches` (el unico net.http_post del
--     esquema) ni en `push_tokens`.
--   · EFECTO COLATERAL CONOCIDO Y ACOTADO: crear 2 usuarios sinteticos
--     dispara los triggers que YA existen — `handle_new_user` en auth.users
--     (crea el profile) y `create_wallet_for_new_profile` en profiles (crea
--     un wallet con saldo 0). Son filas nuevas dentro de la transaccion y el
--     ROLLBACK las descarta. NO se mueve dinero: la suite verifica al final
--     que `wallet_transactions` no cambio. Tampoco hay reservas ni pagos.
--   · Las `quotes` sinteticas se insertan como `postgres`, que es dueño y por
--     tanto no pasa por RLS; el trigger `guard_quote_spam` SI se dispara, asi
--     que se usan 4 grupos distintos y menos de 15 en total para no marcar
--     ningun fraud_signal.
--
-- Requiere que sql/734 ya este aplicada.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _r (i serial, nombre text, ok boolean, detalle text) ON COMMIT DROP;

CREATE OR REPLACE FUNCTION pg_temp.chk(p_nombre text, p_ok boolean, p_detalle text DEFAULT '')
RETURNS void LANGUAGE sql AS $$
  INSERT INTO _r (nombre, ok, detalle) VALUES (p_nombre, COALESCE(p_ok,false), p_detalle);
$$;

-- captura el SQLSTATE de un intento sin abortar la suite
CREATE OR REPLACE FUNCTION pg_temp.intenta(p_sql text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql; RETURN 'OK';
EXCEPTION WHEN OTHERS THEN RETURN SQLSTATE;
END $$;

DO $suite$
DECLARE
  u_cli    UUID := gen_random_uuid();
  u_otro   UUID := gen_random_uuid();
  ev       UUID := gen_random_uuid();
  ev2      UUID := gen_random_uuid();
  prop     UUID;
  prop2    UUID;
  it_mus   UUID;
  it_food  UUID;
  it_hueco UUID;
  it_nuevo UUID;
  g1 UUID; g2 UUID; g3 UUID; g4 UUID;
  v_grupos UUID[];
  v_nuevo  UUID;
  q1 UUID; q2 UUID; q3 UUID;
  v_rc  TEXT;
  v_n   INT;
  v_wtx_antes  INT;
  v_cola_antes INT;
  v_row RECORD;
BEGIN
  -- ════════════════ PREFLIGHT ════════════════
  IF to_regclass('public.party_proposals') IS NULL THEN
    RAISE EXCEPTION 'sql/734 no esta aplicada: no hay nada que probar.';
  END IF;

  -- 4 grupos reales distintos SOLO para satisfacer la FK a groups y para no
  -- chocar con el anti-spam (max 3 pendientes por grupo). No se modifica
  -- ninguno: se leen sus ids.
  -- Se exigen de Mexico A PROPOSITO: el evento sintetico es de Jalisco, y
  -- `guard_cross_border_quote` pondria status='blocked_no_visa' si el grupo
  -- fuera de otro pais sin visa, falseando las pruebas [7]. La prueba NO
  -- depende de ids concretos, solo de que existan 4 grupos de Mexico.
  SELECT array_agg(id ORDER BY id) INTO v_grupos
    FROM (SELECT id FROM public.groups
           WHERE COALESCE(country,'Mexico') IN ('Mexico','México')
           ORDER BY id LIMIT 4) s;
  IF COALESCE(array_length(v_grupos,1),0) < 4 THEN
    RAISE EXCEPTION 'Se necesitan al menos 4 grupos de Mexico para la prueba; hay %.',
      COALESCE(array_length(v_grupos,1),0);
  END IF;
  g1 := v_grupos[1]; g2 := v_grupos[2]; g3 := v_grupos[3]; g4 := v_grupos[4];

  -- usuarios y eventos sinteticos
  -- linea base de lo que NO debe moverse
  SELECT count(*) INTO v_wtx_antes  FROM public.wallet_transactions;
  SELECT count(*) INTO v_cola_antes FROM net.http_request_queue;

  -- `auth.users` tiene el trigger on_auth_user_created -> handle_new_user, que
  -- YA crea el profile. El ON CONFLICT hace que la prueba funcione tanto si el
  -- trigger lo creo como si no, en vez de depender de ese detalle.
  INSERT INTO auth.users (id) VALUES (u_cli), (u_otro);
  INSERT INTO public.profiles (id, full_name, role)
  VALUES (u_cli,'Cli 735','client'), (u_otro,'Otro 735','client')
  ON CONFLICT (id) DO UPDATE SET full_name = EXCLUDED.full_name, role = EXCLUDED.role;
  INSERT INTO public.events (id, client_id, event_date, event_time, address, status,
                             event_type, guest_count, budget_max, budget_currency,
                             event_municipio, event_estado, name)
  VALUES (ev,  u_cli,  CURRENT_DATE + 30, '20:00', 'Calle 735 #1', 'active',
          'boda', 120, 80000, 'MXN', 'Guadalajara', 'Jalisco', 'Fiesta 735'),
         (ev2, u_cli,  CURRENT_DATE + 45, '18:00', 'Calle 735 #2', 'active',
          -- events_event_type_check solo admite: fiesta_privada, boda,
          -- cumpleanos, graduacion, empresarial, otro. 'xv' NO es valido.
          'cumpleanos', 80, 50000, 'MXN', 'Zapopan', 'Jalisco', 'Fiesta 735 bis');

  -- ════════════════ [1] events sigue siendo la fuente canonica ════════════
  PERFORM pg_temp.chk('[1] el modelo NO duplica columnas canonicas de events',
    NOT EXISTS (SELECT 1 FROM information_schema.columns
      WHERE table_schema='public' AND table_name IN ('party_proposals','party_proposal_items')
        AND column_name IN ('event_date','event_time','address','event_municipio','event_estado',
                            'guest_count','budget_max','budget_currency','client_id')),
    'fecha/hora/direccion/municipio/estado/invitados/presupuesto/dueño solo viven en events');

  PERFORM pg_temp.chk('[1] el item NO copia precio ni el estado de la cotizacion',
    NOT EXISTS (SELECT 1 FROM information_schema.columns
      WHERE table_schema='public' AND table_name='party_proposal_items'
        AND (column_name LIKE '%price%' OR column_name LIKE '%total%'
             OR column_name LIKE '%amount%' OR column_name='quote_status')),
    'quotes.status es la unica verdad');

  -- ════════════════ [2] propuesta: una viva por evento ════════════════════
  INSERT INTO public.party_proposals (event_id) VALUES (ev) RETURNING id INTO prop;
  PERFORM pg_temp.chk('[2] se crea la propuesta en draft',
    (SELECT status = 'draft' AND requested_at IS NULL FROM public.party_proposals WHERE id = prop),
    'estado inicial');

  v_rc := pg_temp.intenta(format('INSERT INTO public.party_proposals (event_id) VALUES (%L)', ev));
  PERFORM pg_temp.chk('[2] NO se puede abrir una segunda propuesta viva para el mismo evento',
    v_rc = '23505', 'SQLSTATE=' || v_rc || ' (unique_violation esperado por ux_pp_event_viva)');

  UPDATE public.party_proposals SET status='closed' WHERE id = prop;
  v_rc := pg_temp.intenta(format('INSERT INTO public.party_proposals (event_id) VALUES (%L)', ev));
  PERFORM pg_temp.chk('[2] pero SI se puede rearmar despues de cerrar la anterior',
    v_rc = 'OK', 'SQLSTATE=' || v_rc);
  DELETE FROM public.party_proposals WHERE event_id = ev AND id <> prop;
  UPDATE public.party_proposals SET status='draft' WHERE id = prop;

  -- ════════════════ [3] constraints del item ══════════════════════════════
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, item_status, quote_id) VALUES (%L,''musica'',''requested'',NULL)', prop));
  PERFORM pg_temp.chk('[3] un item requested SIN quote_id se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_requested_tiene_quote)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, item_status, replaced_by_item_id) VALUES (%L,''musica'',''replaced'',NULL)', prop));
  PERFORM pg_temp.chk('[3] un item replaced sin apuntar al sustituto se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_replaced_apunta)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, item_status, removed_at) VALUES (%L,''musica'',''removed'',NULL)', prop));
  PERFORM pg_temp.chk('[3] un item removed sin fecha se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_removed_fecha)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, duration_hours) VALUES (%L,''musica'',0)', prop));
  PERFORM pg_temp.chk('[3] duration_hours = 0 se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_duration)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category) VALUES (%L,''   '')', prop));
  PERFORM pg_temp.chk('[3] categoria vacia se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_category_no_vacia)');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, category_details) VALUES (%L,''musica'',''[]''::jsonb)', prop));
  PERFORM pg_temp.chk('[3] category_details que no sea objeto se rechaza',
    v_rc = '23514', 'SQLSTATE=' || v_rc || ' (chk_ppi_details_es_objeto)');

  -- ════════════════ [4] items validos: proveedor + hueco ══════════════════
  INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id, duration_hours, position, category_details)
  VALUES (prop, 'musica', 'Norteno', g1, 4, 0, '{"needs_sound":true}'::jsonb) RETURNING id INTO it_mus;
  INSERT INTO public.party_proposal_items (proposal_id, category, group_id, duration_hours, position)
  VALUES (prop, 'comida', g2, 5, 1) RETURNING id INTO it_food;
  -- HUECO: servicio pedido sin proveedor compatible
  INSERT INTO public.party_proposal_items (proposal_id, category, group_id, position)
  VALUES (prop, 'brincolines', NULL, 2) RETURNING id INTO it_hueco;

  PERFORM pg_temp.chk('[4] se admite un HUECO (servicio sin proveedor)',
    (SELECT group_id IS NULL AND item_status='suggested' FROM public.party_proposal_items WHERE id = it_hueco),
    'group_id NULL es legitimo');

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, genre, group_id) VALUES (%L,''musica'',''Norteno'',%L)', prop, g3));
  PERFORM pg_temp.chk('[4] NO se puede pedir dos veces el mismo servicio (categoria+genero)',
    v_rc = '23505', 'SQLSTATE=' || v_rc || ' (ux_ppi_servicio_unico)');

  -- ════════════════ [5] condicion derivada ANTES de cotizar ═══════════════
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_mus;
  PERFORM pg_temp.chk('[5] item con proveedor y sin cotizar = por_solicitar', v_rc = 'por_solicitar', v_rc);
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_hueco;
  PERFORM pg_temp.chk('[5] hueco = sin_opcion', v_rc = 'sin_opcion', v_rc);

  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[5] antes de solicitar: 0 requeridos, 2 por solicitar, 1 sin opcion, NO lista',
    v_row.requeridos = 0 AND v_row.por_solicitar = 2 AND v_row.sin_opcion = 1
    AND v_row.esta_lista = false,
    format('req=%s por_sol=%s sin_op=%s lista=%s', v_row.requeridos, v_row.por_solicitar, v_row.sin_opcion, v_row.esta_lista));

  -- ════════════════ [6] enlace con quotes e idempotencia ══════════════════
  -- 3 cotizaciones sinteticas, cada una de un grupo distinto (anti-spam)
  -- `quotes` exige event_type, venue_covered, venue_size y needs_sound (NOT NULL
  -- sin default) y los tres son TEXT con lista cerrada, no booleanos:
  --   venue_covered : si | no | no_se
  --   venue_size    : patio_pequeno | salon_mediano | jardin_grande | escenario_profesional
  --   needs_sound   : no_group_brings | si_50 | si_100 | si_200 | si | no | ya_tengo
  --   duration_hours: BETWEEN 3 AND 12
  --   event_type    : fiesta_privada | boda | cumpleanos | graduacion | empresarial | otro
  INSERT INTO public.quotes (id, group_id, client_id, event_id, event_date, event_time,
                             event_address, event_municipio, event_estado, duration_hours,
                             event_type, venue_covered, venue_size, needs_sound, status)
  VALUES (gen_random_uuid(), g1, u_cli, ev, CURRENT_DATE+30, '20:00', 'Calle 735 #1','Guadalajara','Jalisco', 4,
          'boda', 'si', 'salon_mediano', 'no', 'pending')
  RETURNING id INTO q1;
  INSERT INTO public.quotes (id, group_id, client_id, event_id, event_date, event_time,
                             event_address, event_municipio, event_estado, duration_hours,
                             event_type, venue_covered, venue_size, needs_sound, status)
  VALUES (gen_random_uuid(), g2, u_cli, ev, CURRENT_DATE+30, '20:00', 'Calle 735 #1','Guadalajara','Jalisco', 5,
          'boda', 'si', 'salon_mediano', 'no', 'pending')
  RETURNING id INTO q2;

  -- `guard_cross_border_quote` puede cambiar el status en el INSERT si el
  -- evento y el grupo son de paises distintos. Los 4 grupos usados son de
  -- Mexico/Jalisco y Jalisco resuelve a Mexico, asi que no deberia pasar;
  -- se normaliza de todos modos para que la prueba no dependa de eso.
  UPDATE public.quotes SET status='pending' WHERE id IN (q1, q2);

  UPDATE public.party_proposal_items SET item_status='requested', quote_id=q1 WHERE id = it_mus;
  UPDATE public.party_proposal_items SET item_status='requested', quote_id=q2 WHERE id = it_food;
  UPDATE public.party_proposals SET status='requested', requested_at=now() WHERE id = prop;

  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, group_id, item_status, quote_id) VALUES (%L,''otro'',%L,''requested'',%L)', prop, g3, q1));
  PERFORM pg_temp.chk('[6] IDEMPOTENCIA: una cotizacion no puede enlazarse a dos items',
    v_rc = '23505', 'SQLSTATE=' || v_rc || ' (ux_ppi_quote)');

  -- ════════════════ [7] las TRES condiciones, no dos ══════════════════════
  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[7] 2 requeridos, 2 esperando, 0 presentables, NO lista',
    v_row.requeridos = 2 AND v_row.esperando = 2 AND v_row.presentables = 0 AND v_row.esta_lista = false,
    format('req=%s esp=%s pres=%s lista=%s', v_row.requeridos, v_row.esperando, v_row.presentables, v_row.esta_lista));

  UPDATE public.quotes SET status='quoted', base_price=18000, total_amount=21600 WHERE id = q1;
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_mus;
  PERFORM pg_temp.chk('[7] quoted = presentable', v_rc = 'presentable', v_rc);

  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[7] 1 de 2 presentable y la propuesta NO esta lista todavia',
    v_row.presentables = 1 AND v_row.requeridos = 2 AND v_row.esta_lista = false,
    format('pres=%s/%s lista=%s', v_row.presentables, v_row.requeridos, v_row.esta_lista));

  -- rejected NO cuenta como exito
  UPDATE public.quotes SET status='rejected' WHERE id = q2;
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_food;
  PERFORM pg_temp.chk('[7] rejected = requiere_accion, NO presentable', v_rc = 'requiere_accion', v_rc);

  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[7] con un rejected la propuesta NO queda lista',
    v_row.esta_lista = false AND v_row.requieren_accion = 1,
    format('lista=%s req_accion=%s', v_row.esta_lista, v_row.requieren_accion));

  -- expired y blocked_no_visa tampoco
  UPDATE public.quotes SET status='expired' WHERE id = q2;
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_food;
  PERFORM pg_temp.chk('[7] expired = requiere_accion', v_rc = 'requiere_accion', v_rc);
  UPDATE public.quotes SET status='blocked_no_visa' WHERE id = q2;
  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_food;
  PERFORM pg_temp.chk('[7] blocked_no_visa = requiere_accion', v_rc = 'requiere_accion', v_rc);

  -- ════════════════ [8] reemplazo sin perder historial ════════════════════
  INSERT INTO public.quotes (id, group_id, client_id, event_id, event_date, event_time,
                             event_address, event_municipio, event_estado, duration_hours,
                             event_type, venue_covered, venue_size, needs_sound, status)
  VALUES (gen_random_uuid(), g3, u_cli, ev, CURRENT_DATE+30, '20:00','Calle 735 #1','Guadalajara','Jalisco', 5,
          'boda', 'si', 'salon_mediano', 'no', 'quoted')
  RETURNING id INTO q3;
  UPDATE public.quotes SET status='quoted' WHERE id = q3;

  -- ORDEN EQUIVOCADO (se prueba que falla): insertar el nuevo mientras el
  -- viejo sigue en 'requested' pone a los dos dentro del predicado de
  -- ux_ppi_servicio_unico.
  v_rc := pg_temp.intenta(format(
    'INSERT INTO public.party_proposal_items (proposal_id, category, group_id, duration_hours, position) VALUES (%L,''comida'',%L,5,1)',
    prop, g3));
  PERFORM pg_temp.chk('[8] ORDEN INVERSO: insertar el sustituto antes de liberar al viejo FALLA',
    v_rc = '23505',
    'SQLSTATE=' || v_rc || ' (ux_ppi_servicio_unico) — por esto la RPC debe liberar primero');

  -- ORDEN CORRECTO, el que debe usar la RPC de la etapa 3:
  --   1) id pregenerado  2) UPDATE del viejo (FK diferida)  3) INSERT del nuevo
  v_nuevo := gen_random_uuid();
  UPDATE public.party_proposal_items
     SET item_status='replaced', replaced_by_item_id=v_nuevo, updated_at=now()
   WHERE id = it_food;
  INSERT INTO public.party_proposal_items (id, proposal_id, category, group_id,
                                           duration_hours, position, item_status, quote_id)
  VALUES (v_nuevo, prop, 'comida', g3, 5, 1, 'requested', q3);
  it_nuevo := v_nuevo;

  -- La FK diferida se valida en el COMMIT, y esta suite termina en ROLLBACK:
  -- se fuerza la validacion AQUI para probar de verdad que queda satisfecha.
  v_rc := pg_temp.intenta('SET CONSTRAINTS ALL IMMEDIATE');
  PERFORM pg_temp.chk('[8] ORDEN CORRECTO: la FK diferida queda satisfecha al validarla',
    v_rc = 'OK',
    'SQLSTATE=' || v_rc || ' — UPDATE del viejo y luego INSERT del nuevo con id pregenerado');
  EXECUTE 'SET CONSTRAINTS ALL DEFERRED';

  PERFORM pg_temp.chk('[8] el item viejo se CONSERVA con su cotizacion y apuntando al nuevo',
    (SELECT item_status = 'replaced' AND quote_id = q2 AND replaced_by_item_id = it_nuevo
     FROM public.party_proposal_items WHERE id = it_food),
    'historial intacto: no se borra nada');

  SELECT condicion INTO v_rc FROM public.v_party_proposal_item_state WHERE item_id = it_food;
  PERFORM pg_temp.chk('[8] el item reemplazado sale del conteo (historial_reemplazado)',
    v_rc = 'historial_reemplazado', v_rc);

  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[8] tras reemplazar: 2 requeridos, 2 presentables y la propuesta QUEDA LISTA',
    v_row.requeridos = 2 AND v_row.presentables = 2 AND v_row.requieren_accion = 0
    AND v_row.esta_lista = true,
    format('req=%s pres=%s req_accion=%s lista=%s', v_row.requeridos, v_row.presentables, v_row.requieren_accion, v_row.esta_lista));

  PERFORM pg_temp.chk('[8] y el HUECO sigue aparte sin bloquear la publicacion',
    v_row.sin_opcion = 1 AND v_row.esta_lista = true,
    format('sin_opcion=%s lista=%s', v_row.sin_opcion, v_row.esta_lista));

  -- ════════════════ [9] quitar un servicio desbloquea ═════════════════════
  -- se rompe a proposito: un servicio requerido que no se puede presentar
  UPDATE public.quotes SET status='rejected' WHERE id = q3;
  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[9] con el reemplazo rechazado, deja de estar lista',
    v_row.esta_lista = false AND v_row.requieren_accion = 1, format('lista=%s', v_row.esta_lista));

  UPDATE public.party_proposal_items SET item_status='removed', removed_at=now() WHERE id = it_nuevo;
  SELECT * INTO v_row FROM public.v_party_proposal_progress WHERE proposal_id = prop;
  PERFORM pg_temp.chk('[9] al QUITAR ese servicio, deja de ser requerido y vuelve a estar lista',
    v_row.requeridos = 1 AND v_row.presentables = 1 AND v_row.esta_lista = true,
    format('req=%s pres=%s lista=%s', v_row.requeridos, v_row.presentables, v_row.esta_lista));

  PERFORM pg_temp.chk('[9] quitar un servicio NO destruye los demas',
    (SELECT count(*) FROM public.party_proposal_items WHERE proposal_id = prop) = 4,
    'siguen los 4 renglones: 1 presentable + 1 hueco + 2 de historial');

  -- ════════════════ [10] ACL y RLS ════════════════════════════════════════
  SELECT count(DISTINCT (table_name, privilege_type)) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND grantee='anon'
     AND table_name IN ('party_proposals','party_proposal_items',
                        'v_party_proposal_item_state','v_party_proposal_progress');
  PERFORM pg_temp.chk('[10] anon no tiene NINGUN privilegio sobre los 4 objetos', v_n = 0, 'privilegios=' || v_n);

  SELECT count(DISTINCT (table_name, privilege_type)) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type <> 'SELECT'
     AND table_name IN ('party_proposals','party_proposal_items',
                        'v_party_proposal_item_state','v_party_proposal_progress');
  PERFORM pg_temp.chk('[10] authenticated NO tiene TRUNCATE ni escritura (solo SELECT)',
    v_n = 0, 'privilegios distintos de SELECT=' || v_n);

  PERFORM pg_temp.chk('[10] TRUNCATE para anon/authenticated sigue en 0 en TODO el esquema',
    (SELECT count(*) FROM information_schema.role_table_grants
      WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated')) = 0,
    'las tablas nuevas no nacieron abiertas');

  PERFORM pg_temp.chk('[10] las 2 tablas tienen RLS y NO hay politicas de escritura',
    (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace
       AND relname IN ('party_proposals','party_proposal_items') AND relrowsecurity) = 2
    AND (SELECT count(*) FROM pg_policies WHERE schemaname='public'
          AND tablename IN ('party_proposals','party_proposal_items') AND cmd <> 'SELECT') = 0,
    'la unica puerta de escritura sera una RPC SECURITY DEFINER');

  PERFORM pg_temp.chk('[10] la FK del historial es DEFERRABLE INITIALLY DEFERRED',
    EXISTS (SELECT 1 FROM pg_constraint
             WHERE conrelid='public.party_proposal_items'::regclass
               AND contype='f' AND condeferrable AND condeferred
               AND conname ILIKE '%replaced_by_item_id%'),
    'sin esto el reemplazo es imposible en una transaccion');

  PERFORM pg_temp.chk('[10] hay 6 politicas (dueno + admin + admin_ops por pais, x2 tablas)',
    (SELECT count(*) FROM pg_policies WHERE schemaname='public'
      AND tablename IN ('party_proposals','party_proposal_items')) = 6,
    'admin_ops acotado por pais, no global');

  PERFORM pg_temp.chk('[10] la politica de admin_ops usa admin_ops_country y country_code_of',
    (SELECT count(*) FROM pg_policies
      WHERE schemaname='public' AND policyname IN ('pp_select_admin_ops','ppi_select_admin_ops')
        AND qual ILIKE '%admin_ops_country%' AND qual ILIKE '%country_code_of%') = 2,
    'misma regla de pais que el resto del esquema');

  PERFORM pg_temp.chk('[10] las 2 vistas usan security_invoker (si no, se saltarian el RLS)',
    (SELECT count(*) FROM pg_class WHERE relnamespace='public'::regnamespace AND relkind='v'
       AND relname IN ('v_party_proposal_item_state','v_party_proposal_progress')
       AND array_to_string(reloptions,',') LIKE '%security_invoker=true%') = 2,
    'imprescindible para que el RLS de las tablas base aplique al que consulta');

  -- ════════════════ [11] CASCADE desde events ═════════════════════════════
  INSERT INTO public.party_proposals (event_id) VALUES (ev2) RETURNING id INTO prop2;
  INSERT INTO public.party_proposal_items (proposal_id, category, group_id) VALUES (prop2, 'musica', g4);
  DELETE FROM public.events WHERE id = ev2;
  PERFORM pg_temp.chk('[11] borrar el evento arrastra su propuesta y sus renglones',
    NOT EXISTS (SELECT 1 FROM public.party_proposals WHERE id = prop2)
    AND NOT EXISTS (SELECT 1 FROM public.party_proposal_items WHERE proposal_id = prop2),
    'ON DELETE CASCADE desde events');

  -- ════════════════ [12] no se puede perder una cotizacion ════════════════
  v_rc := pg_temp.intenta(format('DELETE FROM public.quotes WHERE id = %L', q1));
  PERFORM pg_temp.chk('[12] no se puede borrar una cotizacion enlazada a un item',
    v_rc = '23503', 'SQLSTATE=' || v_rc || ' (ON DELETE RESTRICT en quote_id)');

  -- ════════════════ [13] ni dinero ni efectos externos ═══════════════════
  PERFORM pg_temp.chk('[13] no se movio dinero: wallet_transactions sin cambios',
    (SELECT count(*) FROM public.wallet_transactions) = v_wtx_antes,
    'antes=' || v_wtx_antes || ' ahora=' || (SELECT count(*) FROM public.wallet_transactions));

  PERFORM pg_temp.chk('[13] cero efectos externos: net.http_request_queue sin cambios',
    (SELECT count(*) FROM net.http_request_queue) = v_cola_antes,
    'antes=' || v_cola_antes || ' ahora=' || (SELECT count(*) FROM net.http_request_queue));

  PERFORM pg_temp.chk('[13] no se creo ninguna reserva',
    NOT EXISTS (SELECT 1 FROM public.reservations WHERE client_id IN (u_cli, u_otro)),
    'la suite no toca reservations');

  PERFORM pg_temp.chk('[13] no se creo ningun dispatch Express (es el unico net.http_post)',
    NOT EXISTS (SELECT 1 FROM public.express_dispatches ed
                 JOIN public.event_requests er ON er.id = ed.request_id
                 WHERE er.client_id IN (u_cli, u_otro)),
    'Express intacto');

  -- ════════════════ REPORTE ════════════════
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
    RAISE EXCEPTION E'PRUEBAS sql/735\n%\n  PASS: %   FAIL: %\n', v_rep, v_pass, v_fail;
  END;
END
$suite$;

ROLLBACK;
