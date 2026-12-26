-- ═══════════════════════════════════════════════════════════════════════════
-- sql/767 — INDICE UNIQUE PARCIAL SOBRE reservations.quote_id
-- ═══════════════════════════════════════════════════════════════════════════
--
-- EN REVISION — NO EJECUTAR hasta autorizacion explicita.
--
-- Auditado en produccion el 2026-12-17 (proyecto sqgzyipqpewzbnfrtdqk,
-- system_identifier 7581440907192989109).
--
-- ╔═════════════════════════════════════════════════════════════════════════╗
-- ║  *** REQUISITO DE EJECUCION — LEER ANTES DE PEGAR NADA ***              ║
-- ║                                                                         ║
-- ║  Este archivo NO LLEVA BEGIN/COMMIT, y eso es DELIBERADO.               ║
-- ║                                                                         ║
-- ║  CREATE INDEX CONCURRENTLY no puede ejecutarse dentro de un bloque de    ║
-- ║  transaccion. Si el ejecutor envuelve el archivo en una transaccion      ║
-- ║  implicita, Postgres lo rechaza con 25001                               ║
-- ║  ("CREATE INDEX CONCURRENTLY cannot run inside a transaction block").    ║
-- ║                                                                         ║
-- ║  EJECUTAR EN AUTOCOMMIT, sentencia por sentencia.                       ║
-- ║                                                                         ║
-- ║  El 25001 es, en si mismo, la proteccion: si el entorno esta mal, el     ║
-- ║  archivo FALLA CERRADO y no crea nada. No hay forma portable de          ║
-- ║  detectar desde SQL si estamos dentro de un bloque de transaccion, asi   ║
-- ║  que no se intenta: se confia en el rechazo de Postgres y en la          ║
-- ║  postcondicion obligatoria del final.                                   ║
-- ╚═════════════════════════════════════════════════════════════════════════╝
--
-- ─────────────────────────────────────────────────────────────────────────────
-- EL PROBLEMA
-- ─────────────────────────────────────────────────────────────────────────────
--   client_accept_quote protege el doble alta con un check-then-insert SIN
--   bloqueo:
--
--     SELECT * INTO v_quote FROM public.quotes WHERE id = p_quote_id;   -- sin FOR UPDATE
--     ...
--     IF v_quote.status = 'accepted' THEN
--       SELECT id INTO v_reservation_id FROM public.reservations WHERE quote_id = p_quote_id LIMIT 1;
--       IF v_reservation_id IS NOT NULL THEN RETURN ... 'already_accepted' ...
--
--   Dos llamadas concurrentes sobre una cotizacion en 'pending' leen ambas
--   status='pending', ambas saltan el bloque y AMBAS hacen INSERT. Hoy la base
--   no las detiene: el unico indice sobre quote_id es
--
--     CREATE INDEX idx_reservations_quote ON public.reservations
--       USING btree (quote_id) WHERE (quote_id IS NOT NULL)
--
--   ...que es de RENDIMIENTO, no de unicidad (indisunique = false), y no tiene
--   constraint asociado. La unica integridad declarada es la FK:
--
--     reservations_quote_id_fkey
--       FOREIGN KEY (quote_id) REFERENCES quotes(id) ON DELETE SET NULL  [validado]
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE EL INDICE VA ANTES QUE EL FOR UPDATE DE sql/768
-- ─────────────────────────────────────────────────────────────────────────────
--   El indice hace el fallo IMPOSIBLE; el FOR UPDATE lo hace IMPROBABLE.
--   Con el indice puesto, aunque nadie tocara la funcion, la base ya rechaza el
--   duplicado: falla cerrado. sql/768 convierte despues ese rechazo duro
--   (error 23505 crudo) en idempotencia limpia.
--
--   CONSECUENCIA ACEPTADA: entre sql/767 y sql/768 una carrera real devolveria
--   un 23505 con el texto crudo de la constraint en vez de 'already_accepted'.
--   Es feo, pero es CORRECTO: ninguna reserva duplicada se crea. Por eso sql/768
--   debe aplicarse inmediatamente despues, y su precondicion 2 exige que este
--   indice ya exista y sea valido.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- POR QUE PARCIAL (WHERE quote_id IS NOT NULL)
-- ─────────────────────────────────────────────────────────────────────────────
--   quote_id es NULLABLE (is_nullable = 'YES') y SOLO client_accept_quote lo
--   escribe. Las otras tres rutas de alta (client_accept_proposal,
--   create_booking_with_event, instant_accept_request) lo dejan en NULL.
--   Postgres no considera iguales dos NULL, asi que un indice unico sin
--   predicado tambien seria correcto; el predicado se pone para que la
--   intencion quede explicita y para conservar la misma forma que el
--   idx_reservations_quote existente.
--
-- ─────────────────────────────────────────────────────────────────────────────
-- LO QUE ESTA MIGRACION NO HACE
-- ─────────────────────────────────────────────────────────────────────────────
--   * No elimina idx_reservations_quote. Queda redundante para busquedas, pero
--     quitarlo es un cambio aparte, sin beneficio de seguridad. Deuda
--     documentada.
--   * No modifica client_accept_quote (eso es sql/768).
--   * No modifica la FK, ni ninguna politica, permiso, trigger ni funcion.
--   * No toca Storage, Stripe, Conekta ni el flujo de anticipos.
--   * No toca los bloques A, B1, B2, B4 ni AdminCalendar.
--
-- CRITERIO DE PARO
--   Si la precondicion falla, DETENERSE: hay duplicados que decidir a mano.
--   Si la postcondicion falla, DETENERSE y limpiar con el DROP que indica.
-- ═══════════════════════════════════════════════════════════════════════════


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — PRECONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
-- Este DO corre en su propia transaccion implicita y termina antes del
-- CREATE INDEX CONCURRENTLY. No abre ningun bloque de transaccion.
DO $pre$
DECLARE
  v_n        INT;
  v_dup      INT;
  v_nullable TEXT;
BEGIN
  -- ── 1. La tabla y la columna son las auditadas ─────────────────────────
  IF to_regclass('public.reservations') IS NULL THEN
    RAISE EXCEPTION 'Falta public.reservations. Abortando.';
  END IF;

  SELECT is_nullable INTO v_nullable
    FROM information_schema.columns
   WHERE table_schema = 'public' AND table_name = 'reservations'
     AND column_name = 'quote_id';
  IF v_nullable IS NULL THEN
    RAISE EXCEPTION 'Falta la columna reservations.quote_id. Abortando.';
  END IF;
  IF v_nullable <> 'YES' THEN
    RAISE EXCEPTION
      'reservations.quote_id ya no es nullable (is_nullable=%). El indice parcial asume que SI lo es. Reauditar. Abortando.', v_nullable;
  END IF;

  -- ── 2. El indice no existe todavia ─────────────────────────────────────
  IF to_regclass('public.uq_reservations_quote_id') IS NOT NULL THEN
    RAISE EXCEPTION
      'uq_reservations_quote_id ya existe. sql/767 parece aplicada. Abortando.';
  END IF;

  -- ── 3. *** NO HAY DUPLICADOS *** (verificado: 0 el 2026-12-17) ─────────
  -- Si esto falla, NO se crea nada y hay que decidir a mano que reserva
  -- sobrevive. NUNCA borrar reservas para que entre el indice.
  SELECT count(*), COALESCE(max(n), 0) INTO v_n, v_dup
    FROM (SELECT quote_id, count(*) AS n
            FROM public.reservations
           WHERE quote_id IS NOT NULL
           GROUP BY quote_id HAVING count(*) > 1) d;
  IF v_n <> 0 THEN
    RAISE EXCEPTION
      'Hay % cotizaciones con mas de una reserva (maximo % reservas sobre una misma). DETENERSE: decidir a mano cual sobrevive. Abortando.',
      v_n, v_dup;
  END IF;

  -- ── 4. La FK sigue en su sitio y validada ──────────────────────────────
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint con
     WHERE con.conrelid = to_regclass('public.reservations')
       AND con.conname  = 'reservations_quote_id_fkey'
       AND con.contype  = 'f'
       AND con.convalidated)
  THEN
    RAISE EXCEPTION
      'reservations_quote_id_fkey no existe o no esta validada. El esquema cambio. Abortando.';
  END IF;

  -- ── 5. El indice de rendimiento existente sigue como se audito ─────────
  IF NOT EXISTS (
    SELECT 1 FROM pg_index idx JOIN pg_class i ON i.oid = idx.indexrelid
     WHERE i.relname = 'idx_reservations_quote'
       AND idx.indrelid = to_regclass('public.reservations')
       AND NOT idx.indisunique)
  THEN
    RAISE EXCEPTION
      'idx_reservations_quote no existe o cambio de forma. Reauditar antes de anadir el unico. Abortando.';
  END IF;

  RAISE NOTICE 'PREFLIGHT OK — quote_id nullable, 0 duplicados, FK validada, sin indice unico previo';
END
$pre$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — EL INDICE
-- ═══════════════════════════════════════════════════════════════════════════
-- CONCURRENTLY aunque hoy reservations este vacia: asi el procedimiento sigue
-- siendo valido el dia que tenga datos y no haya que reescribirlo.
CREATE UNIQUE INDEX CONCURRENTLY uq_reservations_quote_id
  ON public.reservations (quote_id)
  WHERE quote_id IS NOT NULL;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — COMENTARIO
-- ═══════════════════════════════════════════════════════════════════════════
COMMENT ON INDEX public.uq_reservations_quote_id IS
  'sql/767: una cotizacion produce como maximo UNA reserva. Red de seguridad '
  'bajo el check-then-insert sin bloqueo de client_accept_quote, que sin esto '
  'permite que dos llamadas concurrentes creen dos reservas para la misma '
  'cotizacion. Parcial porque quote_id es nullable y las otras tres rutas de '
  'alta lo dejan en NULL. NO sustituye al FOR UPDATE de sql/768: lo respalda. '
  'OJO: la FK reservations_quote_id_fkey es ON DELETE SET NULL, asi que borrar '
  'la cotizacion vacia este hueco (deuda documentada en sql/770).';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — POSTCONDICION *** OBLIGATORIA ***
-- ═══════════════════════════════════════════════════════════════════════════
-- CREATE INDEX CONCURRENTLY puede dejar un indice INVALIDO sin abortar. Un
-- indice invalido NO impone unicidad: estariamos peor que antes, porque
-- sql/768 daria por supuesta una proteccion que no existe.
--
-- Como esto corre en autocommit, un RAISE aqui NO deshace el indice: solo
-- avisa. La limpieza es manual y esta indicada en el propio mensaje.
DO $post$
DECLARE
  idx RECORD;
BEGIN
  SELECT i.relname, x.indisunique, x.indisvalid, x.indisready, x.indislive,
         pg_get_indexdef(x.indexrelid) AS definicion,
         pg_get_expr(x.indpred, x.indrelid) AS predicado
    INTO idx
    FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid
   WHERE i.relname = 'uq_reservations_quote_id'
     AND x.indrelid = to_regclass('public.reservations');

  IF idx IS NULL THEN
    RAISE EXCEPTION 'El indice no se creo. Abortando.';
  END IF;

  IF NOT idx.indisunique THEN
    RAISE EXCEPTION 'El indice NO quedo UNIQUE. Abortando.';
  END IF;

  IF NOT (idx.indisvalid AND idx.indisready AND idx.indislive) THEN
    RAISE EXCEPTION
      'INDICE INVALIDO (indisvalid=%, indisready=%, indislive=%). NO impone unicidad. '
      'Limpiar con:  DROP INDEX CONCURRENTLY public.uq_reservations_quote_id;  '
      'y reauditar antes de reintentar. NO aplicar sql/768 sobre este estado. Abortando.',
      idx.indisvalid, idx.indisready, idx.indislive;
  END IF;

  IF idx.predicado IS DISTINCT FROM '(quote_id IS NOT NULL)' THEN
    RAISE EXCEPTION 'El predicado parcial quedo en "%". Abortando.', idx.predicado;
  END IF;

  -- El indice de rendimiento previo NO se toco.
  IF to_regclass('public.idx_reservations_quote') IS NULL THEN
    RAISE EXCEPTION 'Desaparecio idx_reservations_quote. Esta migracion no debe tocarlo. Abortando.';
  END IF;

  -- Los otros tres indices unicos de reservations siguen ahi.
  IF (SELECT count(*) FROM pg_index x JOIN pg_class i ON i.oid = x.indexrelid
       WHERE x.indrelid = to_regclass('public.reservations')
         AND i.relname IN ('reservations_pkey','reservations_folio_unique',
                           'uq_reservations_mp_payment_id')) <> 3
  THEN
    RAISE EXCEPTION 'Falta alguno de los 3 indices unicos previos de reservations. Abortando.';
  END IF;

  RAISE NOTICE 'sql/767 OK — uq_reservations_quote_id UNIQUE, valido, parcial sobre quote_id IS NOT NULL';
  RAISE NOTICE 'SIGUIENTE: aplicar sql/768 de inmediato para convertir el 23505 en idempotencia.';
END
$post$;


-- ═══════════════════════════════════════════════════════════════════════════
-- DESPUES DE APLICAR
-- ═══════════════════════════════════════════════════════════════════════════
-- 1. Verificacion en produccion (solo lectura):
--
--      SELECT i.relname, idx.indisunique, idx.indisvalid, idx.indisready,
--             idx.indislive, pg_get_indexdef(idx.indexrelid) AS definicion,
--             pg_get_expr(idx.indpred, idx.indrelid) AS predicado
--        FROM pg_index idx JOIN pg_class i ON i.oid = idx.indexrelid
--       WHERE i.relname = 'uq_reservations_quote_id';
--
--    Exigir: indisunique=t, indisvalid=t, indisready=t, indislive=t,
--            predicado = (quote_id IS NOT NULL).
--
-- 2. Aplicar sql/768 de inmediato.
--
-- 3. ROLLBACK, si hiciera falta (tambien fuera de transaccion):
--      DROP INDEX CONCURRENTLY public.uq_reservations_quote_id;
--    OJO: revertir este indice DEVUELVE la posibilidad de reservas duplicadas.
--    Si sql/768 ya esta aplicado, su rama WHEN unique_violation queda inerte
--    (codigo muerto) pero no rompe nada.
-- ═══════════════════════════════════════════════════════════════════════════
