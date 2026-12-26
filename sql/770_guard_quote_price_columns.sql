-- ═══════════════════════════════════════════════════════════════════════════
-- sql/770 — GUARD DE COLUMNAS DE PRECIO EN quotes
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- Auditado en produccion el 2026-12-17 (proyecto sqgzyipqpewzbnfrtdqk,
-- system_identifier 7581440907192989109).
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL PROBLEMA
-- ─────────────────────────────────────────────────────────────────────────────
--   client_accept_quote COPIA el precio de quotes a reservations, sin
--   recalcularlo:
--
--     v_final_total := public.apply_referral_client_discount(
--                        auth.uid(), v_quote.total_amount, v_quote.base_price, v_currency);
--     INSERT INTO public.reservations (... base_price, total_price ...)
--     VALUES (... v_quote.base_price, v_final_total ...);
--
--   Y el cliente puede reescribir CUALQUIER columna de su propia cotizacion:
--     * anon y authenticated tienen UPDATE de tabla sobre quotes.
--     * La politica client_own_quotes es FOR ALL con USING (client_id = auth.uid())
--       y WITH CHECK NULO — Postgres reutiliza el USING como check.
--     * CERO ACL por columna (las 392 filas de column_privileges para
--       anon/authenticated son 49 columnas x 4 privilegios x 2 roles).
--     * Ninguno de los 5 triggers de quotes protege columnas.
--
--   Es decir: el precio era adulterable AGUAS ARRIBA del guard de reservations.
--   _00_guard_reservation_columns protege la tabla equivocada para este vector:
--   el INSERT llega dentro de una SECDEF de postgres y pasa su CAPA 1
--   correctamente, pero el dato que entra ya venia manipulado desde quotes.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- TRES DIFERENCIAS DELIBERADAS RESPECTO DE _00_guard_reservation_columns
-- ─────────────────────────────────────────────────────────────────────────────
--   1. CAPA 1 SOLO POR current_user — el patron CORREGIDO de sql/762, NO el
--      fail-open de sql/746. Este guard NO lee el claim de rol del JWT y NO
--      trata la cadena vacia como backend. Seria absurdo nacer con el defecto
--      que sql/762 corrige. La postcondicion 4 lo comprueba.
--
--   2. ALLOWLIST POR ACTOR, no una lista unica. El dueno del grupo escribe
--      precios; el cliente no.
--
--   3. CONGELACION POR ESTADO. Fuera de 'pending' el proveedor no edita NADA.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE SECURITY INVOKER  (si esto se equivoca, nace muerto)
-- ─────────────────────────────────────────────────────────────────────────────
--   El bypass de backend se apoya en current_user. Como SECURITY DEFINER
--   propiedad de postgres, dentro de la funcion current_user seria 'postgres'
--   SIEMPRE y la CAPA 1 daria true en todas las llamadas: el guard no
--   protegeria nada. La postcondicion 3 aborta si queda DEFINER.
--   Mismo razonamiento, y mismo precedente, que guard_group_platform_columns.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE EL NOMBRE _00_  (requisito de SEGURIDAD, no estetica)
-- ─────────────────────────────────────────────────────────────────────────────
--   Los BEFORE disparan en orden alfabetico segun la collation de la base
--   (en_US.UTF-8). De los 5 triggers actuales de quotes, DOS mutan NEW:
--     set_quotes_updated_at        BEFORE UPDATE  (NEW.updated_at := now())
--     trg_guard_cross_border_quote BEFORE INSERT  (NEW.status := 'blocked_no_visa')
--   El guard tiene que comparar OLD contra el NEW ORIGINAL del cliente, asi que
--   DEBE disparar antes que ambos. Verificado programaticamente: el nombre
--   propuesto queda por delante de los cinco.
--
--   CONSECUENCIA 1: updated_at no necesita permiso propio en la rama del
--   cliente ni ser forzada aqui — set_quotes_updated_at corre DESPUES y la
--   escribe de todas formas. Se incluye en las allowlists por si el cliente la
--   enviara explicitamente, no por necesidad.
--
--   CONSECUENCIA 2: blocked_no_visa SIGUE FUNCIONANDO. La CAPA 3 fuerza
--   status='pending' y trg_guard_cross_border_quote la sobrescribe despues.
--   Invertido el orden, el bloqueo por visa se perderia.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA VENTANA DE EDICION DEL PROVEEDOR: SOLO 'pending'   (decision T-2)
-- ─────────────────────────────────────────────────────────────────────────────
--   La app ya lo impone:
--     src/screens/group/QuoteDetailScreen.tsx:147
--       const isReadOnly = quote.status !== 'pending';
--     src/components/quote/QuoteFormShared.tsx:1125
--       {!isReadOnly && ( ... Rechazar ... Enviar ... )}
--   Los DOS botones desaparecen fuera de 'pending', y los campos estan todos
--   tras editable={!isReadOnly}. El proveedor nunca escribe desde 'quoted'.
--
--   Apretar a 'pending' no pierde ninguna capacidad existente y cierra una
--   ventana real: con status='quoted' el cliente ya tiene el precio delante, y
--   cambiarlo entonces le haria aceptar un numero distinto del que vio.
--
--   NO bloquea nada del cliente: desde 'quoted' la cotizacion sigue pudiendo ir
--   a 'accepted' (client_accept_quote, CAPA 1), a 'expired' (cron, CAPA 1) y a
--   'rejected' por el CLIENTE, cuya rama admite 'pending' y 'quoted'.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LA RAMA DEL CLIENTE NO CONGELA POR ESTADO, SINO POR RESERVA   (decision T-1)
-- ─────────────────────────────────────────────────────────────────────────────
--   El cliente SI hace accepted -> rejected de forma legitima, y congelar por
--   estado habria roto un flujo de rescate que existe en produccion:
--
--     src/screens/client/ReservationsScreen.tsx:442-463
--       quotes.filter(q => q.status === 'accepted')
--         ... if (q._reservation) return q._reservation;        // con reserva
--         ... return { _isQuote: true, ... };                   // SIN reserva
--
--     src/screens/client/ReservationsScreen.tsx:1026-1040
--       if (r._isQuote) { ... .from('quotes').update({ status: 'rejected' }) ... }
--
--   Es la via de escape para una cotizacion 'accepted' que quedo SIN reserva —
--   estado real y esperable: la FK es ON DELETE SET NULL, y admin_respond_quote
--   tambien deja 'accepted' (ruta de conserjeria) sin pasar por
--   client_accept_quote.
--
--   Por eso la condicion del cliente es EXISTENCIA DE RESERVA, no estado.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- preset_package_price — REFERENCIA INICIAL, NO PRECIO           (decision V-9)
-- ─────────────────────────────────────────────────────────────────────────────
--   Se CONSERVA escribible por el cliente en el INSERT, y por eso NO se
--   neutraliza en la CAPA 3. Razon: el cliente la envia en su payload
--   (QuoteFormScreen.tsx:557) y el proveedor la usa para PRERRELLENAR su precio
--   por hora. Neutralizarla romperia ese prerrelleno.
--
--   *** QUE ES Y QUE NO ES ***
--     ES:     una REFERENCIA INICIAL — el paquete que el cliente selecciono.
--     NO ES:  el precio definitivo.
--     NO ES:  fuente autorizada para NINGUN calculo financiero.
--
--   El precio lo fija el PROVEEDOR (base_price / total_amount) y queda
--   congelado al salir de 'pending'. Ninguna funcion financiera lee
--   preset_package_price: verificado el 2026-12-17 sobre pg_proc.prosrc.
--   En UPDATE si queda protegida (esta en v_precio_doc y fuera de la allowlist
--   del cliente).
--
--   Riesgo aceptado y declarado: es un vector de ANCLAJE — el cliente propone
--   el numero que el proveedor ve por defecto. No es un salto de privilegio: el
--   proveedor confirma el importe final y desde ahi queda congelado.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE ESTA MIGRACION NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * No revoca UPDATE ni INSERT de anon ni de authenticated.
--   * No crea grants por columna. Esta es la PRIMERA capa, no la unica
--     necesaria: un REVOKE por columna sigue siendo deuda.
--   * No modifica ninguna politica RLS de quotes (las 5 siguen igual).
--   * No modifica NINGUNA funcion existente: ni client_accept_quote, ni
--     admin_respond_quote, ni expire_stale_quotes, ni notify_pending_quotes,
--     ni los 5 triggers actuales.
--   * No usa set_config, GUC ni bandera de bypass.
--   * No toca Storage, Stripe, Conekta ni el flujo de anticipos.
--   * No toca los bloques A, B1, B2, B4 ni AdminCalendar.
--
--   *** NO CUBRE DELETE — DEUDA DOCUMENTADA, DELIBERADA ***
--   El trigger es BEFORE INSERT OR UPDATE. El cliente puede BORRAR su propia
--   cotizacion en cualquier estado (ReservationsScreen.tsx:404, permitido por
--   client_own_quotes que es FOR ALL). Como la FK es ON DELETE SET NULL, borrar
--   una cotizacion ya aceptada pone reservations.quote_id a NULL y VACIA el
--   hueco del indice unico de sql/767 para esa reserva. Cerrarlo exige decidir
--   si el cliente debe poder borrar cotizaciones y con que estados: es una
--   decision aparte, fuera del alcance de esta tanda.
--
-- CRITERIO DE PARO
--   Cualquier RAISE EXCEPTION aborta TODO. No reintentar, no reparar a mano.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;
SET LOCAL lock_timeout      = '5s';
SET LOCAL statement_timeout = '60s';

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT
-- ───────────────────────────────────────────────────────────────────────────
DO $pre$
DECLARE
  v_n       INT;
  v_falta   TEXT;
  v_primero TEXT;
  -- Los 5 triggers de quotes auditados el 2026-12-17.
  c_trg     TEXT[] := ARRAY[
    'set_quotes_updated_at','trg_guard_cross_border_quote','trg_guard_quote_spam',
    'trg_notify_admin_event_review','trg_notify_sound_coordination'];
BEGIN
  IF to_regclass('public.quotes') IS NULL THEN
    RAISE EXCEPTION 'Falta public.quotes. Abortando.';
  END IF;

  -- ── El guard no debe existir todavia ───────────────────────────────────
  IF EXISTS (SELECT 1 FROM pg_trigger
              WHERE tgrelid = 'public.quotes'::regclass
                AND tgname  = '_00_guard_quote_price_columns') THEN
    RAISE EXCEPTION '_00_guard_quote_price_columns ya existe. sql/770 parece aplicada. Abortando.';
  END IF;

  -- ── Los 5 triggers esperados estan, uno por uno ────────────────────────
  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(c_trg) AS x
   WHERE NOT EXISTS (SELECT 1 FROM pg_trigger t
                      WHERE t.tgrelid = 'public.quotes'::regclass
                        AND NOT t.tgisinternal AND t.tgname = x);
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Faltan triggers esperados en quotes: %. El esquema cambio. Abortando.', v_falta;
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger t
   WHERE t.tgrelid = 'public.quotes'::regclass AND NOT t.tgisinternal;
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Esperaba 5 triggers en quotes y hay %. Abortando.', v_n;
  END IF;

  -- ── EL REQUISITO DE ORDEN: el guard quedaria PRIMERO entre los BEFORE ──
  SELECT min(nombre COLLATE "default") INTO v_primero
    FROM (SELECT t.tgname AS nombre FROM pg_trigger t
           WHERE t.tgrelid = 'public.quotes'::regclass AND NOT t.tgisinternal
             AND (t.tgtype & 2) <> 0
          UNION ALL SELECT '_00_guard_quote_price_columns') q;
  IF v_primero <> '_00_guard_quote_price_columns' THEN
    RAISE EXCEPTION
      'El guard NO quedaria primero: el minimo seria "%". Sin eso comparararia un NEW ya mutado. Abortando.', v_primero;
  END IF;

  -- ── Y antes de CADA trigger que muta NEW ───────────────────────────────
  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid = 'public.quotes'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_quote_price_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'El guard quedaria DESPUES de estos triggers que mutan NEW: %. Abortando.', v_falta;
  END IF;

  -- ── Las 4 escritoras legitimas siguen tomando el bypass de CAPA 1 ──────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('client_accept_quote','admin_respond_quote',
                       'expire_stale_quotes','notify_pending_quotes')
     AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres';
  IF v_n <> 4 THEN
    RAISE EXCEPTION
      'Solo % de 4 escritoras de quotes son SECDEF de postgres. El guard las romperia. Abortando.', v_n;
  END IF;

  -- ── is_group_owner existe y es SECDEF (evita depender de RLS) ──────────
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'is_group_owner' AND p.prosecdef)
  THEN
    RAISE EXCEPTION
      'Falta is_group_owner SECURITY DEFINER. Sin ella el guard dependeria de las politicas SELECT de groups. Abortando.';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.is_group_owner(uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated no puede ejecutar is_group_owner. El guard fallaria cerrado para el proveedor. Abortando.';
  END IF;

  -- ── La lectura de profiles de la CAPA 2 esta habilitada ────────────────
  IF NOT EXISTS (
    SELECT 1 FROM pg_policy pol
     WHERE pol.polrelid = to_regclass('public.profiles')
       AND pol.polcmd IN ('r','*'))
  THEN
    RAISE EXCEPTION 'profiles no tiene politicas de SELECT: la CAPA 2 (admin) fallaria. Abortando.';
  END IF;

  -- ── El precedente sigue siendo INVOKER (el patron que se copia) ────────
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'guard_group_platform_columns') THEN
    RAISE EXCEPTION 'guard_group_platform_columns ya es DEFINER: el patron cambio. Abortando.';
  END IF;

  -- ── Las columnas que la CAPA 3 neutraliza son NULLABLE o reciben default
  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(ARRAY['base_price','total_amount','commission_amount','commission_pct',
                      'group_earnings','price_per_hour','extra_hour_price',
                      'overtime_1h_price','overtime_2h_price','overtime_3h_price']) AS x
   WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns c
                      WHERE c.table_schema='public' AND c.table_name='quotes'
                        AND c.column_name = x AND c.is_nullable = 'YES');
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'Estas columnas ya no admiten NULL y la CAPA 3 las pondria a NULL: %. Abortando.', v_falta;
  END IF;

  -- ── Linea base ─────────────────────────────────────────────────────────
  PERFORM set_config('daricefy.b770_pol',
    (SELECT count(*)::text FROM pg_policy WHERE polrelid='public.quotes'::regclass), true);
  PERFORM set_config('daricefy.b770_grants',
    (SELECT count(*)::text FROM information_schema.role_table_grants
      WHERE table_schema='public' AND table_name='quotes'), true);
  PERFORM set_config('daricefy.b770_cols',
    (SELECT count(*)::text FROM information_schema.columns
      WHERE table_schema='public' AND table_name='quotes'), true);
  PERFORM set_config('daricefy.b770_rows',
    (SELECT count(*)::text FROM public.quotes), true);
  PERFORM set_config('daricefy.b770_trg',
    (SELECT count(*)::text FROM pg_trigger
      WHERE tgrelid='public.quotes'::regclass AND NOT tgisinternal), true);

  RAISE NOTICE 'PREFLIGHT OK — 5 triggers presentes, el guard quedaria primero, 4 escritoras SECDEF, is_group_owner disponible';
END
$pre$;

-- ═══════════════════════════════════════════════════════════════════════════
-- EL GUARD
-- ═══════════════════════════════════════════════════════════════════════════
-- SECURITY INVOKER a proposito (ver cabecera). NO lleva SECURITY DEFINER.
CREATE OR REPLACE FUNCTION public.guard_quote_price_columns()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, public
AS $$
DECLARE
  -- Lo que el dueno del grupo SI escribe. Tomado LITERALMENTE de las 14
  -- columnas de src/screens/group/QuoteDetailScreen.tsx:244-257, mas
  -- updated_at (que la app no envia; ver CONSECUENCIA 1 de la cabecera).
  v_grupo_ok text[] := ARRAY[
    'status','price_per_hour','base_price','travel_cost','commission_amount',
    'commission_pct','total_amount','group_earnings','overtime_1h_price',
    'overtime_2h_price','overtime_3h_price','num_integrantes',
    'member_distribution','group_notes','updated_at'];

  v_uid      uuid := auth.uid();
  v_es_grupo boolean;
  v_old      jsonb;
  v_new      jsonb;
  v_col      text;
BEGIN
  -- ── CAPA 1: backend ──────────────────────────────────────────────────
  -- SOLO current_user: el rol EFECTIVO de Postgres, que no viaja en el token y
  -- que quien llama no puede influir. Es el patron CORREGIDO de sql/762.
  -- Deliberadamente NO se lee el claim de rol del JWT ni se trata la cadena
  -- vacia como backend: ese es el fail-open de sql/746, y este guard no nace
  -- con el. La postcondicion 4 lo comprueba buscando el patron en este cuerpo.
  --   peticion normal de PostgREST ....... current_user = 'authenticated'
  --   peticion con service_role key ...... current_user = 'service_role'
  --   dentro de una SECDEF de postgres ... current_user = 'postgres'
  --   cron (username=postgres) ........... current_user = 'postgres'
  -- Cubre a client_accept_quote, admin_respond_quote, expire_stale_quotes y
  -- notify_pending_quotes, las cuatro SECDEF propiedad de postgres.
  IF current_user IN ('postgres', 'service_role', 'supabase_admin') THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 2: admin / admin_ops ────────────────────────────────────────
  -- Misma convencion que guard_group_platform_columns y otras 57 funciones: un
  -- EXISTS inline sobre profiles. Habilitado por la politica
  -- profiles_authenticated_read, que es USING (true) para authenticated.
  -- Deliberadamente NO se usa el helper booleano de un solo rol que existe en
  -- el esquema: su cuerpo es role = 'admin' SIN admin_ops, y usarlo excluiria
  -- silenciosamente a admin_ops. Su nombre se omite aqui a proposito, porque
  -- la postcondicion 4 lo busca dentro de este cuerpo para que no se cuele.
  -- Si esta lectura fallara, el fallo es CERRADO e inocuo: un admin perderia el
  -- bypass, pero nada se corrompe.
  IF v_uid IS NOT NULL AND EXISTS (
       SELECT 1 FROM public.profiles p
        WHERE p.id = v_uid AND p.role IN ('admin', 'admin_ops')) THEN
    RETURN NEW;
  END IF;

  -- ── CAPA 3: INSERT — el cliente crea su solicitud SIN autoridad de precio
  -- Se NEUTRALIZA en vez de rechazar (patron de guard_group_platform_columns):
  -- el cliente SI tiene una via legitima de INSERT (QuoteFormScreen.tsx:577).
  -- Comprobado contra el payload real: NINGUNA de estas columnas viaja en el,
  -- asi que para el flujo legitimo esto es una operacion NULA. Solo muerde a un
  -- payload inyectado.
  --   travel_cost es NOT NULL DEFAULT 0 ........ se pone 0, no NULL.
  --   member_distribution es DEFAULT '[]'::jsonb  se pone '[]'.
  --   status es NOT NULL DEFAULT 'pending' ..... se pone 'pending'
  --     (trg_guard_cross_border_quote corre DESPUES y puede pasarla a
  --      'blocked_no_visa'; ver CONSECUENCIA 2 de la cabecera).
  --   preset_package_price NO se neutraliza — decision V-9, ver cabecera.
  IF TG_OP = 'INSERT' THEN
    NEW.base_price          := NULL;
    NEW.total_amount        := NULL;
    NEW.commission_amount   := NULL;
    NEW.commission_pct      := NULL;
    NEW.group_earnings      := NULL;
    NEW.price_per_hour      := NULL;
    NEW.extra_hour_price    := NULL;
    NEW.overtime_1h_price   := NULL;
    NEW.overtime_2h_price   := NULL;
    NEW.overtime_3h_price   := NULL;
    NEW.travel_cost         := 0;
    NEW.member_distribution := '[]'::jsonb;
    NEW.status              := 'pending';
    RETURN NEW;
  END IF;

  -- ── CAPA 4: UPDATE ───────────────────────────────────────────────────
  -- Como este trigger dispara PRIMERO (nombre _00_), NEW es exactamente lo que
  -- envio el cliente: ningun otro trigger lo ha mutado todavia.
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);

  -- ── RESCATE T-1, COMPARTIDO POR AMBAS RAMAS  (corrige P-5) ───────────
  -- Se evalua ANTES de bifurcar por actor, a proposito: si se dejara dentro
  -- de la rama del cliente, una persona que sea A LA VEZ cliente de ESTA
  -- cotizacion y duena del grupo entraria por la rama del proveedor
  -- (is_group_owner devuelve true) y quedaria congelada por 4a, sin poder
  -- cancelar una aceptada que quedo sin reserva. Izarlo evita duplicar la
  -- regla en las dos ramas, que es como se desincronizan.
  --
  -- Permite UNA sola cosa, y las cinco condiciones son ACUMULATIVAS:
  --   1) el actor es el CLIENTE de ESTA cotizacion (aunque ademas sea duena
  --      del grupo). Un proveedor ajeno no gana nada: su client_id no coincide.
  --   2) la cotizacion esta 'accepted'.
  --   3) el destino es 'rejected' y ningun otro.
  --   4) NO existe reserva atada a esta cotizacion.
  --   5) NINGUNA columna fuera de status/updated_at cambia en el mismo UPDATE.
  --
  -- La condicion 5 es la que impide que esto sirva de vehiculo: v_new es
  -- to_jsonb(NEW), es decir TODAS las columnas de la fila, no una lista
  -- enumerada. Si cualquiera difiere, el NOT EXISTS es falso, el IF entero es
  -- falso y la ejecucion sigue hasta el bucle de 4a (proveedor) o el de la
  -- rama del cliente, que abortan con 42501 en la primera columna distinta.
  -- Es allowlist, no denylist: una columna nueva en quotes queda cubierta sola.
  -- Enviar status='rejected' Y base_price=1 en el mismo UPDATE hace falsa la
  -- condicion 5 y se aborta el statement COMPLETO: no se aplica la parte "buena".
  --
  -- NO sustituye al RAISE T-1 de la rama del cliente, que sigue siendo
  -- necesario: sin el, un cliente CON reserva que solo cambiara status a
  -- 'rejected' pasaria el bucle y la comprobacion de estado de esa rama.
  IF OLD.client_id = v_uid
     AND OLD.status = 'accepted'
     AND NEW.status = 'rejected'
     AND NOT EXISTS (
           SELECT 1 FROM public.reservations r WHERE r.quote_id = OLD.id)
     AND NOT EXISTS (
           SELECT 1 FROM jsonb_object_keys(v_new) AS k
            WHERE k NOT IN ('status', 'updated_at')
              AND (v_old -> k) IS DISTINCT FROM (v_new -> k))
  THEN
    RETURN NEW;
  END IF;

  -- is_group_owner es SECDEF propiedad de postgres, asi que NO le aplica RLS:
  -- el guard no depende de las politicas SELECT de groups. Si auth.uid() fuese
  -- NULL devuelve false y se cae a la rama del cliente, que solo permite
  -- status -> 'rejected'. Falla CERRADO.
  v_es_grupo := public.is_group_owner(OLD.group_id);

  IF v_es_grupo THEN

    -- 4a. CONGELACION POR ESTADO  (decisiones V-1, V-2, V-3 + T-2)
    -- Fuera de 'pending' el proveedor no edita NADA salvo updated_at.
    -- Es allowlist por estado y no una lista de columnas sensibles: enumerar
    -- dejaba fuera member_distribution (reparto prometido a los integrantes),
    -- num_integrantes (su divisor) y la propia status, que permitia pasar una
    -- cotizacion ACEPTADA a 'rejected' dejando la reserva colgando. Asi,
    -- cualquier columna que se agregue a quotes en el futuro queda cubierta
    -- sola, sin tener que recordarla.
    IF OLD.status <> 'pending' THEN
      FOR v_col IN SELECT k FROM jsonb_object_keys(v_new) AS k
      LOOP
        IF v_col <> 'updated_at'
           AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
          RAISE EXCEPTION
            'forbidden: la cotizacion esta en "%" y ya no se edita (intento sobre "%")', OLD.status, v_col
            USING ERRCODE = '42501',
                  HINT = 'Solo se edita mientras esta pendiente. Despues queda congelada: haz una cotizacion nueva.';
        END IF;
      END LOOP;
      RETURN NEW;
    END IF;

    -- 4b. En 'pending': solo las columnas de su pantalla.
    FOR v_col IN SELECT k FROM jsonb_object_keys(v_new) AS k
    LOOP
      IF NOT (v_col = ANY (v_grupo_ok))
         AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
        RAISE EXCEPTION
          'forbidden: el proveedor no modifica "%" de quotes', v_col
          USING ERRCODE = '42501',
                HINT = 'Ese dato lo controla el cliente o el backend.';
      END IF;
    END LOOP;

    -- 4c. El proveedor NO se auto-acepta la cotizacion.
    IF NEW.status IS DISTINCT FROM OLD.status
       AND NEW.status NOT IN ('quoted', 'rejected') THEN
      RAISE EXCEPTION
        'forbidden: el proveedor solo deja la cotizacion en "quoted" o "rejected", no en "%"', NEW.status
        USING ERRCODE = '42501',
              HINT = 'Aceptar es del cliente, via client_accept_quote.';
    END IF;

    RETURN NEW;
  END IF;

  -- ── Resto: el cliente dueno de la cotizacion. SOLO rechazar ──────────
  -- Un integrante del grupo que no sea dueno nunca llega aqui: las politicas de
  -- quotes solo dan UPDATE al cliente (client_own_quotes), al dueno del grupo
  -- (group_own_quotes) y a admin. RLS lo bloquea antes que el trigger.
  FOR v_col IN SELECT k FROM jsonb_object_keys(v_new) AS k
  LOOP
    IF v_col NOT IN ('status', 'updated_at')
       AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION
        'forbidden: "%" de quotes no se modifica con un UPDATE directo', v_col
        USING ERRCODE = '42501',
              HINT = 'El precio lo fija el proveedor. Tu puedes aceptar (client_accept_quote) o rechazar.';
    END IF;
  END LOOP;

  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status <> 'rejected' THEN
    RAISE EXCEPTION
      'forbidden: solo puedes rechazar la cotizacion, no pasarla a "%"', NEW.status
      USING ERRCODE = '42501',
            HINT = 'Para aceptar usa client_accept_quote.';
  END IF;

  -- T-1: el cliente SI puede rechazar una cotizacion ACEPTADA, pero SOLO
  -- mientras quedo sin reserva (ReservationsScreen.tsx:1040, la via de rescate
  -- para una aceptada huerfana). Con reserva viva, no: rechazar la cotizacion
  -- no cancela la reserva ni devuelve el pago, y dejaria la reserva colgando de
  -- una cotizacion marcada como rechazada.
  -- La lectura de reservations es fiable: SEIS politicas redundantes dan al
  -- cliente SELECT sobre las suyas por client_id = auth.uid(); harian falta las
  -- seis para que esto fallara. Si fallara, falla ABIERTO, pero el dano queda
  -- contenido por uq_reservations_quote_id (sql/767) y por el manejo de
  -- unique_violation (sql/768): una reaceptacion devuelve la reserva existente
  -- en vez de crear una segunda, asi que el registro financiero sigue intacto.
  IF OLD.status = 'accepted'
     AND EXISTS (SELECT 1 FROM public.reservations r WHERE r.quote_id = OLD.id) THEN
    RAISE EXCEPTION
      'forbidden: esta cotizacion ya tiene una reserva: cancelala desde la reserva'
      USING ERRCODE = '42501',
            HINT = 'Rechazar la cotizacion no cancela la reserva ni devuelve el pago.';
  END IF;

  RETURN NEW;
END
$$;

COMMENT ON FUNCTION public.guard_quote_price_columns() IS
  'sql/770: impide que el cliente escriba el precio de su propia cotizacion. '
  'client_accept_quote copia base_price y total_amount TAL CUAL de quotes a '
  'reservations, asi que sin este guard el precio era adulterable aguas arriba '
  'del guard de reservations. '
  'PROVEEDOR: las 14 columnas de QuoteDetailScreen, y SOLO mientras la '
  'cotizacion esta en pending (T-2); fuera de pending no edita nada salvo '
  'updated_at. No puede auto-aceptarse: solo quoted o rejected. '
  'CLIENTE: solo status -> rejected, y sobre una aceptada unicamente mientras '
  'no exista reserva (T-1, via de rescate de ReservationsScreen:1040). '
  'preset_package_price se conserva escribible por el cliente en el INSERT para '
  'no romper el prerrelleno del proveedor. Es una REFERENCIA INICIAL: NO es el '
  'precio definitivo NI fuente autorizada para ningun calculo financiero. '
  'SECURITY INVOKER a proposito: su bypass depende de current_user, y como '
  'DEFINER current_user seria siempre postgres y el guard no protegeria nada. '
  'CAPA 1 usa el patron de sql/762 (solo current_user), NO el fail-open de 746. '
  'Debe disparar PRIMERO (trigger _00_...) para ver el NEW original del cliente '
  'y para que trg_guard_cross_border_quote pueda poner blocked_no_visa despues. '
  'NO cubre DELETE: deuda documentada en la cabecera de sql/770. '
  'Esta capa NO sustituye un REVOKE por columna; es la primera capa.';

-- ───────────────────────────────────────────────────────────────────────────
-- NIVEL DE BLOQUEO DE ESTE CREATE TRIGGER
-- ───────────────────────────────────────────────────────────────────────────
-- CREATE TRIGGER adquiere SHARE ROW EXCLUSIVE sobre public.quotes.
-- NO es ACCESS EXCLUSIVE: la diferencia importa, porque ACCESS EXCLUSIVE
-- bloquearia tambien las lecturas y este modo no lo hace.
--
--   SIGUEN PASANDO con normalidad:
--     SELECT ......................... ACCESS SHARE, no entra en conflicto
--     SELECT ... FOR UPDATE / SHARE ... ROW SHARE,    no entra en conflicto
--   Es decir: los listados del cliente, del grupo y de talento, el carrusel de
--   solicitudes y las pantallas de estadisticas siguen funcionando mientras
--   esta migracion corre.
--
--   SE BLOQUEAN hasta el COMMIT:
--     INSERT / UPDATE / DELETE sobre quotes ....... ROW EXCLUSIVE
--       -> una cotizacion nueva del cliente (QuoteFormScreen),
--          una respuesta del proveedor (QuoteDetailScreen),
--          un rechazo de cualquiera de los dos.
--     VACUUM, ANALYZE, CREATE INDEX CONCURRENTLY .. SHARE UPDATE EXCLUSIVE
--     otro CREATE TRIGGER sobre quotes ............ SHARE ROW EXCLUSIVE
--       (el modo es AUTO-EXCLUSIVO: solo una sesion puede mantenerlo)
--     ALTER TABLE / DROP TABLE .................... ACCESS EXCLUSIVE
--   Y los crons que escriben quotes: expire-stale-quotes (0 * * * *) y
--   notify-pending-quotes (15 * * * *), ambos con su propio advisory lock.
--
-- DURACION: todo sql/770 es UNA transaccion, asi que el bloqueo se mantiene
-- desde este CREATE TRIGGER hasta el COMMIT final. Con quotes en el orden de
-- unidades de filas son milisegundos.
--
-- SI ALGUIEN LO TIENE TOMADO: SET LOCAL lock_timeout = '5s' (fijado arriba)
-- hace que la migracion se RINDA a los 5 segundos y aborte ENTERA, en vez de
-- encolarse detras de una escritura abierta y bloquear a su vez a todo el que
-- llegue despues. Falla cerrado: no queda nada a medias.
-- ───────────────────────────────────────────────────────────────────────────
CREATE TRIGGER _00_guard_quote_price_columns
  BEFORE INSERT OR UPDATE ON public.quotes
  FOR EACH ROW EXECUTE FUNCTION public.guard_quote_price_columns();

-- ───────────────────────────────────────────────────────────────────────────
-- POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $post$
DECLARE
  v_n       INT;
  v_txt     TEXT;
  v_primero TEXT;
  v_falta   TEXT;
BEGIN
  -- ── 1. El trigger existe con el nombre y el timing exactos ─────────────
  SELECT pg_get_triggerdef(t.oid) INTO v_txt FROM pg_trigger t
   WHERE t.tgrelid = 'public.quotes'::regclass
     AND t.tgname  = '_00_guard_quote_price_columns' AND NOT t.tgisinternal;
  IF v_txt IS NULL THEN
    RAISE EXCEPTION 'No quedo el trigger _00_guard_quote_price_columns. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%BEFORE INSERT OR UPDATE%' THEN
    RAISE EXCEPTION 'El trigger no es BEFORE INSERT OR UPDATE: %. Abortando.', v_txt;
  END IF;
  IF v_txt NOT LIKE '%FOR EACH ROW%' THEN
    RAISE EXCEPTION 'El trigger no es FOR EACH ROW. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%guard_quote_price_columns()%' THEN
    RAISE EXCEPTION 'El trigger no ejecuta guard_quote_price_columns(). Abortando.';
  END IF;

  -- ── 2. LA CONDICION DE ORDEN (requisito de seguridad) ──────────────────
  SELECT min(t.tgname COLLATE "default") INTO v_primero
    FROM pg_trigger t
   WHERE t.tgrelid = 'public.quotes'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0;
  IF v_primero <> '_00_guard_quote_price_columns' THEN
    RAISE EXCEPTION
      'ORDEN: el primer BEFORE de quotes es "%" y debe ser el guard. Abortando.', v_primero;
  END IF;

  SELECT string_agg(t.tgname, ', ' ORDER BY t.tgname) INTO v_falta
    FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
   WHERE t.tgrelid = 'public.quotes'::regclass AND NOT t.tgisinternal
     AND (t.tgtype & 2) <> 0
     AND t.tgname <> '_00_guard_quote_price_columns'
     AND p.prosrc ~ 'NEW\.[a-z_]+\s*:?='
     AND NOT ('_00_guard_quote_price_columns' COLLATE "default" < t.tgname COLLATE "default");
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'ORDEN: el guard quedo DESPUES de %. Abortando.', v_falta;
  END IF;

  -- ── 3. Es INVOKER, no DEFINER (si no, nace muerta) ─────────────────────
  IF (SELECT p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname = 'guard_quote_price_columns') THEN
    RAISE EXCEPTION
      'guard_quote_price_columns quedo SECURITY DEFINER: current_user seria siempre postgres y el guard no protegeria nada. Abortando.';
  END IF;

  SELECT COALESCE(array_to_string(p.proconfig, ','), '') INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'guard_quote_price_columns';
  IF v_txt NOT LIKE 'search_path=pg_catalog%' THEN
    RAISE EXCEPTION 'search_path del guard quedo en "%". Abortando.', v_txt;
  END IF;

  -- ── 4. EL CUERPO: no nace con el fail-open de sql/746 ──────────────────
  SELECT p.prosrc INTO v_txt
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'guard_quote_price_columns';

  IF v_txt ~ 'auth\.role' THEN
    RAISE EXCEPTION
      'El guard lee el claim de rol del JWT: es el fail-open de sql/746. Abortando.';
  END IF;
  IF v_txt LIKE '%IN (''service_role'', '''')%' THEN
    RAISE EXCEPTION
      'El guard trata la cadena vacia como backend (fail-open). Abortando.';
  END IF;
  IF v_txt !~ 'current_user' THEN
    RAISE EXCEPTION 'El guard no mira current_user: no distinguiria al backend. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%current_user IN (''postgres'', ''service_role'', ''supabase_admin'')%' THEN
    RAISE EXCEPTION 'Falta el bypass de backend por current_user. Abortando.';
  END IF;
  IF v_txt LIKE '%is_admin()%' THEN
    RAISE EXCEPTION 'El guard usa is_admin(), que excluye admin_ops. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%role IN (''admin'', ''admin_ops'')%' THEN
    RAISE EXCEPTION 'Falta el bypass de admin/admin_ops con la convencion existente. Abortando.';
  END IF;
  IF v_txt LIKE '%set_config%' OR v_txt LIKE '%current_setting%' THEN
    RAISE EXCEPTION 'El guard usa GUC/bandera de sesion y no debe. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%42501%' THEN
    RAISE EXCEPTION 'El guard no aborta con ERRCODE 42501. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%IS DISTINCT FROM%' THEN
    RAISE EXCEPTION 'La comparacion OLD/NEW no es IS DISTINCT FROM. Abortando.';
  END IF;

  -- ── 5. Las cuatro capas y las decisiones estan ─────────────────────────
  IF v_txt NOT LIKE '%TG_OP = ''INSERT''%' THEN
    RAISE EXCEPTION 'CAPA 3: falta el tratamiento del INSERT. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%is_group_owner(OLD.group_id)%' THEN
    RAISE EXCEPTION 'CAPA 4: no usa is_group_owner (decision V-5). Abortando.';
  END IF;
  IF v_txt NOT LIKE '%OLD.status <> ''pending''%' THEN
    RAISE EXCEPTION 'CAPA 4a: falta la congelacion por estado en pending (decision T-2). Abortando.';
  END IF;
  IF v_txt NOT LIKE '%jsonb_object_keys%' THEN
    RAISE EXCEPTION 'CAPA 4: falta el recorrido de columnas OLD/NEW. Abortando.';
  END IF;
  -- La allowlist del proveedor, columna por columna: las 14 de
  -- QuoteDetailScreen.tsx:244-257 mas updated_at. Se comprueba cada una por
  -- separado y no la cadena completa, para que un reformateo del ARRAY no
  -- produzca un falso fallo ni, peor, un falso aprobado.
  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(ARRAY['status','price_per_hour','base_price','travel_cost',
                      'commission_amount','commission_pct','total_amount',
                      'group_earnings','overtime_1h_price','overtime_2h_price',
                      'overtime_3h_price','num_integrantes','member_distribution',
                      'group_notes','updated_at']) AS x
   WHERE v_txt NOT LIKE '%''' || x || '''%';
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION
      'CAPA 4b: faltan en la allowlist del proveedor: %. Romperia el envio de cotizaciones. Abortando.', v_falta;
  END IF;
  IF v_txt NOT LIKE '%NOT IN (''quoted'', ''rejected'')%' THEN
    RAISE EXCEPTION 'CAPA 4c: el proveedor podria auto-aceptarse. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%OLD.status = ''accepted''%' THEN
    RAISE EXCEPTION 'T-1: falta la condicion de cotizacion aceptada. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%r.quote_id = OLD.id%' THEN
    RAISE EXCEPTION 'T-1: la comprobacion de reserva no ata la reserva a ESTA cotizacion. Abortando.';
  END IF;

  -- ── 5b. LA EXCEPCION T-1 COMPARTIDA  (correccion de P-5) ───────────────
  -- Sus cinco condiciones acumulativas, una por una.
  IF v_txt NOT LIKE '%OLD.client_id = v_uid%' THEN
    RAISE EXCEPTION
      'P-5: falta la condicion 1 de la excepcion T-1 compartida (OLD.client_id = v_uid). Un cliente que ademas sea dueno del grupo quedaria sin la via de rescate. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%NEW.status = ''rejected''%' THEN
    RAISE EXCEPTION
      'P-5: falta la condicion 3 (NEW.status = ''rejected''): la excepcion admitiria otros destinos. Abortando.';
  END IF;
  IF v_txt NOT LIKE '%k NOT IN (''status'', ''updated_at'')%' THEN
    RAISE EXCEPTION
      'P-5: falta la condicion 5 (k NOT IN (status, updated_at)): la excepcion dejaria colar otras columnas en el mismo UPDATE. Abortando.';
  END IF;

  -- IZADA: la excepcion debe evaluarse ANTES de bifurcar por actor. Si quedara
  -- despues de is_group_owner no cubriria el caso de P-5, que es justamente
  -- aquel en que is_group_owner devuelve true para el propio cliente.
  IF position('OLD.client_id = v_uid' in v_txt)
     > position('is_group_owner(OLD.group_id)' in v_txt) THEN
    RAISE EXCEPTION
      'P-5: la excepcion T-1 quedo DESPUES de is_group_owner: no cubriria al cliente que tambien es dueno del grupo. Abortando.';
  END IF;

  -- NO SE DUPLICO NI SE PERDIO: la comprobacion de reserva debe aparecer
  -- EXACTAMENTE DOS veces — una en la excepcion izada (que PERMITE el rechazo
  -- sin reserva) y otra en el RAISE de la rama del cliente (que lo PROHIBE
  -- cuando si hay reserva). Con una sola, falta una de las dos mitades.
  v_n := (length(v_txt) - length(replace(v_txt, 'r.quote_id = OLD.id', '')))
         / length('r.quote_id = OLD.id');
  IF v_n <> 2 THEN
    RAISE EXCEPTION
      'P-5/T-1: la comprobacion de reserva aparece % veces y deben ser 2 (la excepcion izada y el RAISE de la rama del cliente). Abortando.', v_n;
  END IF;

  -- ── 6. preset_package_price NO se neutraliza (decision V-9) ────────────
  IF v_txt LIKE '%NEW.preset_package_price%' THEN
    RAISE EXCEPTION
      'La CAPA 3 neutraliza preset_package_price y la decision V-9 dice que NO: romperia el prerrelleno del proveedor. Abortando.';
  END IF;

  -- ── 7. NO se tocaron ACL, politicas, columnas, filas ni triggers ───────
  SELECT count(*) INTO v_n FROM pg_policy WHERE polrelid='public.quotes'::regclass;
  IF v_n <> current_setting('daricefy.b770_pol')::int THEN
    RAISE EXCEPTION 'Las politicas de quotes pasaron de % a %. Abortando.',
      current_setting('daricefy.b770_pol'), v_n;
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND table_name='quotes';
  IF v_n <> current_setting('daricefy.b770_grants')::int THEN
    RAISE EXCEPTION 'Los grants de quotes pasaron de % a %. Abortando.',
      current_setting('daricefy.b770_grants'), v_n;
  END IF;

  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='quotes';
  IF v_n <> current_setting('daricefy.b770_cols')::int THEN
    RAISE EXCEPTION 'Cambio el numero de columnas de quotes. Abortando.';
  END IF;

  IF (SELECT count(*) FROM public.quotes) <> current_setting('daricefy.b770_rows')::bigint THEN
    RAISE EXCEPTION 'Cambio el numero de filas de quotes. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.quotes'::regclass AND NOT tgisinternal;
  IF v_n <> current_setting('daricefy.b770_trg')::int + 1 THEN
    RAISE EXCEPTION 'quotes tenia % triggers, esperaba % y tiene %. Abortando.',
      current_setting('daricefy.b770_trg'),
      current_setting('daricefy.b770_trg')::int + 1, v_n;
  END IF;

  SELECT string_agg(x, ', ') INTO v_falta
    FROM unnest(ARRAY['set_quotes_updated_at','trg_guard_cross_border_quote',
                      'trg_guard_quote_spam','trg_notify_admin_event_review',
                      'trg_notify_sound_coordination']) AS x
   WHERE NOT EXISTS (SELECT 1 FROM pg_trigger t
                      WHERE t.tgrelid='public.quotes'::regclass
                        AND NOT t.tgisinternal AND t.tgname = x);
  IF v_falta IS NOT NULL THEN
    RAISE EXCEPTION 'Desaparecieron triggers de quotes: %. Abortando.', v_falta;
  END IF;

  SELECT count(*) INTO v_n FROM pg_trigger
   WHERE tgrelid='public.quotes'::regclass AND NOT tgisinternal AND tgenabled <> 'O';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Hay % triggers deshabilitados en quotes. Abortando.', v_n;
  END IF;

  -- ── 8. Las 4 escritoras legitimas intactas ─────────────────────────────
  SELECT count(*) INTO v_n
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('client_accept_quote','admin_respond_quote',
                       'expire_stale_quotes','notify_pending_quotes')
     AND p.prosecdef AND pg_get_userbyid(p.proowner) = 'postgres';
  IF v_n <> 4 THEN
    RAISE EXCEPTION 'Las 4 escritoras de quotes dejaron de tomar el bypass. Abortando.';
  END IF;

  -- ── 9. Canarios ────────────────────────────────────────────────────────
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE'
     AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'C5: TRUNCATE anon/auth = %. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'C7: % tablas sin RLS. Abortando.', v_n; END IF;

  RAISE NOTICE 'sql/770 OK — guard INVOKER instalado y PRIMERO en quotes; proveedor solo en pending; cliente solo rechazo sin reserva';
END
$post$;

COMMIT;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT (SELECT count(*) FROM pg_trigger
--                WHERE tgrelid=to_regclass('public.quotes')
--                  AND tgname='_00_guard_quote_price_columns' AND tgenabled='O') AS trigger_ok,
--             (SELECT min(t.tgname COLLATE "default") FROM pg_trigger t
--                WHERE t.tgrelid=to_regclass('public.quotes')
--                  AND NOT t.tgisinternal AND (t.tgtype & 2)<>0)                 AS primer_before,
--             p.prosecdef                      AS es_definer,
--             array_to_string(p.proconfig,',')  AS search_path,
--             (p.prosrc ~ 'auth\.role')         AS nace_con_failopen,
--             (p.prosrc ~ 'current_user')       AS usa_current_user
--        FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
--       WHERE n.nspname='public' AND p.proname='guard_quote_price_columns';
--
--    Esperado: trigger_ok=1, primer_before=_00_guard_quote_price_columns,
--              es_definer=false, search_path='pg_catalog, public',
--              nace_con_failopen=false, usa_current_user=true.
--
-- 2. PRUEBA CRITICA DE NO-REGRESION, antes que ninguna otra: que el proveedor
--    pueda enviar una cotizacion de verdad desde la app, con las 14 columnas,
--    sobre una cotizacion en 'pending'. Si eso falla, REVERTIR.
--
-- 3. Correr sql/602 antes y despues, exigiendo el mismo numero de PASS.
--
-- 4. ROLLBACK:
--      DROP TRIGGER _00_guard_quote_price_columns ON public.quotes;
--      DROP FUNCTION public.guard_quote_price_columns();
--    Revertir devuelve a quotes SIN ninguna capa de columna: el cliente vuelve
--    a poder reescribir el precio de su propia cotizacion.
--
-- 5. SIGUE PENDIENTE la segunda capa: un REVOKE por columna sobre quotes,
--    equivalente a lo que sql/697 es para reservations. Mientras no exista,
--    este guard es la UNICA defensa de columna de quotes.
--
-- 6. SIGUE PENDIENTE la decision sobre DELETE (ver la cabecera): el cliente
--    puede borrar su propia cotizacion en cualquier estado, y la FK
--    ON DELETE SET NULL vacia el hueco del indice unico de sql/767.
-- ═══════════════════════════════════════════════════════════════════════════
