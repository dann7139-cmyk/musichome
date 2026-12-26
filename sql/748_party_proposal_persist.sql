-- ═══════════════════════════════════════════════════════════════════════════
-- sql/748 — Guardar y recuperar la fiesta ("Arma tu fiesta", Fase 2)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- ¡OJO CON EL NÚMERO! Esto se pidió como "sql/740", pero 740 YA EXISTE y está
-- aplicado (740_arrival_actor_columns, 2026-10-03). Las migraciones del
-- proyecto llegan a 747, así que esta es la 748. No renombrar.
--
-- PROPOSITO
--   Hoy la fiesta que el cliente arma vive SOLO en memoria de la pantalla: si
--   cierra Daricefy, pierde los servicios, las horas, las preferencias y el
--   proveedor que había elegido. Verificado en produccion:
--   party_proposals = 0 filas, party_proposal_items = 0 filas. Nada ha escrito
--   nunca estas tablas.
--
--   Esto añade las dos funciones que faltaban y UNA columna nueva. No crea
--   tablas, no altera ninguna columna existente, no toca ninguna FK y no
--   toca cotizaciones, pagos, reservas ni notificaciones.
--
-- ── QUE CAMBIA EL ESQUEMA (lo unico) ──────────────────────────────────────
--   party_proposal_items.group_snapshot jsonb NULL  (ADD COLUMN IF NOT EXISTS)
--   Guarda una copia del proveedor al elegirlo, para no perder la evidencia
--   cuando la FK ON DELETE SET NULL anule group_id al borrarse el proveedor.
--   Es aditivo, nullable y sin default: no reescribe la tabla, y hoy tiene 0
--   filas. La FK NO se modifica. Ver el PASO 1.
--
-- ── CONCURRENCIA ENTRE DOS DISPOSITIVOS ───────────────────────────────────
--   El guardado exige la `version` (el `updated_at` de la propuesta que el
--   cliente leyo al recuperarla) y la comprueba DENTRO de la transaccion,
--   sobre la fila bloqueada con FOR UPDATE. Si no coincide, el guardado se
--   RECHAZA con `conflicto_de_version` en vez de pisar el cambio del otro
--   dispositivo. Antes ganaba el ultimo y el otro perdia su trabajo sin
--   enterarse; eso ya no pasa. Ver el PASO 2, seccion 4a.
--
-- POR QUE HACEN FALTA FUNCIONES Y NO ESCRITURA DIRECTA
--   Las dos tablas tienen RLS ACTIVA y sus 6 politicas son TODAS de SELECT
--   (pp_select_dueno, pp_select_admin, pp_select_admin_ops y sus equivalentes
--   de items). No existe ninguna politica de INSERT, UPDATE ni DELETE, asi que
--   el rol `authenticated` no puede escribir estas tablas de ninguna forma.
--   Se resuelve con SECURITY DEFINER + comprobacion explicita de propiedad,
--   que es mas estrecho que abrir permisos de escritura al cliente.
--
-- ── COMO SE REPRESENTA LA ELECCION DEL CLIENTE ────────────────────────────
--   `item_status` NO sirve para eso, y no es una opinion: lo dicen dos CHECK
--   que ya existen en la tabla.
--     · chk_ppi_suggested_sin_quote : 'suggested'  => quote_id IS NULL
--     · chk_ppi_requested_tiene_quote: 'requested' => quote_id IS NOT NULL
--   O sea que `item_status` describe el ciclo de la COTIZACION.
--
--   El proveedor elegido es `group_id`. Lo confirma el indice parcial que ya
--   existe, `ix_ppi_huecos`, que indexa (proposal_id) WHERE
--   item_status='suggested' AND group_id IS NULL: la propia base llama
--   "huecos" a los servicios SIN proveedor elegido.
--
--     group_id IS NULL                      -> servicio sin elegir (hueco)
--     group_id puesto + 'suggested'         -> elegido, sin cotizar
--     'requested' + quote_id                -> cotizacion enviada (Fase 5)
--
-- ── DUPLICADOS: YA LOS IMPIDE LA BASE, AQUI SOLO SE RESPETAN ──────────────
--     · ux_pp_event_viva        UNIQUE(event_id) WHERE status <> 'closed'
--       -> UNA sola propuesta viva por evento. Imposible duplicar la fiesta.
--     · ux_ppi_servicio_unico   UNIQUE(proposal_id, category,
--                               COALESCE(genre,''), slot_no)
--                               WHERE item_status IN ('suggested','requested')
--       -> UN solo servicio vivo por identidad. Es EXACTAMENTE la identidad
--          que usa PartyProposalScreen (`categoria|genero|slot_no`) y la que
--          usa client_suggest_party (sql/738).
--     · ux_ppi_quote            UNIQUE(quote_id) WHERE quote_id IS NOT NULL
--   Por eso aqui se hace UPSERT por identidad y NUNCA un INSERT a ciegas.
--
--   VARIOS SERVICIOS DE LA MISMA CATEGORIA: soportados y probados. Dos grupos
--   norteños son (grupo, 'Norteño', 1) y (grupo, 'Norteño', 2). Se respetan
--   los mismos topes que sql/738: 12 servicios en total y 4 por
--   (categoria, genero), para que lo que se guarda sea siempre algo que el
--   motor de sugerencias pueda volver a procesar.
--
-- ── LO QUE NUNCA SE TOCA ──────────────────────────────────────────────────
--   · Un item con item_status='requested' o con quote_id NO NULO es INMUTABLE.
--     No se actualiza, no se retira y no se reordena. Se cuenta en
--     `protegidos` y se informa al cliente.
--   · NUNCA se hace DELETE. Un servicio que el cliente quita pasa a
--     item_status='removed' con removed_at=now(). El historico se conserva
--     entero, y asi tambien se respeta la FK quote_id ON DELETE RESTRICT, que
--     en la Fase 5 impediria borrar un item ya cotizado.
--   · No se escribe `requested_at` ni `ready_notified_at`: esos son de la
--     Fase 5. La propuesta nace y se queda en 'draft'.
--
-- ── NOTIFICACIONES: NINGUNA ───────────────────────────────────────────────
--   Comprobado en produccion: party_proposals y party_proposal_items NO
--   tienen NI UN TRIGGER, y ninguna funcion del esquema las escribe. La unica
--   que las menciona es notify_pending_quotes, y solo en un comentario
--   obsoleto ("requiere party_proposals, que todavia no existe"). Guardar aqui
--   no puede disparar ningun aviso a ningun proveedor.
--
-- ── DETALLE QUE SE DESCUBRIO AUDITANDO ────────────────────────────────────
--   Estas dos tablas NO tienen trigger de `updated_at` (quotes si lo tiene:
--   set_quotes_updated_at). Por eso aqui `updated_at = now()` se escribe a
--   mano en cada UPDATE. Si no, la columna se quedaria con la fecha de
--   creacion para siempre.
--
-- IDEMPOTENCIA DE ESTA MIGRACION
--   CREATE OR REPLACE en las dos funciones. Se puede volver a ejecutar.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — EVIDENCIA DEL PROVEEDOR ELEGIDO  (unico cambio de esquema)
-- ═══════════════════════════════════════════════════════════════════════════
-- EL PROBLEMA
--   La FK party_proposal_items.group_id es ON DELETE SET NULL (viene de
--   sql/736). Si un proveedor se borra, el group_id se vuelve NULL por su
--   cuenta y el servicio pasa a ser un "hueco": la eleccion del cliente
--   desaparece SIN DEJAR RASTRO y sin que nadie se lo diga.
--
-- LA SOLUCION DE MENOR RIESGO
--   Una columna nueva, NULLABLE y sin default, que guarda una copia del
--   proveedor en el momento de elegirlo. NO se toca la FK, NO se toca ninguna
--   columna existente y NO se reescribe la tabla (ADD COLUMN nullable sin
--   default no la reescribe, y ademas hoy tiene 0 filas).
--
--   Se evaluaron dos alternativas y se descartaron:
--     · Cambiar la FK a ON DELETE RESTRICT: impediria borrar proveedores y
--       afectaria a operaciones ajenas a esto. Demasiado invasivo.
--     · Meter la copia dentro de `category_details`: esa columna la manda el
--       cliente y se sobreescribe en cada guardado, asi que la evidencia se
--       perderia. Y mezclaria sus preferencias con datos del sistema.
--
-- COMO SE DISTINGUE "LO SOLTE YO" DE "SE PERDIO"
--   · El cliente deselecciona a proposito  -> group_id NULL **y** snapshot NULL
--   · Borraron al proveedor por detras     -> group_id NULL **y** snapshot CON
--     datos. Eso es lo que el getter reporta como `proveedor_perdido`.
ALTER TABLE public.party_proposal_items
  ADD COLUMN IF NOT EXISTS group_snapshot jsonb;

COMMENT ON COLUMN public.party_proposal_items.group_snapshot IS
  'Copia del proveedor en el momento de elegirlo (nombre, ciudad, estado, '
  'genero, fecha). Sirve para no perder la evidencia cuando la FK '
  'ON DELETE SET NULL anula group_id al borrarse el proveedor. '
  'group_id NULL + snapshot NULL = el cliente lo solto; '
  'group_id NULL + snapshot con datos = se perdio el proveedor.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — GUARDAR
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.client_save_party_proposal(
  p_event_id  uuid,
  p_servicios jsonb,
  -- ── CONTROL DE VERSION (concurrencia entre dispositivos) ────────────────
  -- El cliente manda el `version` que leyo al recuperar la fiesta. Si la
  -- propuesta cambio desde entonces, este guardado se RECHAZA en vez de
  -- pisarlo. Antes ganaba siempre el ultimo que guardaba y el otro perdia su
  -- trabajo sin enterarse.
  --
  -- La comprobacion ocurre DENTRO de la transaccion y sobre la fila
  -- bloqueada con FOR UPDATE, asi que entre comprobar y escribir no se puede
  -- colar nadie. El advisory lock serializa; esto detecta el conflicto.
  --
  -- NULL significa "no traigo version":
  --   · si no hay propuesta viva -> es la primera vez, se permite
  --   · si SI hay propuesta viva -> se rechaza con `version_requerida`,
  --     para que no exista una via facil de saltarse el control.
  p_version         timestamptz DEFAULT NULL,
  -- SEGURO CONTRA VACIADO ACCIDENTAL.
  -- Un arreglo vacio significa "el cliente quito todos sus servicios", y hay
  -- que poder guardarlo. Pero tambien es lo que mandaria la pantalla si
  -- guardara ANTES de haber cargado su estado, o si un debounce saltara justo
  -- al desmontarse: un bug de la app borraria la fiesta entera.
  -- Por eso vaciar exige decirlo a proposito. Sin este seguro, el riesgo que
  -- corremos es perder servicios y proveedores ya elegidos, que es
  -- exactamente lo que no debe pasar.
  p_permitir_vaciar boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO pg_catalog, public
AS $fn$
DECLARE
  v_uid         uuid := auth.uid();
  v_ev          RECORD;
  v_permitido   boolean;
  v_prop_id     uuid;
  v_prop_status text;
  v_srv         jsonb;
  v_cat         text;
  v_gen         text;
  v_slot        int;
  v_dur         int;
  v_det         jsonb;
  v_grp         uuid;
  v_pos         int := 0;
  v_ident       text;
  v_idents      text[] := '{}';
  v_grupos      uuid[] := '{}';
  v_prefijo     text;
  v_prefijos    text[] := '{}';
  v_item        RECORD;
  v_n_total     int;
  v_nuevos      int := 0;
  v_actualiz    int := 0;
  v_retirados   int := 0;
  v_protegidos  int := 0;
  v_prot_det    jsonb  := '[]'::jsonb;
  v_vivos         uuid[] := '{}';
  v_n_actuales    int := 0;
  v_n_prot_fuera  int := 0;
  v_version_actual timestamptz;
  v_version_nueva  timestamptz;
  v_snap          jsonb;
BEGIN
  -- ── 1. AUTORIZACION FAIL-CLOSED ─────────────────────────────────────────
  -- Mismo patron que sql/738: se compara con IS NOT TRUE para que un NULL
  -- (anon, sin sesion) niegue el acceso en vez de colarse. Es la leccion de
  -- la ronda 3.6 (sql/724-730): el fail-open por NULL afectaba 54 RPC.
  SELECT e.* INTO v_ev FROM public.events e WHERE e.id = p_event_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'event_not_found');
  END IF;

  v_permitido := (v_ev.client_id = v_uid);
  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_owner');
  END IF;

  -- ── 2. PAYLOAD ──────────────────────────────────────────────────────────
  -- Se admite el arreglo VACIO a proposito: el cliente que borra todos sus
  -- servicios tiene derecho a que eso se guarde. Lo que no se admite es NULL
  -- ni algo que no sea un arreglo, porque seria un error del cliente y
  -- retirarle todo por un bug seria destructivo.
  IF p_servicios IS NULL OR jsonb_typeof(p_servicios) <> 'array' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'servicios_invalidos',
      'detalle', 'p_servicios debe ser un arreglo jsonb');
  END IF;

  v_n_total := jsonb_array_length(p_servicios);
  IF v_n_total > 12 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'demasiados_servicios',
      'detalle', 'El maximo es 12 servicios por fiesta', 'recibidos', v_n_total);
  END IF;

  -- Validacion COMPLETA antes de escribir una sola fila: si algo esta mal, no
  -- se guarda nada a medias.
  FOR v_srv IN SELECT value FROM jsonb_array_elements(p_servicios) LOOP
    v_cat := nullif(btrim(coalesce(v_srv->>'categoria', '')), '');
    IF v_cat IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'categoria_requerida');
    END IF;

    v_gen := nullif(btrim(coalesce(v_srv->>'genero', '')), '');

    -- slot_no: si no viene, 1. Es el valor por omision de la columna y el que
    -- usa sql/738 cuando el cliente pide un solo servicio de ese genero.
    BEGIN
      v_slot := coalesce((v_srv->>'slot_no')::int, 1);
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'slot_no_invalido',
        'detalle', 'slot_no debe ser un entero');
    END;
    IF v_slot < 1 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'slot_no_invalido',
        'detalle', 'slot_no debe ser >= 1 (chk_ppi_slot_no)');
    END IF;

    -- duration_hours: NULL es legitimo (servicio al que todavia no se le puso
    -- duracion). Si viene, se exige 3..12, el mismo rango que
    -- quotes_duration_hours_check, para que lo guardado pueda cotizarse
    -- despues sin sorpresas. La columna sola solo exige > 0.
    IF v_srv ? 'duration_hours' AND jsonb_typeof(v_srv->'duration_hours') <> 'null' THEN
      BEGIN
        v_dur := (v_srv->>'duration_hours')::int;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'duracion_invalida',
          'detalle', 'duration_hours debe ser un entero o nulo');
      END;
      IF v_dur < 3 OR v_dur > 12 THEN
        RETURN jsonb_build_object('ok', false, 'error', 'duracion_fuera_de_rango',
          'detalle', 'duration_hours admite 3..12', 'valor', v_dur);
      END IF;
    ELSE
      v_dur := NULL;
    END IF;

    -- category_details: la columna exige un OBJETO (chk_ppi_details_es_objeto).
    v_det := coalesce(v_srv->'category_details', '{}'::jsonb);
    IF jsonb_typeof(v_det) <> 'object' THEN
      RETURN jsonb_build_object('ok', false, 'error', 'detalles_invalidos',
        'detalle', 'category_details debe ser un objeto jsonb');
    END IF;

    -- group_id: NULL = servicio sin proveedor elegido, que es un estado
    -- legitimo y hay que poder guardarlo. El cast va protegido: un texto que
    -- no sea uuid debe dar un error claro, no un 22P02 crudo.
    BEGIN
      v_grp := nullif(btrim(coalesce(v_srv->>'group_id', '')), '')::uuid;
    EXCEPTION WHEN others THEN
      RETURN jsonb_build_object('ok', false, 'error', 'group_id_invalido',
        'detalle', 'group_id debe ser un uuid o nulo');
    END;
    IF v_grp IS NOT NULL THEN
      IF NOT EXISTS (SELECT 1 FROM public.groups g WHERE g.id = v_grp) THEN
        RETURN jsonb_build_object('ok', false, 'error', 'proveedor_inexistente',
          'detalle', 'El group_id elegido no existe', 'group_id', v_grp);
      END IF;
      -- Un mismo proveedor en dos servicios de la misma fiesta no se acepta:
      -- todavia no hay validacion de compatibilidad de horarios que respalde
      -- que pueda atender los dos. Es la misma regla que ya aplica la
      -- pantalla, repetida aqui porque el servidor no confia en el cliente.
      IF v_grp = ANY (v_grupos) THEN
        RETURN jsonb_build_object('ok', false, 'error', 'proveedor_repetido',
          'detalle', 'El mismo proveedor esta elegido en dos servicios',
          'group_id', v_grp);
      END IF;
      v_grupos := array_append(v_grupos, v_grp);
    END IF;

    -- Identidad unica dentro del propio payload: si el cliente manda dos
    -- veces el mismo (categoria, genero, slot_no), ux_ppi_servicio_unico
    -- reventaria a mitad del guardado. Mejor rechazarlo entero y antes.
    v_ident := v_cat || '|' || coalesce(v_gen, '') || '|' || v_slot::text;
    IF v_ident = ANY (v_idents) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'servicio_duplicado',
        'detalle', 'Dos servicios con la misma categoria, genero y slot',
        'identidad', v_ident);
    END IF;
    v_idents := array_append(v_idents, v_ident);

    -- Tope de 4 por (categoria, genero), igual que sql/738.
    v_prefijo := v_cat || '|' || coalesce(v_gen, '');
    IF (SELECT count(*) FROM unnest(v_prefijos) x WHERE x = v_prefijo) >= 4 THEN
      RETURN jsonb_build_object('ok', false, 'error', 'demasiados_slots',
        'detalle', 'El maximo es 4 servicios por categoria y genero',
        'categoria', v_cat, 'genero', v_gen);
    END IF;
    v_prefijos := array_append(v_prefijos, v_prefijo);
  END LOOP;

  -- ── 3. SERIALIZACION ────────────────────────────────────────────────────
  -- Dos guardados simultaneos del MISMO evento (la pantalla guarda al cambiar
  -- la eleccion y tambien al salir) chocarian contra ux_pp_event_viva y uno
  -- de los dos moriria con error de unicidad. El lock los pone en fila. Es
  -- xact: se libera al terminar la transaccion, pase lo que pase.
  PERFORM pg_advisory_xact_lock(hashtext('save_party_proposal:' || p_event_id::text));

  -- ── 4. PROPUESTA VIVA: UNA, O SE CREA ───────────────────────────────────
  -- FOR UPDATE bloquea la fila: entre comprobar la version y escribir no se
  -- puede colar otra transaccion. El advisory lock ya serializa los guardados
  -- del mismo evento, pero esto lo deja garantizado tambien si alguna vez se
  -- llega aqui por otro camino.
  SELECT pp.id, pp.status, pp.updated_at
  INTO v_prop_id, v_prop_status, v_version_actual
  FROM public.party_proposals pp
  WHERE pp.event_id = p_event_id AND pp.status <> 'closed'
  LIMIT 1
  FOR UPDATE;

  -- ── 4a. CONTROL DE VERSION ──────────────────────────────────────────────
  IF v_prop_id IS NULL THEN
    -- No hay propuesta viva. Si el cliente trae una version, es que la que
    -- tenia desaparecio (se cerro) mientras el editaba: no se crea otra por
    -- encima sin avisarle.
    IF p_version IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'conflicto_de_version',
        'detalle', 'La fiesta que tenias abierta ya no existe.',
        'version_actual', NULL);
    END IF;

    INSERT INTO public.party_proposals (event_id, status)
    VALUES (p_event_id, 'draft')
    RETURNING id, status, updated_at
    INTO v_prop_id, v_prop_status, v_version_actual;
  ELSE
    IF p_version IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'error', 'version_requerida',
        'detalle', 'Esta fiesta ya tiene datos guardados. Hay que recuperarla '
                || 'primero y mandar su version para no pisar otro cambio.',
        'version_actual', v_version_actual,
        'proposal_id', v_prop_id);
    END IF;

    IF p_version <> v_version_actual THEN
      -- Alguien (otro dispositivo, otra pestaña) guardo despues de que este
      -- cliente leyera. Se rechaza SIN escribir nada y se devuelve la version
      -- buena, para que la pantalla pueda recargar y rehacer el cambio.
      RETURN jsonb_build_object('ok', false, 'error', 'conflicto_de_version',
        'detalle', 'Esta fiesta se modifico en otro dispositivo. Recargala '
                || 'antes de volver a guardar.',
        'version_que_enviaste', p_version,
        'version_actual', v_version_actual,
        'proposal_id', v_prop_id);
    END IF;
  END IF;

  -- ── 4b. SEGURO CONTRA VACIADO ACCIDENTAL ────────────────────────────────
  -- Se comprueba AQUI, ya con la propuesta localizada y bajo el lock, porque
  -- hasta ahora no se sabia cuantos servicios vivos hay.
  IF v_n_total = 0 THEN
    SELECT count(*) INTO v_n_actuales
    FROM public.party_proposal_items i
    WHERE i.proposal_id = v_prop_id
      AND i.item_status IN ('suggested', 'requested');

    IF v_n_actuales > 0 AND p_permitir_vaciar IS NOT TRUE THEN
      RETURN jsonb_build_object('ok', false, 'error', 'vaciado_no_confirmado',
        'detalle', 'El guardado llego sin servicios y la fiesta tiene ' ||
                   v_n_actuales || '. Para vaciarla hay que pedirlo con ' ||
                   'p_permitir_vaciar => true.',
        'servicios_actuales', v_n_actuales,
        'proposal_id', v_prop_id);
    END IF;
  END IF;

  -- ── 4c. EL TOPE DE 12 SE CUENTA SOBRE LO QUE VA A QUEDAR VIVO ───────────
  -- El tope del paso 2 solo mira el payload, y eso no basta: los servicios ya
  -- cotizados son inmutables y SIGUEN vivos aunque el payload no los mande.
  -- Sin esta cuenta se podrian acumular 12 del payload + los protegidos de
  -- fuera, y entonces client_suggest_party (que corta en 12) ya no podria
  -- volver a procesar la fiesta recuperada. Se comprueba aqui porque hasta
  -- tener la propuesta localizada no se sabe cuantos protegidos hay.
  SELECT count(*) INTO v_n_prot_fuera
  FROM public.party_proposal_items i
  WHERE i.proposal_id = v_prop_id
    AND (i.item_status = 'requested' OR i.quote_id IS NOT NULL)
    AND NOT ((i.category || '|' || coalesce(i.genre, '') || '|' || i.slot_no::text)
             = ANY (v_idents));

  IF v_n_total + v_n_prot_fuera > 12 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'demasiados_servicios',
      'detalle', 'Entre los servicios enviados y los que ya tienen cotizacion ' ||
                 'se pasaria de 12.',
      'enviados', v_n_total,
      'ya_cotizados_fuera_del_envio', v_n_prot_fuera);
  END IF;

  -- ── 5. UPSERT POR IDENTIDAD ─────────────────────────────────────────────
  v_pos := 0;
  FOR v_srv IN SELECT value FROM jsonb_array_elements(p_servicios) LOOP
    v_cat  := nullif(btrim(coalesce(v_srv->>'categoria', '')), '');
    v_gen  := nullif(btrim(coalesce(v_srv->>'genero', '')), '');
    v_slot := coalesce((v_srv->>'slot_no')::int, 1);
    v_det  := coalesce(v_srv->'category_details', '{}'::jsonb);
    v_grp  := nullif(btrim(coalesce(v_srv->>'group_id', '')), '')::uuid;
    IF v_srv ? 'duration_hours' AND jsonb_typeof(v_srv->'duration_hours') <> 'null' THEN
      v_dur := (v_srv->>'duration_hours')::int;
    ELSE
      v_dur := NULL;
    END IF;

    -- Copia del proveedor en el momento de elegirlo. Si el cliente lo suelta
    -- (group_id NULL), la copia se borra tambien: eso distingue "lo solte yo"
    -- de "me lo borraron por detras".
    IF v_grp IS NULL THEN
      v_snap := NULL;
    ELSE
      SELECT jsonb_build_object(
               'group_id', g.id, 'nombre', g.name, 'ciudad', g.city,
               'estado', g.state, 'genero', g.genre,
               'capturado_en', clock_timestamp())
      INTO v_snap
      FROM public.groups g WHERE g.id = v_grp;
    END IF;

    SELECT i.id, i.item_status, i.quote_id INTO v_item
    FROM public.party_proposal_items i
    WHERE i.proposal_id = v_prop_id
      AND i.category = v_cat
      AND coalesce(i.genre, '') = coalesce(v_gen, '')
      AND i.slot_no = v_slot
      AND i.item_status IN ('suggested', 'requested')
    LIMIT 1;

    IF FOUND THEN
      -- INMUTABLE si ya se cotizo. Ni se actualiza ni se reordena: lo que el
      -- proveedor recibio tiene que seguir siendo exactamente eso.
      IF v_item.item_status = 'requested' OR v_item.quote_id IS NOT NULL THEN
        -- Se descarta el cambio que venia para este servicio, pero NO en
        -- silencio: se devuelve cual fue, para que la pantalla pueda decir
        -- "esto ya se cotizo y no se puede cambiar" en vez de fingir que se
        -- guardo.
        v_protegidos := v_protegidos + 1;
        v_prot_det := v_prot_det || jsonb_build_object(
          'item_id',     v_item.id,
          'categoria',   v_cat,
          'genero',      v_gen,
          'slot_no',     v_slot,
          'item_status', v_item.item_status,
          'quote_id',    v_item.quote_id,
          'motivo',      'cotizacion_ya_enviada',
          'en_payload',  true);
        v_vivos := array_append(v_vivos, v_item.id);
      ELSE
        UPDATE public.party_proposal_items i
        SET group_id         = v_grp,
            group_snapshot   = v_snap,
            duration_hours   = v_dur,
            category_details = v_det,
            "position"       = v_pos,
            updated_at       = now()
        WHERE i.id = v_item.id;
        v_actualiz := v_actualiz + 1;
        v_vivos := array_append(v_vivos, v_item.id);
      END IF;
    ELSE
      -- Si existiera una fila 'removed' con esta misma identidad, NO se
      -- revive: se inserta una nueva y la retirada se queda como historico.
      -- ux_ppi_servicio_unico no estorba porque excluye 'removed'.
      INSERT INTO public.party_proposal_items
        (proposal_id, category, genre, slot_no, group_id, group_snapshot,
         duration_hours, category_details, "position", item_status)
      VALUES
        (v_prop_id, v_cat, v_gen, v_slot, v_grp, v_snap,
         v_dur, v_det, v_pos, 'suggested')
      RETURNING id INTO v_item;
      v_nuevos := v_nuevos + 1;
      v_vivos := array_append(v_vivos, v_item.id);
    END IF;

    v_pos := v_pos + 1;
  END LOOP;

  -- ── 6. RETIRAR LO QUE EL CLIENTE QUITO (SIN BORRAR NADA) ────────────────
  -- Solo los 'suggested' sin cotizacion. chk_ppi_removed_fecha exige
  -- removed_at, asi que va en el mismo UPDATE.
  WITH retirados AS (
    UPDATE public.party_proposal_items i
    SET item_status = 'removed',
        removed_at  = now(),
        updated_at  = now()
    WHERE i.proposal_id = v_prop_id
      AND i.item_status = 'suggested'
      AND i.quote_id IS NULL
      AND NOT (i.id = ANY (v_vivos))
    RETURNING i.id
  )
  SELECT count(*) INTO v_retirados FROM retirados;

  -- Los 'requested' que el cliente ya no manda NO se retiran: se conservan y
  -- se informan. Retirar un servicio cuya cotizacion ya viajo al proveedor
  -- dejaria al cliente sin rastro de una solicitud que sigue viva.
  SELECT v_protegidos + count(*),
         v_prot_det || coalesce(jsonb_agg(jsonb_build_object(
           'item_id',     i.id,
           'categoria',   i.category,
           'genero',      i.genre,
           'slot_no',     i.slot_no,
           'item_status', i.item_status,
           'quote_id',    i.quote_id,
           'motivo',      'cotizacion_ya_enviada',
           'en_payload',  false)), '[]'::jsonb)
  INTO v_protegidos, v_prot_det
  FROM public.party_proposal_items i
  WHERE i.proposal_id = v_prop_id
    AND (i.item_status = 'requested' OR i.quote_id IS NOT NULL)
    AND NOT (i.id = ANY (v_vivos));

  -- `clock_timestamp()` y no `now()`: now() es la hora de INICIO de la
  -- transaccion y es constante dentro de ella, asi que dos guardados podrian
  -- quedarse con la misma version y el control no detectaria el segundo
  -- cambio. clock_timestamp() avanza de verdad.
  UPDATE public.party_proposals pp
  SET updated_at = clock_timestamp()
  WHERE pp.id = v_prop_id
  RETURNING pp.updated_at INTO v_version_nueva;

  RETURN jsonb_build_object(
    'ok',                true,
    'proposal_id',       v_prop_id,
    'status',            v_prop_status,
    -- La version que el cliente tiene que devolver en su proximo guardado.
    'version',           v_version_nueva,
    'nuevos',            v_nuevos,
    'actualizados',      v_actualiz,
    'retirados',         v_retirados,
    'protegidos',        v_protegidos,
    'protegidos_detalle', v_prot_det,
    'vivos',             coalesce(array_length(v_vivos, 1), 0)
  );
END;
$fn$;

COMMENT ON FUNCTION public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean) IS
  'Guarda la fiesta en curso (Arma tu fiesta). UPSERT por (category, genre, slot_no). '
  'La eleccion del cliente es group_id, NO item_status. Nunca borra: retira con '
  'item_status=removed. Los items ya cotizados son inmutables. No envia nada.';

REVOKE ALL ON FUNCTION public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean) TO authenticated, service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — RECUPERAR
-- ═══════════════════════════════════════════════════════════════════════════
-- STABLE y no VOLATILE: no escribe nada y no depende de ninguna funcion
-- VOLATILE (a diferencia de client_suggest_party, que arrastra can_schedule).
CREATE OR REPLACE FUNCTION public.client_get_party_proposal(
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO pg_catalog, public
AS $fn$
DECLARE
  v_uid       uuid := auth.uid();
  v_ev        RECORD;
  v_permitido boolean;
  v_prop      RECORD;
  v_servicios jsonb;
  v_histor    int;
  v_evento    jsonb;
BEGIN
  SELECT e.* INTO v_ev FROM public.events e WHERE e.id = p_event_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'event_not_found');
  END IF;

  v_permitido := (v_ev.client_id = v_uid);
  IF v_permitido IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'error', 'not_owner');
  END IF;

  -- El evento se arma UNA vez y se reutiliza en las dos salidas. Estaba
  -- duplicado literalmente, y dos copias divergen en cuanto alguien edite
  -- una sola: la pantalla veria un campo en un caso y no en el otro.
  v_evento := jsonb_build_object(
    'event_id',  v_ev.id,
    'fecha',     v_ev.event_date,
    'hora',      v_ev.event_time,
    'hora_fin',  v_ev.end_time,
    'direccion', v_ev.address,
    'municipio', v_ev.event_municipio,
    'estado',    v_ev.event_estado,
    'nombre',    v_ev.name,
    'tipo',      v_ev.event_type,
    'invitados', v_ev.guest_count,
    'presupuesto_max', v_ev.budget_max,
    'moneda',    v_ev.budget_currency
  );

  SELECT pp.* INTO v_prop
  FROM public.party_proposals pp
  WHERE pp.event_id = p_event_id AND pp.status <> 'closed'
  LIMIT 1;

  -- Sin propuesta viva no es un error: es una fiesta que nunca se guardo.
  -- `existe=false` es lo que la pantalla necesita para no ofrecer
  -- "Continuar mi fiesta" cuando no hay nada que continuar.
  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'ok', true, 'existe', false,
      'evento', v_evento
    );
  END IF;

  -- Los servicios VIVOS, en el orden en que el cliente los armo.
  -- Se ordena por la COLUMNA `position`, no por un texto rellenado: ordenar
  -- numeros como cadenas pondria el 10 antes del 2.
  SELECT coalesce(jsonb_agg(x ORDER BY pos, creado), '[]'::jsonb)
  INTO v_servicios
  FROM (
    SELECT i."position" AS pos, i.created_at AS creado, jsonb_build_object(
      'item_id',          i.id,
      'position',         i."position",
      'categoria',        i.category,
      'genero',           i.genre,
      'slot_no',          i.slot_no,
      'duration_hours',   i.duration_hours,
      'category_details', i.category_details,
      -- La ELECCION del cliente.
      'group_id',         i.group_id,
      'item_status',      i.item_status,
      'quote_id',         i.quote_id,
      -- `hueco` = servicio sin proveedor elegido. Mismo criterio que el
      -- indice ix_ppi_huecos que ya existe en la tabla.
      'hueco',            (i.group_id IS NULL),
      -- EVIDENCIA DEL PROVEEDOR QUE SE PERDIO.
      -- group_id NULL + snapshot con datos solo puede significar una cosa: la
      -- FK ON DELETE SET NULL anulo la eleccion porque borraron al proveedor.
      -- Si el cliente lo hubiera soltado el mismo, el snapshot tambien seria
      -- NULL, porque el guardado los borra juntos. Asi se le puede decir
      -- "elegiste a X y ya no esta" en vez de dejarle un hueco sin explicacion.
      'proveedor_perdido', (i.group_id IS NULL AND i.group_snapshot IS NOT NULL),
      -- Se devuelve SIEMPRE que exista: tambien cuando el proveedor sigue ahi,
      -- porque documenta en que estado estaba cuando el cliente lo eligio.
      'proveedor_snapshot', i.group_snapshot,
      'proveedor',        CASE WHEN i.group_id IS NULL THEN NULL ELSE
        jsonb_build_object(
          'group_id',   g.id,
          'nombre',     g.name,
          'ciudad',     g.city,
          'estado',     g.state,
          'genero',     g.genre,
          -- Se INFORMA si el proveedor dejo de estar disponible; no se borra
          -- la eleccion por detras. Quien decide si lo cambia es el cliente.
          --
          -- CRITERIO COPIADO LITERALMENTE de sql/738 (lineas 417-418 y 475-476)
          -- para que la pantalla no muestre dos verdades distintas. Dos
          -- detalles que es facil equivocar y que ahi estan asi:
          --   · f_activo incluye `suspended_at IS NULL`, no solo is_active.
          --   · f_disponible hace coalesce(availability,'available'): un NULL
          --     cuenta como DISPONIBLE, no como no disponible.
          -- Y el orden de los motivos es el mismo: primero inactivo, luego
          -- no disponible.
          -- El coalesce exterior es FAIL-CLOSED y hace falta: `is_active` es
          -- NULLABLE (default true), asi que la expresion de sql/738 puede dar
          -- NULL, y un `vigente: null` en el JSON la pantalla lo leeria como
          -- "no sé" cuando lo unico seguro es no afirmar disponibilidad.
          -- Para cualquier valor no nulo es identico al criterio del motor.
          'vigente',    coalesce(g.is_active AND g.suspended_at IS NULL
                                 AND coalesce(g.availability, 'available') = 'available',
                                 false),
          -- NO hay rama de "proveedor eliminado" a proposito: la FK
          -- party_proposal_items.group_id es ON DELETE SET NULL, asi que si
          -- borran al proveedor el group_id se vuelve NULL por su cuenta y el
          -- servicio ya entra por la rama de hueco. Una rama para g.id IS NULL
          -- seria codigo muerto que aparenta una proteccion inexistente.
          'motivo_no_vigente', CASE
            WHEN (g.is_active AND g.suspended_at IS NULL) IS NOT TRUE
              THEN 'inactivo_o_suspendido'
            WHEN coalesce(g.availability, 'available') <> 'available'
              THEN 'no_disponible'
            ELSE NULL END
        ) END
    ) AS x
    FROM public.party_proposal_items i
    LEFT JOIN public.groups g ON g.id = i.group_id
    WHERE i.proposal_id = v_prop.id
      AND i.item_status IN ('suggested', 'requested')
  ) s;

  SELECT count(*) INTO v_histor
  FROM public.party_proposal_items i
  WHERE i.proposal_id = v_prop.id
    AND i.item_status NOT IN ('suggested', 'requested');

  RETURN jsonb_build_object(
    'ok',            true,
    'existe',        true,
    'proposal_id',   v_prop.id,
    'status',        v_prop.status,
    -- VERSION: el cliente tiene que devolver este valor tal cual en su
    -- proximo guardado. Es lo que impide que dos dispositivos se pisen.
    'version',       v_prop.updated_at,
    'requested_at',  v_prop.requested_at,
    'created_at',    v_prop.created_at,
    'updated_at',    v_prop.updated_at,
    'evento',            v_evento,
    'servicios',         v_servicios,
    'total_servicios',   jsonb_array_length(v_servicios),
    'historicos',        v_histor
  );
END;
$fn$;

COMMENT ON FUNCTION public.client_get_party_proposal(uuid) IS
  'Recupera la fiesta guardada de un evento propio: servicios vivos en orden, '
  'con el proveedor elegido (group_id) y si sigue vigente. Solo lectura.';

REVOKE ALL ON FUNCTION public.client_get_party_proposal(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_get_party_proposal(uuid) TO authenticated, service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
-- Se ejecutan dentro de la MISMA transaccion: si algo no quedo como debe, el
-- COMMIT no llega y la migracion se deshace sola.
DO $post$
DECLARE
  v_n        int;
  v_secdef   boolean;
  v_vol      char;
  v_path     text[];
  v_src      text;
  v_anon     boolean;
BEGIN
  -- 1. Las dos funciones existen, con la firma exacta.
  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('client_save_party_proposal', 'client_get_party_proposal');
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'Se esperaban 2 funciones y hay %. Abortando.', v_n;
  END IF;

  -- 2. Guardado: SECURITY DEFINER, VOLATILE, search_path endurecido.
  SELECT p.prosecdef, p.provolatile, p.proconfig
  INTO v_secdef, v_vol, v_path
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_save_party_proposal';
  IF v_secdef IS NOT TRUE OR v_vol <> 'v' THEN
    RAISE EXCEPTION 'client_save_party_proposal no quedo SECDEF/VOLATILE. Abortando.';
  END IF;
  IF v_path IS NULL OR NOT (v_path @> ARRAY['search_path=pg_catalog, public']) THEN
    RAISE EXCEPTION 'client_save_party_proposal sin search_path fijo: %. Abortando.', v_path;
  END IF;

  -- 3. Recuperacion: SECURITY DEFINER y STABLE (no puede escribir).
  SELECT p.prosecdef, p.provolatile, p.proconfig
  INTO v_secdef, v_vol, v_path
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_get_party_proposal';
  IF v_secdef IS NOT TRUE OR v_vol <> 's' THEN
    RAISE EXCEPTION 'client_get_party_proposal no quedo SECDEF/STABLE. Abortando.';
  END IF;
  IF v_path IS NULL OR NOT (v_path @> ARRAY['search_path=pg_catalog, public']) THEN
    RAISE EXCEPTION 'client_get_party_proposal sin search_path fijo. Abortando.';
  END IF;

  -- 4. anon NO puede ejecutar ninguna de las dos.
  SELECT bool_or(has_function_privilege('anon', p.oid, 'EXECUTE')) INTO v_anon
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('client_save_party_proposal', 'client_get_party_proposal');
  IF v_anon IS NOT FALSE THEN
    RAISE EXCEPTION 'anon puede ejecutar las RPC de propuestas. Abortando.';
  END IF;

  -- 5. NINGUNA de las dos borra filas, y la de lectura no escribe en absoluto.
  --    Misma defensa que usa sql/738 sobre su propio cuerpo.
  SELECT p.prosrc INTO v_src
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_save_party_proposal';
  IF v_src ~* '(DELETE[[:space:]]+FROM|TRUNCATE)' THEN
    RAISE EXCEPTION 'client_save_party_proposal contiene DELETE/TRUNCATE. Abortando.';
  END IF;
  IF v_src ~* '(INSERT[[:space:]]+INTO|UPDATE)[[:space:]]+public\.(quotes|reservations|payments|wallet)' THEN
    RAISE EXCEPTION 'client_save_party_proposal toca cotizaciones/reservas/pagos. Abortando.';
  END IF;

  SELECT p.prosrc INTO v_src
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_get_party_proposal';
  IF v_src ~* '(INSERT[[:space:]]+INTO|UPDATE[[:space:]]+[a-z_."]+[[:space:]]+SET|DELETE[[:space:]]+FROM|TRUNCATE)' THEN
    RAISE EXCEPTION 'client_get_party_proposal contiene DML. Abortando.';
  END IF;

  -- 6. Los tres indices unicos en los que se apoya el anti-duplicado siguen
  --    ahi. Si alguien los quitara, estas funciones dejarian de ser seguras.
  SELECT count(*) INTO v_n FROM pg_indexes
  WHERE schemaname = 'public'
    AND indexname IN ('ux_pp_event_viva', 'ux_ppi_servicio_unico', 'ux_ppi_quote');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Faltan indices unicos de anti-duplicado (hay % de 3). Abortando.', v_n;
  END IF;

  -- 7. No se creo ningun trigger en las tablas de propuestas: guardar no
  --    puede disparar notificaciones.
  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
  WHERE c.relname IN ('party_proposals', 'party_proposal_items')
    AND NOT t.tgisinternal;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Aparecieron % triggers en las tablas de propuestas. Abortando.', v_n;
  END IF;

  -- 8. La columna de evidencia existe, es jsonb y es NULLABLE. Si quedara
  --    NOT NULL romperia cualquier insercion de un servicio sin proveedor.
  SELECT count(*) INTO v_n
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
    AND column_name = 'group_snapshot'
    AND data_type = 'jsonb' AND is_nullable = 'YES';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'group_snapshot no quedo como jsonb nullable. Abortando.';
  END IF;

  -- 9. LA FK NO SE TOCO. Tiene que seguir siendo ON DELETE SET NULL, que es
  --    como la dejo sql/736. Si alguien la cambiara, la logica de
  --    `proveedor_perdido` dejaria de tener sentido y habria que revisarla.
  SELECT count(*) INTO v_n
  FROM pg_constraint con
  JOIN pg_class c ON c.oid = con.conrelid
  WHERE c.relname = 'party_proposal_items'
    AND con.conname = 'party_proposal_items_group_id_fkey'
    AND con.confdeltype = 'n';          -- 'n' = SET NULL
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'La FK de group_id ya no es ON DELETE SET NULL. Abortando.';
  END IF;

  -- 10. Ninguna columna existente perdio su nullability ni su tipo: se
  --     comprueban las que estas funciones escriben.
  SELECT count(*) INTO v_n
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
    AND ((column_name = 'group_id'         AND is_nullable = 'YES')
      OR (column_name = 'duration_hours'   AND is_nullable = 'YES')
      OR (column_name = 'category_details' AND is_nullable = 'NO')
      OR (column_name = 'item_status'      AND is_nullable = 'NO')
      OR (column_name = 'slot_no'          AND is_nullable = 'NO'));
  IF v_n <> 5 THEN
    RAISE EXCEPTION 'Las columnas existentes no estan como se esperaba (% de 5). Abortando.', v_n;
  END IF;

  RAISE NOTICE 'sql/748 OK — client_save_party_proposal (SECDEF, VOLATILE, sin DELETE, sin tocar quotes/reservas/pagos, con control de version FOR UPDATE) y client_get_party_proposal (SECDEF, STABLE, sin DML) creadas; group_snapshot jsonb nullable añadida; FK group_id sigue ON DELETE SET NULL; anon sin acceso; 3 indices unicos presentes; 0 triggers; propuestas cotizadas protegidas.';
END;
$post$;

COMMIT;
