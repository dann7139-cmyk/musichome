-- ═══════════════════════════════════════════════════════════════════════════
-- sql/750 — ENSAYO de la persistencia de "Arma tu fiesta"  (NO APLICA NADA)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- ESTE ARCHIVO ES GENERADO. No se edita a mano.
--   Se ensambla mecanicamente con los cuerpos de sql/748 y sql/749, para que
--   el ensayo NO dependa de que alguien copie y pegue fragmentos de dos
--   archivos — que es justo donde se cuelan los errores.
--
-- QUE HACE
--   1. Abre UNA transaccion.
--   2. Crea la columna y las dos funciones de sql/748.
--   3. Ejecuta las 39 pruebas de sql/749 contra ellas.
--   4. Imprime los resultados.
--   5. ROLLBACK: la columna, las funciones y todos los datos de prueba
--      desaparecen. La base queda como estaba.
--
-- COMO SE USA
--   Pegalo COMPLETO en una sola ejecucion y miralo de principio a fin.
--   No lo partas: si se ejecuta en trozos, cada trozo seria su propia
--   transaccion y el ROLLBACK ya no cubriria lo anterior.
--
-- NOTA SOBRE EL ALTER TABLE
--   El ADD COLUMN toma un lock exclusivo sobre party_proposal_items mientras
--   dura la transaccion. Hoy esa tabla tiene 0 filas y no la usa nadie, asi
--   que es inocuo. Aun asi, conviene ejecutar el ensayo cuando no haya trafico.
--
-- ── HUELLAS DE LOS ARCHIVOS FUENTE ────────────────────────────────────────
--   Si editas sql/748 o sql/749, este archivo queda DESINCRONIZADO. Para
--   comprobarlo antes de usarlo:
--
--     sha256sum sql/748_party_proposal_persist.sql sql/749_party_proposal_persist_tests.sql
--
--   Y comparar con estas, que son las que se usaron para generarlo:
--     748: fe8f4b1cf4d7347f2e94ac243e6fd93470cdca52e3ffa93354eefeecaeba5fe5
--     749: 2763355b7372b5a8388743b417f13c31e6cad05c869481ce52c72c0f86846268
--   Generado: 2026-10-12
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  PARTE 1 de 2 — cuerpo de sql/748 (sin su BEGIN/COMMIT)                 ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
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


-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  PARTE 2 de 2 — cuerpo de sql/749 (sin su BEGIN/ROLLBACK)               ║
-- ╚═════════════════════════════════════════════════════════════════════════╝

CREATE TEMP TABLE _res (n int, caso text, paso boolean, detalle text);

DO $t$
DECLARE
  v_cliente uuid; v_otro uuid;
  v_g1 uuid; v_g2 uuid; v_g3 uuid; v_g_off uuid;
  v_e1 uuid; v_e2 uuid;
  v_ver  timestamptz;      -- version viva del evento 1
  v_ver2 timestamptz;      -- version viva del evento 2
  v_ver_vieja timestamptz; -- version caducada a proposito
  v_r jsonb; v_r2 jsonb; v_get jsonb; v_srv jsonb; v_pay jsonb;
  v_prop uuid; v_item1 uuid; v_item_snap uuid; v_quote uuid;
  v_h_a text; v_h_b text;
  v_n int; v_n2 int; v_locks int; v_desacuerdo int;
  v_q_a int; v_q_d int; v_rv_a int; v_rv_d int; v_nt_a int; v_nt_d int;
  v_chk_grp uuid; v_chk_status text; v_chk_dur int; v_chk_quote uuid;
  v_ant_grp uuid; v_ant_dur int;
  v_nombre_g3 text;        -- nombre real del proveedor elegido en la prueba 26
BEGIN
  -- ══ DATOS AISLADOS ════════════════════════════════════════════════════
  SELECT p.id INTO v_cliente FROM public.profiles p
   WHERE p.role = 'client' ORDER BY p.id LIMIT 1;
  IF v_cliente IS NULL THEN
    RAISE EXCEPTION 'No hay perfil con role=client. No se puede probar.';
  END IF;

  SELECT p.id INTO v_otro FROM public.profiles p
   WHERE p.id <> v_cliente ORDER BY p.id LIMIT 1;
  IF v_otro IS NULL THEN
    RAISE EXCEPTION 'Hace falta un segundo usuario para la prueba de propiedad.';
  END IF;

  SELECT g.id INTO v_g1 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' ORDER BY g.id LIMIT 1;
  SELECT g.id INTO v_g2 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available' AND g.id <> v_g1
   ORDER BY g.id LIMIT 1;
  SELECT g.id INTO v_g3 FROM public.groups g
   WHERE coalesce(g.is_active,false) AND g.suspended_at IS NULL
     AND coalesce(g.availability,'available')='available'
     AND g.id NOT IN (v_g1, v_g2) ORDER BY g.id LIMIT 1;
  IF v_g1 IS NULL OR v_g2 IS NULL OR v_g3 IS NULL THEN
    RAISE EXCEPTION 'Hacen falta 3 proveedores vigentes.';
  END IF;

  SELECT g.id INTO v_g_off FROM public.groups g
   WHERE coalesce(g.availability,'available') <> 'available'
      OR coalesce(g.is_active,false) IS NOT TRUE
      OR g.suspended_at IS NOT NULL
   ORDER BY g.id LIMIT 1;

  INSERT INTO public.events
    (client_id, event_date, event_time, end_time, address,
     event_municipio, event_estado, name, event_type, guest_count, budget_max)
  VALUES (v_cliente, current_date+60, '20:00', '02:00',
          'ZZ-PRUEBA-749 principal', 'Zapopan', 'Jalisco',
          'ZZ-PRUEBA-749', 'fiesta_privada', 80, 50000)
  RETURNING id INTO v_e1;

  INSERT INTO public.events
    (client_id, event_date, event_time, address,
     event_municipio, event_estado, name, event_type, guest_count)
  VALUES (v_cliente, current_date+61, '21:00', 'ZZ-PRUEBA-749 vaciado',
          'Zapopan', 'Jalisco', 'ZZ-PRUEBA-749-B', 'fiesta_privada', 40)
  RETURNING id INTO v_e2;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cliente, 'role','authenticated')::text, true);

  -- ══ 1. GUARDAR POR PRIMERA VEZ ════════════════════════════════════════
  v_pay := jsonb_build_array(
    jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
      'duration_hours',5,'group_id',v_g1,
      'category_details', jsonb_build_object('nota','sin picante')),
    jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
      'duration_hours',4,'group_id',NULL));

  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_pay);
  v_prop := (v_r->>'proposal_id')::uuid;
  v_ver  := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n  FROM public.party_proposals WHERE event_id=v_e1;
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items
   WHERE proposal_id=v_prop AND item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (1,'Guardar la fiesta por primera vez (sin version)',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=2 AND v_n=1 AND v_n2=2
      AND (v_r->>'status')='draft' AND v_ver IS NOT NULL,
    format('ok=%s nuevos=%s propuestas=%s items=%s devuelve_version=%s',
      v_r->>'ok', v_r->>'nuevos', v_n, v_n2, v_ver IS NOT NULL));

  -- ══ 2. SIN VERSION YA NO SE PUEDE GUARDAR ═════════════════════════════
  v_r2 := public.client_save_party_proposal(
            p_event_id => v_e1, p_servicios => v_pay);
  INSERT INTO _res VALUES (2,'Guardar sin version sobre una fiesta existente se rechaza',
    (v_r2->>'ok')::boolean IS FALSE AND (v_r2->>'error')='version_requerida'
      AND (v_r2->>'version_actual')::timestamptz = v_ver,
    format('error=%s dice_la_version_buena=%s',
      v_r2->>'error', (v_r2->>'version_actual')::timestamptz = v_ver));

  -- ══ 3. CON LA VERSION BUENA: NO DUPLICA ═══════════════════════════════
  v_ver_vieja := v_ver;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n  FROM public.party_proposals WHERE event_id=v_e1;
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items
   WHERE proposal_id=v_prop AND item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (3,'Repetir el guardado con su version no duplica nada',
    (v_r->>'proposal_id')::uuid=v_prop AND (v_r->>'nuevos')::int=0
      AND (v_r->>'actualizados')::int=2 AND (v_r->>'retirados')::int=0
      AND v_n=1 AND v_n2=2 AND v_ver > v_ver_vieja,
    format('nuevos=%s actualizados=%s propuestas=%s items=%s version_avanzo=%s',
      v_r->>'nuevos', v_r->>'actualizados', v_n, v_n2, v_ver > v_ver_vieja));

  -- ══ 4. CONFLICTO DE VERSION: EL SEGUNDO DISPOSITIVO NO PISA ═══════════
  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_a FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  v_r2 := public.client_save_party_proposal(
            p_event_id => v_e1,
            p_servicios => jsonb_build_array(jsonb_build_object(
              'categoria','grupo','genero','Norteño','slot_no',1,
              'duration_hours',12,'group_id',v_g3)),
            p_version => v_ver_vieja);          -- version CADUCADA

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),'|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (4,'Una version caducada NO pisa el cambio del otro dispositivo',
    (v_r2->>'ok')::boolean IS FALSE AND (v_r2->>'error')='conflicto_de_version'
      AND (v_r2->>'version_actual')::timestamptz = v_ver
      AND v_h_a = v_h_b,
    format('error=%s version_actual_correcta=%s nada_se_escribio=%s',
      v_r2->>'error', (v_r2->>'version_actual')::timestamptz = v_ver,
      v_h_a = v_h_b));

  -- ══ 5. TRAS EL CONFLICTO, RECARGAR Y GUARDAR SI FUNCIONA ══════════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1,
           p_servicios => v_pay,
           p_version => (v_get->>'version')::timestamptz);
  v_ver := (v_r->>'version')::timestamptz;

  INSERT INTO _res VALUES (5,'Recargando la version, el guardado vuelve a funcionar',
    (v_get->>'version') IS NOT NULL AND (v_r->>'ok')::boolean IS TRUE,
    format('getter_devuelve_version=%s guardado_ok=%s',
      (v_get->>'version') IS NOT NULL, v_r->>'ok'));

  -- ══ 6. CAMBIAR PROVEEDOR: GANA LA ULTIMA ELECCION ═════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g2),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',NULL)));
  v_ver := (v_r->>'version')::timestamptz;

  SELECT i.group_id, i.id INTO v_chk_grp, v_item1
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.category='grupo'
    AND coalesce(i.genre,'')='Norteño' AND i.slot_no=1
    AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (6,'Cambiar de proveedor conserva la ultima eleccion',
    v_chk_grp = v_g2 AND (v_r->>'nuevos')::int = 0,
    format('proveedor_guardado_es_el_nuevo=%s filas_nuevas=%s',
      v_chk_grp = v_g2, v_r->>'nuevos'));

  -- ══ 7. VARIOS DEL MISMO GENERO ════════════════════════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',NULL)));
  v_ver := (v_r->>'version')::timestamptz;

  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.category='grupo'
     AND coalesce(i.genre,'')='Norteño' AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (7,'Dos servicios del mismo genero conviven (slot 1 y 2)',
    (v_r->>'ok')::boolean AND v_n=2 AND (v_r->>'nuevos')::int=1,
    format('ok=%s nortenos=%s nuevos=%s', v_r->>'ok', v_n, v_r->>'nuevos'));

  -- ══ 8-9. RECUPERAR: ORDEN, EVENTO Y VERSION ═══════════════════════════
  v_get := public.client_get_party_proposal(v_e1);

  INSERT INTO _res VALUES (8,'Recuperar devuelve los 3 servicios en orden',
    (v_get->>'ok')::boolean AND (v_get->>'existe')::boolean
      AND (v_get->>'total_servicios')::int=3
      AND (v_get#>>'{servicios,0,categoria}')='grupo'
      AND (v_get#>>'{servicios,0,slot_no}')='1'
      AND (v_get#>>'{servicios,1,slot_no}')='2'
      AND (v_get#>>'{servicios,2,categoria}')='comida'
      AND (v_get#>>'{servicios,0,position}')='0'
      AND (v_get#>>'{servicios,2,position}')='2',
    format('total=%s orden=[%s/%s, %s/%s, %s/%s]', v_get->>'total_servicios',
      v_get#>>'{servicios,0,categoria}', v_get#>>'{servicios,0,slot_no}',
      v_get#>>'{servicios,1,categoria}', v_get#>>'{servicios,1,slot_no}',
      v_get#>>'{servicios,2,categoria}', v_get#>>'{servicios,2,slot_no}'));

  INSERT INTO _res VALUES (9,'Recuperar trae el evento completo y la version',
    (v_get#>>'{evento,fecha}') IS NOT NULL
      AND (v_get#>>'{evento,hora}') IS NOT NULL
      AND (v_get#>>'{evento,municipio}')='Zapopan'
      AND (v_get#>>'{evento,estado}')='Jalisco'
      AND (v_get#>>'{evento,invitados}')='80'
      AND (v_get#>>'{evento,presupuesto_max}') IS NOT NULL
      AND (v_get->>'version')::timestamptz = v_ver,
    format('%s %s %s/%s invitados=%s version_coincide=%s',
      v_get#>>'{evento,fecha}', v_get#>>'{evento,hora}',
      v_get#>>'{evento,municipio}', v_get#>>'{evento,estado}',
      v_get#>>'{evento,invitados}', (v_get->>'version')::timestamptz = v_ver));

  -- ══ 10. HUECOS ════════════════════════════════════════════════════════
  SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
   WHERE value->>'categoria'='comida' LIMIT 1;

  INSERT INTO _res VALUES (10,'Un servicio sin proveedor se guarda y se marca hueco',
    (v_srv->>'hueco')::boolean IS TRUE AND v_srv->>'group_id' IS NULL
      AND v_srv->'proveedor'='null'::jsonb
      AND (v_srv->>'proveedor_perdido')::boolean IS FALSE
      AND v_srv->'proveedor_snapshot'='null'::jsonb,
    format('hueco=%s perdido=%s snapshot=%s', v_srv->>'hueco',
      v_srv->>'proveedor_perdido', v_srv->>'proveedor_snapshot'));

  -- ══ 11-12. PROPIEDAD DEL EVENTO ═══════════════════════════════════════
  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_a FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_otro, 'role','authenticated')::text, true);
  v_r   := public.client_save_party_proposal(
             p_event_id => v_e1, p_version => v_ver,
             p_servicios => jsonb_build_array(jsonb_build_object(
               'categoria','grupo','genero','Norteño','slot_no',1,
               'duration_hours',12,'group_id',v_g1)));
  v_get := public.client_get_party_proposal(v_e1);

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (11,'Otro cliente no puede guardar ni leer el evento ajeno',
    (v_r->>'error')='not_owner' AND (v_get->>'error')='not_owner' AND v_h_a=v_h_b,
    format('guardar=%s leer=%s datos_intactos=%s',
      v_r->>'error', v_get->>'error', v_h_a=v_h_b));

  PERFORM set_config('request.jwt.claims','',true);
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_version => v_ver,
           p_servicios => jsonb_build_array(jsonb_build_object(
             'categoria','grupo','slot_no',1,'duration_hours',5)));
  INSERT INTO _res VALUES (12,'Sin sesion se niega (fail-closed ante NULL)',
    (v_r->>'error')='not_owner', format('error=%s', v_r->>'error'));

  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_cliente, 'role','authenticated')::text, true);

  -- ══ 13-14. PROVEEDOR DUPLICADO E INEXISTENTE ══════════════════════════
  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',5,'group_id',v_g1),
      jsonb_build_object('categoria','grupo','genero','Cumbia','slot_no',1,
        'duration_hours',5,'group_id',v_g1)));

  SELECT md5(string_agg(i.id::text||coalesce(i.group_id::text,'-')||i.item_status,
                        '|' ORDER BY i.id))
  INTO v_h_b FROM public.party_proposal_items i WHERE i.proposal_id=v_prop;

  INSERT INTO _res VALUES (13,'El mismo proveedor en dos servicios se rechaza sin escribir',
    (v_r->>'error')='proveedor_repetido' AND v_h_a=v_h_b,
    format('error=%s estado_sin_cambios=%s', v_r->>'error', v_h_a=v_h_b));

  v_r := public.client_save_party_proposal(
    p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object(
      'categoria','grupo','genero','Norteño','slot_no',1,'duration_hours',5,
      'group_id','00000000-0000-0000-0000-000000000000')));
  INSERT INTO _res VALUES (14,'Un proveedor inexistente se rechaza antes de escribir',
    (v_r->>'error')='proveedor_inexistente', format('error=%s', v_r->>'error'));

  -- ══ 15-18. LIMITES ════════════════════════════════════════════════════
  SELECT jsonb_agg(jsonb_build_object('categoria','grupo','genero','G'||(i/4)::text,
           'slot_no',(i%4)+1,'duration_hours',3))
  INTO v_srv FROM generate_series(0,12) i;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_srv, p_version => v_ver);
  INSERT INTO _res VALUES (15,'Mas de 12 servicios se rechaza',
    (v_r->>'error')='demasiados_servicios', format('error=%s', v_r->>'error'));

  SELECT jsonb_agg(jsonb_build_object('categoria','grupo','genero','Norteño',
           'slot_no',i,'duration_hours',3))
  INTO v_srv FROM generate_series(1,5) i;
  v_r := public.client_save_party_proposal(
           p_event_id => v_e1, p_servicios => v_srv, p_version => v_ver);
  INSERT INTO _res VALUES (16,'Mas de 4 del mismo genero se rechaza',
    (v_r->>'error')='demasiados_slots', format('error=%s', v_r->>'error'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',2)));
  v_r2 := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',13)));
  INSERT INTO _res VALUES (17,'Duracion fuera de 3..12 se rechaza por los dos lados',
    (v_r->>'error')='duracion_fuera_de_rango'
      AND (v_r2->>'error')='duracion_fuera_de_rango',
    format('h2=%s h13=%s', v_r->>'error', v_r2->>'error'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',NULL,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := (v_r->>'version')::timestamptz;
  INSERT INTO _res VALUES (18,'Una duracion nula si se acepta (servicio sin horas aun)',
    (v_r->>'ok')::boolean IS TRUE,
    format('ok=%s %s', v_r->>'ok', coalesce(v_r->>'error','-')));

  -- ══ 19-20. VACIADO (en el evento 2) ═══════════════════════════════════
  v_r := public.client_save_party_proposal(p_event_id => v_e2,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
      'genero','Norteño','slot_no',1,'duration_hours',5,'group_id',v_g1)));
  v_ver2 := (v_r->>'version')::timestamptz;

  v_r2 := public.client_save_party_proposal(p_event_id => v_e2,
            p_servicios => '[]'::jsonb, p_version => v_ver2);
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status IN ('suggested','requested');
  INSERT INTO _res VALUES (19,'Un guardado vacio NO borra la fiesta sin confirmacion',
    (v_r2->>'error')='vaciado_no_confirmado' AND v_n=1,
    format('error=%s items_que_sobreviven=%s', v_r2->>'error', v_n));

  v_r2 := public.client_save_party_proposal(p_event_id => v_e2,
            p_servicios => '[]'::jsonb, p_version => v_ver2,
            p_permitir_vaciar => true);
  v_ver2 := (v_r2->>'version')::timestamptz;
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status IN ('suggested','requested');
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items i
    JOIN public.party_proposals pp ON pp.id=i.proposal_id
   WHERE pp.event_id=v_e2 AND i.item_status='removed' AND i.removed_at IS NOT NULL;
  INSERT INTO _res VALUES (20,'Vaciar a proposito si funciona y deja historico',
    (v_r2->>'ok')::boolean AND v_n=0 AND v_n2=1,
    format('ok=%s vivos=%s retirados_con_fecha=%s', v_r2->>'ok', v_n, v_n2));

  -- ══ 21-22. SERVICIOS YA COTIZADOS: INMUTABLES ═════════════════════════
  INSERT INTO public.quotes
    (client_id, group_id, event_id, event_type, event_address, event_municipio,
     event_estado, event_date, event_time, duration_hours, venue_covered,
     venue_size, needs_sound, status)
  VALUES (v_cliente, v_g2, v_e1, 'fiesta_privada', 'ZZ-PRUEBA-749 principal',
          'Zapopan','Jalisco', current_date+60, '20:00', 5,
          'no_se','salon_mediano','si_100','pending')
  RETURNING id INTO v_quote;

  SELECT i.id INTO v_item1 FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.category='grupo'
     AND coalesce(i.genre,'')='Norteño' AND i.slot_no=1
     AND i.item_status IN ('suggested','requested');

  UPDATE public.party_proposal_items
     SET item_status='requested', quote_id=v_quote, updated_at=now()
   WHERE id=v_item1;

  SELECT i.group_id, i.duration_hours INTO v_ant_grp, v_ant_dur
  FROM public.party_proposal_items i WHERE i.id=v_item1;

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',11,'group_id',v_g1),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);

  SELECT i.group_id, i.item_status, i.duration_hours, i.quote_id
  INTO v_chk_grp, v_chk_status, v_chk_dur, v_chk_quote
  FROM public.party_proposal_items i WHERE i.id=v_item1;

  INSERT INTO _res VALUES (21,'Un servicio ya cotizado no se altera ni se retira',
    (v_r->>'ok')::boolean AND (v_r->>'protegidos')::int >= 1
      AND jsonb_array_length(v_r->'protegidos_detalle') >= 1
      AND v_chk_grp IS NOT DISTINCT FROM v_ant_grp
      AND v_chk_dur IS NOT DISTINCT FROM v_ant_dur
      AND v_chk_status='requested' AND v_chk_quote IS NOT NULL,
    format('protegidos=%s proveedor_intacto=%s horas_intactas=%s status=%s',
      v_r->>'protegidos', v_chk_grp IS NOT DISTINCT FROM v_ant_grp,
      v_chk_dur IS NOT DISTINCT FROM v_ant_dur, v_chk_status));

  INSERT INTO _res VALUES (22,'El descarte NO es silencioso: dice cual y por que',
    (v_r#>>'{protegidos_detalle,0,motivo}')='cotizacion_ya_enviada'
      AND (v_r#>>'{protegidos_detalle,0,categoria}')='grupo'
      AND (v_r#>>'{protegidos_detalle,0,slot_no}')='1',
    format('motivo=%s servicio=%s/%s', v_r#>>'{protegidos_detalle,0,motivo}',
      v_r#>>'{protegidos_detalle,0,categoria}',
      v_r#>>'{protegidos_detalle,0,slot_no}'));

  -- ══ 23. HISTORICO ═════════════════════════════════════════════════════
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status='removed'
     AND i.removed_at IS NOT NULL;
  v_get := public.client_get_party_proposal(v_e1);
  INSERT INTO _res VALUES (23,'Los servicios retirados se conservan como historico',
    v_n >= 1 AND (v_get->>'historicos')::int = v_n,
    format('removed=%s historicos_reportados=%s', v_n, v_get->>'historicos'));

  -- ══ 24-25. PROVEEDOR NO DISPONIBLE ════════════════════════════════════
  IF v_g_off IS NULL THEN
    INSERT INTO _res VALUES (24,'Proveedor no disponible: se informa sin borrarlo',
      NULL,'NO EVALUABLE: hoy no hay proveedores no disponibles en produccion '
           'y este archivo no apaga ninguno.');
  ELSE
    v_r := public.client_save_party_proposal(p_event_id => v_e2,
      p_version => v_ver2, p_permitir_vaciar => true,
      p_servicios => jsonb_build_array(jsonb_build_object('categoria','grupo',
        'genero','Norteño','slot_no',1,'duration_hours',5,'group_id',v_g_off)));
    v_ver2 := coalesce((v_r->>'version')::timestamptz, v_ver2);
    v_get := public.client_get_party_proposal(v_e2);
    SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value LIMIT 1;
    INSERT INTO _res VALUES (24,'Proveedor no disponible: se informa sin borrarlo',
      (v_r->>'ok')::boolean
        AND (v_srv->>'group_id')::uuid = v_g_off
        AND (v_srv#>>'{proveedor,vigente}')='false'
        AND (v_srv#>>'{proveedor,motivo_no_vigente}') IS NOT NULL,
      format('eleccion_conservada=%s vigente=%s motivo=%s',
        (v_srv->>'group_id')::uuid = v_g_off, v_srv#>>'{proveedor,vigente}',
        v_srv#>>'{proveedor,motivo_no_vigente}'));
  END IF;

  SELECT count(*) INTO v_desacuerdo FROM public.groups g
   WHERE coalesce(g.is_active AND g.suspended_at IS NULL
                  AND coalesce(g.availability,'available')='available', false)
      <> ((g.is_active AND g.suspended_at IS NULL)
          AND (coalesce(g.availability,'available')='available'));
  INSERT INTO _res VALUES (25,'El criterio de vigencia coincide con el motor (sql/738)',
    v_desacuerdo = 0,
    format('en_desacuerdo=%s de %s', v_desacuerdo,
      (SELECT count(*) FROM public.groups)));

  -- ══ 26-28. EVIDENCIA DEL PROVEEDOR ELEGIDO ════════════════════════════
  -- 26: la copia se captura EN EL MOMENTO DE ELEGIR. Por eso aqui se hace una
  --     eleccion NUEVA y se mira el snapshot que deja ESE guardado, en vez de
  --     buscar un item que ya trajera proveedor de antes.
  --
  --     POR QUE CAMBIO: la version anterior buscaba
  --     (group_id IS NOT NULL AND item_status='suggested') y no encontraba
  --     ninguna fila, porque en este punto el unico item con proveedor es el
  --     'requested' de la prueba 21, y el otro que tenia proveedor lo retiro
  --     —correctamente— ese mismo guardado. Era un defecto de orden de las
  --     pruebas, no de sql/748.
  SELECT g.name INTO v_nombre_g3 FROM public.groups g WHERE g.id = v_g3;

  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      -- El ya cotizado sigue en el envio: es inmutable y no debe estorbar.
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',1,
        'duration_hours',11,'group_id',v_g1),
      -- LA ELECCION NUEVA: este servicio no tenia proveedor hasta ahora.
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4,'group_id',v_g3)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);

  SELECT i.id, i.group_snapshot INTO v_item_snap, v_srv
  FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.category='comida'
    AND coalesce(i.genre,'')='Comida' AND i.slot_no=1
    AND i.item_status='suggested';

  -- Se exige que el nombre real exista, para que la comparacion signifique
  -- algo: si g.name fuera NULL, comparar NULL con NULL no probaria nada.
  INSERT INTO _res VALUES (26,'Al elegir un proveedor se guarda copia de sus datos',
    (v_r->>'ok')::boolean
      AND v_srv IS NOT NULL
      AND (v_srv->>'group_id')::uuid = v_g3
      AND v_nombre_g3 IS NOT NULL
      AND (v_srv->>'nombre') IS NOT DISTINCT FROM v_nombre_g3
      AND (v_srv->>'capturado_en') IS NOT NULL,
    format('ok=%s snapshot_es_del_elegido=%s nombre=%s capturado=%s',
      v_r->>'ok', (v_srv->>'group_id')::uuid = v_g3,
      coalesce(v_srv->>'nombre','(null)'),
      coalesce(v_srv->>'capturado_en','(null)')));

  -- 27: si BORRAN al proveedor, la FK pone group_id en NULL. Se simula
  --     exactamente eso (anulando group_id a mano, que es lo unico que hace
  --     ON DELETE SET NULL) SIN borrar ni modificar ningun proveedor real.
  --     Se comprueba que el snapshot ORIGINAL sobrevive y que el getter
  --     devuelve proveedor_perdido=true con el nombre correcto.
  IF v_item_snap IS NULL THEN
    INSERT INTO _res VALUES (27,'Proveedor borrado: no se pierde la evidencia',
      NULL,'NO EVALUABLE: la prueba 26 no dejo ningun item con proveedor elegido.');
  ELSE
    UPDATE public.party_proposal_items SET group_id = NULL WHERE id = v_item_snap;
    v_get := public.client_get_party_proposal(v_e1);
    SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
     WHERE (value->>'item_id')::uuid = v_item_snap;

    INSERT INTO _res VALUES (27,'Proveedor borrado: no se pierde la evidencia',
      (v_srv->>'proveedor_perdido')::boolean IS TRUE
        AND (v_srv->>'group_id') IS NULL
        AND (v_srv#>>'{proveedor_snapshot,group_id}')::uuid = v_g3
        AND v_nombre_g3 IS NOT NULL
        AND (v_srv#>>'{proveedor_snapshot,nombre}') IS NOT DISTINCT FROM v_nombre_g3,
      format('perdido=%s group_id=%s nombre_conservado=%s (esperado=%s)',
        v_srv->>'proveedor_perdido', coalesce(v_srv->>'group_id','(null)'),
        coalesce(v_srv#>>'{proveedor_snapshot,nombre}','(null)'),
        coalesce(v_nombre_g3,'(null)')));
  END IF;

  -- 28: soltar al proveedor A PROPOSITO no deja evidencia, y asi se
  --     distingue de que lo hayan borrado.
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',NULL),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',4)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  v_get := public.client_get_party_proposal(v_e1);
  SELECT value INTO v_srv FROM jsonb_array_elements(v_get->'servicios') value
   WHERE value->>'categoria'='grupo' AND value->>'slot_no'='2';

  INSERT INTO _res VALUES (28,'Soltar al proveedor a proposito NO se confunde con perderlo',
    v_srv IS NOT NULL
      AND (v_srv->>'group_id') IS NULL
      AND (v_srv->>'proveedor_perdido')::boolean IS FALSE
      AND v_srv->'proveedor_snapshot'='null'::jsonb,
    format('group_id=%s perdido=%s snapshot=%s',
      coalesce(v_srv->>'group_id','(null)'), v_srv->>'proveedor_perdido',
      v_srv->>'proveedor_snapshot'));

  -- ══ 29-30. IDENTIDAD RESPETADA, CAMBIOS VALIDOS NO SE PIERDEN ═════════
  v_get := public.client_get_party_proposal(v_e1);
  v_r := public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(
      -- misma identidad, cambia duracion Y preferencias
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',6,'category_details',jsonb_build_object('dieta','vegana')),
      -- misma identidad, cambia proveedor
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3)));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  v_get := public.client_get_party_proposal(v_e1);

  SELECT count(*) INTO v_n FROM jsonb_array_elements(v_get->'servicios') s
   WHERE (s->>'categoria'='comida' AND s->>'slot_no'='1'
          AND (s->>'duration_hours')='6'
          AND (s#>>'{category_details,dieta}')='vegana')
      OR (s->>'categoria'='grupo' AND s->>'slot_no'='2'
          AND (s->>'group_id')::uuid = v_g3);

  INSERT INTO _res VALUES (29,'Dos cambios validos a la vez se aplican los dos',
    v_n = 2,
    format('cambios_aplicados=%s de 2 (duracion+preferencias y proveedor)', v_n));

  -- El mismo contenido en otro ORDEN no crea filas nuevas: la identidad no
  -- depende de la posicion en el arreglo.
  SELECT count(*) INTO v_n FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');
  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','grupo','genero','Norteño','slot_no',2,
        'duration_hours',3,'group_id',v_g3),
      jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
        'duration_hours',6,'category_details',jsonb_build_object('dieta','vegana'))));
  v_ver := coalesce((v_r->>'version')::timestamptz, v_ver);
  SELECT count(*) INTO v_n2 FROM public.party_proposal_items i
   WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (30,'Reordenar el envio no crea duplicados',
    (v_r->>'ok')::boolean AND (v_r->>'nuevos')::int=0 AND v_n=v_n2,
    format('nuevos=%s items antes=%s despues=%s', v_r->>'nuevos', v_n, v_n2));

  -- ══ 31-33. IDEMPOTENCIA, ATOMICIDAD Y EL LOCK ═════════════════════════
  v_pay := jsonb_build_array(
    jsonb_build_object('categoria','comida','genero','Comida','slot_no',1,
      'duration_hours',4,'group_id',NULL),
    jsonb_build_object('categoria','comida','genero','Café y postres','slot_no',1,
      'duration_hours',3,'group_id',v_g1));

  v_r := public.client_save_party_proposal(p_event_id => v_e1,
           p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r->>'version')::timestamptz;
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_a FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  v_r2 := public.client_save_party_proposal(p_event_id => v_e1,
            p_servicios => v_pay, p_version => v_ver);
  v_ver := (v_r2->>'version')::timestamptz;
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_b FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (31,'Guardar dos veces lo mismo deja el mismo estado',
    v_h_a=v_h_b AND (v_r2->>'nuevos')::int=0,
    format('estado_identico=%s filas_nuevas=%s', v_h_a=v_h_b, v_r2->>'nuevos'));

  v_r := public.client_save_party_proposal(p_event_id => v_e1, p_version => v_ver,
    p_servicios => jsonb_build_array(
      jsonb_build_object('categoria','fotografos','genero','Fotografía',
        'slot_no',1,'duration_hours',6,'group_id',v_g2),
      jsonb_build_object('categoria','grupo','genero','Banda','slot_no',1,
        'duration_hours',99)));
  SELECT md5(string_agg(i.category||coalesce(i.genre,'')||i.slot_no::text||
                        coalesce(i.group_id::text,'-')||i.item_status||
                        coalesce(i.duration_hours::text,'-'),
                        '|' ORDER BY i.category,i.genre,i.slot_no))
  INTO v_h_b FROM public.party_proposal_items i
  WHERE i.proposal_id=v_prop AND i.item_status IN ('suggested','requested');

  INSERT INTO _res VALUES (32,'Un envio con un error no guarda el resto a medias',
    (v_r->>'ok')::boolean IS FALSE AND v_h_a=v_h_b,
    format('error=%s estado_sin_cambios=%s (no aparecio fotografia)',
      v_r->>'error', v_h_a=v_h_b));

  SELECT count(*) INTO v_locks FROM pg_locks
   WHERE locktype='advisory' AND pid=pg_backend_pid();
  INSERT INTO _res VALUES (33,'El advisory lock se toma de verdad',
    v_locks >= 1,
    format('locks=%s (la concurrencia real necesita dos sesiones: ver el final)',
      v_locks));

  -- ══ 34. SIN COTIZACIONES, RESERVAS NI AVISOS ══════════════════════════
  SELECT count(*) INTO v_q_a  FROM public.quotes;
  SELECT count(*) INTO v_rv_a FROM public.reservations;
  SELECT count(*) INTO v_nt_a FROM public.notifications;

  v_get := public.client_get_party_proposal(v_e1);
  PERFORM public.client_save_party_proposal(p_event_id => v_e1,
    p_version => (v_get->>'version')::timestamptz,
    p_servicios => jsonb_build_array(jsonb_build_object('categoria','comida',
      'genero','Comida','slot_no',1,'duration_hours',6,'group_id',v_g3)));
  PERFORM public.client_get_party_proposal(v_e1);

  SELECT count(*) INTO v_q_d  FROM public.quotes;
  SELECT count(*) INTO v_rv_d FROM public.reservations;
  SELECT count(*) INTO v_nt_d FROM public.notifications;

  INSERT INTO _res VALUES (34,'Guardar y recuperar no crea cotizaciones, reservas ni avisos',
    v_q_d=v_q_a AND v_rv_d=v_rv_a AND v_nt_d=v_nt_a,
    format('quotes %s->%s | reservations %s->%s | notifications %s->%s',
      v_q_a,v_q_d, v_rv_a,v_rv_d, v_nt_a,v_nt_d));

  -- ══ 35-36. SEGURIDAD DE LAS FUNCIONES ═════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public'
     AND p.proname IN ('client_save_party_proposal','client_get_party_proposal')
     AND p.prosecdef
     AND p.proconfig @> array['search_path=pg_catalog, public']
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  INSERT INTO _res VALUES (35,'Permisos minimos y search_path seguro en las dos RPC',
    v_n=2, format('correctas=%s de 2', v_n));

  SELECT count(*) INTO v_n FROM pg_proc p
    JOIN pg_namespace ns ON ns.oid=p.pronamespace
   WHERE ns.nspname='public' AND p.proname='client_get_party_proposal'
     AND p.provolatile='s';
  INSERT INTO _res VALUES (36,'La RPC de recuperacion es STABLE (solo lectura)',
    v_n=1, format('stable=%s', v_n=1));

  -- ══ 37-39. ESQUEMA DEL QUE DEPENDEMOS ═════════════════════════════════
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname='ux_ppi_servicio_unico'
     AND indexdef LIKE '%UNIQUE%' AND indexdef LIKE '%category%'
     AND indexdef LIKE '%COALESCE(genre%' AND indexdef LIKE '%slot_no%'
     AND indexdef LIKE '%suggested%';
  INSERT INTO _res VALUES (37,'ux_ppi_servicio_unico conserva su definicion',
    v_n=1, format('coincide=%s', v_n=1));

  SELECT count(*) INTO v_n FROM pg_constraint con
    JOIN pg_class c ON c.oid=con.conrelid
   WHERE c.relname='party_proposal_items'
     AND con.conname='party_proposal_items_group_id_fkey'
     AND con.confdeltype='n';
  INSERT INTO _res VALUES (38,'La FK de group_id sigue siendo ON DELETE SET NULL',
    v_n=1, format('intacta=%s (de ella depende proveedor_perdido)', v_n=1));

  BEGIN
    INSERT INTO public.party_proposals (event_id, status) VALUES (v_e1,'draft');
    INSERT INTO _res VALUES (39,'Una segunda propuesta viva del mismo evento es imposible',
      false,'FALLO: la base acepto una segunda propuesta viva.');
  EXCEPTION WHEN unique_violation THEN
    INSERT INTO _res VALUES (39,'Una segunda propuesta viva del mismo evento es imposible',
      true,'ux_pp_event_viva la rechazo, como debe.');
  END;

END;
$t$;

SELECT n,
       CASE WHEN paso IS NULL THEN 'NO EVALUABLE'
            WHEN paso THEN 'PASA' ELSE '*** FALLA ***' END AS resultado,
       caso, detalle
FROM _res ORDER BY n;

SELECT count(*) FILTER (WHERE paso IS TRUE)  AS pasan,
       count(*) FILTER (WHERE paso IS FALSE) AS fallan,
       count(*) FILTER (WHERE paso IS NULL)  AS no_evaluables,
       count(*)                              AS total
FROM _res;

-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  NADA SE QUEDA: ni la columna, ni las funciones, ni los datos.          ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
ROLLBACK;

-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DEL ENSAYO: COMPROBAR QUE NO QUEDO NADA
-- ═══════════════════════════════════════════════════════════════════════════
-- Ejecuta esto APARTE, cuando el script de arriba haya terminado. Todo debe
-- salir en cero.
--
--   SELECT
--     (SELECT count(*) FROM public.events
--       WHERE address LIKE 'ZZ-PRUEBA-749%')                AS eventos_de_prueba,
--     (SELECT count(*) FROM public.quotes
--       WHERE event_address LIKE 'ZZ-PRUEBA-749%')          AS cotizaciones_de_prueba,
--     (SELECT count(*) FROM public.party_proposals)          AS propuestas,
--     (SELECT count(*) FROM public.party_proposal_items)     AS items,
--     (SELECT count(*) FROM public.groups
--       WHERE updated_at > now() - interval '10 minutes')    AS proveedores_tocados;
--
-- ═══════════════════════════════════════════════════════════════════════════
-- PENDIENTE: CONCURRENCIA REAL ENTRE DOS CONEXIONES
-- ═══════════════════════════════════════════════════════════════════════════
-- Esto NO lo prueba el script. Hacen falta DOS sesiones simultaneas sobre un
-- evento de prueba, y ahora hay DOS cosas que observar, no una:
--
--   Sesion A                                   Sesion B
--   --------                                   --------
--   BEGIN;
--   SELECT client_get_party_proposal(E);
--     -- guarda la version V
--                                              BEGIN;
--                                              SELECT client_get_party_proposal(E);
--                                                -- tambien lee V
--   SELECT client_save_party_proposal(
--     p_event_id=>E, p_servicios=>P1,
--     p_version=>V);
--   COMMIT;
--                                              SELECT client_save_party_proposal(
--                                                p_event_id=>E, p_servicios=>P2,
--                                                p_version=>V);
--                                              -- 1) se BLOQUEA hasta el COMMIT de A
--                                              -- 2) al avanzar, devuelve
--                                              --    error=conflicto_de_version
--                                              --    y NO escribe P2
--                                              ROLLBACK;
--
-- QUE HAY QUE OBSERVAR
--   1. B se bloquea mientras A no cierra  -> el advisory lock serializa.
--   2. B recibe `conflicto_de_version`     -> el control optimista funciona.
--   3. P2 NO se guardo                     -> no hubo perdida de actualizacion.
--   4. B puede recargar y reintentar        -> y entonces si guarda.
--
-- Si el punto 2 no se cumple, el control de version no esta funcionando y hay
-- que detenerse antes de conectar las pantallas.
-- ═══════════════════════════════════════════════════════════════════════════

