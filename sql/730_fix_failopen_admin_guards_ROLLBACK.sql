-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/730 v2 — ETAPA 3.6D (54 funciones)
-- ═══════════════════════════════════════════════════════════════════════════
-- ⚠ REABRE EL AGUJERO: devuelve el guard fail-open por NULL a las 54 RPC de
-- Admin, con el que `anon` y cualquier `authenticated` sin perfil quedan como
-- ADMIN GLOBAL (liberar pagos, fijar precios de cotizacion, leer CLABE).
-- Solo corre esto si 730 rompio un flujo legitimo de Admin y necesitas la
-- operacion de vuelta mientras se investiga.
--
-- 3 pasos independientes, de MENOR a MAYOR daño:
--   PASO 1 — devuelve `anon` a las 54. NO reabre el defecto si el guard del
--            PASO 1 de 730 sigue puesto: rechaza igual. Rollback improbable.
--   PASO 2 — devuelve `authenticated`/`anon` a cancel_reservation.
--   PASO 3 — ⚠ REVIERTE LOS 54 CUERPOS. Reabre el defecto por completo.
--
-- ── GARANTIA BYTE A BYTE DEL PASO 3 ───────────────────────────────────────
-- No se reconstruye nada por deduccion: la tabla lleva el texto LITERAL del
-- `IF` original de cada funcion y su lista de roles exacta, asi que la
-- reversion es una sustitucion textual, no una inferencia.
-- Al final se compara el md5 de las 54 contra la linea base. Si CUALQUIERA no
-- coincide, la transaccion entera aborta: o vuelven las 54 a sus bytes
-- exactos, o no vuelve ninguna. Nunca queda un hibrido.
--
-- `cancel_reservation` NO esta en esta restauracion: 730 nunca toco su cuerpo.
-- Su md5 es y debe seguir siendo 2cf5f464de0d68628260abc24c7ba646.
-- ═══════════════════════════════════════════════════════════════════════════


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 1 — devolver EXECUTE a anon (no reabre el defecto por si solo)
-- ───────────────────────────────────────────────────────────────────────────
/*  Descomenta para ejecutarlo.
BEGIN;
DO $rb1$
DECLARE r RECORD; v_n INT := 0;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure::text AS firma
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prosecdef
      AND p.prosrc ~* 'AND role IN \([[:space:]]*''admin'
      AND p.prosrc ~* 'IF[[:space:]]+v_[a-z_]+[[:space:]]+IS NULL[[:space:]]+THEN'
  LOOP
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon', r.firma);
    v_n := v_n + 1;
  END LOOP;
  RAISE NOTICE 'anon devuelto en % funciones', v_n;
END
$rb1$;
COMMIT;
*/

-- ───────────────────────────────────────────────────────────────────────────
-- PASO 2 — devolver acceso a cancel_reservation
-- ───────────────────────────────────────────────────────────────────────────
/*  Descomenta. Sigue teniendo el defecto de p_actor_override.
BEGIN;
GRANT EXECUTE ON FUNCTION public.cancel_reservation(uuid,text,uuid) TO authenticated, anon;
COMMIT;
*/

-- ───────────────────────────────────────────────────────────────────────────
-- PASO 3 — ⚠ REVERTIR LOS 54 CUERPOS AL ESTADO FAIL-OPEN
-- ───────────────────────────────────────────────────────────────────────────
/*  Descomenta para ejecutarlo. SABIENDO QUE REABRE EL AGUJERO COMPLETO.
BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _base (
  firma    text PRIMARY KEY,   -- formato CANONICO de regprocedure: solo tipos
  md5_orig text NOT NULL,
  roles    text NOT NULL,
  if_orig  text NOT NULL       -- texto LITERAL del IF original
) ON COMMIT DROP;

INSERT INTO _base (firma, md5_orig, roles, if_orig) VALUES
    ('admin_approve_provider_application(uuid,text,text,text)', '1e6f02b8de3dc3a64f5f6c981f3e9e26', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_block_unverified_payout(uuid)', '52484488b5a90fdcff589cc1f94325e5', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_claim_item(text,text)', 'ea49a72ac1c594cc6beed2cb12ab53bc', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_complete_payout(uuid,text,text)', 'db9ee2721f0cac7dad7bd3324658ead2', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_force_complete_event(uuid,text)', '400dbc51780389469bb5516715fc7493', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_force_start_event(uuid)', 'f581e1dcc62fd9e38cb40c8db3b114c8', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_chargebacks()', 'aaf06277e115da51af2f07546a21553e', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_claims(text,text[])', 'e73842a643055692f2593cfa3593c345', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_concierge_live_reservations(integer)', 'eb518b5c4bb5d5e00da89b23d30b1a01', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_concierge_quotes(integer)', '08217f5c0418e822ad2729b25891025e', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_cross_border_detail(uuid,text,integer)', 'bfa9f52b13d81ec7c43a21db93e1c795', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_cross_border_report(integer)', '08d5e9adcbb6e05eb917117072943fbb', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_no_shows_history(integer)', '457686ce9521addaddc1573237bb974f', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_no_shows(integer)', '1baea88f1815b36a1dc8b1b1f6ad148d', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_payment_history(integer)', 'a0b8f489d3c6e6a075250bff447fb810', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_pending_gift_payouts()', '7fdbb3815fdb1e1f95adfe4a125ab219', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_pending_group_payments(integer)', 'f582b01d4c43a1a480902b24ebb6b493', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_pending_group_verifications(integer)', 'd0ba956fb5445b3ca54ec26a9f322d86', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_pending_media(integer)', 'e0933b0d0b8dfb20eeb5f8327a6d9f9a', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_pending_profile_verifications(text,integer)', 'ac557009e4a25edd296c88720120ae23', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_provider_applications(text)', '36c689b14e4d87ed0890f00c922c51c5', '''admin'',''admin_ops''', 'IF v_caller_role NOT IN (''admin'',''admin_ops'') THEN'),
    ('admin_get_stuck_events(integer)', '7fa490a5f3a3c9935374a95e0a431c81', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_stuck_service_events(integer)', '38c44a9c8189cb40ec780f919b2a6d0d', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_unverified_payouts(integer)', '585f2cf77acff1389e7aa63431e9677f', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_get_upcoming_group_payments(integer)', '65fca921800504087768950d01fac0e2', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_manual_refund_queue(text)', '85d1c322e02b013dbbbea3e7e4b014ee', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_mark_no_show(uuid)', 'c21ff05afa51f4fbbbacae1f61bacd9f', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_ops_country_summary(date,date)', '7a3a0267b84b5f375809263bd240f855', '''admin_ops''', 'IF v_caller_role <> ''admin_ops'' THEN'),
    ('admin_process_manual_refund(uuid,text,text,text)', 'd451fd717358dfb1bb49a00d306f7cc7', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_propose_extra_hours(uuid,integer,numeric,text)', '040b054e32d5fb5b18b930dd14402f66', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_register_gift_payout(uuid,numeric,text,text,text,timestamp with time zone)', '2532014b4c21f5a89c304b39c81cc413', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_register_group_payment(uuid,numeric,text,text,text,text,timestamp with time zone)', 'a761f3a8b976f1a9c3381cd891dc7b4a', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_reject_provider_application(uuid,text)', '1f198e7adfe19a76e66e09523efdadc7', '''admin'',''admin_ops''', 'IF v_caller_role NOT IN (''admin'',''admin_ops'') THEN'),
    ('admin_release_claim(text,text)', '58764d9afec2e0262071011e6fb3538b', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_resolve_no_show(uuid,text,text)', 'b988149ea97b6fa7a099f5e4d316bc89', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_respond_quote(uuid,numeric,numeric,numeric,numeric,numeric,text)', '3dc60f49c53d45bff19c2c4f4ea44127', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_review_group_verification(uuid,boolean,text)', '07ecd7e896f06d73afa0612be82c27f6', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_review_media(uuid,text,text,text)', '588237caee2ab746f488e47f5fa3d6ca', '''admin''', 'IF v_caller_role <> ''admin'' THEN'),
    ('admin_set_client_blocked(uuid,boolean,text)', '08e8fe0424d675e69c805bd3bfaa973c', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_set_muted_countries(text[])', '3da1c95817aa392e9a23bd39c8e563f3', '''admin''', 'IF v_caller_role <> ''admin'' THEN'),
    ('admin_set_profile_verified(uuid,boolean,text)', '7700a6a98db0c2c8e246012ec3f0f611', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_transfer_totals_by_country()', '5d59bfa68440c11d472acf3c9b70ad63', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_verify_arrival_and_release(uuid)', '48f323f1bb984018daae07e4e8c7cb28', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('admin_withdrawals_queue(integer)', '1c72aae4a9d3103249762b3515cc585f', '''admin'', ''admin_ops''', 'IF v_caller_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('approve_ad(uuid,integer)', '85f0f5a5222efa8504660f9f790d586b', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('approve_group_photo(uuid)', '8d0decc20317e44f350b37e8e5ea3d06', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('approve_group_video(uuid)', 'a7f037f1ce4a74f95cfea1167b9a4750', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('create_free_ad(text,text,text,text,text,text,text,integer,text,text,integer,integer,text)', 'f8bba9c65c3c99eac3aac7671d1af220', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('delete_ad(uuid)', '38d5eb3d02523131d30c40219d7e693a', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('reject_ad(uuid,text)', '6e90d0ce45670c6d109d290c7e295d77', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('reject_group_photo(uuid,text)', '9749a99f136d5faf1ecc845044f41924', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('reject_group_video(uuid,text)', 'a98d98fed76b31a33b48e29e03aabd39', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('toggle_ad(uuid)', 'cefc21cc76f3048947817cc6eef05ba6', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN'),
    ('update_free_ad(uuid,text,text,text,text,text,text,text,integer,text,text,integer,integer,text)', 'e297d896a0e9360d718d0d1b0b2f3e24', '''admin'', ''admin_ops''', 'IF v_role NOT IN (''admin'', ''admin_ops'') THEN');

DO $rb3$
DECLARE
  b          RECORD;
  v_def      TEXT;
  v_src      TEXT;
  v_and      TEXT;
  v_if_nuevo TEXT;
  v_var      TEXT;
  v_n        INT;
  v_total    INT := 0;
  v_malas    TEXT;
BEGIN
  IF (SELECT count(*) FROM _base) <> 54 THEN
    RAISE EXCEPTION 'La linea base no tiene 54 filas, tiene %. Abortando.', (SELECT count(*) FROM _base);
  END IF;

  FOR b IN SELECT * FROM _base ORDER BY firma LOOP
    IF to_regprocedure(b.firma) IS NULL THEN
      RAISE EXCEPTION '% no existe. Abortando.', b.firma;
    END IF;
    SELECT prosrc INTO v_src FROM pg_proc WHERE oid = to_regprocedure(b.firma);

    v_and := chr(10) || '    AND role IN (' || b.roles || ');';
    IF position(v_and in v_src) = 0 THEN
      RAISE EXCEPTION '% : no tiene la lista blanca que puso 730; no hay nada que revertir o el cuerpo cambio. Abortando.', b.firma;
    END IF;

    v_var := (regexp_match(b.if_orig, 'IF[[:space:]]+(v_[a-z_]+)[[:space:]]'))[1];
    v_if_nuevo := 'IF ' || v_var || ' IS NULL THEN';
    IF position(v_if_nuevo in v_src) = 0 THEN
      RAISE EXCEPTION '% : no tiene el guard fail-closed de 730. Abortando.', b.firma;
    END IF;

    SELECT pg_get_functiondef(to_regprocedure(b.firma)) INTO v_def;
    v_def := replace(v_def, v_and, ';');
    v_def := replace(v_def, v_if_nuevo, b.if_orig);
    EXECUTE v_def;
    v_total := v_total + 1;
  END LOOP;

  IF v_total <> 54 THEN
    RAISE EXCEPTION 'Se revirtieron % de 54. Abortando.', v_total;
  END IF;

  -- ── LA GARANTIA: md5 identico al original, funcion por funcion ──────────
  SELECT count(*), string_agg(b.firma || ' (esperaba ' || b.md5_orig || ', quedo ' ||
                              COALESCE((SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure(b.firma)),'NULL') || ')',
                              E'\n  ')
  INTO v_n, v_malas
  FROM _base b
  WHERE COALESCE((SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure(b.firma)), '') <> b.md5_orig;

  IF v_n <> 0 THEN
    RAISE EXCEPTION E'% de 54 NO volvieron a sus bytes originales:\n  %\nAbortando: no queda ningun hibrido.', v_n, v_malas;
  END IF;

  -- cancel_reservation nunca se toco y debe seguir igual
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.cancel_reservation(uuid,text,uuid)'))
     <> '2cf5f464de0d68628260abc24c7ba646' THEN
    RAISE EXCEPTION 'cancel_reservation cambio en algun momento. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 3: las 54 volvieron byte a byte a su estado previo a 730.';
END
$rb3$;

COMMIT;
*/

NOTIFY pgrst, 'reload schema';
