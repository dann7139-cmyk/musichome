-- ═══════════════════════════════════════════════════════════════════════════
-- sql/752 — Hora de inicio POR SERVICIO en "Arma tu fiesta" (Fase 4, etapa 1)
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR todavia. Entregada para autorizacion.
--
-- PROPOSITO
--   Hoy un servicio de la fiesta guarda su DURACION pero no su HORA DE INICIO:
--   `party_proposal_items` tiene `duration_hours` y nada mas. Por eso, cuando
--   la Fase 4 cree las cotizaciones, todas heredarian la unica hora del evento
--   (`events.event_time`) y el cliente no podria poner dos grupos seguidos,
--   dejar media hora de descanso, ni meter un comediante en medio.
--
--   Toda la cadena de abajo YA soporta horarios individuales — se verifico
--   funcion por funcion:
--     · `quotes.event_time` es por cotizacion.
--     · `client_accept_quote` la copia a `reservations.event_time`.
--     · `trg_01_set_busy_range` calcula `busy_range` con `make_busy_range`
--       (-30 min de montaje, +45 min de desmontaje, +75 min por hora extra).
--     · `can_schedule` solo da `time_overlap` cuando se solapa el rango del
--       MISMO grupo, asi que dos proveedores distintos pueden coincidir: las
--       actividades simultaneas siguen permitidas.
--     · `auto_start_due_events` se guia por el `event_time` de CADA reserva y
--       hace `CONTINUE` si la hora todavia no llego: ningun temporizador se
--       adelanta.
--   El unico eslabon que falta es este: que la fiesta pueda guardar la hora.
--
-- ── QUE CAMBIA ────────────────────────────────────────────────────────────
--   1. UNA columna nueva: `party_proposal_items.start_time time` NULL.
--   2. `client_save_party_proposal`  -> acepta y guarda `start_time`.
--   3. `client_get_party_proposal`   -> lo devuelve.
--   Nada mas. No crea tablas, no altera columnas existentes, no toca FKs,
--   indices, CHECKs ni politicas RLS. No toca cotizaciones, reservas, pagos,
--   notificaciones ni temporizadores.
--
-- ── LAS FIESTAS EXISTENTES SE CONSERVAN ───────────────────────────────────
--   La columna es NULLABLE y SIN DEFAULT: `ADD COLUMN` asi no reescribe la
--   tabla y no inventa ninguna hora. Las dos fiestas que ya existen quedan con
--   `start_time` NULL, que significa exactamente "hereda la hora del evento",
--   es decir el comportamiento de HOY. El PASO 4 lo comprueba comparando una
--   foto de los datos tomada ANTES del cambio.
--
-- ── LA DECISION FINA: AUSENTE NO ES LO MISMO QUE NULO ─────────────────────
--   El guardado escribe TODAS las columnas del servicio, asi que lo que no
--   viaja se borra. Para `start_time` eso seria peligroso durante la
--   transicion: una version vieja de la app (Expo Go o TestFlight que el
--   cliente no haya actualizado) no manda `start_time`, y con la regla normal
--   borraria todas las horas que el cliente acabe de poner en la version
--   nueva.
--
--   Por eso `start_time` distingue tres casos, y es el UNICO campo que lo
--   hace:
--     · la clave NO viene          -> se CONSERVA la hora guardada
--     · la clave viene en null     -> se BORRA (el cliente la quito a proposito)
--     · la clave viene con valor   -> se guarda
--
--   `duration_hours` no necesita esto porque existe desde la primera version:
--   ninguna app instalada puede omitirlo. `start_time` se agrega a una tabla
--   que YA tiene datos y con apps vivas en la calle, y ahi la compatibilidad
--   manda sobre la simetria del contrato.
--
-- ── LO QUE ESTA MIGRACION NO HACE A PROPOSITO ─────────────────────────────
--   · NO valida solapes entre servicios. Dos proveedores a la misma hora es
--     legitimo (actividades simultaneas) y los descansos entre actuaciones
--     tambien. El mismo proveedor en dos servicios ya lo rechaza
--     `proveedor_repetido`. El aviso de incompatibilidades es trabajo de la
--     pantalla, que puede explicarlo; un CHECK solo sabria prohibir.
--   · NO toca `group_default_break_type` (el defecto D1 del sonido). Eso va
--     en su propia migracion, con sus pruebas.
--   · NO habilita ningun envio de cotizaciones.
--
-- IDEMPOTENCIA
--   `ADD COLUMN IF NOT EXISTS` + `CREATE OR REPLACE`. Se puede volver a
--   ejecutar sin efecto adicional.
--
-- REQUISITO
--   sql/748 aplicado (lo esta desde 2026-10-12).
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — FOTO DE LOS DATOS ANTES DE TOCAR NADA
-- ═══════════════════════════════════════════════════════════════════════════
-- Para poder DEMOSTRAR al final que no se perdio nada. Es una tabla temporal:
-- vive solo en esta transaccion y desaparece al terminar.
CREATE TEMP TABLE _antes_752 ON COMMIT DROP AS
SELECT id, proposal_id, category, genre, slot_no, group_id, group_snapshot,
       duration_hours, category_details, item_status, quote_id, "position"
FROM public.party_proposal_items;

-- Y si la columna YA existia, porque esta migracion es idempotente y puede
-- volver a ejecutarse. Importa: en una segunda ejecucion habra horas
-- legitimas guardadas por los clientes, y la postcondicion que exige "ninguna
-- hora inventada" solo tiene sentido la PRIMERA vez. Sin esta marca, reaplicar
-- sql/752 abortaria por una comprobacion que ya no aplica.
CREATE TEMP TABLE _meta_752 ON COMMIT DROP AS
SELECT EXISTS (
  SELECT 1 FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
    AND column_name = 'start_time'
) AS columna_ya_existia;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — LA COLUMNA
-- ═══════════════════════════════════════════════════════════════════════════
ALTER TABLE public.party_proposal_items
  ADD COLUMN IF NOT EXISTS start_time time;

COMMENT ON COLUMN public.party_proposal_items.start_time IS
  'Hora de inicio de ESTE servicio dentro de la fiesta. NULL = hereda la hora '
  'del evento (events.event_time), que es el comportamiento anterior a '
  'sql/752. Permite dos grupos seguidos, un descanso entre ellos o un '
  'comediante en medio. No se valida el solape aqui: dos proveedores a la '
  'misma hora es legitimo y el solape del MISMO proveedor ya lo impide '
  'proveedor_repetido (y busy_range/can_schedule al reservar).';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — GUARDAR (ahora con start_time)
-- ═══════════════════════════════════════════════════════════════════════════
CREATE OR REPLACE FUNCTION public.client_save_party_proposal(
  p_event_id  uuid,
  p_servicios jsonb,
  p_version         timestamptz DEFAULT NULL,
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
  v_hora        time;          -- sql/752
  v_trae_hora   boolean;       -- sql/752: venia la clave en el payload?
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

    -- sql/752 — start_time: se VALIDA aqui, antes de escribir una sola fila.
    -- Un texto que no sea una hora tiene que dar un error claro, no un
    -- 22007 crudo a mitad del guardado.
    IF v_srv ? 'start_time' AND jsonb_typeof(v_srv->'start_time') <> 'null' THEN
      BEGIN
        v_hora := (v_srv->>'start_time')::time;
      EXCEPTION WHEN others THEN
        RETURN jsonb_build_object('ok', false, 'error', 'hora_invalida',
          'detalle', 'start_time debe ser una hora (HH:MM) o nulo',
          'valor', v_srv->>'start_time');
      END;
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

    -- sql/752 — AUSENTE NO ES NULO. Si la clave no viene se CONSERVA la
    -- hora guardada; solo un null explicito la borra. Es el unico campo
    -- que distingue los dos casos, y es para que una version vieja de la
    -- app (que no manda start_time) no borre los horarios que el cliente
    -- acaba de poner en la version nueva.
    v_trae_hora := (v_srv ? 'start_time');
    IF v_trae_hora AND jsonb_typeof(v_srv->'start_time') <> 'null' THEN
      v_hora := (v_srv->>'start_time')::time;
    ELSE
      v_hora := NULL;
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

    -- `start_time` entra en el SELECT para poder conservarlo si no viene.
    SELECT i.id, i.item_status, i.quote_id, i.start_time INTO v_item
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
            -- Si la clave no vino, se queda la que ya estaba guardada. Se
            -- usa el valor leido arriba (v_item), no una referencia a la
            -- columna: es inequivoco.
            start_time       = CASE WHEN v_trae_hora THEN v_hora
                                    ELSE v_item.start_time END,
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
         duration_hours, start_time, category_details, "position", item_status)
      VALUES
        (v_prop_id, v_cat, v_gen, v_slot, v_grp, v_snap,
         v_dur, v_hora, v_det, v_pos, 'suggested')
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
  'item_status=removed. Los items ya cotizados son inmutables. No envia nada. '
  'sql/752: acepta start_time por servicio; si la clave NO viene en el payload '
  'se conserva la hora guardada (compatibilidad con apps viejas), y solo un '
  'null explicito la borra.';

REVOKE ALL ON FUNCTION public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_save_party_proposal(uuid, jsonb, timestamptz, boolean) TO authenticated, service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — RECUPERAR (ahora devuelve start_time)
-- ═══════════════════════════════════════════════════════════════════════════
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
  -- sql/752 — a igualdad de `position` se ordena por la HORA, para que la
  -- lista llegue en el orden en que la fiesta va a ocurrir.
  SELECT coalesce(jsonb_agg(x ORDER BY pos, hora NULLS LAST, creado), '[]'::jsonb)
  INTO v_servicios
  FROM (
    SELECT i."position" AS pos, i.start_time AS hora, i.created_at AS creado,
    jsonb_build_object(
      'item_id',          i.id,
      'position',         i."position",
      'categoria',        i.category,
      'genero',           i.genre,
      'slot_no',          i.slot_no,
      'duration_hours',   i.duration_hours,
      -- sql/752 — NULL significa "hereda la hora del evento". NO se rellena
      -- aqui con la del evento: entonces seria imposible distinguir una hora
      -- heredada de una que el cliente eligio a proposito.
      'start_time',       i.start_time,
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
  'con el proveedor elegido (group_id) y si sigue vigente. Solo lectura. '
  'sql/752: devuelve start_time por servicio (NULL = hereda la hora del evento).';

REVOKE ALL ON FUNCTION public.client_get_party_proposal(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.client_get_party_proposal(uuid) TO authenticated, service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
-- Dentro de la MISMA transaccion: si algo no quedo como debe, el COMMIT no
-- llega y la migracion se deshace sola.
DO $post$
DECLARE
  v_n        int;
  v_secdef   boolean;
  v_vol      char;
  v_path     text[];
  v_src      text;
  v_anon     boolean;
  v_dif      int;
BEGIN
  -- 1. La columna nueva: time, NULLABLE y SIN default.
  SELECT count(*) INTO v_n
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
    AND column_name = 'start_time'
    AND data_type = 'time without time zone'
    AND is_nullable = 'YES'
    AND column_default IS NULL;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'start_time no quedo como time nullable sin default. Abortando.';
  END IF;

  -- 2. NINGUNA fiesta existente perdio nada. Se compara contra la foto del
  --    PASO 0, columna por columna de las que el guardado escribe.
  SELECT count(*) INTO v_dif
  FROM _antes_752 a
  FULL OUTER JOIN public.party_proposal_items b ON b.id = a.id
  WHERE a.id IS NULL OR b.id IS NULL
     OR a.proposal_id      IS DISTINCT FROM b.proposal_id
     OR a.category         IS DISTINCT FROM b.category
     OR a.genre            IS DISTINCT FROM b.genre
     OR a.slot_no          IS DISTINCT FROM b.slot_no
     OR a.group_id         IS DISTINCT FROM b.group_id
     OR a.group_snapshot   IS DISTINCT FROM b.group_snapshot
     OR a.duration_hours   IS DISTINCT FROM b.duration_hours
     OR a.category_details IS DISTINCT FROM b.category_details
     OR a.item_status      IS DISTINCT FROM b.item_status
     OR a.quote_id         IS DISTINCT FROM b.quote_id
     OR a."position"       IS DISTINCT FROM b."position";
  IF v_dif <> 0 THEN
    RAISE EXCEPTION 'La migracion altero % servicios existentes. Abortando.', v_dif;
  END IF;

  -- 3. Y ninguno quedo con una hora inventada: todos los que ya existian
  --    tienen start_time NULL, que es "hereda la hora del evento".
  --    SOLO se comprueba en la PRIMERA ejecucion: en una reaplicacion las
  --    horas que haya son de los clientes y deben seguir ahi.
  IF NOT (SELECT columna_ya_existia FROM _meta_752) THEN
    SELECT count(*) INTO v_n
    FROM public.party_proposal_items b
    JOIN _antes_752 a ON a.id = b.id
    WHERE b.start_time IS NOT NULL;
    IF v_n <> 0 THEN
      RAISE EXCEPTION '% servicios existentes recibieron una hora inventada. Abortando.', v_n;
    END IF;
  END IF;

  -- 4. Las dos funciones existen y son la version nueva (mencionan start_time).
  SELECT count(*) INTO v_n
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('client_save_party_proposal', 'client_get_party_proposal')
    AND p.prosrc ~ 'start_time';
  IF v_n <> 2 THEN
    RAISE EXCEPTION 'Las 2 funciones no quedaron con soporte de start_time (hay %). Abortando.', v_n;
  END IF;

  -- 5. Guardado: SECDEF, VOLATILE, search_path endurecido.
  SELECT p.prosecdef, p.provolatile, p.proconfig
  INTO v_secdef, v_vol, v_path
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'client_save_party_proposal';
  IF v_secdef IS NOT TRUE OR v_vol <> 'v' THEN
    RAISE EXCEPTION 'client_save_party_proposal no quedo SECDEF/VOLATILE. Abortando.';
  END IF;
  IF v_path IS NULL OR NOT (v_path @> ARRAY['search_path=pg_catalog, public']) THEN
    RAISE EXCEPTION 'client_save_party_proposal sin search_path fijo. Abortando.';
  END IF;

  -- 6. Recuperacion: SECDEF y STABLE (no puede escribir).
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

  -- 7. anon NO puede ejecutar ninguna de las dos.
  SELECT bool_or(has_function_privilege('anon', p.oid, 'EXECUTE')) INTO v_anon
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proname IN ('client_save_party_proposal', 'client_get_party_proposal');
  IF v_anon IS NOT FALSE THEN
    RAISE EXCEPTION 'anon puede ejecutar las RPC de propuestas. Abortando.';
  END IF;

  -- 8. Siguen sin borrar nada y sin tocar dinero.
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

  -- 9. La estructura de la que dependen sigue intacta.
  SELECT count(*) INTO v_n FROM pg_indexes
  WHERE schemaname = 'public'
    AND indexname IN ('ux_pp_event_viva', 'ux_ppi_servicio_unico', 'ux_ppi_quote');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Faltan indices unicos de anti-duplicado (hay % de 3). Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
  FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
  WHERE c.relname IN ('party_proposals', 'party_proposal_items')
    AND NOT t.tgisinternal;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Aparecieron % triggers en las tablas de propuestas. Abortando.', v_n;
  END IF;

  SELECT count(*) INTO v_n
  FROM pg_constraint con JOIN pg_class c ON c.oid = con.conrelid
  WHERE c.relname = 'party_proposal_items'
    AND con.conname = 'party_proposal_items_group_id_fkey'
    AND con.confdeltype = 'n';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 'La FK de group_id ya no es ON DELETE SET NULL. Abortando.';
  END IF;

  -- 10. Las columnas que el guardado escribe conservan su nullability.
  SELECT count(*) INTO v_n
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'party_proposal_items'
    AND ((column_name = 'group_id'         AND is_nullable = 'YES')
      OR (column_name = 'duration_hours'   AND is_nullable = 'YES')
      OR (column_name = 'start_time'       AND is_nullable = 'YES')
      OR (column_name = 'category_details' AND is_nullable = 'NO')
      OR (column_name = 'item_status'      AND is_nullable = 'NO')
      OR (column_name = 'slot_no'          AND is_nullable = 'NO'));
  IF v_n <> 6 THEN
    RAISE EXCEPTION 'Las columnas no estan como se esperaba (% de 6). Abortando.', v_n;
  END IF;

  RAISE NOTICE 'sql/752 OK — start_time time nullable añadida; las 2 RPC la soportan (ausente conserva, null explicito borra); % servicios existentes intactos y sin hora inventada; SECDEF/search_path/permisos y estructura sin cambios.',
    (SELECT count(*) FROM _antes_752);
END;
$post$;

COMMIT;
