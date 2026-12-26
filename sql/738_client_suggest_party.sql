-- ═══════════════════════════════════════════════════════════════════════════
-- sql/738 — ARMA MI FIESTA · ETAPA 2: generador READ-ONLY  (v2)
-- ═══════════════════════════════════════════════════════════════════════════
-- Crea UNA funcion: client_suggest_party(uuid, jsonb, text).
--
-- NO ESCRIBE NADA. No crea propuestas ni items, no crea quotes, no notifica,
-- no cobra, no crea reservas, no modifica events, groups, wallets ni Express.
-- Es un "¿a quien me propondrias?" y se puede llamar mil veces sin efecto.
--
-- ── POR QUE v2 ─────────────────────────────────────────────────────────────
-- La v1 de este archivo nunca se aplico. La auditoria read-only de produccion
-- del 2026-10-05 encontro tres cosas que obligaban a rediseniarla:
--
--  1. UBICACION FAIL-OPEN. La v1 comparaba
--       lower(btrim(COALESCE(g.city,''))) = lower(btrim(COALESCE(ev.mun,'')))
--     Con los datos REALES (0 de 3 eventos tienen event_municipio y 1 de 17
--     grupos no tiene city) esa comparacion se INVIERTE: '' = '' hace que el
--     unico grupo sin ciudad pase el filtro y los 16 que si tienen ciudad se
--     descarten. Es la misma familia del bug de .includes() que se corrigio
--     en el Explorador. En v2 una cadena vacia NUNCA empata.
--
--  2. DURACION GLOBAL. La v1 aceptaba p_duration_hours como valor de toda la
--     fiesta. La decision de producto es duracion POR SERVICIO (terraza 8 h,
--     grupo 3 h, fotografo 5 h). El parametro global desaparece: no hay
--     herencia, no hay default, y no se deriva de events.end_time (que ademas
--     esta NULL en los 3 eventos reales).
--
--  3. category_details SIN DATOS. En produccion los 17 proveedores tienen
--     category_details = '{}' y las 14 claves relevantes tienen 0 ocurrencias.
--     Las 5 categorias que si tienen preferencias (comida, espectaculo, renta,
--     fotografos, terraza) tienen 0 proveedores. Filtrar o rankear con eso
--     devolveria cero candidatos. Se conserva como informacion del cliente que
--     viajara a la cotizacion, y NO participa en filtros ni en ranking.
--
-- ── DISPONIBILIDAD EN V1 ───────────────────────────────────────────────────
-- Mientras no exista hora de inicio por servicio, esta funcion NO evalua
-- traslape horario y NO construye ningun rango de ocupacion. Llama a
-- can_schedule(group_id, event_date, NULL, NULL): leyendo su cuerpo (sql/523),
-- el chequeo de traslape esta guardado por `IF p_range IS NOT NULL`, asi que
-- pasar NULL lo salta por completo y la funcion evalua UNICAMENTE el bloqueo
-- manual del dia y el limite de 2 eventos por dia. Esa es la separacion exacta
-- que se pidio, y se consigue SIN modificar can_schedule.
--
-- Consecuencia buscada: la funcion de rango ocupado (con su COALESCE a 3 horas
-- y su COALESCE a las 17:00) NO participa del camino V1, asi que los dos
-- defaults silenciosos no pueden actuar. Una postcondicion lo comprueba.
--
-- agenda_fecha   -> compatible | dia_bloqueado | limite_diario
-- agenda_horaria -> no_evaluada   (SIEMPRE en V1)
--
-- "agenda_fecha: compatible" NO significa "proveedor completamente
-- disponible". Significa unicamente que ese dia no esta bloqueado y que no ha
-- llegado a su limite diario.
--
-- ── DECISIONES QUE SE CONSERVAN DE LA v1 ───────────────────────────────────
--  · `events` es la FUENTE CANONICA: fecha, hora, municipio, estado,
--    invitados y presupuesto se LEEN de ahi, nunca por parametro.
--  · `min_hours` es SOLO AVISO, nunca filtro. Hoy 11 de 17 lo tienen y
--    ninguna funcion del esquema lo aplica.
--  · `price_from` NULL = "por cotizar". NUNCA excluye y NUNCA se convierte en
--    $0. Hoy solo 1 de 17 lo tiene.
--  · Catalogo incompleto = DESCONOCIDO, no incompatible. Baja el ranking y se
--    reporta en `datos_faltantes`.
--  · Capacidad NULL nunca excluye. Filtro duro SOLO en `terraza`, con la
--    fuente de sql/720: COALESCE(capacity_max, (category_details->>'capacity'))
--    Nota: capacity_max esta en 0 de 17 hoy, asi que es inerte.
--  · El pais se resuelve estado -> states -> countries. NUNCA
--    country_code_of(event_estado): esa funcion espera el nombre de un PAIS y
--    con 'Jalisco' devuelve 'JA'.
--  · Cross-border consistente con `guard_cross_border_quote`.
--  · 1 sugerido + hasta 4 alternativas por servicio.
--  · Categoria sin proveedores compatibles -> 'sin_opcion'. NO se sustituye la
--    categoria, el genero ni las preferencias en silencio. Una categoria con
--    CERO proveedores en el catalogo es exactamente este caso y es correcto.
--  · El presupuesto es REFERENCIA. No se inventan precios.
--  · `slot_no` viaja en la entrada y en la salida, aunque V1 use siempre 1.
--
-- ── CATALOGO DE CATEGORIAS: CONJUNTO CERRADO, FAIL-CLOSED ──────────────────
-- Las 11 claves canonicas estan escritas explicitamente en el cuerpo. NO se
-- descubren por introspeccion de pg_get_functiondef (se probo y se descarto:
-- era fragil a un reformateo de genre_category_key_exact) y NO se crea tabla
-- nueva. No existe ningun camino en el que la validacion se desactive:
-- cualquier categoria fuera de la lista es `categoria_invalida`, siempre.
--
-- El riesgo que queda es DRIFT: que alguien agregue una categoria al mapeo de
-- sql/688 y olvide esta lista. Eso lo vigila sql/739 con una prueba dedicada
-- que compara las 11 claves contra el comportamiento real de
-- genre_category_key_exact; si hay drift la prueba FALLA, y la respuesta
-- correcta es actualizar la lista, nunca desactivar la validacion.
--
-- El genero se valida contra la fuente de backend existente:
-- genre_category_key(genero) debe coincidir con la categoria pedida.
--
-- ── SEMANTICA DE UBICACION: NO SE AFIRMA COBERTURA SIN EVIDENCIA ───────────
--   match_ubicacion = 'municipio'    -> la ciudad propia del proveedor
--   match_ubicacion = 'service_city' -> el proveedor DECLARO ese municipio
--   match_ubicacion = 'estado'       -> solo esta en el mismo estado
-- Los dos primeros son cobertura CONFIRMADA (cobertura_confirmada = true). El
-- tercero NO lo es: no hay ningun dato que diga que viaja a ese municipio, asi
-- que se etiqueta "Cobertura en tu municipio por confirmar", rankea DEBAJO de
-- los dos primeros, y sigue apareciendo solo como alternativa secundaria.
-- Cuando el evento solo trae estado, ubicacion_precision = 'estado' significa
-- busqueda APROXIMADA, no cobertura confirmada, y ningun candidato puede
-- marcarse como confirmado en ese modo.
--
-- VOLATILE a proposito: `can_schedule` es VOLATILE, asi que esta funcion no
-- puede declararse STABLE. No escribe nada de todos modos.
--
-- ROLLBACK: sql/738_client_suggest_party_ROLLBACK.sql
-- PRUEBAS : sql/739_client_suggest_party_tests.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

-- ───────────────────────────────────────────────────────────────────────────
-- PASO 0 — PREFLIGHT
-- ───────────────────────────────────────────────────────────────────────────
DO $p0$
BEGIN
  IF to_regprocedure('public.client_suggest_party(uuid,jsonb,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'client_suggest_party(uuid,jsonb,text) ya existe. sql/738 no se reaplica. Abortando.';
  END IF;
  -- la firma vieja de la v1 nunca se aplico; si apareciera, hay que decidir
  -- a mano cual se queda en vez de dejar dos sobrecargas vivas
  IF to_regprocedure('public.client_suggest_party(uuid,jsonb,integer)') IS NOT NULL THEN
    RAISE EXCEPTION 'Existe la firma vieja (uuid,jsonb,integer). Dos sobrecargas serian ambiguas. Abortando.';
  END IF;

  IF to_regprocedure('public.can_schedule(uuid,date,tstzrange,uuid)') IS NULL
     OR to_regprocedure('public.genre_matches(text,text)') IS NULL
     OR to_regprocedure('public.genre_category_key(text)') IS NULL
     OR to_regprocedure('public.genre_category_key_exact(text)') IS NULL
     OR to_regprocedure('public.tz_for_event(text,text)') IS NULL THEN
    RAISE EXCEPTION 'Falta can_schedule / genre_matches / genre_category_key / genre_category_key_exact / tz_for_event. Abortando.';
  END IF;

  IF to_regclass('public.party_proposal_items') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema='public' AND table_name='party_proposal_items'
                       AND column_name='slot_no') THEN
    RAISE EXCEPTION 'Faltan sql/734 o sql/736 (slot_no). Abortando.';
  END IF;

  RAISE NOTICE 'PASO 0 OK — firma libre y dependencias presentes';
END
$p0$;


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 1 — LA FUNCION
-- ───────────────────────────────────────────────────────────────────────────
CREATE FUNCTION public.client_suggest_party(
  p_event_id  uuid,
  p_servicios jsonb,
  p_mode      text DEFAULT 'strict'
) RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, public
AS $fn$
DECLARE
  v_uid         uuid := auth.uid();
  v_mode        text;
  v_ev          RECORD;
  v_permitido   boolean;
  v_mun         text;
  v_est         text;
  v_precision   text;
  v_pais        text;
  v_tz          text;
  v_cats        text[];
  v_srv         jsonb;
  v_ord         int := 0;
  v_cat         text;
  v_gen         text;
  v_slot        int;
  v_dur         int;
  v_det         jsonb;
  v_ident       text;
  v_idents      text[] := '{}';
  v_prefijos    text[] := '{}';
  v_sin_dur     jsonb  := '[]'::jsonb;
  v_out         jsonb  := '[]'::jsonb;
  v_cands       jsonb;
  v_desc        jsonb;
  v_n_cand      int;
  v_avisos      text[] := '{}';
  v_desde       numeric := 0;
  v_por_cotiz   int := 0;
BEGIN
  -- ── 1. MODO ─────────────────────────────────────────────────────────────
  v_mode := lower(btrim(coalesce(p_mode, 'strict')));
  IF v_mode NOT IN ('draft', 'strict') THEN
    RETURN jsonb_build_object('ok', false, 'error', 'modo_invalido',
      'detalle', 'p_mode solo admite draft o strict');
  END IF;

  -- ── 2. AUTORIZACION FAIL-CLOSED ─────────────────────────────────────────
  SELECT e.* INTO v_ev FROM public.events e WHERE e.id = p_event_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'event_not_found');
  END IF;

  v_permitido := (v_ev.client_id = v_uid);
  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_owner');
  END IF;

  -- ── 3. PAYLOAD ──────────────────────────────────────────────────────────
  IF p_servicios IS NULL OR jsonb_typeof(p_servicios) <> 'array'
     OR jsonb_array_length(p_servicios) = 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'servicios_requeridos',
      'detalle', 'p_servicios debe ser un arreglo JSON con al menos un servicio');
  END IF;

  IF jsonb_array_length(p_servicios) > 12 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'demasiados_servicios',
      'recibidos', jsonb_array_length(p_servicios), 'maximo', 12);
  END IF;

  IF pg_column_size(p_servicios) > 65536 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'payload_demasiado_grande',
      'bytes', pg_column_size(p_servicios), 'maximo', 65536);
  END IF;

  -- ── 4. UBICACION FAIL-CLOSED ────────────────────────────────────────────
  -- Una cadena vacia nunca es una coincidencia. NULLIF(btrim(...),'') convierte
  -- tanto NULL como '' y como '   ' en NULL, de una sola vez.
  v_mun := nullif(btrim(coalesce(v_ev.event_municipio, '')), '');
  v_est := nullif(btrim(coalesce(v_ev.event_estado, '')), '');

  IF v_mun IS NULL AND v_est IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'ubicacion_requerida',
      'detalle', 'El evento no tiene municipio ni estado. Sin ubicacion no se sugiere ningun proveedor.',
      'event_id', v_ev.id);
  END IF;

  IF v_mun IS NOT NULL THEN
    v_precision := 'municipio';
  ELSE
    v_precision := 'estado';
    -- busqueda APROXIMADA: sin municipio no hay forma de confirmar cobertura
    -- El ::text NO es decorativo: sin el, el literal es `unknown` y PostgreSQL
    -- resuelve `||` como anyarray||anyarray, intenta leer la cadena como un
    -- literal de arreglo y falla con 22P02. Lo detecto sql/739.
    v_avisos := v_avisos ||
      'Falta el municipio del evento: la busqueda es aproximada, a nivel estatal, y la cobertura de cada proveedor queda por confirmar.'::text;
  END IF;

  -- ── 5. CONTEXTO DEL EVENTO ──────────────────────────────────────────────
  SELECT c.name INTO v_pais
    FROM public.states s
    JOIN public.countries c ON c.id = s.country_id
   WHERE lower(btrim(s.name)) = lower(coalesce(v_est, ''))
     AND coalesce(v_est, '') <> ''
   LIMIT 1;
  v_pais := coalesce(v_pais, 'México');
  v_tz   := public.tz_for_event(v_ev.event_estado, v_pais);

  IF v_ev.event_time IS NULL THEN
    -- mismo ::text obligatorio que arriba. Esta rama es hoy inalcanzable
    -- (events.event_time es NOT NULL) pero la guarda se conserva.
    v_avisos := v_avisos ||
      'El evento no tiene hora de inicio. No se asume ninguna y la agenda horaria queda sin evaluar.'::text;
  END IF;

  -- ── 6. CATALOGO DE CATEGORIAS: conjunto CERRADO y FAIL-CLOSED ───────────
  -- Las 11 claves canonicas, explicitas. No hay introspeccion, no hay tabla
  -- nueva y NO hay camino en el que la validacion se desactive: cualquier
  -- cosa fuera de esta lista es categoria_invalida, siempre.
  -- La correspondencia de esta lista con el comportamiento real de
  -- genre_category_key_exact la vigila sql/739 con una prueba de drift.
  v_cats := ARRAY['grupo', 'comida', 'espectaculo', 'comediante', 'mc',
                  'solista', 'dj', 'luzSonido', 'renta', 'fotografos',
                  'terraza'];

  -- ── 7. VALIDACION POR SERVICIO (sin tocar groups todavia) ───────────────
  FOR v_srv IN SELECT value FROM jsonb_array_elements(p_servicios) LOOP
    v_ord := v_ord + 1;

    IF jsonb_typeof(v_srv) <> 'object' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'servicio_invalido',
        'posicion', v_ord, 'detalle', 'Cada servicio debe ser un objeto JSON');
    END IF;

    v_cat := btrim(coalesce(v_srv->>'categoria', ''));
    v_gen := nullif(btrim(coalesce(v_srv->>'genero', '')), '');

    IF v_cat = '' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'categoria_requerida', 'posicion', v_ord);
    END IF;

    -- fail-closed: sin excepciones y sin camino de omision
    IF NOT (v_cat = ANY(v_cats)) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'categoria_invalida',
        'posicion', v_ord, 'categoria', v_cat,
        'categorias_validas', to_jsonb(v_cats));
    END IF;

    -- el genero tiene que pertenecer a la categoria pedida, segun la MISMA
    -- fuente de backend que usa el resto del esquema
    IF v_gen IS NOT NULL AND public.genre_category_key(v_gen) IS DISTINCT FROM v_cat THEN
      RETURN jsonb_build_object('ok', false, 'error', 'genero_invalido',
        'posicion', v_ord, 'categoria', v_cat, 'genero', v_gen);
    END IF;

    -- slot_no: numero ENTERO. 1.5 se rechaza, no se redondea.
    IF (v_srv ? 'slot_no') AND jsonb_typeof(v_srv->'slot_no') NOT IN ('number', 'null') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'slot_no_invalido',
        'posicion', v_ord, 'detalle', 'slot_no debe ser un numero entero');
    END IF;
    IF (v_srv->>'slot_no') IS NOT NULL
       AND (v_srv->>'slot_no')::numeric <> trunc((v_srv->>'slot_no')::numeric) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'slot_no_invalido',
        'posicion', v_ord, 'slot_no', v_srv->>'slot_no',
        'detalle', 'slot_no debe ser entero');
    END IF;
    v_slot := coalesce((v_srv->>'slot_no')::numeric::int, 1);
    IF v_slot < 1 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'slot_no_invalido',
        'posicion', v_ord, 'slot_no', v_slot);
    END IF;

    -- category_details: objeto, y nada mas. Informativo.
    IF (v_srv ? 'category_details')
       AND jsonb_typeof(v_srv->'category_details') NOT IN ('object', 'null') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'category_details_invalido',
        'posicion', v_ord, 'tipo_recibido', jsonb_typeof(v_srv->'category_details'));
    END IF;

    -- start_time: aceptado en el contrato, no soportado todavia
    IF (v_srv ? 'start_time') AND jsonb_typeof(v_srv->'start_time') <> 'null' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'start_time_no_soportado',
        'posicion', v_ord,
        'detalle', 'El horario por servicio todavia no existe. Envia start_time nulo o no lo envies.');
    END IF;

    -- duracion: si viene, entero 3..12. Si no viene, se registra.
    IF (v_srv ? 'duration_hours') AND jsonb_typeof(v_srv->'duration_hours') NOT IN ('number', 'null') THEN
      RETURN jsonb_build_object('ok', false, 'error', 'duracion_invalida',
        'posicion', v_ord, 'detalle', 'duration_hours debe ser un numero entero');
    END IF;
    -- entero estricto: 3.5 se RECHAZA, no se redondea a 4 en silencio
    IF (v_srv->>'duration_hours') IS NOT NULL
       AND (v_srv->>'duration_hours')::numeric <> trunc((v_srv->>'duration_hours')::numeric) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'duracion_invalida',
        'posicion', v_ord, 'duration_hours', v_srv->>'duration_hours',
        'detalle', 'duration_hours debe ser un entero de horas, sin fracciones');
    END IF;
    v_dur := (v_srv->>'duration_hours')::numeric::int;
    IF v_dur IS NOT NULL AND (v_dur < 3 OR v_dur > 12) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'duracion_invalida',
        'posicion', v_ord, 'duration_hours', v_dur, 'minimo', 3, 'maximo', 12);
    END IF;
    IF v_dur IS NULL THEN
      v_sin_dur := v_sin_dur || jsonb_build_object(
        'categoria', v_cat, 'genero', v_gen, 'slot_no', v_slot);
    END IF;

    -- identidad activa de sql/736: (categoria, COALESCE(genero,''), slot_no)
    v_ident := v_cat || '|' || coalesce(v_gen, '') || '|' || v_slot::text;
    IF v_ident = ANY(v_idents) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'servicio_duplicado',
        'posicion', v_ord, 'categoria', v_cat, 'genero', v_gen, 'slot_no', v_slot);
    END IF;
    v_idents := v_idents || v_ident;

    -- maximo 4 slots por (categoria, genero)
    v_prefijos := v_prefijos || (v_cat || '|' || coalesce(v_gen, ''));
    IF (SELECT count(*) FROM unnest(v_prefijos) x
         WHERE x = v_cat || '|' || coalesce(v_gen, '')) > 4 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'demasiados_slots',
        'categoria', v_cat, 'genero', v_gen, 'maximo', 4);
    END IF;
  END LOOP;

  -- ── 8. MODO STRICT: la duracion es obligatoria ──────────────────────────
  IF v_mode = 'strict' AND jsonb_array_length(v_sin_dur) > 0 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'duracion_requerida',
      'servicios_sin_duracion', v_sin_dur,
      'detalle', 'Cada servicio necesita su propia duration_hours entre 3 y 12. No se asume ninguna duracion por omision ni se hereda del evento.');
  END IF;

  -- ── 9. CANDIDATOS, UN SERVICIO A LA VEZ ─────────────────────────────────
  v_ord := 0;
  FOR v_srv IN SELECT value FROM jsonb_array_elements(p_servicios) LOOP
    v_ord  := v_ord + 1;
    v_cat  := btrim(coalesce(v_srv->>'categoria', ''));
    v_gen  := nullif(btrim(coalesce(v_srv->>'genero', '')), '');
    v_slot := coalesce((v_srv->>'slot_no')::int, 1);
    v_dur  := (v_srv->>'duration_hours')::numeric::int;
    v_det  := CASE WHEN jsonb_typeof(coalesce(v_srv->'category_details', '{}'::jsonb)) = 'object'
                   THEN coalesce(v_srv->'category_details', '{}'::jsonb)
                   ELSE '{}'::jsonb END;

    -- draft + sin duracion: se identifica y no se evalua agenda ni candidatos
    IF v_dur IS NULL THEN
      v_out := v_out || jsonb_build_object(
        'categoria', v_cat, 'genero', v_gen, 'slot_no', v_slot,
        'duration_hours', NULL, 'duration_origen', 'ninguna',
        'category_details', v_det,
        'estado', 'duracion_pendiente',
        'agenda_fecha', NULL, 'agenda_horaria', 'no_evaluada',
        'mensaje', 'Falta decidir cuantas horas quieres este servicio.',
        'sugerido', NULL, 'alternativas', '[]'::jsonb,
        'candidatos_totales', 0, 'descartados', 0,
        'motivos_descarte', '{}'::jsonb, 'avisos', '[]'::jsonb);
      CONTINUE;
    END IF;

    WITH base AS (
      SELECT g.*,
             coalesce(g.capacity_max, (g.category_details->>'capacity')::int) AS cap_canonica,
             (g.is_active AND g.suspended_at IS NULL)                  AS f_activo,
             (coalesce(g.availability, 'available') = 'available')      AS f_disponible,
             (CASE WHEN v_gen IS NOT NULL
                   THEN public.genre_matches(g.genre, v_gen)
                   ELSE public.genre_category_key(g.genre) = v_cat END) AS f_categoria,
             -- UBICACION FAIL-CLOSED: ningun lado vacio empata nunca.
             (CASE
                WHEN v_mun IS NOT NULL THEN
                  (   (btrim(coalesce(g.city, '')) <> ''
                       AND lower(btrim(g.city)) = lower(v_mun))
                   OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(
                                     CASE WHEN jsonb_typeof(g.service_cities) = 'array'
                                          THEN g.service_cities ELSE '[]'::jsonb END) sc
                               WHERE btrim(sc) <> ''
                                 AND lower(btrim(sc)) = lower(v_mun))
                   OR (v_est IS NOT NULL
                       AND btrim(coalesce(g.state, '')) <> ''
                       AND lower(btrim(g.state)) = lower(v_est)))
                ELSE
                  (btrim(coalesce(g.state, '')) <> ''
                   AND lower(btrim(g.state)) = lower(v_est))
              END)                                                     AS f_ubicacion,
             -- de que forma empato, para el ranking y para el reporte
             (CASE
                WHEN v_mun IS NOT NULL
                     AND btrim(coalesce(g.city, '')) <> ''
                     AND lower(btrim(g.city)) = lower(v_mun)            THEN 'municipio'
                WHEN v_mun IS NOT NULL
                     AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(
                                        CASE WHEN jsonb_typeof(g.service_cities) = 'array'
                                             THEN g.service_cities ELSE '[]'::jsonb END) sc
                                  WHERE btrim(sc) <> ''
                                    AND lower(btrim(sc)) = lower(v_mun)) THEN 'service_city'
                WHEN btrim(coalesce(g.state, '')) <> '' AND v_est IS NOT NULL
                     AND lower(btrim(g.state)) = lower(v_est)           THEN 'estado'
                ELSE NULL
              END)                                                     AS match_ubicacion,
             (coalesce(g.country, v_pais) = v_pais OR coalesce(g.has_work_visa, false))
                                                                        AS f_cross_border,
             (v_cat <> 'terraza'
              OR coalesce(g.capacity_max, (g.category_details->>'capacity')::int) IS NULL
              OR coalesce(g.capacity_max, (g.category_details->>'capacity')::int)
                 >= coalesce(v_ev.guest_count, 0))                      AS f_capacidad
        FROM public.groups g
    ),
    conagenda AS (
      SELECT b.*,
             CASE WHEN b.f_activo AND b.f_disponible AND b.f_categoria
                       AND b.f_ubicacion AND b.f_cross_border AND b.f_capacidad
                  -- rango NULL a proposito: solo dia bloqueado y limite diario
                  THEN public.can_schedule(b.id, v_ev.event_date, NULL, NULL)
                  ELSE 'no_evaluado' END AS agenda
        FROM base b
    ),
    clasificado AS (
      SELECT c.*,
             (c.f_activo AND c.f_disponible AND c.f_categoria AND c.f_ubicacion
              AND c.f_cross_border AND c.f_capacidad AND c.agenda IS NULL) AS es_candidato,
             CASE WHEN NOT c.f_activo       THEN 'inactivo_o_suspendido'
                  WHEN NOT c.f_disponible   THEN 'no_disponible'
                  WHEN NOT c.f_categoria    THEN 'categoria_o_genero_incompatible'
                  WHEN NOT c.f_ubicacion    THEN 'fuera_de_zona'
                  WHEN NOT c.f_cross_border THEN 'otro_pais_sin_visa'
                  WHEN NOT c.f_capacidad    THEN 'capacidad_insuficiente'
                  WHEN c.agenda = 'date_blocked' THEN 'dia_bloqueado'
                  WHEN c.agenda = 'daily_limit'  THEN 'limite_diario'
                  WHEN c.agenda IS NOT NULL      THEN c.agenda
                  ELSE NULL END AS motivo
        FROM conagenda c
    ),
    ordenado AS (
      SELECT cl.*,
             row_number() OVER (
               -- cobertura CONFIRMADA primero (ciudad propia, luego municipio
               -- declarado en service_cities); el mismo estado va al final,
               -- porque ahi no hay evidencia de que cubra ese municipio.
               ORDER BY (CASE cl.match_ubicacion
                           WHEN 'municipio'    THEN 0
                           WHEN 'service_city' THEN 1
                           WHEN 'estado'       THEN 2
                           ELSE 3 END) ASC,
                        cl.is_verified DESC,
                        (coalesce(cl.total_reviews, 0) > 0) DESC,
                        coalesce(cl.rating, 0) DESC,
                        (cl.price_from IS NOT NULL) DESC,
                        (cl.min_hours IS NOT NULL) DESC,
                        cl.id ASC) AS pos
        FROM clasificado cl
       WHERE cl.es_candidato
    )
    SELECT
      (SELECT jsonb_agg(jsonb_build_object(
                'group_id',        o.id,
                'nombre',          o.name,
                'genero',          o.genre,
                'ciudad',          o.city,
                'estado',          o.state,
                'foto',            o.profile_image,
                'is_verified',     o.is_verified,
                'rating',          CASE WHEN coalesce(o.total_reviews, 0) > 0 THEN o.rating ELSE NULL END,
                'total_reviews',   coalesce(o.total_reviews, 0),
                'concierge',       o.concierge_mode,
                'match_ubicacion', o.match_ubicacion,
                -- true SOLO cuando hay evidencia real de cobertura: la ciudad
                -- propia del proveedor, o el municipio declarado por el en
                -- service_cities. 'estado' NO es evidencia de cobertura.
                'cobertura_confirmada', (o.match_ubicacion IN ('municipio', 'service_city')),
                -- PRECIO: nunca inventado. NULL = por cotizar, jamas 0.
                'price_from',      o.price_from,
                'etiqueta_precio', CASE WHEN o.price_from IS NOT NULL THEN 'desde' ELSE 'por_cotizar' END,
                'min_hours',       o.min_hours,
                'included_hours',  o.included_hours,
                'capacidad',       o.cap_canonica,
                'alcance_sonido',  o.sound_capacity_max,
                'agenda_fecha',    'compatible',
                'agenda_horaria',  'no_evaluada',
                'datos_faltantes', (
                   SELECT coalesce(jsonb_agg(x), '[]'::jsonb) FROM (
                     SELECT 'price_from' AS x        WHERE o.price_from IS NULL
                     UNION ALL SELECT 'min_hours'      WHERE o.min_hours IS NULL
                     UNION ALL SELECT 'included_hours' WHERE o.included_hours IS NULL
                     UNION ALL SELECT 'capacidad'      WHERE o.cap_canonica IS NULL
                     UNION ALL SELECT 'sin_resenas'    WHERE coalesce(o.total_reviews, 0) = 0
                   ) f),
                -- min_hours es SOLO AVISO
                'avisos', (
                   SELECT coalesce(jsonb_agg(a), '[]'::jsonb) FROM (
                     SELECT format('Este proveedor indica un minimo de %s horas.', o.min_hours) AS a
                      WHERE o.min_hours IS NOT NULL AND v_dur < o.min_hours
                     UNION ALL
                     -- NO se afirma cobertura: no hay dato que la respalde
                     SELECT 'Proveedor del mismo estado. Cobertura en tu municipio por confirmar.'
                      WHERE o.match_ubicacion = 'estado'
                   ) av)
              ) ORDER BY o.pos)
       FROM ordenado o WHERE o.pos <= 5),
      (SELECT count(*) FROM ordenado),
      (SELECT coalesce(jsonb_object_agg(m.motivo, m.n), '{}'::jsonb)
         FROM (SELECT motivo, count(*) AS n FROM clasificado
                WHERE NOT es_candidato AND motivo IS NOT NULL
                GROUP BY motivo) m)
    INTO v_cands, v_n_cand, v_desc;

    IF coalesce(v_n_cand, 0) = 0 THEN
      v_out := v_out || jsonb_build_object(
        'categoria', v_cat, 'genero', v_gen, 'slot_no', v_slot,
        'duration_hours', v_dur, 'duration_origen', 'servicio',
        'category_details', v_det,
        'estado', 'sin_opcion',
        'agenda_fecha', NULL, 'agenda_horaria', 'no_evaluada',
        'mensaje', 'Aun no encontramos una opcion para este servicio.',
        'sugerido', NULL, 'alternativas', '[]'::jsonb,
        'candidatos_totales', 0,
        'descartados', (SELECT coalesce(sum(value::int), 0) FROM jsonb_each_text(v_desc)),
        'motivos_descarte', v_desc, 'avisos', '[]'::jsonb);
    ELSE
      v_out := v_out || jsonb_build_object(
        'categoria', v_cat, 'genero', v_gen, 'slot_no', v_slot,
        'duration_hours', v_dur, 'duration_origen', 'servicio',
        'category_details', v_det,
        'estado', 'con_opciones',
        'agenda_fecha', 'compatible', 'agenda_horaria', 'no_evaluada',
        'sugerido', v_cands->0,
        'alternativas', coalesce(jsonb_path_query_array(v_cands, '$[1 to last]'), '[]'::jsonb),
        'candidatos_totales', v_n_cand,
        'descartados', (SELECT coalesce(sum(value::int), 0) FROM jsonb_each_text(v_desc)),
        'motivos_descarte', v_desc, 'avisos', '[]'::jsonb);

      IF (v_cands->0->>'price_from') IS NOT NULL THEN
        v_desde := v_desde + (v_cands->0->>'price_from')::numeric;
      ELSE
        v_por_cotiz := v_por_cotiz + 1;
      END IF;
    END IF;
  END LOOP;

  -- ── 10. RESULTADO ───────────────────────────────────────────────────────
  RETURN jsonb_build_object(
    'ok', true,
    'mode', v_mode,
    'evento', jsonb_build_object(
      'event_id',           v_ev.id,
      'nombre',             v_ev.name,
      'fecha',              v_ev.event_date,
      'hora',               v_ev.event_time,
      'hora_fin',           v_ev.end_time,
      'hora_es_estimada',   (v_ev.event_time IS NULL),
      'municipio',          v_mun,
      'estado',             v_est,
      'ubicacion_precision', v_precision,
      'pais',               v_pais,
      'tz',                 v_tz,
      'invitados',          v_ev.guest_count,
      'presupuesto_max',    v_ev.budget_max,
      'moneda',             v_ev.budget_currency),
    'servicios', v_out,
    'agenda_horaria', 'no_evaluada',
    'agenda_horaria_motivo', 'Todavia no existe hora de inicio por servicio: solo se comprobo dia bloqueado y limite diario.',
    'estimado', jsonb_build_object(
      'desde_conocido',        v_desde,
      'servicios_por_cotizar', v_por_cotiz,
      'moneda',                v_ev.budget_currency,
      'es_referencia',         true,
      'nota', 'Suma solo los precios "desde" publicados. El precio final sale de la cotizacion individual de cada proveedor, con traslado cuando corresponda.'),
    'avisos', to_jsonb(v_avisos));
END
$fn$;

COMMENT ON FUNCTION public.client_suggest_party(uuid,jsonb,text) IS
  'sql/738 v2 — "Arma mi fiesta": generador READ-ONLY. Devuelve que proveedores reales propondria Daricefy. NO ESCRIBE NADA. events es la fuente canonica. Duracion POR SERVICIO (3..12), sin default, sin herencia global y sin derivarla del evento: p_mode draft la marca pendiente, strict la exige. Ubicacion FAIL-CLOSED: una cadena vacia nunca empata; sin municipio ni estado devuelve ubicacion_requerida; sin municipio pero con estado la propuesta es estatal y lo declara en ubicacion_precision. Disponibilidad V1: can_schedule con rango NULL, asi que solo se evalua dia bloqueado y limite diario, y agenda_horaria queda no_evaluada. category_details solo viaja como informacion del cliente: no filtra ni rankea (en produccion hay 0 datos). price_from NULL = por cotizar, nunca 0. min_hours solo aviso. El catalogo de categorias es un conjunto CERRADO de 11 claves en el cuerpo, fail-closed y sin camino de omision; sql/739 vigila el drift contra genre_category_key_exact.';

-- ── ACL: authenticated y service_role. NUNCA anon. ────────────────────────
REVOKE ALL ON FUNCTION public.client_suggest_party(uuid,jsonb,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_suggest_party(uuid,jsonb,text) TO authenticated, service_role;


-- ───────────────────────────────────────────────────────────────────────────
-- PASO 2 — POSTCONDICIONES
-- ───────────────────────────────────────────────────────────────────────────
DO $p2$
DECLARE
  v_n    INT;
  v_src  TEXT;
  v_cfg  TEXT[];
BEGIN
  IF to_regprocedure('public.client_suggest_party(uuid,jsonb,text)') IS NULL THEN
    RAISE EXCEPTION 'La funcion no se creo. Abortando.';
  END IF;

  SELECT count(*) INTO v_n FROM pg_proc
   WHERE oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)')
     AND prosecdef AND provolatile = 'v' AND proowner = 'postgres'::regrole
     AND prorettype = 'jsonb'::regtype;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'La funcion no quedo SECURITY DEFINER / VOLATILE / jsonb / de postgres. Abortando.';
  END IF;

  -- search_path con el estandar nuevo
  SELECT proconfig INTO v_cfg FROM pg_proc
   WHERE oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)');
  IF v_cfg IS NULL OR NOT EXISTS (
       SELECT 1 FROM unnest(v_cfg) c
        WHERE c LIKE 'search_path=%' AND c LIKE '%pg_catalog%' AND c LIKE '%public%') THEN
    RAISE EXCEPTION 'search_path no quedo en pg_catalog, public: %. Abortando.', v_cfg;
  END IF;

  -- ACL
  IF has_function_privilege('anon', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'anon puede ejecutarla. Abortando.';
  END IF;
  IF NOT has_function_privilege('authenticated', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.client_suggest_party(uuid,jsonb,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated o service_role no pueden ejecutarla. Abortando.';
  END IF;

  SELECT prosrc INTO v_src FROM pg_proc
   WHERE oid = to_regprocedure('public.client_suggest_party(uuid,jsonb,text)');

  -- READ-ONLY: ninguna forma de DML, con o sin esquema
  IF v_src ~* '(INSERT[[:space:]]+INTO|UPDATE[[:space:]]+[a-z_."]+[[:space:]]+SET|DELETE[[:space:]]+FROM|TRUNCATE|COPY[[:space:]]|CREATE[[:space:]]+(TEMP|TEMPORARY|TABLE)|ALTER[[:space:]]+TABLE|GRANT[[:space:]]|REVOKE[[:space:]]|nextval|setval)' THEN
    RAISE EXCEPTION 'El cuerpo contiene DML. Esta etapa es read-only. Abortando.';
  END IF;

  -- V1: la funcion de rango ocupado NO participa, asi que sus defaults
  -- silenciosos (horas y hora de inicio) no pueden actuar
  IF v_src LIKE '%make\_busy\_range%' THEN
    RAISE EXCEPTION 'El cuerpo invoca la funcion de rango ocupado: V1 no debe construir rangos horarios. Abortando.';
  END IF;

  -- fail-closed de ownership, ubicacion y duracion presentes
  IF v_src NOT LIKE '%v_permitido IS NOT TRUE%' THEN
    RAISE EXCEPTION 'Falta el rechazo fail-closed por ownership. Abortando.';
  END IF;
  IF v_src NOT LIKE '%ubicacion_requerida%'
     OR v_src NOT LIKE '%v_mun IS NULL AND v_est IS NULL%' THEN
    RAISE EXCEPTION 'Falta el rechazo fail-closed por ubicacion. Abortando.';
  END IF;
  IF v_src NOT LIKE '%duracion_requerida%' OR v_src NOT LIKE '%duracion_invalida%' THEN
    RAISE EXCEPTION 'Falta la validacion de duracion por servicio. Abortando.';
  END IF;
  IF v_src NOT LIKE '%start_time_no_soportado%' THEN
    RAISE EXCEPTION 'Falta el rechazo de start_time. Abortando.';
  END IF;
  IF v_src NOT LIKE '%servicio_duplicado%' OR v_src NOT LIKE '%demasiados_servicios%' THEN
    RAISE EXCEPTION 'Faltan las validaciones de duplicados o de tope de servicios. Abortando.';
  END IF;

  -- la validacion de categoria es un conjunto CERRADO, no introspeccion, y no
  -- tiene camino de omision
  IF v_src LIKE '%pg\_get\_functiondef%' THEN
    RAISE EXCEPTION 'El cuerpo descubre categorias por introspeccion. Debe ser un conjunto cerrado. Abortando.';
  END IF;
  IF v_src NOT LIKE '%categoria_invalida%'
     OR v_src NOT LIKE '%NOT (v_cat = ANY(v_cats))%' THEN
    RAISE EXCEPTION 'Falta la validacion fail-closed de categoria. Abortando.';
  END IF;
  SELECT count(*) INTO v_n
    FROM unnest(ARRAY['grupo','comida','espectaculo','comediante','mc','solista',
                      'dj','luzSonido','renta','fotografos','terraza']) k
   WHERE v_src LIKE '%''' || k || '''%';
  IF v_n <> 11 THEN
    RAISE EXCEPTION 'El conjunto cerrado de categorias no tiene las 11 claves (encontradas %). Abortando.', v_n;
  END IF;

  -- la semantica de ubicacion no debe AFIRMAR cobertura sin evidencia
  IF v_src NOT LIKE '%cobertura_confirmada%' THEN
    RAISE EXCEPTION 'Falta la bandera cobertura_confirmada. Abortando.';
  END IF;
  IF v_src LIKE '%Cubre tu municipio desde otra ciudad%' THEN
    RAISE EXCEPTION 'El aviso de estado afirma cobertura sin evidencia. Abortando.';
  END IF;

  -- la llamada de agenda tiene que pasar rango NULL
  IF v_src NOT LIKE '%can_schedule(b.id, v_ev.event_date, NULL, NULL)%' THEN
    RAISE EXCEPTION 'La comprobacion de agenda no esta pasando rango NULL. Abortando.';
  END IF;

  -- canarios de seguridad global
  SELECT count(*) INTO v_n FROM information_schema.role_table_grants
   WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated');
  IF v_n <> 0 THEN RAISE EXCEPTION 'TRUNCATE anon/auth es % y debe ser 0. Abortando.', v_n; END IF;

  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity;
  IF v_n <> 0 THEN RAISE EXCEPTION 'Hay % tablas sin RLS. Abortando.', v_n; END IF;

  -- nada se escribio
  IF (SELECT count(*) FROM public.party_proposals) <> 0
     OR (SELECT count(*) FROM public.party_proposal_items) <> 0 THEN
    RAISE NOTICE 'AVISO: party_proposals/items no estan vacias. sql/738 no escribe, pero revisa el origen.';
  END IF;

  RAISE NOTICE 'PASO 2 OK — client_suggest_party(uuid,jsonb,text) creada: SECDEF, VOLATILE, jsonb, search_path pg_catalog+public, sin DML, sin rangos horarios, anon sin acceso, fail-closed en ownership/ubicacion/duracion';
END
$p2$;

COMMIT;
