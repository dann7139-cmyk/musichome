-- ═══════════════════════════════════════════════════════════════════════════
-- sql/768 — client_accept_quote: FOR UPDATE + IDEMPOTENCIA ANTE unique_violation
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- Auditado en produccion el 2026-12-17 (proyecto sqgzyipqpewzbnfrtdqk,
-- system_identifier 7581440907192989109).
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  *** AVISO DE METODO — EL RIESGO PRINCIPAL DE ESTE ARCHIVO ***          ║
-- ║                                                                         ║
-- ║  El cuerpo de abajo es una REPRODUCCION del que hay en produccion        ║
-- ║  (md5 eef4ed8cf4bd75553fad6ac681fe131f, 3651 bytes), con DOS ediciones   ║
-- ║  y nada mas. Reproducir 3651 bytes es, en si mismo, una oportunidad de   ║
-- ║  introducir un fallo nuevo mientras se corrige otro.                     ║
-- ║                                                                         ║
-- ║  ANTES DE APLICAR, OBLIGATORIO:                                         ║
-- ║    1. Extraer el cuerpo vigente:                                        ║
-- ║         SELECT pg_get_functiondef(to_regprocedure(                      ║
-- ║           'public.client_accept_quote(uuid,uuid,integer)'));            ║
-- ║    2. Compararlo con el de este archivo linea a linea.                   ║
-- ║    3. Confirmar que las UNICAS diferencias son las dos EDICIONes         ║
-- ║       marcadas abajo como [EDICION 1] y [EDICION 2].                    ║
-- ║                                                                         ║
-- ║  La precondicion 1 ancla el md5 vigente y aborta si produccion derivo,   ║
-- ║  pero NO puede comprobar que esta reproduccion sea fiel. Ese paso es     ║
-- ║  HUMANO y no se puede delegar.                                           ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL DEFECTO
-- ─────────────────────────────────────────────────────────────────────────────
--   Check-then-insert sin bloqueo. Dos llamadas concurrentes sobre una
--   cotizacion en 'pending' leen ambas status='pending', ambas saltan el bloque
--   de "ya aceptada" y AMBAS hacen INSERT.
--
--   Hay un segundo camino: si status='accepted' pero NO existe reserva (la FK
--   es ON DELETE SET NULL, y admin_respond_quote tambien deja 'accepted'), la
--   funcion cae a traves del bloque y crea otra.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LAS DOS EDICIONES, Y NADA MAS
-- ─────────────────────────────────────────────────────────────────────────────
--   [EDICION 1]  ... WHERE id = p_quote_id  ->  ... WHERE id = p_quote_id FOR UPDATE
--
--       En READ COMMITTED, SELECT ... FOR UPDATE espera a que la primera
--       transaccion confirme y entonces RE-LEE la version confirmada mas
--       reciente (EvalPlanQual). La segunda llamada ve status='accepted' y
--       entra en la rama de idempotencia que YA EXISTE. Serializa la carrera.
--
--   [EDICION 2]  Rama  WHEN unique_violation  ANTES del  WHEN OTHERS  existente.
--
--       Sin ella, el 23505 que levanta uq_reservations_quote_id (sql/767)
--       caeria en el WHEN OTHERS y volveria como ok:false con el texto crudo de
--       la constraint. Con ella, devuelve la reserva existente.
--
--       DEFENSIVA A PROPOSITO: unique_violation tambien puede venir de
--       reservations_folio_unique o de uq_reservations_mp_payment_id, asi que
--       solo se devuelve 'already_accepted' si DE VERDAD existe una reserva
--       para ESTA cotizacion. Si no, se devuelve 'duplicate_key' y no se miente.
--
--   El WHEN OTHERS existente NO se toca: sus cuatro ramas (date_blocked,
--   daily_event_limit, time_overlap, event_group_limit_reached) siguen
--   identicas, y el contrato de la app no cambia.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE ESTA MIGRACION NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * No cambia el precio, la comision ni ninguna regla de negocio. El
--     INSERT sigue copiando v_quote.base_price y
--     apply_referral_client_discount(...) exactamente igual.
--   * No cambia la firma, el propietario, SECURITY DEFINER ni el search_path.
--   * No cambia el contrato de respuesta: 'already_accepted' YA existia.
--   * No toca quotes, ni politicas, ni permisos, ni triggers, ni indices.
--   * No toca Storage, Stripe, Conekta ni el flujo de anticipos.
--   * No toca los bloques A, B1, B2, B4 ni AdminCalendar.
--
-- DEPENDENCIA DURA
--   Exige sql/767 YA APLICADO y con el indice VALIDO. Sin el, la [EDICION 2]
--   es codigo muerto. La precondicion 2 lo comprueba y aborta.
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta TODO. No reintentar, no reparar a mano.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ───────────────────────────────────────────────────────────────────────────
-- PRECONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_oid oid;
  v_md5 TEXT;
  v_n   INT;
BEGIN
  -- ── 1. Es EXACTAMENTE el cuerpo auditado el 2026-12-17 ─────────────────
  v_oid := to_regprocedure('public.client_accept_quote(uuid,uuid,integer)');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'No existe client_accept_quote(uuid,uuid,integer). Abortando.';
  END IF;

  SELECT md5(p.prosrc) INTO v_md5 FROM pg_proc p WHERE p.oid = v_oid;
  IF v_md5 <> 'eef4ed8cf4bd75553fad6ac681fe131f' THEN
    RAISE EXCEPTION
      'DRIFT: md5 del cuerpo es % y se audito eef4ed8cf4bd75553fad6ac681fe131f. Reauditar y rehacer la reproduccion antes de reemplazar. Abortando.',
      v_md5;
  END IF;

  -- ── 2. *** sql/767 YA APLICADO Y VALIDO *** ────────────────────────────
  -- Sin el indice, la rama WHEN unique_violation seria codigo muerto y
  -- creeriamos tener una proteccion que no existe.
  IF NOT EXISTS (
    SELECT 1 FROM pg_index idx JOIN pg_class i ON i.oid = idx.indexrelid
     WHERE i.relname  = 'uq_reservations_quote_id'
       AND idx.indrelid = to_regclass('public.reservations')
       AND idx.indisunique AND idx.indisvalid AND idx.indisready AND idx.indislive)
  THEN
    RAISE EXCEPTION
      'Falta uq_reservations_quote_id UNIQUE y VALIDO. Aplicar sql/767 primero. Abortando.';
  END IF;

  -- ── 3. Sigue siendo SECDEF de postgres ─────────────────────────────────
  -- De eso depende su bypass de la CAPA 1 de _00_guard_reservation_columns:
  -- dentro de ella current_user es 'postgres' y el INSERT directo se permite.
  -- Si dejara de serlo, el guard rechazaria el INSERT con 42501.
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
     WHERE p.oid = v_oid AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres')
  THEN
    RAISE EXCEPTION
      'client_accept_quote ya no es SECURITY DEFINER propiedad de postgres. El INSERT quedaria rechazado por el guard. Abortando.';
  END IF;

  -- ── 4. El guard de reservations sigue instalado y es el primer BEFORE ──
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = to_regclass('public.reservations')
       AND t.tgname  = '_00_guard_reservation_columns'
       AND NOT t.tgisinternal AND t.tgenabled = 'O')
  THEN
    RAISE EXCEPTION
      'Falta _00_guard_reservation_columns habilitado. El esquema cambio. Abortando.';
  END IF;

  -- ── 5. Las tres funciones que invoca siguen existiendo ─────────────────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('resolve_shared_event_id','apply_referral_client_discount',
                       'group_default_break_type');
  IF v_n < 3 THEN
    RAISE EXCEPTION
      'Falta alguna de resolve_shared_event_id / apply_referral_client_discount / group_default_break_type. Abortando.';
  END IF;

  -- ── 6. Linea base ──────────────────────────────────────────────────────
  PERFORM set_config('daricefy.b768_res',
    (SELECT count(*)::text FROM public.reservations), true);
  PERFORM set_config('daricefy.b768_quo',
    (SELECT count(*)::text FROM public.quotes), true);

  RAISE NOTICE 'PREFLIGHT OK — cuerpo auditado, sql/767 valido, SECDEF de postgres, guard instalado';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- LA CORRECCION
-- Cuerpo de produccion con [EDICION 1] y [EDICION 2]. Nada mas cambia.
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.client_accept_quote(
  p_quote_id   uuid,
  p_event_id   uuid    DEFAULT NULL::uuid,
  p_msi_months integer DEFAULT NULL::integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_quote RECORD; v_address TEXT; v_event_id UUID; v_event_time TIME;
  v_reservation_id UUID; v_currency TEXT; v_final_total NUMERIC; v_break_type TEXT;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated'); END IF;

  -- [EDICION 1 — sql/768] FOR UPDATE.
  -- Serializa dos aceptaciones concurrentes de la MISMA cotizacion. En READ
  -- COMMITTED, la segunda espera el commit de la primera y re-lee la fila
  -- actualizada, asi que ve status='accepted' y cae en la rama de idempotencia
  -- de abajo en vez de insertar una segunda reserva.
  SELECT * INTO v_quote FROM public.quotes WHERE id = p_quote_id FOR UPDATE;

  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'quote_not_found'); END IF;
  IF v_quote.client_id <> auth.uid() THEN RETURN jsonb_build_object('ok', false, 'error', 'not_owner'); END IF;
  IF v_quote.status = 'accepted' THEN
    SELECT id INTO v_reservation_id FROM public.reservations WHERE quote_id = p_quote_id LIMIT 1;
    IF v_reservation_id IS NOT NULL THEN
      RETURN jsonb_build_object('ok', true, 'reservation_id', v_reservation_id, 'event_id', v_quote.event_id, 'already_accepted', true);
    END IF;
  END IF;
  v_address := NULLIF(TRIM(BOTH ', ' FROM CONCAT_WS(', ', v_quote.event_address, v_quote.event_municipio, v_quote.event_estado)), '');
  v_event_time := COALESCE(v_quote.event_time, '20:00')::TIME;
  BEGIN
    v_event_id := public.resolve_shared_event_id(auth.uid(), COALESCE(v_quote.event_id, p_event_id), v_quote.event_date, v_event_time, COALESCE(v_address, ''));
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'event_group_limit_reached%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_group_limit_reached');
    ELSIF SQLERRM LIKE 'event_not_owned_by_client%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_not_owned_by_client');
    ELSIF SQLERRM LIKE 'event_not_found%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_not_found');
    ELSE RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
    END IF;
  END;
  SELECT COALESCE(c.currency_code, 'MXN') INTO v_currency
  FROM public.groups g LEFT JOIN public.countries c ON c.id = g.country_id WHERE g.id = v_quote.group_id;
  v_final_total := public.apply_referral_client_discount(auth.uid(), v_quote.total_amount, v_quote.base_price, v_currency);
  v_break_type := public.group_default_break_type(v_quote.group_id);
  BEGIN
    INSERT INTO public.reservations (
      event_id, client_id, group_id, event_date, event_time, address,
      base_price, total_price, status, quote_id, notes, msi_months, break_type,
      is_gift, gift_recipient_name, gift_recipient_contact, gift_message,
      hours_count
    ) VALUES (
      v_event_id, auth.uid(), v_quote.group_id, v_quote.event_date, v_event_time, v_address,
      v_quote.base_price, v_final_total, 'accepted', v_quote.id, v_quote.comments,
      CASE WHEN COALESCE(p_msi_months, 1) > 1 THEN p_msi_months ELSE NULL END, v_break_type,
      v_quote.is_gift, v_quote.gift_recipient_name, v_quote.gift_recipient_contact, v_quote.gift_message,
      v_quote.duration_hours
    ) RETURNING id INTO v_reservation_id;
  EXCEPTION
    -- [EDICION 2 — sql/768] Respalda a uq_reservations_quote_id (sql/767).
    -- VA ANTES del WHEN OTHERS a proposito: en PL/pgSQL las ramas se evaluan
    -- en orden, y WHEN OTHERS atraparia el 23505 primero.
    -- Defensiva: unique_violation tambien puede venir de
    -- reservations_folio_unique o uq_reservations_mp_payment_id, asi que solo
    -- se declara 'already_accepted' si existe reserva para ESTA cotizacion.
    WHEN unique_violation THEN
      SELECT id INTO v_reservation_id
        FROM public.reservations WHERE quote_id = p_quote_id LIMIT 1;
      IF v_reservation_id IS NOT NULL THEN
        RETURN jsonb_build_object('ok', true, 'reservation_id', v_reservation_id,
                                  'event_id', v_event_id, 'already_accepted', true);
      END IF;
      RETURN jsonb_build_object('ok', false, 'error', 'duplicate_key');
    WHEN OTHERS THEN
    IF SQLERRM LIKE '%date_blocked%' OR SQLERRM LIKE '%date_taken%' THEN RETURN jsonb_build_object('ok', false, 'error', 'date_blocked');
    ELSIF SQLERRM LIKE '%daily_event_limit%' THEN RETURN jsonb_build_object('ok', false, 'error', 'daily_event_limit');
    ELSIF SQLERRM LIKE '%time_overlap%' THEN RETURN jsonb_build_object('ok', false, 'error', 'time_overlap');
    ELSIF SQLERRM LIKE '%event_group_limit_reached%' THEN RETURN jsonb_build_object('ok', false, 'error', 'event_group_limit_reached');
    ELSE RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
    END IF;
  END;
  UPDATE public.quotes SET status = 'accepted' WHERE id = p_quote_id;
  RETURN jsonb_build_object('ok', true, 'reservation_id', v_reservation_id, 'event_id', v_event_id);
END;
$function$;

COMMENT ON FUNCTION public.client_accept_quote(uuid,uuid,integer) IS
  'sql/768: unica puerta de aceptacion de cotizaciones por el cliente. '
  'Bloquea la fila de quotes con FOR UPDATE para serializar dos aceptaciones '
  'concurrentes de la misma cotizacion, y maneja unique_violation devolviendo '
  'la reserva existente (already_accepted) en vez del 23505 crudo de '
  'uq_reservations_quote_id (sql/767). SECURITY DEFINER propiedad de postgres: '
  'de eso depende su bypass de la CAPA 1 de _00_guard_reservation_columns, sin '
  'el cual su INSERT directo seria rechazado con 42501. '
  'El precio NO se recalcula aqui: se copia de quotes (base_price y '
  'apply_referral_client_discount sobre total_amount), por eso quotes necesita '
  'su propio guard de columnas (sql/770).';

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- Por PROPIEDADES y no por md5: el md5 del cuerpo depende de como lo envie el
-- ejecutor (saltos de linea), asi que fijar un md5 esperado crearia un fallo
-- espurio segun la herramienta. Mismo criterio que sql/762.
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_oid oid;
  v_src TEXT;
BEGIN
  v_oid := to_regprocedure('public.client_accept_quote(uuid,uuid,integer)');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'Post 1: la funcion desaparecio. Abortando.';
  END IF;
  SELECT p.prosrc INTO v_src FROM pg_proc p WHERE p.oid = v_oid;

  -- ── 2. [EDICION 1] presente, y sobre quotes ────────────────────────────
  IF v_src !~ 'FOR UPDATE' THEN
    RAISE EXCEPTION 'Post 2: falta el FOR UPDATE. Abortando.';
  END IF;
  IF v_src !~ 'FROM public\.quotes WHERE id = p_quote_id FOR UPDATE' THEN
    RAISE EXCEPTION 'Post 2b: el FOR UPDATE no esta en el SELECT de quotes. Abortando.';
  END IF;

  -- ── 3. [EDICION 2] presente y ANTES del WHEN OTHERS del INSERT ─────────
  IF v_src !~ 'WHEN unique_violation THEN' THEN
    RAISE EXCEPTION 'Post 3: falta la rama WHEN unique_violation. Abortando.';
  END IF;
  IF position('WHEN unique_violation THEN' in v_src)
     > position('date_blocked' in v_src) THEN
    RAISE EXCEPTION
      'Post 3b: WHEN unique_violation quedo DESPUES del WHEN OTHERS: el 23505 lo atraparia OTHERS y la rama seria inalcanzable. Abortando.';
  END IF;

  -- ── 4. La comprobacion defensiva de la rama nueva ──────────────────────
  IF v_src !~ 'FROM public\.reservations WHERE quote_id = p_quote_id' THEN
    RAISE EXCEPTION
      'Post 4: la rama unique_violation no comprueba que la reserva sea de ESTA cotizacion. Abortando.';
  END IF;
  IF v_src !~ 'duplicate_key' THEN
    RAISE EXCEPTION 'Post 4b: falta la salida duplicate_key de la rama defensiva. Abortando.';
  END IF;

  -- ── 5. El WHEN OTHERS existente quedo INTACTO (sus 4 ramas) ────────────
  IF v_src !~ 'date_blocked'              THEN RAISE EXCEPTION 'Post 5: se perdio date_blocked. Abortando.'; END IF;
  IF v_src !~ 'daily_event_limit'         THEN RAISE EXCEPTION 'Post 5: se perdio daily_event_limit. Abortando.'; END IF;
  IF v_src !~ 'time_overlap'              THEN RAISE EXCEPTION 'Post 5: se perdio time_overlap. Abortando.'; END IF;
  IF v_src !~ 'event_group_limit_reached' THEN RAISE EXCEPTION 'Post 5: se perdio event_group_limit_reached. Abortando.'; END IF;
  IF v_src !~ 'not_authenticated'         THEN RAISE EXCEPTION 'Post 5: se perdio not_authenticated. Abortando.'; END IF;
  IF v_src !~ 'quote_not_found'           THEN RAISE EXCEPTION 'Post 5: se perdio quote_not_found. Abortando.'; END IF;
  IF v_src !~ 'not_owner'                 THEN RAISE EXCEPTION 'Post 5: se perdio not_owner. Abortando.'; END IF;

  -- ── 6. Identidad y seguridad sin cambios ───────────────────────────────
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
     WHERE p.oid = v_oid AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres')
  THEN
    RAISE EXCEPTION 'Post 6: dejo de ser SECDEF de postgres. Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
     WHERE p.oid = v_oid AND 'search_path=public' = ANY (p.proconfig))
  THEN
    RAISE EXCEPTION 'Post 6b: se perdio SET search_path TO public. Abortando.';
  END IF;

  -- ── 7. El precio se sigue copiando de quotes, sin recalcular ───────────
  IF v_src !~ 'apply_referral_client_discount' THEN
    RAISE EXCEPTION 'Post 7: desaparecio apply_referral_client_discount. Abortando.';
  END IF;
  IF v_src !~ 'resolve_shared_event_id' THEN
    RAISE EXCEPTION 'Post 7b: desaparecio resolve_shared_event_id. Abortando.';
  END IF;
  IF v_src !~ 'group_default_break_type' THEN
    RAISE EXCEPTION 'Post 7c: desaparecio group_default_break_type. Abortando.';
  END IF;
  -- El precio se sigue COPIANDO de quotes, no se recalcula aqui: el INSERT
  -- tiene que seguir enviando v_quote.base_price y v_final_total, y no debe
  -- aparecer ninguna funcion de calculo de precio que antes no estaba.
  IF v_src !~ 'v_quote\.base_price, v_final_total' THEN
    RAISE EXCEPTION
      'Post 7d: el INSERT ya no copia base_price/total_price tal cual de la cotizacion. Abortando.';
  END IF;
  IF v_src ~ 'calculate_final_price' THEN
    RAISE EXCEPTION
      'Post 7e: aparecio calculate_final_price, que esta funcion NO invocaba. Abortando.';
  END IF;

  -- ── 8. NINGUN dato se movio ────────────────────────────────────────────
  IF (SELECT count(*) FROM public.reservations) <> current_setting('daricefy.b768_res')::bigint THEN
    RAISE EXCEPTION 'Post 8: cambio el numero de filas de reservations. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.quotes) <> current_setting('daricefy.b768_quo')::bigint THEN
    RAISE EXCEPTION 'Post 8b: cambio el numero de filas de quotes. Abortando.';
  END IF;

  RAISE NOTICE 'sql/768 OK — FOR UPDATE puesto, unique_violation manejada antes de OTHERS, 4 ramas previas intactas';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT md5(p.prosrc) AS md5_nuevo,
--             (p.prosrc ~ 'FOR UPDATE')       AS tiene_for_update,
--             (p.prosrc ~ 'unique_violation') AS maneja_23505,
--             (p.prosrc ~ 'duplicate_key')    AS rama_defensiva,
--             p.prosecdef, pg_get_userbyid(p.proowner) AS dueno,
--             array_to_string(p.proconfig,',') AS search_path
--        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public' AND p.proname='client_accept_quote';
--
-- 2. Anotar el md5 nuevo: sera el ancla de futuras migraciones.
--
-- 3. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 4. ROLLBACK: restaurar el cuerpo previo (md5 eef4ed8cf4bd75553fad6ac681fe131f)
--    extrayendolo con pg_get_functiondef ANTES de aplicar esta migracion y
--    guardandolo. Revertir DEVUELVE la carrera: dos aceptaciones concurrentes
--    volverian a chocar contra el indice de sql/767 con un 23505 crudo en vez
--    de responder already_accepted. Ninguna reserva duplicada se crearia.
-- ═══════════════════════════════════════════════════════════════════════════
