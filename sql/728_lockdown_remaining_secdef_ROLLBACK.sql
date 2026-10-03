-- ═══════════════════════════════════════════════════════════════════════════
-- ROLLBACK de sql/728 — ETAPA 3.6C (v2)
-- ═══════════════════════════════════════════════════════════════════════════
-- NO SE EJECUTA SALVO EMERGENCIA DELIBERADA.
--
-- Tres pasos GRADUADOS, de menos a mas invasivo. Cada uno es una transaccion
-- independiente a proposito: en una emergencia uno quiere poder devolver solo
-- lo que rompio, no todo. Ejecutar SOLO el paso necesario.
--
--   R1 : devuelve los 3 cuerpos a su version byte-a-byte previa a 728.
--        Usar si un guard de identidad rompio un flujo legitimo de la app.
--   R2 : devuelve el ACL de las 20 a su estado exacto previo a 728.
--        Usar si una funcion interna dejo de ser alcanzable por quien la
--        necesitaba. Reabre anon: entender el costo antes de correrlo.
--   R3 : devuelve TRUNCATE a anon y authenticated (125 y 127 objetos).
--        CASI NUNCA se necesita: se verifico que ningun llamador real usa
--        TRUNCATE. Restaurarlo reabre un privilegio que ignora RLS.
--
-- Garantia de R1: los 3 cuerpos se restauran byte a byte o la transaccion
-- aborta. La comprobacion es por md5 de `prosrc` contra el valor auditado,
-- asi que si la reconstruccion no fuera exacta, no se confirma nada.
-- ═══════════════════════════════════════════════════════════════════════════


-- ───────────────────────────────────────────────────────────────────────────
-- R1 — restaurar los 3 cuerpos (quita los guards de identidad de 3.6C)
-- ───────────────────────────────────────────────────────────────────────────
BEGIN;

SET LOCAL search_path TO public;

DO $r1$
DECLARE
  v_def TEXT;
  v_ins TEXT;
  v_anc TEXT;
  v_n   INT;
  v_md5 TEXT;
BEGIN
  -- ════ R1.a request_extra_hours_client ════
  v_anc := '  IF p_hours <= 0 OR p_total_cost <= 0 THEN';
  v_ins :=
      '  -- sql/728 (ETAPA 3.6C): autorizacion de identidad.'                     || chr(10)
   || '  -- Antes, cualquier usuario autenticado y tambien anon podian inyectar'   || chr(10)
   || '  -- una solicitud de horas extra sobre la reserva de OTRO cliente, con'    || chr(10)
   || '  -- client_confirmed_at = NOW() (consentimiento falso del cliente).'       || chr(10)
   || '  -- IS DISTINCT FROM es NULL-safe: si client_id o auth.uid() son NULL la'  || chr(10)
   || '  -- condicion es TRUE y se rechaza. Fail-closed.'                          || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR v_res.client_id IS DISTINCT FROM auth.uid() THEN'                   || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10)
   || '  END IF;'                                                                  || chr(10)
   || chr(10);

  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');

  v_n := (length(v_def) - length(replace(v_def, v_ins || v_anc, ''))) / length(v_ins || v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'request_extra_hours_client: el bloque de 728 aparece % veces, esperaba 1. El cuerpo no es el que dejo 728. Abortando.', v_n;
  END IF;

  EXECUTE replace(v_def, v_ins || v_anc, v_anc);

  SELECT md5(prosrc) INTO v_md5 FROM pg_proc
   WHERE oid = to_regprocedure('public.request_extra_hours_client(uuid,integer,numeric)');
  IF v_md5 <> 'b80e1836ebc4c62077724ad31e833c40' THEN
    RAISE EXCEPTION 'request_extra_hours_client: md5 restaurado % != original b80e1836ebc4c62077724ad31e833c40. No quedo byte a byte. Abortando.', v_md5;
  END IF;

  -- ════ R1.b dispatch_express_request ════
  v_anc := '  IF v_request.status <> ''open'' THEN';
  v_ins :=
      '  -- sql/728 (ETAPA 3.6C): solo el cliente dueño del request puede'         || chr(10)
   || '  -- despacharlo. Antes anon podia disparar hasta 10 INSERT en'             || chr(10)
   || '  -- express_dispatches por request, y cada INSERT dispara'                 || chr(10)
   || '  -- notify_group_on_express_dispatch -> net.http_post (push real).'        || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR v_request.client_id IS DISTINCT FROM auth.uid() THEN'               || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');' || chr(10)
   || '  END IF;'                                                                  || chr(10)
   || chr(10);

  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');

  v_n := (length(v_def) - length(replace(v_def, v_ins || v_anc, ''))) / length(v_ins || v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'dispatch_express_request: el bloque de 728 aparece % veces, esperaba 1. Abortando.', v_n;
  END IF;

  EXECUTE replace(v_def, v_ins || v_anc, v_anc);

  SELECT md5(prosrc) INTO v_md5 FROM pg_proc
   WHERE oid = to_regprocedure('public.dispatch_express_request(uuid)');
  IF v_md5 <> 'd52ef80b20f03cdf151aef974cbc8ca3' THEN
    RAISE EXCEPTION 'dispatch_express_request: md5 restaurado % != original d52ef80b20f03cdf151aef974cbc8ca3. Abortando.', v_md5;
  END IF;

  -- ════ R1.c complete_express_dispatch ════
  v_anc := '  IF v_dispatch.status NOT IN (''pending_broadcast'', ''quoting'') THEN';
  v_ins :=
      '  -- sql/728 (ETAPA 3.6C): solo el proveedor dueño del grupo de ESE'        || chr(10)
   || '  -- dispatch puede marcarlo como cotizado. Antes cualquiera con el UUID'   || chr(10)
   || '  -- podia sacar del carousel el dispatch de otro proveedor.'               || chr(10)
   || '  IF auth.uid() IS NULL'                                                    || chr(10)
   || '     OR NOT EXISTS ('                                                       || chr(10)
   || '       SELECT 1 FROM public.groups g'                                        || chr(10)
   || '        WHERE g.id = v_dispatch.group_id'                                    || chr(10)
   || '          AND g.owner_id = auth.uid()'                                       || chr(10)
   || '     ) THEN'                                                                 || chr(10)
   || '    RETURN jsonb_build_object(''ok'', false, ''error'', ''unauthorized'');'  || chr(10)
   || '  END IF;'                                                                   || chr(10)
   || chr(10);

  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');

  v_n := (length(v_def) - length(replace(v_def, v_ins || v_anc, ''))) / length(v_ins || v_anc);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'complete_express_dispatch: el bloque de 728 aparece % veces, esperaba 1. Abortando.', v_n;
  END IF;

  EXECUTE replace(v_def, v_ins || v_anc, v_anc);

  SELECT md5(prosrc) INTO v_md5 FROM pg_proc
   WHERE oid = to_regprocedure('public.complete_express_dispatch(uuid)');
  IF v_md5 <> '497810e65c13ba032cc6ea14fdc79699' THEN
    RAISE EXCEPTION 'complete_express_dispatch: md5 restaurado % != original 497810e65c13ba032cc6ea14fdc79699. Abortando.', v_md5;
  END IF;

  RAISE NOTICE 'R1 OK — los 3 cuerpos restaurados byte a byte (md5 originales verificados)';
END
$r1$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- R2 — restaurar el ACL exacto de las 20 (REABRE anon: leer antes de correr)
-- ───────────────────────────────────────────────────────────────────────────
-- Se restauran las TRES formas medidas antes de 728, cada una a su estado
-- literal, no una forma uniforme:
--   A) 16 : PUBLIC + anon + authenticated + service_role
--   B)  3 : PUBLIC + service_role (sin grants directos a anon/authenticated)
--   C)  1 : anon + service_role (sin PUBLIC) — create_manual_refund
BEGIN;

SET LOCAL search_path TO public;

DO $r2$
DECLARE
  r RECORD;
BEGIN
  FOR r IN
    SELECT * FROM (VALUES
      ('public.request_extra_hours_client(uuid,integer,numeric)','A'),
      ('public.dispatch_express_request(uuid)','A'),
      ('public.complete_express_dispatch(uuid)','A'),
      ('public.create_manual_refund(uuid,numeric,text,text,text,text,text)','C'),
      ('public.log_payment_event(text,text,uuid,text,numeric,numeric,text,integer,text,text,text,jsonb)','A'),
      ('public.run_daily_notification_engine()','B'),
      ('public._send_wave(record,integer,integer,boolean)','A'),
      ('public._notify_matching_wave(uuid,integer)','A'),
      ('public._check_event_compliance(uuid)','A'),
      ('public.start_smart_matching(uuid)','A'),
      ('public.resolve_shared_event_id(uuid,uuid,date,time without time zone,text)','A'),
      ('public.refresh_state_demand_cache()','A'),
      ('public.send_city_notifications(text,text,text,text,jsonb)','B'),
      ('public.send_client_city_notifications()','B'),
      ('public.notify_express_groups(uuid,double precision,double precision,double precision)','A'),
      ('public.notify_new_city_groups(uuid)','A'),
      ('public.notify_high_demand_groups(text)','A'),
      ('public.notify_seeding_followup()','A'),
      ('public.purge_group_location_history()','A'),
      ('public.transition_city_statuses()','A')
    ) AS t(firma, forma)
  LOOP
    IF to_regprocedure(r.firma) IS NULL THEN
      RAISE EXCEPTION 'La firma % no existe. Abortando sin restaurar nada.', r.firma;
    END IF;

    -- se parte de cero para no dejar mezclas de los dos estados
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon, authenticated', r.firma);
    EXECUTE format('GRANT  EXECUTE ON FUNCTION %s TO service_role', r.firma);

    IF r.forma = 'A' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC, anon, authenticated', r.firma);
    ELSIF r.forma = 'B' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC', r.firma);
    ELSIF r.forma = 'C' THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO anon', r.firma);
    END IF;
  END LOOP;

  RAISE NOTICE 'R2 OK — ACL de las 20 restaurado a su estado previo a 728 (anon reabierto)';
END
$r2$;

COMMIT;


-- ───────────────────────────────────────────────────────────────────────────
-- R3 — restaurar TRUNCATE a anon y authenticated
-- ───────────────────────────────────────────────────────────────────────────
-- CASI NUNCA hace falta. TRUNCATE ignora RLS y se verifico que ningun
-- llamador real lo usa. Esta aqui solo por simetria del rollback.
-- Listas literales capturadas de produccion antes de 728: authenticated
-- tenia 127 objetos y anon 125 (el de anon es subconjunto estricto; los 2
-- extra de authenticated son `event_requests` y `pricing_config`).
BEGIN;

SET LOCAL search_path TO public;

DO $r3$
DECLARE
  v_127 TEXT[] := ARRAY[
    'ad_audit_log','ad_messages','ad_packages','admin_claims','admin_payment_evidence',
    'admin_talent_overview','advertisements','audio_tracks','audit_logs','bid_orders',
    'bid_packages','boost_packages','cancellation_records','categories',
    'category_interest_requests','chargebacks','cities','city_metrics','client_locations',
    'client_reviews','commission_tiers','connected_payouts','contact_violation_logs',
    'countries','demand_heatmap','direct_messages','dispute_evidence','dispute_messages',
    'disputes','event_breaks','event_disputes','event_feedback','event_financial_summary',
    'event_payouts','event_request_proposals','event_requests','events','express_dispatches',
    'extra_hours','financial_audit_logs','financial_ledger','financial_monthly_summary',
    'fraud_signals','gift_catalog','gift_catalog_prices','group_event_photos',
    'group_event_post_comment_likes','group_event_post_comments','group_event_post_likes',
    'group_event_posts','group_follows','group_gift_payout_requests','group_gifts',
    'group_location_history','group_locations','group_payment_requests',
    'group_profile_views','group_reservation_payments','group_service_areas',
    'group_strikes','group_unavailability','group_videos','group_views','group_wallets',
    'groups','instrumentals','job_board_profiles','job_invitations','loyalty_events',
    'manual_refunds','merch_orders','merchandise','motivational_messages',
    'notification_log','notifications','overtime_requests','package_member_distribution',
    'page_views','payment_attempts','payment_config','payment_event_logs',
    'payment_receipts','payment_transactions','platform_analytics_snapshots',
    'platform_fee_rules','plus_subscriptions','pricing_config','profiles','promotions',
    'proposal_logs','provider_applications','provider_categories','provider_refund_claims',
    'providers','purchases','push_tokens','quotes','quotes_summary',
    'recommendation_orders','referral_events','referral_invitations','refund_intents',
    'refund_requests','request_matching_state','reservation_financial_summary',
    'reservation_items','reservation_member_confirmations','reservation_messages',
    'reservations','reviews','service_packages','sponsored_groups','state_demand_cache',
    'states','talent_locations','talent_reviews','track_purchases','users',
    'v_orphan_advertisements','v_orphan_bid_orders','v_orphan_rec_orders',
    'v_recommendation_audit','verification_requests','wallet_transactions',
    'wallet_transactions_legacy','wallets','withdrawals'
  ];
  v_solo_auth TEXT[] := ARRAY['event_requests','pricing_config'];
  v_t TEXT;
  v_n INT := 0;
BEGIN
  IF array_length(v_127, 1) <> 127 THEN
    RAISE EXCEPTION 'La lista tiene % objetos, esperaba 127. Abortando.', array_length(v_127, 1);
  END IF;

  FOREACH v_t IN ARRAY v_127 LOOP
    IF to_regclass('public.' || quote_ident(v_t)) IS NULL THEN
      RAISE NOTICE 'El objeto public.% ya no existe; se omite.', v_t;
      CONTINUE;
    END IF;
    EXECUTE format('GRANT TRUNCATE ON TABLE public.%I TO authenticated', v_t);
    IF NOT (v_t = ANY (v_solo_auth)) THEN
      EXECUTE format('GRANT TRUNCATE ON TABLE public.%I TO anon', v_t);
    END IF;
    v_n := v_n + 1;
  END LOOP;

  RAISE NOTICE 'R3 OK — TRUNCATE restaurado en % objetos (anon pierde los 2 de solo-authenticated)', v_n;
END
$r3$;

COMMIT;
