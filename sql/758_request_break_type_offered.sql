-- ═══════════════════════════════════════════════════════════════════════════
-- sql/758 — Modalidad ofrecida en la RUTA DE PROPUESTA (event_requests)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR. Entregada para autorizacion.
--
-- REQUISITOS: sql/756 aplicado (necesita `groups.default_break_type`).
--             sql/757 recomendado antes, por coherencia de vocabulario.
--
-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║  LAS 4 RUTAS QUE CREAN RESERVAS — BUSQUEDA EXHAUSTIVA                 ║
-- ║                                                                       ║
-- ║  Se buscaron TODAS las funciones con INSERT INTO reservations.         ║
-- ║  Son EXACTAMENTE 4, y coinciden con el HINT de guard_reservation_      ║
-- ║  columns. No hay una quinta ruta.                                     ║
-- ║                                                                       ║
-- ║   1. client_accept_quote        -> protegida por sql/757              ║
-- ║   2. client_accept_proposal     -> LA PROTEGE ESTE ARCHIVO            ║
-- ║   3. create_booking_with_event  -> NO NECESITA CAMBIO (ver abajo)     ║
-- ║   4. instant_accept_request     -> NO HAY NADA QUE PROTEGER (ver)     ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
--
-- ── POR QUE CADA RUTA ES DISTINTA (y no se copia la solucion de 757) ──────
--
--   RUTA 2 — client_accept_proposal. SI tiene fase de oferta: el grupo
--   propone con `propose_event_request`, que deja la solicitud en
--   `status='en_negociacion'` con su `proposal_data`. Entre ese momento y el
--   "acepto" del cliente pueden pasar dias, asi que el hueco existe y hay que
--   sellarlo. Su linea de hoy:
--       v_break_type := COALESCE(group_default_break_type(v_group.id),
--                                COALESCE(v_req.break_type, 'A'));
--   lee al GRUPO primero. Con sql/756 aplicado, eso es la preferencia VIGENTE
--   y no la ofrecida.
--
--   RUTA 3 — create_booking_with_event. **NO SE TOCA.** No tiene fase de
--   oferta: el cliente contrata en el mismo instante en que ve las
--   condiciones, asi que "ofrecido" y "aceptado" son el mismo momento y no
--   hay hueco que proteger. Su linea
--       v_break_type := COALESCE(group_default_break_type(p_group_id), p_break_type)
--   ya resuelve a la preferencia declarada en cuanto 756 este aplicado.
--   Cambiarla no protegeria nada y si tocaria una funcion de contratacion con
--   15 parametros, varios de pagos (installment_plan, installment_months,
--   payment_mode). No se toca a proposito.
--
--   RUTA 4 — instant_accept_request. **NO SE TOCA.** El grupo acepta una
--   solicitud abierta del cliente a un precio; **nunca ofrece una modalidad**.
--   Se verifico: la funcion no menciona `break_type` ni una vez, asi que la
--   reserva nace con NULL. Para un musico eso es lo CORRECTO: el grupo la
--   acuerda con el cliente al llegar. No hay condicion ofrecida que congelar,
--   y sellar algo aqui seria inventar un acuerdo que no existio.
--   (Queda un defecto de COHERENCIA, no de proteccion, anotado al final.)
--
-- ── LA TRAMPA DE LAS SOLICITUDES VIEJAS ───────────────────────────────────
--   `event_requests.break_type` es NOT NULL DEFAULT 'A', igual que en quotes:
--   lo escribe el cliente desde OpenRequestScreen, cuyo selector esta
--   DESACTIVADO, asi que siempre sale 'A' sin que nadie lo elija.
--   Mismo remedio que 757: un SELLO, no una migracion de datos.
--     · `break_type_offered_at` NULL -> el 'A' es default: se IGNORA y se usa
--       la cadena de respaldo de siempre, LITERAL.
--     · con fecha -> el grupo lo ofrecio: se COPIA.
--   Hoy `event_requests` tiene **0 filas**, asi que no hay nada que
--   reinterpretar; el sello protege de aqui en adelante.
--
-- ── POR QUE UN TRIGGER Y NO TOCAR propose_event_request ───────────────────
--   `propose_event_request` son 5656 bytes que arman `proposal_data`,
--   calculan precios y notifican. Reproducirla byte a byte para añadir dos
--   lineas es un riesgo que no hace falta correr. Un trigger BEFORE UPDATE
--   solo escribe en NEW. Queda INTACTA (md5 cb72f13014a582771df1ee37ac003802).
--
-- ── LO QUE NO SE TOCA ─────────────────────────────────────────────────────
--   Pagos, comisiones, descuentos y precios: ni una linea. En
--   `client_accept_proposal` cambia UNA asignacion; `v_client_total`,
--   `v_group_price`, `v_commission` y el INSERT quedan identicos.
--   Modalidades A/B/D y `event_break_boundaries`: intactas.
--   `create_booking_with_event`, `instant_accept_request`,
--   `propose_event_request`, `admin_respond_quote`: intactas, con md5
--   comprobado en las postcondiciones.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — COMPUERTAS DE VERSION
-- ═══════════════════════════════════════════════════════════════════════════
DO $gate$
DECLARE v_md5 text;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'groups'
      AND column_name = 'default_break_type'
  ) THEN
    RAISE EXCEPTION 'Falta groups.default_break_type: aplica sql/756 primero. Abortando.';
  END IF;

  -- La funcion que se va a reescribir tiene que ser la auditada.
  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'client_accept_proposal';
  IF v_md5 IS DISTINCT FROM '362d4a3c884e2cd5e5a51128c5a7fc11' THEN
    RAISE EXCEPTION 'client_accept_proposal no es la version auditada (md5=%). Reescribirla borraria cambios ajenos. Abortando.', v_md5;
  END IF;

  -- Y las que NO se tocan, tampoco deben haber cambiado desde la auditoria.
  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'propose_event_request';
  IF v_md5 IS DISTINCT FROM 'cb72f13014a582771df1ee37ac003802' THEN
    RAISE EXCEPTION 'propose_event_request cambio desde la auditoria (md5=%). Abortando.', v_md5;
  END IF;
  SELECT md5(prosrc) INTO v_md5 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'instant_accept_request';
  IF v_md5 IS DISTINCT FROM 'a5dffe3d273846f6efbfdef2df412c30' THEN
    RAISE EXCEPTION 'instant_accept_request cambio desde la auditoria (md5=%). Abortando.', v_md5;
  END IF;
END $gate$;

CREATE TEMP TABLE _antes_758 ON COMMIT DROP AS
SELECT
  (SELECT count(*) FROM public.reservations)     AS n_reservas,
  (SELECT count(*) FROM public.event_requests)   AS n_requests,
  (SELECT md5(coalesce(string_agg(
      er.id::text || coalesce(er.break_type, '-') || coalesce(er.status, '-'),
      '|' ORDER BY er.id), 'vacio')) FROM public.event_requests er) AS huella_requests,
  (SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.total_price::text, '-')
        || coalesce(r.platform_commission::text, '-') || coalesce(r.group_earnings::text, '-'),
      '|' ORDER BY r.id), 'vacio')) FROM public.reservations r)     AS huella_reservas,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'propose_event_request')     AS md5_propose,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'instant_accept_request')    AS md5_instant,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'create_booking_with_event') AS md5_booking,
  (SELECT md5(prosrc) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries')    AS md5_boundaries;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — EL SELLO EN LA SOLICITUD
-- ═══════════════════════════════════════════════════════════════════════════
ALTER TABLE public.event_requests
  ADD COLUMN IF NOT EXISTS break_type_offered_at timestamptz;

COMMENT ON COLUMN public.event_requests.break_type_offered_at IS
  'Cuando el grupo OFRECIO de verdad la modalidad de break_type al proponer. '
  'NULL = el break_type es el DEFAULT de columna (lo manda OpenRequestScreen '
  'con su selector desactivado) y nadie lo eligio: client_accept_proposal lo '
  'ignora y usa su cadena de respaldo de siempre. Lo pone '
  'trg_01_snapshot_request_break_type al pasar a en_negociacion, y solo si el '
  'proveedor tiene preferencia declarada. sql/758.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — EL TRIGGER QUE CONGELA LO OFRECIDO AL PROPONER
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.snapshot_request_break_type()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_pref text;
BEGIN
  -- Solo en la transicion a 'en_negociacion' (el momento en que el grupo
  -- propone, via propose_event_request) y solo UNA vez. Asi, si el proveedor
  -- cambia su preferencia DESPUES de proponer, esta solicitud conserva lo que
  -- ofrecio.
  IF NEW.status <> 'en_negociacion' THEN RETURN NEW; END IF;
  IF OLD.status = 'en_negociacion' THEN RETURN NEW; END IF;
  IF NEW.break_type_offered_at IS NOT NULL THEN RETURN NEW; END IF;

  -- El grupo que propone se identifica por `negotiating_group_id`, que
  -- `propose_event_request` llena con auth.uid() — o sea el OWNER del grupo,
  -- no el id del grupo. Por eso se busca por owner_id, exactamente igual que
  -- hace client_accept_proposal al resolver v_group.
  IF NEW.negotiating_group_id IS NULL THEN RETURN NEW; END IF;

  SELECT g.default_break_type INTO v_pref
  FROM public.groups g
  WHERE g.owner_id = NEW.negotiating_group_id
  LIMIT 1;

  -- Si no declaro nada, NO se sella: la solicitud se queda con su default de
  -- columna y al aceptar se usara la cadena de respaldo de siempre. Se lee la
  -- columna directo y NO group_default_break_type(), porque esa deduce 'D' por
  -- genero y sellar una deduccion seria convertir una suposicion en oferta.
  IF v_pref IS NULL THEN RETURN NEW; END IF;

  NEW.break_type            := v_pref;
  NEW.break_type_offered_at := now();
  RETURN NEW;
END;
$fn$;

COMMENT ON FUNCTION public.snapshot_request_break_type() IS
  'Congela en la solicitud la modalidad de descansos que el proveedor tenia '
  'declarada al proponer. Solo en la transicion a en_negociacion, solo una '
  'vez, y solo si hay preferencia declarada. No sella deducciones. sql/758.';

DROP TRIGGER IF EXISTS trg_01_snapshot_request_break_type ON public.event_requests;
CREATE TRIGGER trg_01_snapshot_request_break_type
  BEFORE UPDATE ON public.event_requests
  FOR EACH ROW
  EXECUTE FUNCTION public.snapshot_request_break_type();


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — client_accept_proposal: UNA LINEA DISTINTA
-- ═══════════════════════════════════════════════════════════════════════════
-- Cuerpo reproducido de la version auditada (md5 362d4a3c..., 3178 bytes). El
-- UNICO cambio esta marcado con «sql/758». Todo lo demas —v_client_total,
-- v_group_price, v_commission, el INSERT y el UPDATE de la solicitud— es
-- identico, linea por linea.
CREATE OR REPLACE FUNCTION public.client_accept_proposal(
  p_request_id uuid,
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO public
AS $fn$
DECLARE
  v_req          RECORD;
  v_group        RECORD;
  v_client_total NUMERIC;
  v_group_price  NUMERIC;
  v_commission   NUMERIC;
  v_res_id       UUID;
  v_hours        INT;
  v_code         TEXT;
  v_resolved_event_id UUID;
  v_break_type   TEXT;
BEGIN
  SELECT * INTO v_req FROM public.event_requests WHERE id = p_request_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'request_not_found'); END IF;
  IF v_req.client_id <> auth.uid() THEN RETURN jsonb_build_object('ok', false, 'error', 'not_owner'); END IF;

  SELECT id INTO v_res_id FROM public.reservations WHERE event_request_id = p_request_id LIMIT 1;
  IF FOUND THEN
    RETURN jsonb_build_object('ok', true, 'reservation_id', v_res_id, 'already_created', true);
  END IF;

  IF v_req.status <> 'en_negociacion' THEN RETURN jsonb_build_object('ok', false, 'error', 'not_in_negotiation'); END IF;
  IF v_req.negotiating_group_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'no_group'); END IF;

  SELECT * INTO v_group FROM public.groups WHERE owner_id = v_req.negotiating_group_id LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'error', 'group_not_found'); END IF;

  v_hours := COALESCE(v_req.hours, 1);
  v_client_total := COALESCE(
    (v_req.proposal_data->>'total_amount')::NUMERIC,
    (v_req.proposal_data->>'group_price')::NUMERIC,
    (v_req.proposal_data->>'total')::NUMERIC, 0);
  v_group_price := COALESCE(
    (v_req.proposal_data->>'group_price')::NUMERIC,
    (v_req.proposal_data->>'group_earnings')::NUMERIC,
    ROUND(v_client_total / 1.15), 0);
  v_commission := v_client_total - v_group_price;
  v_code := LPAD(FLOOR(RANDOM() * 10000)::TEXT, 4, '0');
  -- sql/758 — LA UNICA LINEA QUE CAMBIA.
  -- Si el grupo OFRECIO una modalidad al proponer (hay sello), la reserva
  -- copia ESA y no la preferencia que tenga hoy. Sin sello, la cadena de
  -- respaldo queda EXACTAMENTE como estaba, asi que las solicitudes anteriores
  -- a sql/758 se comportan igual y un 'A' por default nunca se toma por un
  -- acuerdo.
  v_break_type := CASE
    WHEN v_req.break_type_offered_at IS NOT NULL THEN v_req.break_type
    ELSE COALESCE(public.group_default_break_type(v_group.id), COALESCE(v_req.break_type, 'A'))
  END;

  IF p_event_id IS NOT NULL THEN
    v_resolved_event_id := public.resolve_shared_event_id(
      v_req.client_id, p_event_id, v_req.event_date,
      COALESCE((v_req.proposal_data->>'start_time'), v_req.event_time::TEXT, '20:00')::TIME,
      COALESCE(v_req.location_address, v_req.location_city, '')
    );
  ELSE
    v_resolved_event_id := NULL;
  END IF;

  INSERT INTO public.reservations (
    group_id, client_id, event_date, event_time, address, total_price, base_price,
    platform_commission, group_earnings, status, hours_count, event_request_id,
    break_type, arrival_code, event_id
  ) VALUES (
    v_group.id, v_req.client_id, v_req.event_date,
    COALESCE((v_req.proposal_data->>'start_time'), v_req.event_time::TEXT, '20:00')::TIME,
    COALESCE(v_req.location_address, v_req.location_city, ''),
    v_client_total, v_group_price, v_commission, v_group_price, 'accepted',
    v_hours, p_request_id, v_break_type, v_code, v_resolved_event_id
  )
  RETURNING id INTO v_res_id;

  UPDATE public.event_requests
  SET status = 'accepted', accepted_by_group_id = v_group.id, accepted_reservation_id = v_res_id
  WHERE id = p_request_id;

  RETURN jsonb_build_object('ok', true, 'reservation_id', v_res_id, 'arrival_code', v_code, 'event_id', v_resolved_event_id);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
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
  SELECT * INTO v_antes FROM _antes_758;

  -- 1. El sello: timestamptz, nullable, sin default.
  SELECT count(*) INTO v_n FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'event_requests'
    AND column_name = 'break_type_offered_at'
    AND data_type = 'timestamp with time zone'
    AND is_nullable = 'YES' AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'break_type_offered_at no quedo como timestamptz nullable sin default. Abortando.';
  END IF;

  -- 2. NINGUNA solicitud existente quedo sellada.
  SELECT count(*) INTO v_n FROM public.event_requests WHERE break_type_offered_at IS NOT NULL;
  IF v_n <> 0 THEN
    RAISE EXCEPTION '% solicitudes quedaron selladas sin que nadie ofreciera nada. Abortando.', v_n;
  END IF;

  -- 3. El trigger existe, es BEFORE UPDATE y no escribe fuera de NEW.
  SELECT count(*) INTO v_n FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
  WHERE c.relname = 'event_requests' AND t.tgname = 'trg_01_snapshot_request_break_type'
    AND NOT t.tgisinternal;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'Falta el trigger trg_01_snapshot_request_break_type. Abortando.';
  END IF;
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'snapshot_request_break_type';
  IF v_src ~* '(INSERT[[:space:]]+INTO|UPDATE[[:space:]]+public\.|DELETE[[:space:]]+FROM|TRUNCATE)' THEN
    RAISE EXCEPTION 'El trigger escribe fuera de NEW. Abortando.';
  END IF;

  -- 4. client_accept_proposal lee el sello Y conserva su cadena de respaldo.
  SELECT p.prosrc INTO v_src FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_accept_proposal';
  IF v_src !~ 'break_type_offered_at' THEN
    RAISE EXCEPTION 'client_accept_proposal no consulta el sello. Abortando.';
  END IF;
  IF v_src !~ 'COALESCE\(public\.group_default_break_type\(v_group\.id\), COALESCE\(v_req\.break_type, ''A''\)\)' THEN
    RAISE EXCEPTION 'Se perdio la cadena de respaldo original. Abortando.';
  END IF;

  -- 5. Y NO perdio nada de dinero. Cada linea de importes, literal.
  IF v_src !~ 'v_commission := v_client_total - v_group_price;' THEN
    RAISE EXCEPTION 'Se altero el calculo de la comision. Abortando.';
  END IF;
  IF v_src !~ 'ROUND\(v_client_total / 1\.15\)' THEN
    RAISE EXCEPTION 'Se altero el respaldo de group_price. Abortando.';
  END IF;
  IF v_src !~ 'platform_commission, group_earnings, status, hours_count, event_request_id,' THEN
    RAISE EXCEPTION 'Cambio la lista de columnas del INSERT. Abortando.';
  END IF;
  IF v_src !~ 'arrival_code' OR v_src !~ 'resolve_shared_event_id' THEN
    RAISE EXCEPTION 'Se perdio el codigo de llegada o la resolucion del evento. Abortando.';
  END IF;

  -- 6. LAS OTRAS 3 RUTAS, INTACTAS. Es el requisito duro de este archivo.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'propose_event_request';
  IF v_txt IS DISTINCT FROM v_antes.md5_propose THEN
    RAISE EXCEPTION 'propose_event_request cambio. Debia quedar intacta. Abortando.';
  END IF;
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'instant_accept_request';
  IF v_txt IS DISTINCT FROM v_antes.md5_instant THEN
    RAISE EXCEPTION 'instant_accept_request cambio. Debia quedar intacta. Abortando.';
  END IF;
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'create_booking_with_event';
  IF v_txt IS DISTINCT FROM v_antes.md5_booking THEN
    RAISE EXCEPTION 'create_booking_with_event cambio. Debia quedar intacta. Abortando.';
  END IF;

  -- 7. Modalidades, sin tocar.
  SELECT md5(prosrc) INTO v_txt FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'event_break_boundaries';
  IF v_txt IS DISTINCT FROM v_antes.md5_boundaries THEN
    RAISE EXCEPTION 'event_break_boundaries cambio. Abortando.';
  END IF;

  -- 8. Y SIGUEN SIENDO 4 LAS RUTAS QUE INSERTAN RESERVAS. Si apareciera una
  --    quinta, la proteccion estaria incompleta sin que nadie se enterara.
  SELECT count(*) INTO v_n FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.prosrc ~* 'INSERT[[:space:]]+INTO[[:space:]]+(public\.)?reservations';
  IF v_n <> 4 THEN
    RAISE EXCEPTION 'Hay % funciones que insertan reservas; la auditoria encontro 4. Revisar antes de seguir. Abortando.', v_n;
  END IF;

  -- 9. NINGUN dato existente se movio: ni modalidades, ni estados, ni importes.
  IF (SELECT count(*) FROM public.event_requests) <> v_antes.n_requests
     OR (SELECT count(*) FROM public.reservations) <> v_antes.n_reservas THEN
    RAISE EXCEPTION 'Cambio el numero de solicitudes o reservas. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      er.id::text || coalesce(er.break_type, '-') || coalesce(er.status, '-'),
      '|' ORDER BY er.id), 'vacio')) INTO v_txt FROM public.event_requests er;
  IF v_txt IS DISTINCT FROM v_antes.huella_requests THEN
    RAISE EXCEPTION 'Se altero alguna solicitud. Abortando.';
  END IF;
  SELECT md5(coalesce(string_agg(
      r.id::text || coalesce(r.break_type, '-') || coalesce(r.total_price::text, '-')
        || coalesce(r.platform_commission::text, '-') || coalesce(r.group_earnings::text, '-'),
      '|' ORDER BY r.id), 'vacio')) INTO v_txt FROM public.reservations r;
  IF v_txt IS DISTINCT FROM v_antes.huella_reservas THEN
    RAISE EXCEPTION 'Se altero alguna reserva (modalidad, precio o comision). Abortando.';
  END IF;

  RAISE NOTICE 'sql/758 OK — sello en event_requests, trigger acotado, client_accept_proposal con UNA linea nueva; las otras 3 rutas intactas; 4 rutas confirmadas; % solicitudes y % reservas sin mover.',
    v_antes.n_requests, v_antes.n_reservas;
END;
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- PENDIENTE DECLARADO — NO ES PARTE DE ESTE ARCHIVO
-- ═══════════════════════════════════════════════════════════════════════════
-- `instant_accept_request` no escribe `break_type`, asi que la reserva nace
-- con NULL para TODAS las categorias. Para un musico es correcto (el grupo la
-- acuerda al llegar), pero para comida, renta, fotografia, comediante, MC y
-- terraza deberia ser 'D' como en las otras 3 rutas: hoy se les abriria el
-- modal de descansos sin necesidad.
--
-- Es un defecto de COHERENCIA, no de proteccion, y arreglarlo exige reescribir
-- 4222 bytes de una funcion de contratacion. Se deja fuera a proposito, con su
-- propia autorizacion y su propio ensayo. `event_requests` tiene 0 filas, asi
-- que hoy no afecta a nadie.
