-- ═══════════════════════════════════════════════════════════════════════════
-- sql/739 — PRUEBAS de sql/738 v2 (generador read-only)
-- ═══════════════════════════════════════════════════════════════════════════
-- UNA transaccion que termina en ROLLBACK. No deja nada.
--
--   · Datos 100% SINTETICOS. Los grupos y eventos reales solo se LEEN, y solo
--     como PLANTILLA de columnas.
--   · La RPC es READ-ONLY: la suite verifica al final que no creo propuestas,
--     items, quotes ni nada mas.
--   · `auth.uid()` se simula con set_config('request.jwt.claims', ...). Es lo
--     que ya hacen sql/723 y sql/729. NO cambia `current_user`, y la RPC es
--     SECURITY DEFINER: lo unico que necesita es auth.uid(). Como NO se hace
--     SET ROLE, esta suite NO cae en la trampa de pg_temp/42501 que si afecto
--     a sql/743: las aserciones no pueden pasar "por el motivo equivocado".
--   · EFECTO COLATERAL CONOCIDO: crear usuarios sinteticos dispara
--     handle_new_user y create_wallet_for_new_profile. El ROLLBACK lo descarta
--     y se verifica que wallet_transactions y la cola HTTP no cambian.
--   · NO se toca net._http_response.
--
-- ── ESTRATEGIA DE FIXTURES: UNA POR TABLA, SEGUN SU ESQUEMA ────────────────
-- No hay una tecnica buena para las tres tablas. La auditoria del esquema vivo
-- (2026-10-05) decide cual va en cada caso:
--
--   events  -> CLON de una fila real + overrides, via
--              jsonb_populate_record(NULL::public.events, to_jsonb(real) || ov)
--              Es seguro: 3 columnas NOT NULL sin default (event_date,
--              event_time, address), NINGUN indice unico mas alla del PK,
--              NINGUN trigger de INSERT y una sola FK (client_id), que se
--              sobrescribe. El clon aporta `address` sin inventarla.
--
--   groups  -> INSERT EXPLICITO de 16 columnas. El clon se ABANDONO: tiene 98
--              columnas pero CERO NOT NULL sin default, asi que nunca fue
--              necesario, y arrastraba referral_code (UNIQUE sin default ->
--              23505), name (UNIQUE por expresion que no figura en
--              pg_constraint), 6 FK hacia filas reales y estado financiero.
--
--   reservations -> INSERT EXPLICITO. La tabla esta vacia en produccion, asi
--              que no hay fila real que clonar.
--
-- En los tres casos el CATALOGO decide que columnas son obligatorias y una
-- guarda lo verifica ANTES del INSERT, para que una columna nueva se reporte
-- por nombre en vez de reventar el setup con un error opaco.
--
-- Requiere sql/734, sql/736 y sql/738 v2 aplicadas.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- Helper de aserciones
-- ───────────────────────────────────────────────────────────────────────────
CREATE TEMP TABLE _r739 (n serial, nombre text, ok boolean, detalle text);

CREATE OR REPLACE FUNCTION pg_temp.chk(p_nombre text, p_ok boolean, p_detalle text DEFAULT '')
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO _r739 (nombre, ok, detalle) VALUES (p_nombre, coalesce(p_ok, false), p_detalle);
END $$;

-- ───────────────────────────────────────────────────────────────────────────
-- PREFLIGHT DIRIGIDO POR CATALOGO
-- ───────────────────────────────────────────────────────────────────────────
-- Devuelve '' si el override sintetico es compatible con el esquema VIVO de
-- la tabla, o una descripcion que NOMBRA la columna problematica. Tres cosas:
--
--   1. override que pone NULL en una columna NOT NULL  -> el 23502 que nos
--      tumbo la primera corrida (events.event_time) y el que estaba latente
--      (groups.has_work_visa, NOT NULL con default).
--   2. columna NOT NULL sin default que quedaria NULL incluso despues de
--      aplicar la plantilla -> el fixture no la cubre.
--   3. override sobre una columna GENERADA -> Postgres lo rechaza siempre.
--
-- No hay segunda definicion manual del esquema: todo sale de pg_attribute y
-- pg_attrdef. Si manana alguien agrega o endurece una columna, esta funcion lo
-- reporta por nombre ANTES del INSERT en vez de dejar que reviente el setup.
--
-- AMBITO: desde que `groups` usa INSERT explicito, el UNICO clon que queda es
-- `events`, y ahi se aplica esta funcion. A proposito NO comprueba UNIQUE ni
-- EXCLUDE: `events` no tiene ningun indice unico mas alla de su PK ni ninguna
-- EXCLUDE, asi que ese chequeo nunca se dispararia y seria complejidad muerta.
-- Si alguien vuelve a clonar `groups` u otra tabla con indices unicos, hay que
-- agregar ese cuarto chequeo leyendo pg_index (NO pg_constraint: el indice
-- groups_name_unique_ci es por expresion y no figura en pg_constraint; fue
-- justo la familia de fallos que tumbo el diseno del clon).
CREATE OR REPLACE FUNCTION pg_temp.revisa_overrides(
  p_tabla regclass, p_overrides jsonb, p_plantilla jsonb)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v_null_sobre_nn text[];
  v_obligatorias  text[];
  v_generadas     text[];
BEGIN
  SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_null_sobre_nn
    FROM pg_attribute a
   WHERE a.attrelid = p_tabla AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attnotnull
     AND p_overrides ? a.attname
     AND jsonb_typeof(p_overrides -> a.attname) = 'null';

  SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_obligatorias
    FROM pg_attribute a
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE a.attrelid = p_tabla AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attnotnull AND d.adbin IS NULL AND a.attgenerated = ''
     AND coalesce(jsonb_typeof((p_plantilla || p_overrides) -> a.attname), 'null') = 'null';

  SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_generadas
    FROM pg_attribute a
   WHERE a.attrelid = p_tabla AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attgenerated <> '' AND p_overrides ? a.attname;

  IF v_null_sobre_nn IS NULL AND v_obligatorias IS NULL AND v_generadas IS NULL THEN
    RETURN '';
  END IF;

  RETURN p_tabla::text
    || CASE WHEN v_null_sobre_nn IS NULL THEN ''
            ELSE ' -> override pone NULL en columna NOT NULL: '
                 || array_to_string(v_null_sobre_nn, ', ') END
    || CASE WHEN v_obligatorias IS NULL THEN ''
            ELSE ' -> columna NOT NULL sin default quedaria NULL: '
                 || array_to_string(v_obligatorias, ', ') END
    || CASE WHEN v_generadas IS NULL THEN ''
            ELSE ' -> override sobre columna GENERADA: '
                 || array_to_string(v_generadas, ', ') END;
END $$;

-- Llama la RPC como un uid dado y devuelve el jsonb
CREATE OR REPLACE FUNCTION pg_temp.llamar(p_uid uuid, p_event uuid, p_srv jsonb, p_mode text DEFAULT 'strict')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v jsonb;
BEGIN
  IF p_uid IS NULL THEN
    PERFORM set_config('request.jwt.claims', '', true);
  ELSE
    PERFORM set_config('request.jwt.claims',
      json_build_object('sub', p_uid::text, 'role', 'authenticated')::text, true);
  END IF;
  SELECT public.client_suggest_party(p_event, p_srv, p_mode) INTO v;
  RETURN v;
END $$;

DO $todo$
DECLARE
  v_plantilla_g   jsonb;
  v_plantilla_e   jsonb;
  v_cliente       uuid := gen_random_uuid();
  v_ajeno         uuid := gen_random_uuid();
  v_ev_mun        uuid := gen_random_uuid();   -- municipio + estado
  v_ev_solo_est   uuid := gen_random_uuid();   -- solo estado
  v_ev_sin_ubic   uuid := gen_random_uuid();   -- ni municipio ni estado
  v_g_mun         uuid := gen_random_uuid();   -- ciudad = QA_MUNICIPIO
  v_g_est         uuid := gen_random_uuid();   -- otra ciudad, mismo estado
  v_g_vacio       uuid := gen_random_uuid();   -- city NULL + state '' (el bug fail-open)
  v_g_sc          uuid := gen_random_uuid();   -- declara el municipio en service_cities
  v_g_bloq        uuid := gen_random_uuid();   -- para date_blocked
  v_g_limite      uuid := gen_random_uuid();   -- para daily_limit
  v_fecha         date := current_date + 60;
  v_MUN           text := 'QA_MUNICIPIO_739';
  v_EST           text := 'QA_ESTADO_739';
  r               jsonb;
  v_n             int;
  v_wtx_antes     bigint;
  v_pp_antes      bigint;
  v_ppi_antes     bigint;
  v_q_antes       bigint;
  v_res_antes     bigint;
  v_ev_antes      bigint;
  v_g_antes       bigint;
  v_bloq_ok       boolean := false;
  v_limite_ok     boolean := false;
  v_res_creadas   int := 0;
  v_oblig         text[];
  v_fixture       text[];
  v_faltan        text[];
  v_cats_738      text[] := ARRAY['grupo','comida','espectaculo','comediante','mc',
                                  'solista','dj','luzSonido','renta','fotografos','terraza'];
  v_cats_reales   text[];
  v_drift         text[];
  v_ovs_e         jsonb[];
  v_probs         text[];
  v_oblig_g       text[];
  v_fixture_g     text[];
BEGIN
  -- ═════════════════════════════════════════════════════════════════════
  -- LINEA BASE
  -- ═════════════════════════════════════════════════════════════════════
  SELECT count(*) INTO v_wtx_antes FROM public.wallet_transactions;
  SELECT count(*) INTO v_pp_antes  FROM public.party_proposals;
  SELECT count(*) INTO v_ppi_antes FROM public.party_proposal_items;
  SELECT count(*) INTO v_q_antes   FROM public.quotes;
  SELECT count(*) INTO v_res_antes FROM public.reservations;
  SELECT count(*) INTO v_ev_antes  FROM public.events;
  SELECT count(*) INTO v_g_antes   FROM public.groups;

  PERFORM pg_temp.chk('[0] sql/738 v2 esta aplicada',
    to_regprocedure('public.client_suggest_party(uuid,jsonb,text)') IS NOT NULL);

  SELECT to_jsonb(g) INTO v_plantilla_g FROM public.groups g ORDER BY g.created_at LIMIT 1;
  SELECT to_jsonb(e) INTO v_plantilla_e FROM public.events e ORDER BY e.created_at LIMIT 1;
  PERFORM pg_temp.chk('[0] hay plantilla de groups y de events para clonar',
    v_plantilla_g IS NOT NULL AND v_plantilla_e IS NOT NULL);
  IF v_plantilla_g IS NULL OR v_plantilla_e IS NULL THEN
    RAISE EXCEPTION 'Sin filas reales que usar como plantilla. No se puede correr la suite.';
  END IF;

  -- ═════════════════════════════════════════════════════════════════════
  -- DATOS SINTETICOS
  -- ═════════════════════════════════════════════════════════════════════
  BEGIN
    INSERT INTO auth.users (id, email, encrypted_password, email_confirmed_at,
                            created_at, updated_at, raw_user_meta_data)
    VALUES (v_cliente, 'qa739-cliente@example.invalid', 'x', now(), now(), now(),
            jsonb_build_object('role','client','full_name','QA739 Cliente')),
           (v_ajeno,   'qa739-ajeno@example.invalid',   'x', now(), now(), now(),
            jsonb_build_object('role','client','full_name','QA739 Ajeno'));
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'No se pudieron crear los usuarios sinteticos: % / %', SQLSTATE, SQLERRM;
  END;

  -- handle_new_user deberia haber creado los profiles; si no, se crean
  INSERT INTO public.profiles (id, role, full_name)
  SELECT u, 'client', 'QA739'
    FROM unnest(ARRAY[v_cliente, v_ajeno]) u
   WHERE NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u);

  -- ── eventos: tres variantes de ubicacion ────────────────────────────
  -- OJO: events.event_time es NOT NULL en el esquema vivo (auditado
  -- 2026-10-05; la tabla base lo tenia nullable y una migracion posterior lo
  -- endurecio). El evento que prueba `ubicacion_requerida` lleva una hora
  -- VALIDA: lo que esa prueba ejercita es municipio y estado vacios, y no debe
  -- mezclarse con una condicion que el esquema actual ni permite.
  v_ovs_e := ARRAY[
    jsonb_build_object(
      'id', v_ev_mun, 'client_id', v_cliente, 'event_date', v_fecha,
      'event_time', '18:00', 'end_time', NULL,
      'event_municipio', v_MUN, 'event_estado', v_EST,
      'name', 'QA739 con municipio', 'guest_count', NULL,
      'created_at', now(), 'updated_at', now()),
    jsonb_build_object(
      'id', v_ev_solo_est, 'client_id', v_cliente, 'event_date', v_fecha,
      'event_time', '18:00', 'end_time', NULL,
      'event_municipio', '   ', 'event_estado', v_EST,
      'name', 'QA739 solo estado', 'guest_count', NULL,
      'created_at', now(), 'updated_at', now()),
    jsonb_build_object(
      'id', v_ev_sin_ubic, 'client_id', v_cliente, 'event_date', v_fecha,
      'event_time', '18:00', 'end_time', NULL,
      'event_municipio', NULL, 'event_estado', '',
      'name', 'QA739 sin ubicacion', 'guest_count', NULL,
      'created_at', now(), 'updated_at', now())
  ];

  SELECT array_agg(x) INTO v_probs
    FROM (SELECT pg_temp.revisa_overrides('public.events'::regclass, o, v_plantilla_e) AS x
            FROM unnest(v_ovs_e) o) t
   WHERE x <> '';
  PERFORM pg_temp.chk('[setup] ningun override de events choca con el esquema vivo',
    v_probs IS NULL, coalesce(array_to_string(v_probs, '  ;;  '), ''));

  INSERT INTO public.events
  SELECT (jsonb_populate_record(NULL::public.events, v_plantilla_e || o)).*
    FROM unnest(v_ovs_e) o;

  -- ── grupos sinteticos: INSERT EXPLICITO, NO clon ────────────────────
  -- g_mun    : ciudad exacta = municipio del evento
  -- g_est     : otra ciudad, mismo estado, min_hours 6 (solo aviso)
  -- g_vacio   : SIN ciudad (NULL) y estado VACIO -> no puede empatar nunca
  -- g_sc      : otra ciudad de OTRO estado, declara el municipio en service_cities
  -- g_bloq    : ciudad exacta, con group_unavailability ese dia
  -- g_limite  : ciudad exacta, con 2 reservaciones ese dia
  --
  -- POR QUE SE ABANDONO EL CLON DE UNA FILA REAL (auditoria 2026-10-05):
  --   · `groups` tiene 98 columnas y CERO NOT NULL sin default, asi que el
  --     clon nunca fue necesario: un INSERT explicito de 16 columnas es
  --     completo por construccion y los otros 82 campos toman su default.
  --   · El clon arrastraba `referral_code`, que tiene UNIQUE y ningun default
  --     -> 6 clones de la misma plantilla = duplicate key (23505). Aqui se
  --     OMITE a proposito para que `trg_assign_referral_code` lo genere: su
  --     cuerpo verifica unicidad contra `groups` DENTRO de la transaccion, asi
  --     que 6 filas seguidas reciben codigos distintos sin commit intermedio.
  --   · El clon tambien arrastraba `name` (hay un UNIQUE por EXPRESION,
  --     groups_name_unique_ci sobre lower(trim(name)), que NO figura en
  --     pg_constraint), 6 claves ajenas hacia filas reales (city_id, state_id,
  --     country_code, referred_by_user_id, suspended_by) y estado financiero y
  --     operativo real (stripe_account_id, badges, trust_score, boost_*).
  --   · NO reintroducir el clon aqui sin volver a auditar los indices unicos
  --     por expresion: fueron la familia de fallos que lo tumbo.
  --
  -- NO se fijan `rating`, `total_reviews`, `badges` ni `ranking_score`: la
  -- cadena trg_founder_badge -> apply_ranking_boost ->
  -- recalculate_group_reputation los RECALCULA en el mismo INSERT, asi que
  -- ponerlos sugeriria un control que no existe. Ninguna asercion los usa.
  SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_oblig_g
    FROM pg_attribute a
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE a.attrelid = 'public.groups'::regclass
     AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attnotnull AND d.adbin IS NULL AND a.attgenerated = '';

  v_fixture_g := ARRAY['id','owner_id','name','genre','city','state','country',
                       'is_active','suspended_at','availability','concierge_mode',
                       'is_verified','service_cities','category_details',
                       'price_from','min_hours'];

  SELECT array_agg(x) INTO v_faltan
    FROM unnest(coalesce(v_oblig_g, '{}'::text[])) x
   WHERE NOT (x = ANY(v_fixture_g));

  PERFORM pg_temp.chk('[setup] el INSERT explicito de groups cubre todas las columnas obligatorias',
    v_faltan IS NULL,
    'faltan en el fixture: ' || coalesce(array_to_string(v_faltan, ', '), '(ninguna)')
      || ' | obligatorias reales: ' || coalesce(array_to_string(v_oblig_g, ', '), '(ninguna)'));

  INSERT INTO public.groups (
    id, owner_id, name, genre, city, state, country,
    is_active, suspended_at, availability, concierge_mode, is_verified,
    service_cities, category_details, price_from, min_hours
  ) VALUES
    (v_g_mun,    v_cliente, 'QA739 Municipio',   'Norteño', v_MUN,                  v_EST,                'México',
     true, NULL, 'available', false, true,  '[]'::jsonb,              '{}'::jsonb, NULL, NULL),
    (v_g_est,    v_cliente, 'QA739 Estado',      'Norteño', 'QA_OTRA_CIUDAD_739',   v_EST,                'México',
     true, NULL, 'available', false, false, '[]'::jsonb,              '{}'::jsonb, NULL, 6),
    (v_g_vacio,  v_cliente, 'QA739 Sin Ciudad',  'Norteño', NULL,                   '',                   'México',
     true, NULL, 'available', false, false, '[]'::jsonb,              '{}'::jsonb, NULL, NULL),
    (v_g_sc,     v_cliente, 'QA739 ServiceCity', 'Norteño', 'QA_CIUDAD_LEJANA_739', 'QA_OTRO_ESTADO_739', 'México',
     true, NULL, 'available', false, false, jsonb_build_array(v_MUN), '{}'::jsonb, NULL, NULL),
    (v_g_bloq,   v_cliente, 'QA739 Bloqueado',   'Cumbia',  v_MUN,                  v_EST,                'México',
     true, NULL, 'available', false, false, '[]'::jsonb,              '{}'::jsonb, NULL, NULL),
    (v_g_limite, v_cliente, 'QA739 Limite',      'Salsa',   v_MUN,                  v_EST,                'México',
     true, NULL, 'available', false, false, '[]'::jsonb,              '{}'::jsonb, 5000, NULL);

  -- el trigger genero un referral_code distinto para cada uno, sin commit
  PERFORM pg_temp.chk('[setup] trg_assign_referral_code dio un codigo UNICO a cada grupo QA',
    (SELECT count(DISTINCT referral_code) FROM public.groups
      WHERE id IN (v_g_mun, v_g_est, v_g_vacio, v_g_sc, v_g_bloq, v_g_limite)
        AND referral_code IS NOT NULL) = 6,
    'codigos distintos: ' ||
    (SELECT count(DISTINCT referral_code)::text FROM public.groups
      WHERE id IN (v_g_mun, v_g_est, v_g_vacio, v_g_sc, v_g_bloq, v_g_limite)
        AND referral_code IS NOT NULL));

  -- normalize_group_city deja city en NULL; la cadena vacia es inalcanzable
  -- en groups, asi que el caso '' se cubre con state, que nadie normaliza
  PERFORM pg_temp.chk('[setup] g_vacio quedo con city NULL y state cadena vacia',
    (SELECT city IS NULL AND state = '' FROM public.groups WHERE id = v_g_vacio),
    (SELECT 'city=' || coalesce('"' || city || '"', 'NULL') ||
            ' state=' || coalesce('"' || state || '"', 'NULL')
       FROM public.groups WHERE id = v_g_vacio));

  -- bloqueo manual del dia para g_bloq
  BEGIN
    INSERT INTO public.group_unavailability (group_id, date)
    VALUES (v_g_bloq, v_fecha);
    v_bloq_ok := true;
  EXCEPTION WHEN OTHERS THEN
    v_bloq_ok := false;
    PERFORM pg_temp.chk('[setup] se pudo bloquear el dia de g_bloq', false,
      SQLSTATE || ' ' || SQLERRM);
  END;

  -- ── fixture de reservations, dirigido por el ESQUEMA REAL ───────────────
  -- `reservations` esta VACIA en produccion, asi que no hay fila real que
  -- clonar. En vez de adivinar la lista de columnas y esperar a que un error
  -- nos diga cual falto (es lo que paso en sql/747 con extra_hours), el
  -- catalogo DICE cuales son obligatorias y la prueba lo verifica ANTES de
  -- insertar. Auditado 2026-10-05: las unicas NOT NULL sin default son
  -- event_date, address y total_price; el resto tiene default.
  SELECT array_agg(a.attname ORDER BY a.attnum) INTO v_oblig
    FROM pg_attribute a
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE a.attrelid = 'public.reservations'::regclass
     AND a.attnum > 0 AND NOT a.attisdropped
     AND a.attnotnull AND d.adbin IS NULL AND a.attgenerated = '';

  v_fixture := ARRAY['id','group_id','client_id','event_date','event_time',
                     'status','hours_count','address','total_price','currency_code'];

  SELECT array_agg(x) INTO v_faltan
    FROM unnest(v_oblig) x WHERE NOT (x = ANY(v_fixture));

  PERFORM pg_temp.chk('[setup] el fixture cubre TODAS las columnas obligatorias de reservations',
    v_faltan IS NULL,
    'faltan en el fixture: ' || coalesce(array_to_string(v_faltan, ', '), '(ninguna)')
      || ' | obligatorias reales: ' || coalesce(array_to_string(v_oblig, ', '), '(ninguna)'));

  -- 2 reservaciones ese dia para g_limite -> daily_limit.
  -- 12:00 y 20:00 a proposito: sus rangos de ocupacion NO se traslapan, asi
  -- que trg_02_enforce_group_availability deja pasar la segunda y lo que se
  -- prueba es el limite de 2 por dia, no un solape.
  BEGIN
    INSERT INTO public.reservations (id, group_id, client_id, event_date, event_time,
                                     status, hours_count, address, total_price, currency_code)
    VALUES (gen_random_uuid(), v_g_limite, v_cliente, v_fecha, '12:00', 'confirmed', 3,
            'QA739 direccion sintetica', 1000, 'MXN'),
           (gen_random_uuid(), v_g_limite, v_cliente, v_fecha, '20:00', 'confirmed', 3,
            'QA739 direccion sintetica', 1000, 'MXN');
    v_limite_ok := true;
  EXCEPTION WHEN OTHERS THEN
    v_limite_ok := false;
    PERFORM pg_temp.chk('[setup] se pudieron crear las 2 reservaciones de daily_limit', false,
      SQLSTATE || ' ' || SQLERRM);
  END;

  -- ═════════════════════════════════════════════════════════════════════
  -- [1] OWNERSHIP / SESION — FAIL-CLOSED
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_ajeno, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[1] un usuario AJENO al evento recibe not_owner',
    r->>'ok' = 'false' AND r->>'error' = 'not_owner', r::text);

  r := pg_temp.llamar(NULL, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[1] sin sesion (auth.uid() NULL) tambien recibe not_owner',
    r->>'ok' = 'false' AND r->>'error' = 'not_owner', r::text);

  r := pg_temp.llamar(v_cliente, gen_random_uuid(), '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[1] evento inexistente: event_not_found',
    r->>'ok' = 'false' AND r->>'error' = 'event_not_found', r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [2] UBICACION — FAIL-CLOSED
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_cliente, v_ev_sin_ubic, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[2] sin municipio NI estado: ubicacion_requerida',
    r->>'ok' = 'false' AND r->>'error' = 'ubicacion_requerida', r::text);

  PERFORM pg_temp.chk('[2] y NO devuelve ningun proveedor en ese caso',
    r->'servicios' IS NULL, r::text);

  -- el nucleo del bug corregido
  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[2] el grupo sin ciudad (NULL) y con estado vacio no empata con un municipio real',
    NOT (r::text LIKE '%' || v_g_vacio::text || '%'), r::text);

  PERFORM pg_temp.chk('[2] ubicacion_precision = municipio cuando hay municipio',
    r->'evento'->>'ubicacion_precision' = 'municipio', r::text);

  PERFORM pg_temp.chk('[2] el grupo de la ciudad exacta SI aparece',
    r::text LIKE '%' || v_g_mun::text || '%', r::text);

  PERFORM pg_temp.chk('[2] el sugerido es el de ciudad exacta, no el del estado',
    r->'servicios'->0->'sugerido'->>'group_id' = v_g_mun::text,
    (r->'servicios'->0->'sugerido')::text);

  PERFORM pg_temp.chk('[2] el del mismo estado aparece con match_ubicacion = estado',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_est::text AND a->>'match_ubicacion' = 'estado'),
    (r->'servicios'->0->'alternativas')::text);

  -- busqueda estatal cuando falta municipio
  r := pg_temp.llamar(v_cliente, v_ev_solo_est, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[2] sin municipio pero con estado: ok y precision = estado',
    r->>'ok' = 'true' AND r->'evento'->>'ubicacion_precision' = 'estado', r::text);

  PERFORM pg_temp.chk('[2] y avisa que falta el municipio',
    r::text LIKE '%Falta el municipio%', (r->'avisos')::text);

  PERFORM pg_temp.chk('[2] en modo estatal el grupo con estado CADENA VACIA tampoco entra',
    NOT (r::text LIKE '%' || v_g_vacio::text || '%'), r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [2b] SEMANTICA DE UBICACION: no se afirma cobertura sin evidencia
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","duration_hours":3}]'::jsonb);

  PERFORM pg_temp.chk('[2b] municipio exacto: cobertura_confirmada = true',
    (r->'servicios'->0->'sugerido'->>'cobertura_confirmada') = 'true'
    AND r->'servicios'->0->'sugerido'->>'match_ubicacion' = 'municipio',
    (r->'servicios'->0->'sugerido')::text);

  PERFORM pg_temp.chk('[2b] service_city declarado: match = service_city y cobertura_confirmada = true',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_sc::text
               AND a->>'match_ubicacion' = 'service_city'
               AND (a->>'cobertura_confirmada') = 'true'),
    (r->'servicios'->0->'alternativas')::text);

  PERFORM pg_temp.chk('[2b] solo mismo estado: cobertura_confirmada = FALSE',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_est::text
               AND a->>'match_ubicacion' = 'estado'
               AND (a->>'cobertura_confirmada') = 'false'),
    (r->'servicios'->0->'alternativas')::text);

  PERFORM pg_temp.chk('[2b] el aviso del estado NO afirma que cubre el municipio',
    NOT (r::text LIKE '%Cubre tu municipio%'), r::text);

  PERFORM pg_temp.chk('[2b] el aviso del estado dice "por confirmar"',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_est::text
               AND (a->'avisos')::text LIKE '%por confirmar%'),
    (r->'servicios'->0->'alternativas')::text);

  -- RANKING: estado SIEMPRE debajo de municipio y de service_city
  PERFORM pg_temp.chk('[2b] ranking: municipio y service_city van ANTES que estado',
    (SELECT min(ord) FROM jsonb_array_elements(r->'servicios'->0->'alternativas')
              WITH ORDINALITY AS t(a, ord)
      WHERE t.a->>'match_ubicacion' = 'estado')
    >
    (SELECT max(ord) FROM jsonb_array_elements(r->'servicios'->0->'alternativas')
              WITH ORDINALITY AS t(a, ord)
      WHERE t.a->>'match_ubicacion' = 'service_city'),
    (r->'servicios'->0->'alternativas')::text);

  PERFORM pg_temp.chk('[2b] el sugerido nunca es el de solo-estado habiendo cobertura confirmada',
    r->'servicios'->0->'sugerido'->>'group_id' <> v_g_est::text,
    (r->'servicios'->0->'sugerido')::text);

  -- modo estatal: busqueda APROXIMADA, nadie puede marcarse como confirmado
  r := pg_temp.llamar(v_cliente, v_ev_solo_est,
         '[{"categoria":"grupo","genero":"Norteño","duration_hours":3}]'::jsonb);

  PERFORM pg_temp.chk('[2b] precision=estado: NINGUN candidato tiene cobertura_confirmada',
    NOT EXISTS (
      SELECT 1 FROM jsonb_array_elements(
                      coalesce(r->'servicios'->0->'alternativas', '[]'::jsonb)
                      || jsonb_build_array(coalesce(r->'servicios'->0->'sugerido', 'null'::jsonb))) a
       WHERE (a->>'cobertura_confirmada') = 'true'),
    (r->'servicios'->0)::text);

  PERFORM pg_temp.chk('[2b] precision=estado: el aviso dice que es aproximada',
    r::text LIKE '%aproximada%', (r->'avisos')::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [3] CATEGORIA Y GENERO
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"no_existe","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[3] categoria inexistente: categoria_invalida',
    r->>'ok' = 'false' AND r->>'error' = 'categoria_invalida', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"comida","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[3] categoria VALIDA con cero proveedores: ok + sin_opcion',
    r->>'ok' = 'true' AND r->'servicios'->0->>'estado' = 'sin_opcion', r::text);

  PERFORM pg_temp.chk('[3] sin_opcion NO sustituye la categoria por otra',
    r->'servicios'->0->>'categoria' = 'comida', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Terraza","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[3] genero que no pertenece a la categoria: genero_invalido',
    r->>'ok' = 'false' AND r->>'error' = 'genero_invalido', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[3] genero valido para su categoria: ok',
    r->>'ok' = 'true', r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [3b] DRIFT DEL CATALOGO DE CATEGORIAS
  -- ═════════════════════════════════════════════════════════════════════
  -- sql/738 lleva las 11 claves escritas explicitamente, a proposito: su
  -- validacion debe ser fail-closed y no depender de parsear nada. El riesgo
  -- que eso deja es DRIFT: que alguien agregue o renombre una categoria en el
  -- mapeo de sql/688 y olvide la lista de 738.
  --
  -- AQUI si se usa introspeccion, y es correcto: en una PRUEBA, una tecnica
  -- fragil que FALLA ruidosamente es justo lo que se busca. Si esta prueba
  -- falla, la respuesta es actualizar la lista de 738 — NUNCA desactivar la
  -- validacion de categorias.
  BEGIN
    SELECT array_agg(DISTINCT m[1] ORDER BY m[1]) INTO v_cats_reales
      FROM regexp_matches(
             pg_get_functiondef(to_regprocedure('public.genre_category_key_exact(text)')::oid),
             'THEN\s+''([A-Za-z]+)''', 'g') AS m;
  EXCEPTION WHEN OTHERS THEN
    v_cats_reales := NULL;
  END;

  PERFORM pg_temp.chk('[3b] se pudo leer el mapeo canonico de genre_category_key_exact',
    v_cats_reales IS NOT NULL AND array_length(v_cats_reales, 1) >= 11,
    'leidas: ' || coalesce(array_to_string(v_cats_reales, ', '), '(ninguna)'));

  -- claves en el mapeo real que sql/738 NO conoce
  SELECT array_agg(x ORDER BY x) INTO v_drift
    FROM unnest(coalesce(v_cats_reales, '{}'::text[])) x
   WHERE NOT (x = ANY(v_cats_738));
  PERFORM pg_temp.chk('[3b] DRIFT: ninguna categoria del mapeo real falta en la lista de sql/738',
    v_drift IS NULL,
    'sql/738 desconoce: ' || coalesce(array_to_string(v_drift, ', '), '(ninguna)')
      || ' -- ACTUALIZA la lista de sql/738, no desactives la validacion');

  -- claves que sql/738 declara y el mapeo real NO produce
  SELECT array_agg(x ORDER BY x) INTO v_drift
    FROM unnest(v_cats_738) x
   WHERE NOT (x = ANY(coalesce(v_cats_reales, '{}'::text[])));
  PERFORM pg_temp.chk('[3b] DRIFT: ninguna categoria de sql/738 sobra respecto al mapeo real',
    v_drift IS NULL,
    'sql/738 declara de mas: ' || coalesce(array_to_string(v_drift, ', '), '(ninguna)'));

  PERFORM pg_temp.chk('[3b] la lista de sql/738 tiene exactamente 11 claves',
    array_length(v_cats_738, 1) = 11);

  -- comportamiento real, no solo texto: un genero representativo por categoria
  PERFORM pg_temp.chk('[3b] el mapeo real clasifica los 11 generos representativos',
    (SELECT count(*) FROM (VALUES
       ('Norteño','grupo'), ('Comida','comida'), ('Espectáculo','espectaculo'),
       ('Comediante','comediante'), ('Maestro de Ceremonias','mc'),
       ('Solistas','solista'), ('DJ','dj'), ('Sonido / Iluminación','luzSonido'),
       ('Renta de mesas','renta'), ('Fotografía','fotografos'), ('Terraza','terraza')
     ) AS t(gen, cat)
      WHERE public.genre_category_key_exact(t.gen) = t.cat) = 11,
    'alguna categoria canonica cambio de genero representativo');

  -- y que 738 ACEPTA las 11 (fail-closed no debe rechazar lo valido)
  PERFORM pg_temp.chk('[3b] sql/738 acepta las 11 categorias canonicas',
    (SELECT count(*) FROM unnest(v_cats_738) k
      WHERE (pg_temp.llamar(v_cliente, v_ev_mun,
               jsonb_build_array(jsonb_build_object(
                 'categoria', k, 'duration_hours', 3)))->>'ok') = 'true') = 11,
    'alguna de las 11 fue rechazada por la validacion fail-closed');

  -- ═════════════════════════════════════════════════════════════════════
  -- [4] LIMITES DE ENTRADA
  -- ═════════════════════════════════════════════════════════════════════
  SELECT jsonb_agg(jsonb_build_object('categoria','grupo','slot_no',i,'duration_hours',3))
    INTO r FROM generate_series(1, 13) i;
  r := pg_temp.llamar(v_cliente, v_ev_mun, r);
  PERFORM pg_temp.chk('[4] 13 servicios se rechazan: demasiados_servicios',
    r->>'ok' = 'false' AND r->>'error' = 'demasiados_servicios', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[]'::jsonb);
  PERFORM pg_temp.chk('[4] arreglo vacio: servicios_requeridos',
    r->>'ok' = 'false' AND r->>'error' = 'servicios_requeridos', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '{"categoria":"grupo"}'::jsonb);
  PERFORM pg_temp.chk('[4] un objeto en vez de un arreglo: servicios_requeridos',
    r->>'ok' = 'false' AND r->>'error' = 'servicios_requeridos', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":4}]'::jsonb);
  PERFORM pg_temp.chk('[4] misma identidad (cat,genero,slot) dos veces: servicio_duplicado',
    r->>'ok' = 'false' AND r->>'error' = 'servicio_duplicado', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":2,"duration_hours":4}]'::jsonb);
  PERFORM pg_temp.chk('[4] mismo servicio en slots DISTINTOS si es valido',
    r->>'ok' = 'true' AND jsonb_array_length(r->'servicios') = 2, r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","slot_no":0,"duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[4] slot_no = 0: slot_no_invalido',
    r->>'ok' = 'false' AND r->>'error' = 'slot_no_invalido', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","slot_no":1.5,"duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[4] slot_no fraccionario: slot_no_invalido (no se redondea)',
    r->>'ok' = 'false' AND r->>'error' = 'slot_no_invalido', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":2,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":3,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":4,"duration_hours":3},
           {"categoria":"grupo","genero":"Norteño","slot_no":5,"duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[4] 5 slots de la misma identidad: demasiados_slots',
    r->>'ok' = 'false' AND r->>'error' = 'demasiados_slots', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","duration_hours":3,"category_details":"texto"}]'::jsonb);
  PERFORM pg_temp.chk('[4] category_details que no es objeto: category_details_invalido',
    r->>'ok' = 'false' AND r->>'error' = 'category_details_invalido', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","duration_hours":3,"start_time":"20:00"}]'::jsonb);
  PERFORM pg_temp.chk('[4] start_time con valor: start_time_no_soportado',
    r->>'ok' = 'false' AND r->>'error' = 'start_time_no_soportado', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","duration_hours":3,"start_time":null}]'::jsonb);
  PERFORM pg_temp.chk('[4] start_time nulo si se acepta',
    r->>'ok' = 'true', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb, 'otro');
  PERFORM pg_temp.chk('[4] p_mode distinto de draft/strict: modo_invalido',
    r->>'ok' = 'false' AND r->>'error' = 'modo_invalido', r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [5] DURACION POR SERVICIO
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":2}]'::jsonb);
  PERFORM pg_temp.chk('[5] duracion 2 se rechaza: duracion_invalida',
    r->>'ok' = 'false' AND r->>'error' = 'duracion_invalida', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":13}]'::jsonb);
  PERFORM pg_temp.chk('[5] duracion 13 se rechaza: duracion_invalida',
    r->>'ok' = 'false' AND r->>'error' = 'duracion_invalida', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3.5}]'::jsonb);
  PERFORM pg_temp.chk('[5] duracion 3.5 se rechaza (no se redondea a 4)',
    r->>'ok' = 'false' AND r->>'error' = 'duracion_invalida', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[5] duracion 3 se acepta',
    r->>'ok' = 'true' AND (r->'servicios'->0->>'duration_hours')::int = 3, r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":12}]'::jsonb);
  PERFORM pg_temp.chk('[5] duracion 12 se acepta',
    r->>'ok' = 'true' AND (r->'servicios'->0->>'duration_hours')::int = 12, r::text);

  -- duraciones DISTINTAS por servicio en la misma llamada
  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":3},
           {"categoria":"grupo","genero":"Cumbia","slot_no":1,"duration_hours":8}]'::jsonb);
  PERFORM pg_temp.chk('[5] cada servicio conserva SU duracion (3 y 8)',
    (r->'servicios'->0->>'duration_hours')::int = 3
    AND (r->'servicios'->1->>'duration_hours')::int = 8, r::text);

  -- strict vs draft
  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo"}]'::jsonb, 'strict');
  PERFORM pg_temp.chk('[5] strict sin duracion: duracion_requerida',
    r->>'ok' = 'false' AND r->>'error' = 'duracion_requerida', r::text);

  PERFORM pg_temp.chk('[5] duracion_requerida trae la identidad exacta del servicio',
    r->'servicios_sin_duracion'->0->>'categoria' = 'grupo'
    AND (r->'servicios_sin_duracion'->0->>'slot_no')::int = 1, r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo"}]'::jsonb, 'draft');
  PERFORM pg_temp.chk('[5] draft sin duracion: ok + duracion_pendiente',
    r->>'ok' = 'true' AND r->'servicios'->0->>'estado' = 'duracion_pendiente', r::text);

  PERFORM pg_temp.chk('[5] draft sin duracion NO devuelve candidatos',
    r->'servicios'->0->'sugerido' = 'null'::jsonb
    AND jsonb_array_length(r->'servicios'->0->'alternativas') = 0, r::text);

  -- LA asercion clave: jamas aparece 3 si nadie la dio
  PERFORM pg_temp.chk('[5] JAMAS aparece duracion 3 si nadie la proporciono',
    r->'servicios'->0->'duration_hours' = 'null'::jsonb
    AND r->'servicios'->0->>'duration_origen' = 'ninguna', r::text);

  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","genero":"Norteño","slot_no":1,"duration_hours":5},
           {"categoria":"grupo","genero":"Cumbia","slot_no":1}]'::jsonb, 'draft');
  PERFORM pg_temp.chk('[5] draft mixto: uno evaluado y el otro pendiente, sin tumbar el lote',
    r->>'ok' = 'true'
    AND r->'servicios'->0->>'estado' <> 'duracion_pendiente'
    AND r->'servicios'->1->>'estado' = 'duracion_pendiente', r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [6] AGENDA V1
  -- ═════════════════════════════════════════════════════════════════════
  IF v_bloq_ok THEN
    r := pg_temp.llamar(v_cliente, v_ev_mun,
           '[{"categoria":"grupo","genero":"Cumbia","duration_hours":3}]'::jsonb);
    PERFORM pg_temp.chk('[6] date_blocked: el grupo con el dia bloqueado NO es candidato',
      NOT ((r->'servicios'->0->'sugerido')::text LIKE '%' || v_g_bloq::text || '%'), r::text);

    PERFORM pg_temp.chk('[6] y se reporta como dia_bloqueado en motivos_descarte',
      (r->'servicios'->0->'motivos_descarte'->>'dia_bloqueado')::int >= 1,
      (r->'servicios'->0->'motivos_descarte')::text);
  ELSE
    PERFORM pg_temp.chk('[6] date_blocked NO SE PUDO PROBAR (fallo el setup)', false);
  END IF;

  IF v_limite_ok THEN
    r := pg_temp.llamar(v_cliente, v_ev_mun,
           '[{"categoria":"grupo","genero":"Salsa","duration_hours":3}]'::jsonb);
    PERFORM pg_temp.chk('[6] daily_limit: el grupo con 2 reservaciones ese dia NO es candidato',
      NOT ((r->'servicios'->0->'sugerido')::text LIKE '%' || v_g_limite::text || '%'), r::text);

    PERFORM pg_temp.chk('[6] y se reporta como limite_diario',
      (r->'servicios'->0->'motivos_descarte'->>'limite_diario')::int >= 1,
      (r->'servicios'->0->'motivos_descarte')::text);
  ELSE
    PERFORM pg_temp.chk('[6] daily_limit NO SE PUDO PROBAR (fallo el setup)', false);
  END IF;

  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);
  PERFORM pg_temp.chk('[6] agenda_horaria es SIEMPRE no_evaluada en V1',
    r->>'agenda_horaria' = 'no_evaluada'
    AND r->'servicios'->0->>'agenda_horaria' = 'no_evaluada', r::text);

  PERFORM pg_temp.chk('[6] time_overlap NO se evalua: no aparece en ningun motivo',
    NOT (r::text LIKE '%time_overlap%'), r::text);

  PERFORM pg_temp.chk('[6] agenda_fecha del candidato es compatible',
    r->'servicios'->0->'sugerido'->>'agenda_fecha' = 'compatible', r::text);

  -- la funcion de rango ocupado no participa del camino V1
  SELECT count(*) INTO v_n FROM pg_proc
   WHERE oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)')
     AND prosrc LIKE '%make\_busy\_range%';
  PERFORM pg_temp.chk('[6] el cuerpo NO invoca la funcion de rango ocupado', v_n = 0);

  -- ═════════════════════════════════════════════════════════════════════
  -- [7] PRECIO, min_hours Y category_details
  -- ═════════════════════════════════════════════════════════════════════
  r := pg_temp.llamar(v_cliente, v_ev_mun, '[{"categoria":"grupo","duration_hours":3}]'::jsonb);

  PERFORM pg_temp.chk('[7] price_from NULL no excluye: el grupo sin precio es el sugerido',
    r->'servicios'->0->'sugerido'->>'group_id' = v_g_mun::text, r::text);

  PERFORM pg_temp.chk('[7] price_from NULL se etiqueta por_cotizar, NO como 0',
    r->'servicios'->0->'sugerido'->'price_from' = 'null'::jsonb
    AND r->'servicios'->0->'sugerido'->>'etiqueta_precio' = 'por_cotizar',
    (r->'servicios'->0->'sugerido')::text);

  PERFORM pg_temp.chk('[7] el estimado no inventa precio: desde_conocido = 0 y es_referencia',
    (r->'estimado'->>'desde_conocido')::numeric = 0
    AND r->'estimado'->>'es_referencia' = 'true', (r->'estimado')::text);

  PERFORM pg_temp.chk('[7] price_from faltante se reporta en datos_faltantes',
    r->'servicios'->0->'sugerido'->'datos_faltantes' @> '["price_from"]'::jsonb,
    (r->'servicios'->0->'sugerido'->'datos_faltantes')::text);

  -- min_hours = 6 en g_est y se pide 3: aviso, NO exclusion
  PERFORM pg_temp.chk('[7] min_hours NO excluye: el grupo con min_hours 6 sigue presente con 3 h',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_est::text),
    (r->'servicios'->0->'alternativas')::text);

  PERFORM pg_temp.chk('[7] min_hours produce un AVISO en ese candidato',
    EXISTS (SELECT 1 FROM jsonb_array_elements(r->'servicios'->0->'alternativas') a
             WHERE a->>'group_id' = v_g_est::text
               AND (a->'avisos')::text LIKE '%minimo de 6%'),
    (r->'servicios'->0->'alternativas')::text);

  -- category_details no altera nada
  r := pg_temp.llamar(v_cliente, v_ev_mun,
         '[{"categoria":"grupo","duration_hours":3,"category_details":{"lo_que_sea":"x","otra":["a","b"]}}]'::jsonb);
  PERFORM pg_temp.chk('[7] category_details no excluye a nadie: mismo numero de candidatos',
    (r->'servicios'->0->>'candidatos_totales')::int =
    (SELECT (pg_temp.llamar(v_cliente, v_ev_mun,
              '[{"categoria":"grupo","duration_hours":3}]'::jsonb)
             ->'servicios'->0->>'candidatos_totales')::int), r::text);

  PERFORM pg_temp.chk('[7] category_details no altera el ranking: mismo sugerido',
    r->'servicios'->0->'sugerido'->>'group_id' = v_g_mun::text, r::text);

  PERFORM pg_temp.chk('[7] category_details viaja de vuelta tal cual (informativo)',
    r->'servicios'->0->'category_details'->>'lo_que_sea' = 'x', r::text);

  PERFORM pg_temp.chk('[7] ningun candidato trae score de preferencias',
    NOT (r::text LIKE '%score_preferencias%'), r::text);

  -- ═════════════════════════════════════════════════════════════════════
  -- [8] NO ESCRIBE NADA
  -- ═════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk('[8] no creo party_proposals',
    (SELECT count(*) FROM public.party_proposals) = v_pp_antes);
  PERFORM pg_temp.chk('[8] no creo party_proposal_items',
    (SELECT count(*) FROM public.party_proposal_items) = v_ppi_antes);
  PERFORM pg_temp.chk('[8] no creo quotes',
    (SELECT count(*) FROM public.quotes) = v_q_antes);
  v_res_creadas := CASE WHEN v_limite_ok THEN 2 ELSE 0 END;
  PERFORM pg_temp.chk('[8] no creo reservaciones mas alla de las sinteticas',
    (SELECT count(*) FROM public.reservations) = v_res_antes + v_res_creadas,
    'esperadas ' || (v_res_antes + v_res_creadas)::text);
  PERFORM pg_temp.chk('[8] no creo eventos mas alla de los 3 sinteticos',
    (SELECT count(*) FROM public.events) = v_ev_antes + 3);
  PERFORM pg_temp.chk('[8] no creo grupos mas alla de los 6 sinteticos',
    (SELECT count(*) FROM public.groups) = v_g_antes + 6);
  PERFORM pg_temp.chk('[8] no movio dinero: wallet_transactions sin cambios',
    (SELECT count(*) FROM public.wallet_transactions) = v_wtx_antes);

  -- ═════════════════════════════════════════════════════════════════════
  -- [9] ACL Y FORMA DE LA FUNCION
  -- ═════════════════════════════════════════════════════════════════════
  PERFORM pg_temp.chk('[9] anon NO puede ejecutarla',
    NOT has_function_privilege('anon', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE'));
  PERFORM pg_temp.chk('[9] authenticated y service_role SI pueden',
    has_function_privilege('authenticated', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE'));

  SELECT count(*) INTO v_n FROM pg_proc
   WHERE oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)')
     AND prosecdef AND provolatile = 'v' AND prorettype = 'jsonb'::regtype;
  PERFORM pg_temp.chk('[9] SECURITY DEFINER + VOLATILE + jsonb', v_n = 1);

  SELECT count(*) INTO v_n FROM pg_proc p, unnest(p.proconfig) c
   WHERE p.oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)')
     AND c LIKE 'search_path=%' AND c LIKE '%pg_catalog%' AND c LIKE '%public%';
  PERFORM pg_temp.chk('[9] search_path = pg_catalog, public', v_n >= 1);

  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  PERFORM pg_temp.chk('[9] canario: TRUNCATE anon/auth sigue en 0', v_n = 0);

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  PERFORM pg_temp.chk('[9] canario: 0 tablas sin RLS', v_n = 0);
END
$todo$;

-- ───────────────────────────────────────────────────────────────────────────
-- RESULTADO
-- ───────────────────────────────────────────────────────────────────────────
SELECT n, CASE WHEN ok THEN 'PASS' ELSE 'FAIL' END AS r, nombre,
       CASE WHEN ok THEN '' ELSE left(coalesce(detalle,''), 400) END AS detalle
FROM _r739 ORDER BY n;

SELECT count(*) FILTER (WHERE ok)       AS pass,
       count(*) FILTER (WHERE NOT ok)   AS fail,
       count(*)                          AS total
FROM _r739;

DO $fin$
DECLARE v_fail int;
BEGIN
  SELECT count(*) INTO v_fail FROM _r739 WHERE NOT ok;
  IF v_fail > 0 THEN
    RAISE WARNING 'sql/739: % aserciones FALLARON. Revisa el listado de arriba antes de aplicar nada.', v_fail;
  ELSE
    RAISE NOTICE 'sql/739: TODAS las aserciones pasaron.';
  END IF;
END
$fin$;

ROLLBACK;
