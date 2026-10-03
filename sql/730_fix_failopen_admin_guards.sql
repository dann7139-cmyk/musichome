-- ═══════════════════════════════════════════════════════════════════════════
-- sql/730 — ETAPA 3.6D: cierra el guard "fail-open" por NULL en las RPC de Admin
-- ═══════════════════════════════════════════════════════════════════════════
-- v2 — REDISEÑADA. La v1 aborto en su propia verificacion (correctamente) por
-- un error de INVENTARIO mio, no del parche: seleccionaba la familia con
-- `prosrc ~* 'role[[:space:]]+INTO'`, que exige que `role` este pegado a
-- `INTO`. Eso dejaba fuera dos funciones que meten algo en medio:
--     admin_claim_item                  -> SELECT role, full_name INTO ...
--     admin_transfer_totals_by_country  -> SELECT p.role, COALESCE(...) INTO ...
-- El inventario real es de 54, no de 52. Ver el bloque DIFF al final.
--
-- ── EL DEFECTO ────────────────────────────────────────────────────────────
--     SELECT role INTO v_caller_role FROM profiles WHERE id = auth.uid();
--     IF v_caller_role NOT IN ('admin','admin_ops') THEN  <rechazo>;  END IF;
-- Sin sesion (anon) o sin fila en `profiles`, el SELECT no encuentra nada y la
-- variable queda NULL. `NULL NOT IN (...)` evalua a NULL y un IF sobre NULL
-- **NO ENTRA**: el rechazo se salta. Los sub-chequeos de pais y payouts cuelgan
-- de `IF v_caller_role = 'admin_ops' AND ...`, que con NULL tambien se salta,
-- asi que el llamador no autorizado queda como ADMIN GLOBAL.
-- DOS vias: `anon` (49 de las 54) y cualquier `authenticated` SIN perfil (54).
--
-- ── EL PATRON (el que ya usa `admin_get_user_contact`) ────────────────────
--   ANTES:  SELECT role INTO v_x FROM profiles WHERE id = auth.uid();
--           IF v_x NOT IN ('admin','admin_ops') THEN <rechazo> END IF;
--   DESPUES: SELECT role INTO v_x FROM profiles WHERE id = auth.uid()
--              AND role IN ('admin','admin_ops');      -- lista blanca positiva
--           IF v_x IS NULL THEN <rechazo> END IF;      -- fail-closed
-- El cuerpo del rechazo se conserva BYTE A BYTE, asi que no importa si la
-- funcion devuelve jsonb, json, void, TABLE(...) o hace RAISE. La lista de
-- roles sale del manifest, que es la que ya tenia cada funcion.
-- Para un admin/admin_ops legitimo el resultado es IDENTICO: la fila existe,
-- la variable queda con su rol real y los sub-chequeos siguen funcionando.
--
-- ── LO QUE NO CAMBIA ──────────────────────────────────────────────────────
-- Ningun importe, porcentaje, comision, formula, estado, transicion ni
-- validacion de dominio. Ni Stripe, ni Conekta, ni wallets, ni horas extra,
-- ni Express, ni duracion, ni catalogo, ni capacidad.
-- `cancel_reservation` NO pertenece a esta familia: es fail-closed en el eje
-- NULL y su defecto es otro (confia en `p_actor_override`). Su CUERPO no se
-- toca; solo su ACL, en el PASO 3.
--
-- ── PREFLIGHT YA VERIFICADO EN SECO (solo lectura, 2026-10-03) ────────────
--   · 54 coincidencias con el criterio del IF, excluida cancel_reservation
--   · 54/54 revisadas individualmente: 0 falsas alarmas (los 8 que parecian
--     fail-closed tienen su `IS NULL` DESPUES del guard y sobre otra variable:
--     v_group_id, v_user_name, v_ops_country, v_starts_at)
--   · 54/54 con ancla de IF y de lookup unicas (conteo = 1)
--   · 54/54 transforman limpio: 0 conservan el defecto, 0 quedan sin lista
--     blanca, 0 quedan sin guard nuevo, 0 quedan sin cambio
--   · 0 lookups con JOIN, 0 con subconsulta, 54/54 consultan solo `profiles`,
--     asi que el `AND role IN (...)` sin calificar nunca es ambiguo
--   · admin_claim_item y admin_transfer_totals_by_country conservan sus
--     columnas extra del SELECT INTO exactamente
-- ═══════════════════════════════════════════════════════════════════════════


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 1 — guard fail-closed en las 54, dirigido por MANIFEST
-- ───────────────────────────────────────────────────────────────────────────
BEGIN;

-- search_path fijo: asi `to_regprocedure()` resuelve y
-- `oid::regprocedure::text` renderiza con el MISMO criterio que el manifest.
SET LOCAL search_path TO public;

CREATE TEMP TABLE _manifest (
  firma     text PRIMARY KEY,   -- formato CANONICO de regprocedure: solo tipos
  md5_orig  text NOT NULL,
  roles     text NOT NULL       -- lista EXACTA que ya tenia la funcion
) ON COMMIT DROP;

-- Las 54 firmas NO estan escritas a mano: se generaron desde el catalogo con
-- `p.oid::regprocedure::text` y se congelaron aqui. Ese es el unico formato
-- que `to_regprocedure()` resuelve y el unico que coincide con
-- `oid::regprocedure::text` en la comparacion de igualdad exacta.
INSERT INTO _manifest (firma, md5_orig, roles) VALUES
    ('admin_approve_provider_application(uuid,text,text,text)', '1e6f02b8de3dc3a64f5f6c981f3e9e26', '''admin'', ''admin_ops'''),
    ('admin_block_unverified_payout(uuid)', '52484488b5a90fdcff589cc1f94325e5', '''admin'', ''admin_ops'''),
    ('admin_claim_item(text,text)', 'ea49a72ac1c594cc6beed2cb12ab53bc', '''admin'', ''admin_ops'''),
    ('admin_complete_payout(uuid,text,text)', 'db9ee2721f0cac7dad7bd3324658ead2', '''admin'', ''admin_ops'''),
    ('admin_force_complete_event(uuid,text)', '400dbc51780389469bb5516715fc7493', '''admin'', ''admin_ops'''),
    ('admin_force_start_event(uuid)', 'f581e1dcc62fd9e38cb40c8db3b114c8', '''admin'', ''admin_ops'''),
    ('admin_get_chargebacks()', 'aaf06277e115da51af2f07546a21553e', '''admin'', ''admin_ops'''),
    ('admin_get_claims(text,text[])', 'e73842a643055692f2593cfa3593c345', '''admin'', ''admin_ops'''),
    ('admin_get_concierge_live_reservations(integer)', 'eb518b5c4bb5d5e00da89b23d30b1a01', '''admin'', ''admin_ops'''),
    ('admin_get_concierge_quotes(integer)', '08217f5c0418e822ad2729b25891025e', '''admin'', ''admin_ops'''),
    ('admin_get_cross_border_detail(uuid,text,integer)', 'bfa9f52b13d81ec7c43a21db93e1c795', '''admin'', ''admin_ops'''),
    ('admin_get_cross_border_report(integer)', '08d5e9adcbb6e05eb917117072943fbb', '''admin'', ''admin_ops'''),
    ('admin_get_no_shows_history(integer)', '457686ce9521addaddc1573237bb974f', '''admin'', ''admin_ops'''),
    ('admin_get_no_shows(integer)', '1baea88f1815b36a1dc8b1b1f6ad148d', '''admin'', ''admin_ops'''),
    ('admin_get_payment_history(integer)', 'a0b8f489d3c6e6a075250bff447fb810', '''admin'', ''admin_ops'''),
    ('admin_get_pending_gift_payouts()', '7fdbb3815fdb1e1f95adfe4a125ab219', '''admin'', ''admin_ops'''),
    ('admin_get_pending_group_payments(integer)', 'f582b01d4c43a1a480902b24ebb6b493', '''admin'', ''admin_ops'''),
    ('admin_get_pending_group_verifications(integer)', 'd0ba956fb5445b3ca54ec26a9f322d86', '''admin'', ''admin_ops'''),
    ('admin_get_pending_media(integer)', 'e0933b0d0b8dfb20eeb5f8327a6d9f9a', '''admin'', ''admin_ops'''),
    ('admin_get_pending_profile_verifications(text,integer)', 'ac557009e4a25edd296c88720120ae23', '''admin'', ''admin_ops'''),
    ('admin_get_provider_applications(text)', '36c689b14e4d87ed0890f00c922c51c5', '''admin'',''admin_ops'''),
    ('admin_get_stuck_events(integer)', '7fa490a5f3a3c9935374a95e0a431c81', '''admin'', ''admin_ops'''),
    ('admin_get_stuck_service_events(integer)', '38c44a9c8189cb40ec780f919b2a6d0d', '''admin'', ''admin_ops'''),
    ('admin_get_unverified_payouts(integer)', '585f2cf77acff1389e7aa63431e9677f', '''admin'', ''admin_ops'''),
    ('admin_get_upcoming_group_payments(integer)', '65fca921800504087768950d01fac0e2', '''admin'', ''admin_ops'''),
    ('admin_manual_refund_queue(text)', '85d1c322e02b013dbbbea3e7e4b014ee', '''admin'', ''admin_ops'''),
    ('admin_mark_no_show(uuid)', 'c21ff05afa51f4fbbbacae1f61bacd9f', '''admin'', ''admin_ops'''),
    ('admin_ops_country_summary(date,date)', '7a3a0267b84b5f375809263bd240f855', '''admin_ops'''),
    ('admin_process_manual_refund(uuid,text,text,text)', 'd451fd717358dfb1bb49a00d306f7cc7', '''admin'', ''admin_ops'''),
    ('admin_propose_extra_hours(uuid,integer,numeric,text)', '040b054e32d5fb5b18b930dd14402f66', '''admin'', ''admin_ops'''),
    ('admin_register_gift_payout(uuid,numeric,text,text,text,timestamp with time zone)', '2532014b4c21f5a89c304b39c81cc413', '''admin'', ''admin_ops'''),
    ('admin_register_group_payment(uuid,numeric,text,text,text,text,timestamp with time zone)', 'a761f3a8b976f1a9c3381cd891dc7b4a', '''admin'', ''admin_ops'''),
    ('admin_reject_provider_application(uuid,text)', '1f198e7adfe19a76e66e09523efdadc7', '''admin'',''admin_ops'''),
    ('admin_release_claim(text,text)', '58764d9afec2e0262071011e6fb3538b', '''admin'', ''admin_ops'''),
    ('admin_resolve_no_show(uuid,text,text)', 'b988149ea97b6fa7a099f5e4d316bc89', '''admin'', ''admin_ops'''),
    ('admin_respond_quote(uuid,numeric,numeric,numeric,numeric,numeric,text)', '3dc60f49c53d45bff19c2c4f4ea44127', '''admin'', ''admin_ops'''),
    ('admin_review_group_verification(uuid,boolean,text)', '07ecd7e896f06d73afa0612be82c27f6', '''admin'', ''admin_ops'''),
    ('admin_review_media(uuid,text,text,text)', '588237caee2ab746f488e47f5fa3d6ca', '''admin'''),
    ('admin_set_client_blocked(uuid,boolean,text)', '08e8fe0424d675e69c805bd3bfaa973c', '''admin'', ''admin_ops'''),
    ('admin_set_muted_countries(text[])', '3da1c95817aa392e9a23bd39c8e563f3', '''admin'''),
    ('admin_set_profile_verified(uuid,boolean,text)', '7700a6a98db0c2c8e246012ec3f0f611', '''admin'', ''admin_ops'''),
    ('admin_transfer_totals_by_country()', '5d59bfa68440c11d472acf3c9b70ad63', '''admin'', ''admin_ops'''),
    ('admin_verify_arrival_and_release(uuid)', '48f323f1bb984018daae07e4e8c7cb28', '''admin'', ''admin_ops'''),
    ('admin_withdrawals_queue(integer)', '1c72aae4a9d3103249762b3515cc585f', '''admin'', ''admin_ops'''),
    ('approve_ad(uuid,integer)', '85f0f5a5222efa8504660f9f790d586b', '''admin'', ''admin_ops'''),
    ('approve_group_photo(uuid)', '8d0decc20317e44f350b37e8e5ea3d06', '''admin'', ''admin_ops'''),
    ('approve_group_video(uuid)', 'a7f037f1ce4a74f95cfea1167b9a4750', '''admin'', ''admin_ops'''),
    ('create_free_ad(text,text,text,text,text,text,text,integer,text,text,integer,integer,text)', 'f8bba9c65c3c99eac3aac7671d1af220', '''admin'', ''admin_ops'''),
    ('delete_ad(uuid)', '38d5eb3d02523131d30c40219d7e693a', '''admin'', ''admin_ops'''),
    ('reject_ad(uuid,text)', '6e90d0ce45670c6d109d290c7e295d77', '''admin'', ''admin_ops'''),
    ('reject_group_photo(uuid,text)', '9749a99f136d5faf1ecc845044f41924', '''admin'', ''admin_ops'''),
    ('reject_group_video(uuid,text)', 'a98d98fed76b31a33b48e29e03aabd39', '''admin'', ''admin_ops'''),
    ('toggle_ad(uuid)', 'cefc21cc76f3048947817cc6eef05ba6', '''admin'', ''admin_ops'''),
    ('update_free_ad(uuid,text,text,text,text,text,text,text,integer,text,text,integer,integer,text)', 'e297d896a0e9360d718d0d1b0b2f3e24', '''admin'', ''admin_ops''');

DO $chk$
DECLARE
  v_n INT; v_lista TEXT;
BEGIN
  IF (SELECT count(*) FROM _manifest) <> 54 THEN
    RAISE EXCEPTION 'El manifest no tiene 54 filas, tiene %. Abortando.', (SELECT count(*) FROM _manifest);
  END IF;

  -- a) toda firma del manifest tiene que existir
  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista
  FROM _manifest WHERE to_regprocedure(firma) IS NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% firmas del manifest NO existen: %. Abortando.', v_n, v_lista;
  END IF;

  -- b) toda firma del manifest tiene que seguir en su md5 original
  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista
  FROM _manifest m
  WHERE (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure(m.firma)) <> m.md5_orig;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% funciones cambiaron desde la auditoria (md5 distinto): %. Reauditar. Abortando.', v_n, v_lista;
  END IF;

  -- c) la DETECCION no debe encontrar nada que el manifest no tenga
  SELECT count(*), string_agg(p.proname, ', ') INTO v_n, v_lista
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN[[:space:]]*\([[:space:]]*''admin|(<>|!=)[[:space:]]*''admin)'
    AND p.proname <> 'cancel_reservation'
    AND p.oid::regprocedure::text NOT IN (SELECT firma FROM _manifest);
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'La deteccion encontro % funciones FUERA del manifest: %. Hay que reauditar, no parchear. Abortando.', v_n, v_lista;
  END IF;

  -- d) y el manifest no debe tener nada que la deteccion no vea
  SELECT count(*), string_agg(m.firma, ', ') INTO v_n, v_lista
  FROM _manifest m
  WHERE to_regprocedure(m.firma) NOT IN (
    SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prosecdef
      AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN[[:space:]]*\([[:space:]]*''admin|(<>|!=)[[:space:]]*''admin)');
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% firmas del manifest ya NO tienen el defecto: %. Abortando.', v_n, v_lista;
  END IF;

  RAISE NOTICE '1.A OK: manifest = deteccion = 54 firmas, md5 intactos.';
END
$chk$;


-- ═══════ 1.B — TRANSFORMACION, FUNCION POR FUNCION ═══════
DO $p1$
DECLARE
  m              RECORD;
  v_src          TEXT;
  v_def          TEXT;
  v_lookup       TEXT;
  v_if           TEXT;
  v_var          TEXT;
  v_lista_deriv  TEXT;
  v_lookup_nuevo TEXT;
  v_if_nuevo     TEXT;
  v_post         TEXT;
  v_n            INT;
  v_total        INT := 0;
BEGIN
  FOR m IN SELECT * FROM _manifest ORDER BY firma LOOP
    SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure(m.firma);

    -- 1) una sola estructura vulnerable esperada
    v_if := (regexp_match(v_src,
      '(IF[[:space:]]+v_[a-z_]+[[:space:]]+(?:NOT IN[[:space:]]*\([^)]*\)|(?:<>|!=)[[:space:]]*''[a-z_]+'')[[:space:]]+THEN)'))[1];
    IF v_if IS NULL THEN
      RAISE EXCEPTION '% : no se encontro el IF vulnerable. Abortando.', m.firma;
    END IF;
    v_n := (length(v_src) - length(replace(v_src, v_if, ''))) / length(v_if);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '% : el IF vulnerable aparece % veces, esperaba 1. Abortando.', m.firma, v_n;
    END IF;

    -- 2) un solo lookup, con la regex GENERALIZADA (columnas extra, alias
    --    p.role, varias variables en INTO, multilinea)
    v_lookup := (regexp_match(v_src, '(SELECT[[:space:]]+[^;]*?\mrole\M[^;]*?\mINTO\M[^;]+;)'))[1];
    IF v_lookup IS NULL THEN
      RAISE EXCEPTION '% : no se encontro el SELECT ... role ... INTO. Abortando.', m.firma;
    END IF;
    v_n := (length(v_src) - length(replace(v_src, v_lookup, ''))) / length(v_lookup);
    IF v_n <> 1 THEN
      RAISE EXCEPTION '% : el lookup aparece % veces, esperaba 1. Abortando.', m.firma, v_n;
    END IF;
    -- el lookup tiene que consultar profiles y no traer JOIN ni subconsulta
    IF v_lookup !~* 'profiles' OR v_lookup ~* '\mJOIN\M' OR v_lookup ~* 'SELECT[^;]*SELECT' THEN
      RAISE EXCEPTION '% : el lookup no tiene la forma esperada (%). Abortando.', m.firma, v_lookup;
    END IF;

    -- 3) la lista de roles DERIVADA del cuerpo debe coincidir con el manifest
    v_var := (regexp_match(v_if, 'IF[[:space:]]+(v_[a-z_]+)[[:space:]]'))[1];
    IF v_if ~* 'NOT IN' THEN
      v_lista_deriv := (regexp_match(v_if, 'NOT IN[[:space:]]*\(([^)]*)\)'))[1];
    ELSE
      v_lista_deriv := (regexp_match(v_if, '(<>|!=)[[:space:]]*(''[a-z_]+'')'))[2];
    END IF;
    IF v_lista_deriv IS DISTINCT FROM m.roles THEN
      RAISE EXCEPTION '% : la lista de roles del cuerpo (%) no coincide con el manifest (%). Abortando.',
        m.firma, v_lista_deriv, m.roles;
    END IF;

    -- 4) transformar
    v_lookup_nuevo := rtrim(v_lookup, ';') || chr(10) || '    AND role IN (' || m.roles || ');';
    v_if_nuevo     := 'IF ' || v_var || ' IS NULL THEN';

    SELECT pg_get_functiondef(to_regprocedure(m.firma)) INTO v_def;
    IF position(v_lookup in v_def) = 0 OR position(v_if in v_def) = 0 THEN
      RAISE EXCEPTION '% : las anclas no aparecen en pg_get_functiondef. Abortando.', m.firma;
    END IF;
    v_def := replace(v_def, v_lookup, v_lookup_nuevo);
    v_def := replace(v_def, v_if, v_if_nuevo);
    EXECUTE v_def;

    -- 5) RE-INSPECCIONAR el cuerpo resultante
    SELECT prosrc INTO v_post FROM pg_proc WHERE oid = to_regprocedure(m.firma);
    IF v_post ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN[[:space:]]*\([[:space:]]*''admin|(<>|!=)[[:space:]]*''admin)' THEN
      RAISE EXCEPTION '% : TODAVIA tiene el guard vulnerable despues de parchear. Abortando.', m.firma;
    END IF;
    IF v_post NOT LIKE '%AND role IN (' || m.roles || ')%' THEN
      RAISE EXCEPTION '% : no quedo la lista blanca en el WHERE. Abortando.', m.firma;
    END IF;
    IF v_post NOT LIKE '%' || v_if_nuevo || '%' THEN
      RAISE EXCEPTION '% : no quedo el guard fail-closed. Abortando.', m.firma;
    END IF;
    IF v_post = v_src THEN
      RAISE EXCEPTION '% : el cuerpo quedo identico, no se aplico nada. Abortando.', m.firma;
    END IF;

    v_total := v_total + 1;
  END LOOP;

  IF v_total <> 54 THEN
    RAISE EXCEPTION 'Se procesaron % funciones, esperaba exactamente 54. Abortando.', v_total;
  END IF;
  RAISE NOTICE '1.B OK: 54 cuerpos transformados y re-inspeccionados uno por uno.';
END
$p1$;


-- ═══════ 1.C — los dos casos nuevos: columnas extra conservadas ═══════
DO $chk2$
DECLARE v_src TEXT;
BEGIN
  SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure('admin_claim_item(text,text)');
  IF v_src NOT LIKE '%SELECT role, full_name INTO v_caller_role, v_caller_name FROM public.profiles WHERE id = auth.uid()%' THEN
    RAISE EXCEPTION 'admin_claim_item perdio columnas del SELECT INTO. Abortando.';
  END IF;

  SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure('admin_transfer_totals_by_country()');
  IF v_src NOT LIKE '%COALESCE(p.admin_can_manage_payouts, true)%'
     OR v_src NOT LIKE '%INTO v_role, v_can_payouts%' THEN
    RAISE EXCEPTION 'admin_transfer_totals_by_country perdio columnas del SELECT INTO. Abortando.';
  END IF;
  RAISE NOTICE '1.C OK: columnas extra de los 2 casos nuevos conservadas.';
END
$chk2$;


-- ═══════ 1.D — VERIFICACION EXACTA (sin umbrales) ═══════
DO $v1$
DECLARE
  v_n INT; v_lista TEXT;
BEGIN
  -- exactamente 54 con el guard nuevo, y son EXACTAMENTE las del manifest
  SELECT count(*) INTO v_n FROM _manifest m
  WHERE (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure(m.firma))
        LIKE '%AND role IN (' || m.roles || ')%';
  IF v_n <> 54 THEN
    RAISE EXCEPTION 'Solo % de 54 tienen la lista blanca. Abortando.', v_n;
  END IF;

  -- ninguna del manifest conserva el patron vulnerable
  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista FROM _manifest m
  WHERE (SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure(m.firma))
        ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN[[:space:]]*\([[:space:]]*''admin|(<>|!=)[[:space:]]*''admin)';
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% del manifest conservan el patron vulnerable: %. Abortando.', v_n, v_lista;
  END IF;

  -- y en TODO el esquema solo puede quedar cancel_reservation (excluida a proposito)
  SELECT count(*), string_agg(p.proname, ', ') INTO v_n, v_lista
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosecdef
    AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+(NOT IN[[:space:]]*\([[:space:]]*''admin|(<>|!=)[[:space:]]*''admin)'
    AND p.proname <> 'cancel_reservation';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Quedan % con el patron vulnerable fuera del manifest: %. Abortando.', v_n, v_lista;
  END IF;

  -- restricciones de pais y flags de payouts conservados, por CONTEO EXACTO
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosrc ~* 'admin_ops_country\(\)';
  IF v_n <> 44 THEN
    RAISE EXCEPTION 'Las reglas de pais pasaron de 44 a %. Abortando.', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.prosrc ~* 'admin_can_manage_payouts';
  IF v_n <> 4 THEN
    RAISE EXCEPTION 'Los controles de admin_can_manage_payouts pasaron de 4 a %. Abortando.', v_n;
  END IF;

  -- funciones financieras intocables
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_final_price(numeric,boolean,text,text,numeric,text)'))
     <> '37e3c7bfc9844cc533f6340fed38e206' THEN RAISE EXCEPTION '730 modifico calculate_final_price. Abortando.'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.calculate_commission()'))
     <> 'aae27e71c8d0cb5489bb83bbac9ea703' THEN RAISE EXCEPTION '730 modifico calculate_commission. Abortando.'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.confirm_reservation_payment_v2(text,text,text,uuid,bigint,text,text,bigint,text,jsonb)'))
     <> 'c32015cff0ec4d87db6326eed906f74b' THEN RAISE EXCEPTION '730 modifico confirm_reservation_payment_v2. Abortando.'; END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.make_busy_range(date,time without time zone,text,numeric,integer)'))
     <> '845010692b27fc02ab313d1937788a59' THEN RAISE EXCEPTION '730 modifico make_busy_range. Abortando.'; END IF;

  -- cancel_reservation: cuerpo INTACTO
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.cancel_reservation(uuid,text,uuid)'))
     <> '2cf5f464de0d68628260abc24c7ba646' THEN
    RAISE EXCEPTION '730 modifico el cuerpo de cancel_reservation. Abortando.';
  END IF;

  -- candado de groups de 3.6B
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.groups'::regclass
                 AND tgname = 'trg_00_guard_platform_columns' AND tgenabled = 'O') THEN
    RAISE EXCEPTION 'El trigger de 3.6B ya no esta activo. Abortando.';
  END IF;
  IF (SELECT count(*) FROM information_schema.column_privileges
      WHERE table_schema='public' AND table_name='groups'
        AND privilege_type='UPDATE' AND grantee='authenticated') <> 40 THEN
    RAISE EXCEPTION 'Las columnas de groups de 3.6B cambiaron. Abortando.';
  END IF;

  RAISE NOTICE '1.D OK: verificacion exacta superada.';
END
$v1$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 2 — ACL: ninguna de las 54 necesita `anon`
-- ───────────────────────────────────────────────────────────────────────────
-- Las 54 se llaman desde las pantallas de Admin de la app y/o el panel web,
-- y AMBOS entran con sesion (rol `authenticated`). Ninguna se llama desde una
-- Edge Function. `authenticated` se CONSERVA en las 54; `service_role` tambien.
-- El manifest se vuelve a crear porque el PASO 1 lo destruyo al COMMIT.

BEGIN;

CREATE TEMP TABLE _firmas (firma text PRIMARY KEY) ON COMMIT DROP;
INSERT INTO _firmas (firma)
SELECT p.oid::regprocedure::text
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.prosecdef
  AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
  AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN';

DO $p2$
DECLARE r RECORD; v_total INT := 0;
BEGIN
  IF (SELECT count(*) FROM _firmas) <> 54 THEN
    RAISE EXCEPTION 'Se esperaban 54 firmas con el guard nuevo, hay %. Abortando.', (SELECT count(*) FROM _firmas);
  END IF;
  FOR r IN SELECT firma FROM _firmas ORDER BY firma LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', r.firma);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', r.firma);
    v_total := v_total + 1;
  END LOOP;
  RAISE NOTICE 'PASO 2: ACL ajustado en % funciones', v_total;
END
$p2$;

DO $v2$
DECLARE v_n INT; v_lista TEXT;
BEGIN
  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista FROM _firmas f
  WHERE has_function_privilege('anon', f.firma, 'EXECUTE');
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% siguen abiertas a anon: %. Abortando.', v_n, v_lista;
  END IF;

  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista FROM _firmas f
  WHERE NOT has_function_privilege('authenticated', f.firma, 'EXECUTE');
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% perdieron authenticated (romperia el panel Admin): %. Abortando.', v_n, v_lista;
  END IF;

  SELECT count(*), string_agg(firma, ', ') INTO v_n, v_lista FROM _firmas f
  WHERE NOT has_function_privilege('service_role', f.firma, 'EXECUTE');
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% perdieron service_role: %. Abortando.', v_n, v_lista;
  END IF;
END
$v2$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 3 — cancel_reservation: SOLO ACL, cuerpo y firma SIN TOCAR
-- ───────────────────────────────────────────────────────────────────────────
-- Defecto de clase distinta: es fail-closed en NULL (`IF v_actor IS NULL THEN
-- RAISE`) pero confia en `p_actor_override`:
--     v_actor := COALESCE(p_actor_override, auth.uid());
-- Quien pase el UUID de un admin obtiene v_actor_role='admin' y se salta el
-- bloque de permisos. NO se corrige aqui (decision del usuario).
-- Esta MUERTA: cero callers en app, web y Edge Functions, asi que nada
-- necesita `authenticated`. `service_role` se conserva por si el backend la
-- necesitara; `postgres` conserva EXECUTE como dueño en cualquier caso.

BEGIN;

REVOKE EXECUTE ON FUNCTION public.cancel_reservation(uuid,text,uuid) FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION public.cancel_reservation(uuid,text,uuid) TO service_role;

COMMENT ON FUNCTION public.cancel_reservation(uuid,text,uuid) IS
  'sql/730 — CERRADA a anon/authenticated. Codigo muerto (cero callers) con un defecto de identidad por parametro: confia en p_actor_override, asi que quien pase el UUID de un admin actua como admin. El cuerpo NO se modifico (md5 2cf5f464de0d68628260abc24c7ba646). Si alguna vez se necesita, hay que rediseñar p_actor_override antes de reabrirla.';

DO $v3$
BEGIN
  IF has_function_privilege('anon','public.cancel_reservation(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('authenticated','public.cancel_reservation(uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'cancel_reservation sigue accesible. Abortando.';
  END IF;
  IF NOT has_function_privilege('service_role','public.cancel_reservation(uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'cancel_reservation quedo sin service_role. Abortando.';
  END IF;
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.cancel_reservation(uuid,text,uuid)'))
     <> '2cf5f464de0d68628260abc24c7ba646' THEN
    RAISE EXCEPTION 'El cuerpo de cancel_reservation cambio. Abortando.';
  END IF;
END
$v3$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 4 — cierre informativo
-- ───────────────────────────────────────────────────────────────────────────
-- A diferencia de la v1, este paso NO afirma nada sobre funciones ajenas al
-- manifest: la v1 abortaba porque exigia que NINGUNA admin_* quedara abierta a
-- anon, y hay ~37 que lo estan pero con guard CORRECTO
-- (`NOT EXISTS (... AND role='admin')`, que nunca da NULL; `IS DISTINCT FROM`,
-- que es NULL-safe; o un `IS NULL` explicito). Esas no tienen el defecto y no
-- entran en 3.6D. Quitarles `anon` seria defensa en profundidad, paso aparte.
DO $v4$
DECLARE v_n INT;
BEGIN
  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname LIKE 'admin\_%'
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  RAISE NOTICE 'INFO: quedan % funciones admin_* abiertas a anon, todas con guard correcto (fuera del alcance de 3.6D).', v_n;

  RAISE NOTICE '730 v2 OK: 54 cuerpos fail-closed, 0 abiertas a anon, authenticated y service_role intactos, cancel_reservation cerrada sin tocar su cuerpo.';
END
$v4$;

NOTIFY pgrst, 'reload schema';


-- ═══════════════════════════════════════════════════════════════════════════
-- DIFF respecto a la v1 que aborto
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. INVENTARIO: de 52 descubiertas por regex de lookup, a MANIFEST EXPLICITO
--    de 54 firmas con md5 y lista de roles. La migracion ya no "descubre" su
--    propio conjunto: lo recibe.
-- 2. NUEVAS: admin_claim_item y admin_transfer_totals_by_country.
-- 3. LOOKUP: de 'role[[:space:]]+INTO' a
--    'SELECT[[:space:]]+[^;]*?\mrole\M[^;]*?\mINTO\M[^;]+;' — tolera columnas
--    extra, alias p.role, varias variables en INTO y multilinea.
-- 4. SET-EQUALITY (1.A): manifest y deteccion tienen que coincidir en las dos
--    direcciones. Con 53 o 55 aborta. Y cada md5 se valida antes de tocar.
-- 5. ROLES: antes se derivaban del texto y se usaban a ciegas. Ahora se
--    derivan Y se comparan contra el manifest; si difieren, aborta.
-- 6. RE-INSPECCION (1.B paso 5): despues de cada EXECUTE se vuelve a leer el
--    prosrc y se comprueba que el defecto se fue, que la lista blanca esta,
--    que el guard nuevo esta y que el cuerpo cambio. Antes no se re-leia.
-- 7. SIN UMBRALES: fuera todos los '>= 52'. Ahora son '= 54', '= 44' reglas de
--    pais y '= 4' flags de payouts. El umbral antiguo podia cumplirse con 4
--    funciones ajenas preexistentes (set_client_offline, set_talent_offline,
--    update_my_client_location, update_my_talent_location) que ya contenian
--    'AND role IN ('.
-- 8. PASO 2: el conjunto ya no se arma con un LIKE de nombres; se arma por la
--    presencia del guard NUEVO y se exige que sean exactamente 54.
-- 9. PASO 3: ahora verifica tambien que service_role quede y que el md5 del
--    cuerpo de cancel_reservation no cambie.
-- 10. PASO 4: deja de abortar por las ~37 admin_* ajenas bien escritas; solo
--    informa. Y se añade la comprobacion de que cancel_reservation sigue
--    intacta y de que el candado de groups de 3.6B (trigger + 40 columnas)
--    sigue en pie.
-- ═══════════════════════════════════════════════════════════════════════════
