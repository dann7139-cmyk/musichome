-- ═══════════════════════════════════════════════════════════════════════════
-- sql/757 — La modalidad OFRECIDA en la cotizacion queda protegida
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR. Entregada para autorizacion.
--
-- REQUISITO: sql/756 aplicado (necesita `groups.default_break_type`).
--
-- ── EL PROBLEMA QUE RESUELVE ──────────────────────────────────────────────
--   `client_accept_quote` hace hoy:
--       v_break_type := public.group_default_break_type(v_quote.group_id);
--   O sea: lee al GRUPO, no a la cotizacion. Hoy es inofensivo porque esa
--   funcion se deduce del genero y es estatica. Con sql/756 aplicado deja de
--   serlo:
--     1. El proveedor declara 'D' -> responde -> el cliente ve 3 h de musica.
--     2. El proveedor cambia a 'A' antes de que el cliente acepte.
--     3. El cliente acepta -> la reserva recibe 'A' -> 2 h 15 de musica.
--     4. El cliente pago esperando 3 h.
--   La reserva copiaria la preferencia ACTUAL, no la OFRECIDA.
--
-- ── LA TRAMPA DE LAS COTIZACIONES VIEJAS ──────────────────────────────────
--   `quotes.break_type` es NOT NULL DEFAULT 'A', y las 6 cotizaciones que
--   existen tienen 'A' — las 6 por default de columna, NINGUNA elegida
--   (verificado: 0 filas con un valor distinto). Si `client_accept_quote`
--   empezara a leer `quotes.break_type` sin mas, esas 6 pasarian de recibir
--   NULL (musico -> el grupo elige al llegar) a recibir 'A', convirtiendo un
--   NO-ACUERDO en un acuerdo aparente. Seria una regresion.
--
--   Por eso se añade un SELLO en vez de migrar datos:
--     · `break_type_offered_at` NULL -> el valor es default de columna, se
--       IGNORA y se usa el respaldo de siempre. Las 6 filas viejas nacen asi.
--     · con fecha -> el grupo lo ofrecio de verdad: se COPIA.
--   Mismo vocabulario que el `break_type_agreed_at` que vendria en la Etapa C.
--
-- ── POR QUE UN TRIGGER Y NO TOCAR admin_respond_quote ─────────────────────
--   El sello se pone cuando la cotizacion pasa a 'quoted'. Se podria hacer
--   dentro de `admin_respond_quote`, pero esa funcion son 5190 bytes que
--   calculan comision, total y ganancia del grupo: reproducirla byte a byte
--   para añadir dos lineas es un riesgo que no hace falta correr.
--   Un trigger BEFORE UPDATE solo escribe en NEW y no toca nada mas.
--   `admin_respond_quote` queda INTACTA (md5 af7d436a1d159d49ae75e59f7c496c65).
--
-- ── LO QUE SE TOCA DE client_accept_quote: UNA LINEA ──────────────────────
--   Se cambia EXCLUSIVAMENTE la asignacion de v_break_type. NO se toca:
--     · `apply_referral_client_discount` (el descuento, o sea dinero)
--     · base_price, total_price, msi_months, hours_count
--     · la lista de columnas del INSERT
--     · `resolve_shared_event_id` ni su manejo de excepciones
--     · el `UPDATE quotes SET status='accepted'`
--   El PASO 0 exige que la funcion en produccion sea la auditada
--   (md5 eef4ed8cf4bd75553fad6ac681fe131f, 3651 bytes). Si cambio, ABORTA:
--   reproducir de memoria una version distinta seria perder cambios ajenos.
--   Y la postcondicion 5 comprueba que las lineas de dinero siguen ahi.
--
-- ── ALCANCE INCOMPLETO, DECLARADO ─────────────────────────────────────────
--   Hay OTRAS rutas que crean reservas y tambien resuelven break_type:
--   `client_accept_proposal`, `create_booking_with_event` e
--   `instant_accept_request`. Esta migracion NO las cubre. Mientras no se
--   cubran, aceptar por esas rutas seguira copiando la preferencia vigente.
--   Se deja fuera a proposito: cada una merece su propio ensayo. NO es un
--   descuido — ver el reporte de riesgos.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — COMPUERTAS DE VERSION
-- ═══════════════════════════════════════════════════════════════════════════
DO $gate$
DECLARE v_md5 text;
BEGIN
  -- sql/756 tiene que estar aplicado.
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'groups'
      AND column_name = 'default_break_type'
  ) THEN
    RAISE EXCEPTION 'Falta groups.default_break_type: aplica sql/756 primero. Abortando.';
  END IF;

  -- La funcion de dinero tiene que ser EXACTAMENTE la auditada.
  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'client_accept_quote';
  IF v_md5 IS DISTINCT FROM 'eef4ed8cf4bd75553fad6ac681fe131f' THEN
    RAISE EXCEPTION 'client_accept_quote no es la version auditada (md5=%). Reescribirla borraria cambios ajenos. Abortando.', v_md5;
  END IF;

  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'admin_respond_quote';
  IF v_md5 IS DISTINCT FROM 'af7d436a1d159d49ae75e59f7c496c65' THEN
    RAISE EXCEPTION 'admin_respond_quote cambio desde la auditoria (md5=%). Abortando.', v_md5;
  END IF;
END $gate$;

CREATE TEMP TABLE _antes_757 ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.reservations) AS n_reservas,
  (SELECT count(*) FROM public.quotes)       AS n_quotes,
  (SELECT md5(coalesce(string_agg(
      q.id::text || coalesce(q.break_type, '-') || coalesce(q.status, '-')
        || coalesce(q.base_price::text, '-') || coalesce(q.total_amount::text, '-'),
      '|' ORDER BY q.id), 'vacio')) FROM public.quotes q) AS huella_quotes,
  (SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.total_price::text, '-'),
      '|' ORDER BY r.id), 'vacio')) FROM public.reservations r) AS huella_reservas,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'admin_respond_quote')    AS md5_respond,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries') AS md5_boundaries;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — EL SELLO
-- ═══════════════════════════════════════════════════════════════════════════
-- NULL = "nadie ofrecio esta modalidad, el valor es el default de columna".
-- Las 6 cotizaciones existentes nacen asi y por tanto no cambian de
-- comportamiento.
ALTER TABLE public.quotes
  ADD COLUMN IF NOT EXISTS break_type_offered_at timestamptz;

COMMENT ON COLUMN public.quotes.break_type_offered_at IS
  'Cuando el proveedor OFRECIO de verdad la modalidad de break_type de esta '
  'cotizacion. NULL = el break_type es el DEFAULT de columna y nadie lo '
  'eligio: client_accept_quote lo ignora y usa group_default_break_type(). '
  'Lo pone trg_snapshot_quote_break_type al pasar la cotizacion a quoted, y '
  'solo si el proveedor tiene una preferencia declarada. sql/757.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — EL TRIGGER QUE CONGELA LO OFRECIDO
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.snapshot_quote_break_type()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_pref text;
BEGIN
  -- Solo en la transicion a 'quoted' (el momento en que el proveedor responde)
  -- y solo UNA vez: si ya hay sello, no se vuelve a mover. Asi, si el
  -- proveedor cambia su preferencia DESPUES de responder, esta cotizacion
  -- conserva lo que ofrecio.
  IF NEW.status <> 'quoted' THEN RETURN NEW; END IF;
  IF OLD.status = 'quoted' THEN RETURN NEW; END IF;
  IF NEW.break_type_offered_at IS NOT NULL THEN RETURN NEW; END IF;

  -- La preferencia DECLARADA, leida directo de la columna — NO
  -- `group_default_break_type()`, que para un musico sin preferencia devuelve
  -- NULL y para servicio continuo devuelve 'D' por deduccion. Sellar una
  -- deduccion seria convertir una suposicion en una oferta.
  SELECT g.default_break_type INTO v_pref
  FROM public.groups g WHERE g.id = NEW.group_id;

  IF v_pref IS NULL THEN
    -- El proveedor no declaro nada: NO se sella. La cotizacion se queda con
    -- su default de columna y al aceptar se usara el respaldo de siempre.
    RETURN NEW;
  END IF;

  NEW.break_type            := v_pref;
  NEW.break_type_offered_at := now();
  RETURN NEW;
END;
$fn$;

COMMENT ON FUNCTION public.snapshot_quote_break_type() IS
  'Congela en la cotizacion la modalidad de descansos que el proveedor tenia '
  'declarada al responder. Solo en la transicion a quoted, solo una vez, y '
  'solo si hay preferencia declarada. No sella deducciones por genero. sql/757.';

-- Nombre con prefijo para que el orden de disparo sea explicito y quede antes
-- de set_quotes_updated_at. Solo escribe en NEW: no toca otras filas.
DROP TRIGGER IF EXISTS trg_01_snapshot_quote_break_type ON public.quotes;
CREATE TRIGGER trg_01_snapshot_quote_break_type
  BEFORE UPDATE ON public.quotes
  FOR EACH ROW
  EXECUTE FUNCTION public.snapshot_quote_break_type();


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — client_accept_quote: UNA LINEA DISTINTA
-- ═══════════════════════════════════════════════════════════════════════════
-- Cuerpo reproducido de la version auditada (md5 eef4ed8c..., 3651 bytes). El
-- UNICO cambio esta marcado con «sql/757». Todo lo demas, incluido el
-- descuento por referido y los precios, es identico.
CREATE OR REPLACE FUNCTION public.client_accept_quote(
  p_quote_id uuid,
  p_event_id uuid,
  p_msi_months integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_quote RECORD; v_address TEXT; v_event_id UUID; v_event_time TIME;
  v_reservation_id UUID; v_currency TEXT; v_final_total NUMERIC; v_break_type TEXT;
BEGIN
  IF auth.uid() IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'not_authenticated'); END IF;
  SELECT * INTO v_quote FROM public.quotes WHERE id = p_quote_id;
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
  -- sql/757 — LA UNICA LINEA QUE CAMBIA.
  -- Si el proveedor OFRECIO una modalidad (hay sello), la reserva copia ESA,
  -- no la preferencia que el grupo tenga hoy. Sin sello, el respaldo de
  -- siempre: asi las cotizaciones anteriores a sql/757 se comportan igual que
  -- antes y un 'A' por default de columna nunca se toma por un acuerdo.
  v_break_type := CASE
    WHEN v_quote.break_type_offered_at IS NOT NULL THEN v_quote.break_type
    ELSE public.group_default_break_type(v_quote.group_id)
  END;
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
  EXCEPTION WHEN OTHERS THEN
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
$fn$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $post$
DECLARE
  v_n     int;
  v_antes RECORD;
  v_txt   text;
  v_src   text;
BEGIN
  SELECT * INTO v_antes FROM _antes_757;

  -- 1. El sello: timestamptz, nullable, sin default.
  SELECT count(*) INTO v_n FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'quotes'
    AND column_name = 'break_type_offered_at'
    AND data_type = 'timestamp with time zone'
    AND is_nullable = 'YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'break_type_offered_at no quedo como timestamptz nullable sin default. Abortando.';
  END IF;

  -- 2. NINGUNA cotizacion existente quedo sellada. Es lo que garantiza que las
  --    6 con 'A' por default sigan cayendo al respaldo.
  SELECT count(*) INTO v_n FROM public.quotes WHERE break_type_offered_at IS NOT NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% cotizaciones quedaron selladas sin que nadie ofreciera nada. Abortando.', v_n;
  END IF;

  -- 3. El trigger existe, es BEFORE UPDATE y su funcion no escribe otras filas.
  SELECT count(*) INTO v_n FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
  WHERE c.relname = 'quotes' AND t.tgname = 'trg_01_snapshot_quote_break_type'
    AND NOT t.tgisinternal;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Falta el trigger trg_01_snapshot_quote_break_type. Abortando.';
  END IF;
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'snapshot_quote_break_type';
  IF v_src ~* '(INSERT[[:space:]]+INTO|UPDATE[[:space:]]+public\.|DELETE[[:space:]]+FROM|TRUNCATE)' THEN
    RAISE EXCEPTION 'El trigger escribe fuera de NEW. Abortando.';
  END IF;

  -- 4. client_accept_quote lee el sello.
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_accept_quote';
  IF v_src !~ 'break_type_offered_at' THEN
    RAISE EXCEPTION 'client_accept_quote no consulta el sello. Abortando.';
  END IF;

  -- 5. Y NO perdio nada de dinero ni de alcance. Cada linea que toca importes
  --    o columnas de la reserva tiene que seguir ahi, literal.
  IF v_src !~ 'apply_referral_client_discount' THEN
    RAISE EXCEPTION 'Se perdio el descuento por referido. Abortando.';
  END IF;
  IF v_src !~ 'v_quote\.base_price' OR v_src !~ 'v_final_total' THEN
    RAISE EXCEPTION 'Se perdio base_price o total_price. Abortando.';
  END IF;
  IF v_src !~ 'p_msi_months' OR v_src !~ 'hours_count' THEN
    RAISE EXCEPTION 'Se perdio msi_months o hours_count. Abortando.';
  END IF;
  IF v_src !~ 'resolve_shared_event_id' THEN
    RAISE EXCEPTION 'Se perdio la resolucion del evento compartido. Abortando.';
  END IF;
  IF v_src !~ 'apply_referral_client_discount\(auth\.uid\(\), v_quote\.total_amount, v_quote\.base_price, v_currency\)' THEN
    RAISE EXCEPTION 'La llamada del descuento cambio de argumentos. Abortando.';
  END IF;
  -- Y no aparecio ningun calculo de precio nuevo.
  IF v_src ~* '(commission|platform_fee|service_fee|group_earnings)' THEN
    RAISE EXCEPTION 'client_accept_quote menciona comisiones o fees: no es su trabajo. Abortando.';
  END IF;

  -- 6. admin_respond_quote INTACTA: el sello lo pone el trigger, no ella.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'admin_respond_quote';
  IF v_txt IS DISTINCT FROM v_antes.md5_respond THEN
    RAISE EXCEPTION 'admin_respond_quote cambio. Debia quedar intacta. Abortando.';
  END IF;

  -- 7. Las modalidades, sin tocar.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries';
  IF v_txt IS DISTINCT FROM v_antes.md5_boundaries THEN
    RAISE EXCEPTION 'event_break_boundaries cambio. Abortando.';
  END IF;

  -- 8. NINGUN dato existente se movio: ni break_type, ni estados, ni importes.
  IF (SELECT count(*) FROM public.quotes)       <> v_antes.n_quotes
     OR (SELECT count(*) FROM public.reservations) <> v_antes.n_reservas THEN
    RAISE EXCEPTION 'Cambio el numero de cotizaciones o reservas. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      q.id::text || coalesce(q.break_type, '-') || coalesce(q.status, '-')
        || coalesce(q.base_price::text, '-') || coalesce(q.total_amount::text, '-'),
      '|' ORDER BY q.id), 'vacio')) INTO v_txt FROM public.quotes q;
  IF v_txt IS DISTINCT FROM v_antes.huella_quotes THEN
    RAISE EXCEPTION 'Se altero alguna cotizacion (modalidad, estado o importe). Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.total_price::text, '-'),
      '|' ORDER BY r.id), 'vacio')) INTO v_txt FROM public.reservations r;
  IF v_txt IS DISTINCT FROM v_antes.huella_reservas THEN
    RAISE EXCEPTION 'Se altero alguna reserva (modalidad o importe). Abortando.';
  END IF;

  RAISE NOTICE 'sql/757 OK — sello anadido, trigger acotado, client_accept_quote con UNA linea nueva y el dinero intacto; % cotizaciones y % reservas sin mover.',
    v_antes.n_quotes, v_antes.n_reservas;
END;
$post$;

COMMIT;
