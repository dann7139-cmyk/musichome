-- ═══════════════════════════════════════════════════════════════════════════
-- sql/734 — ARMA MI FIESTA · ETAPA 1: modelo de datos
-- ═══════════════════════════════════════════════════════════════════════════
-- Crea `party_proposals` y `party_proposal_items`, sus indices, constraints,
-- ACL, RLS y DOS VISTAS DERIVADAS. No crea ninguna RPC, no toca ninguna tabla
-- existente, no escribe una sola fila de datos y no cambia nada de la app.
--
-- ── events ES LA FUENTE CANONICA ───────────────────────────────────────────
-- La propuesta NO copia fecha, hora, direccion, municipio, estado, invitados,
-- presupuesto ni moneda: todo eso vive en `events` y se llega por `event_id`.
-- Lo unico que guarda la propuesta es lo que events NO sabe: que servicios
-- quiere el cliente, con que proveedor, con que preferencias, y en que punto
-- del armado va cada uno.
--
-- ── EL ESTADO AUTORITATIVO DE LA COTIZACION NO SE COPIA ────────────────────
-- `quotes.status` sigue siendo la unica verdad sobre una cotizacion
-- (pending/quoted/accepted/rejected/expired/blocked_no_visa). El item guarda
-- SOLO su propio ciclo de vida dentro del paquete (`item_status`), que es una
-- cosa distinta. La condicion de cada servicio y el progreso X de Y se
-- DERIVAN con un JOIN en las vistas del PASO 6 — no hay ninguna columna que
-- replique el estado de la cotizacion, asi que no puede desincronizarse.
--
-- Por eso `party_proposals.status` NO tiene el valor 'ready': la propuesta
-- esta lista o no segun lo que digan las cotizaciones en ese instante, y eso
-- es derivado. Solo se guarda `ready_notified_at`, que no es estado derivado
-- sino el registro de "ya le avisamos al cliente".
--
-- ── TRES CONDICIONES, NO DOS ───────────────────────────────────────────────
-- Un servicio no esta "listo" solo porque su cotizacion dejo de estar
-- pendiente. Se distinguen:
--   · PRESENTABLE      -> quotes.status IN ('quoted','accepted')
--   · REQUIERE_ACCION  -> quotes.status IN ('rejected','expired','blocked_no_visa')
--   · ESPERANDO        -> quotes.status = 'pending'
--   · SIN_OPCION       -> item sin proveedor (hueco): no bloquea a los demas
--   · POR_SOLICITAR    -> tiene proveedor pero aun no se manda a cotizar
-- La propuesta queda lista cuando TODOS los items que siguen requeridos estan
-- presentables. Un `rejected` o un `expired` NO cuenta como exito: deja el
-- servicio en REQUIERE_ACCION, y el cliente lo reemplaza o lo quita. Al
-- quitarlo deja de ser requerido y la propuesta puede quedar lista.
--
-- ── LA TRAMPA DE LOS DEFAULT PRIVILEGES (medida hoy, no supuesta) ──────────
-- Esta migracion corre como `postgres`, y sus default privileges para tablas
-- en `public` son:
--     anon=rxtm                 -> SELECT, REFERENCES, TRIGGER y **TRUNCATE**
--     authenticated=arwdDxtm    -> TODO, incluido **TRUNCATE**
-- O sea que un `CREATE TABLE` a secas haria nacer las dos tablas con TRUNCATE
-- para anon y escritura completa para authenticated, y TRUNCATE ignora RLS.
-- Eso regresaria el canario C5 de 0 a 4 y desharia parte de sql/728. El
-- PASO 4 revoca eso explicitamente; el PASO 7 lo verifica. Lo mismo aplica a
-- las vistas, que tambien aparecen en `role_table_grants`.
--
-- ROLLBACK: sql/734_party_proposals_model_ROLLBACK.sql
-- PRUEBAS : sql/735_party_proposals_tests.sql
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

SET LOCAL search_path TO public;

CREATE TEMP TABLE _b734 (k TEXT PRIMARY KEY, v TEXT) ON COMMIT DROP;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 0 — PREFLIGHT
-- ═══════════════════════════════════════════════════════════════════════════
DO $p0$
BEGIN
  -- 0.a las tablas no existen todavia (si existen, esto ya se aplico)
  IF to_regclass('public.party_proposals') IS NOT NULL
     OR to_regclass('public.party_proposal_items') IS NOT NULL THEN
    RAISE EXCEPTION 'party_proposals / party_proposal_items ya existen. sql/734 no se reaplica. Abortando.';
  END IF;
  IF to_regclass('public.v_party_proposal_progress') IS NOT NULL
     OR to_regclass('public.v_party_proposal_item_state') IS NOT NULL THEN
    RAISE EXCEPTION 'Las vistas de sql/734 ya existen. Abortando.';
  END IF;

  -- 0.b las tablas de las que depende el modelo si existen
  IF to_regclass('public.events') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.quotes')  IS NULL THEN
    RAISE EXCEPTION 'Falta events, groups o quotes. Abortando.';
  END IF;

  -- 0.c PostgreSQL 15+ para `security_invoker` en las vistas
  IF current_setting('server_version_num')::int < 150000 THEN
    RAISE EXCEPTION 'security_invoker necesita PostgreSQL 15+. Version actual: %. Abortando.',
      current_setting('server_version');
  END IF;

  -- 0.d linea base de los canarios que esta migracion NO debe mover
  INSERT INTO _b734(k,v) VALUES
   ('truncate',    (SELECT count(*)::text FROM information_schema.role_table_grants
                     WHERE table_schema='public' AND privilege_type='TRUNCATE'
                       AND grantee IN ('anon','authenticated'))),
   ('anon_writes', (SELECT count(*)::text FROM information_schema.role_table_grants
                     WHERE table_schema='public' AND grantee='anon'
                       AND privilege_type IN ('INSERT','UPDATE','DELETE'))),
   ('sin_rls',     (SELECT count(*)::text FROM pg_class
                     WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity)),
   ('secdef_anon', (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
                     WHERE ns.nspname='public' AND p.prosecdef
                       AND has_function_privilege('anon', p.oid, 'EXECUTE'))),
   ('eventos',     (SELECT count(*)::text FROM public.events)),
   ('quotes',      (SELECT count(*)::text FROM public.quotes)),
   ('grupos',      (SELECT count(*)::text FROM public.groups));

  IF (SELECT v FROM _b734 WHERE k='truncate')   <> '0'   THEN RAISE EXCEPTION 'TRUNCATE anon/auth es % y esperaba 0 (post-728). Abortando.', (SELECT v FROM _b734 WHERE k='truncate'); END IF;
  IF (SELECT v FROM _b734 WHERE k='anon_writes')<> '363' THEN RAISE EXCEPTION 'Escrituras de anon son % y esperaba 363. Abortando.', (SELECT v FROM _b734 WHERE k='anon_writes'); END IF;
  IF (SELECT v FROM _b734 WHERE k='sin_rls')    <> '0'   THEN RAISE EXCEPTION 'Hay % tablas sin RLS y esperaba 0. Abortando.', (SELECT v FROM _b734 WHERE k='sin_rls'); END IF;

  RAISE NOTICE 'PASO 0 OK — tablas ausentes, dependencias presentes, PG %, canarios en linea base',
    current_setting('server_version');
END
$p0$;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 1 — party_proposals
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TABLE public.party_proposals (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  -- events es la fuente canonica: aqui NO se copia nada de sus datos
  event_id           uuid        NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
  -- ciclo de vida del PAQUETE. No existe 'ready': estar lista es derivado.
  status             text        NOT NULL DEFAULT 'draft',
  requested_at       timestamptz,
  -- no es estado derivado: es "ya le avisamos al cliente que esta lista"
  ready_notified_at  timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT chk_pp_status
    CHECK (status IN ('draft','requested','closed')),
  -- si ya se solicito, tiene que constar cuando
  CONSTRAINT chk_pp_requested_at
    CHECK (status <> 'requested' OR requested_at IS NOT NULL),
  -- no se puede avisar de algo que nunca se solicito
  CONSTRAINT chk_pp_notified_implica_requested
    CHECK (ready_notified_at IS NULL OR requested_at IS NOT NULL)
);

COMMENT ON TABLE  public.party_proposals IS
  'sql/734 — "Arma mi fiesta": una propuesta por evento. NO copia datos de events (fecha, hora, direccion, municipio, estado, invitados, presupuesto): events es la fuente canonica y se llega por event_id. NO tiene estado ''ready'': que la propuesta este lista se DERIVA de quotes.status en la vista v_party_proposal_progress.';
COMMENT ON COLUMN public.party_proposals.status IS
  'Ciclo de vida del paquete, no de las cotizaciones: draft (armandose) -> requested (ya se pidieron las cotizaciones) -> closed (cerrada/abandonada).';
COMMENT ON COLUMN public.party_proposals.ready_notified_at IS
  'Marca de "ya se le aviso al cliente que su fiesta esta cotizada". No es estado derivado; evita avisar dos veces.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 2 — party_proposal_items
-- ═══════════════════════════════════════════════════════════════════════════
CREATE TABLE public.party_proposal_items (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  proposal_id         uuid        NOT NULL REFERENCES public.party_proposals(id) ON DELETE CASCADE,
  -- clave de PROVIDER_CATEGORIES (src/constants/providerCategories.ts)
  category            text        NOT NULL,
  -- genero concreto cuando la categoria lo tiene (musica); NULL si no aplica
  genre               text,
  -- proveedor propuesto. NULL = HUECO: servicio pedido sin opcion compatible.
  group_id            uuid        REFERENCES public.groups(id) ON DELETE SET NULL,
  -- se llena al mandar a cotizar. El precio y el estado viven en `quotes`.
  quote_id            uuid        REFERENCES public.quotes(id) ON DELETE RESTRICT,
  item_status         text        NOT NULL DEFAULT 'suggested',
  -- preferencia del cliente, NO precio
  duration_hours      int,
  -- preferencias askClient de CATEGORY_DETAIL_FIELDS; mismo formato que quotes.category_details
  category_details    jsonb       NOT NULL DEFAULT '{}'::jsonb,
  position            int         NOT NULL DEFAULT 0,
  -- Historial de reemplazo: el item viejo apunta al nuevo y se conserva.
  -- DEFERRABLE INITIALLY DEFERRED NO es un adorno. Sin eso un reemplazo es
  -- IMPOSIBLE en una sola transaccion, porque los dos ordenes posibles chocan:
  --   . INSERT del nuevo primero -> el viejo sigue en 'requested' y el nuevo
  --     entra en 'suggested': ambos caen en el predicado de
  --     ux_ppi_servicio_unico -> unique_violation.
  --   . UPDATE del viejo primero -> chk_ppi_replaced_apunta exige
  --     replaced_by_item_id NOT NULL, pero el item nuevo todavia no existe
  --     -> violacion de FK inmediata.
  -- Con la FK diferida al COMMIT, el orden que SI funciona es el que se
  -- documenta en "ORDEN OBLIGATORIO PARA LA RPC DE REEMPLAZO", mas abajo.
  replaced_by_item_id uuid        REFERENCES public.party_proposal_items(id)
                                    ON DELETE SET NULL
                                    DEFERRABLE INITIALLY DEFERRED,
  removed_at          timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT chk_ppi_category_no_vacia
    CHECK (btrim(category) <> ''),
  CONSTRAINT chk_ppi_item_status
    CHECK (item_status IN ('suggested','requested','replaced','removed')),
  CONSTRAINT chk_ppi_duration
    CHECK (duration_hours IS NULL OR duration_hours > 0),
  CONSTRAINT chk_ppi_position
    CHECK (position >= 0),
  CONSTRAINT chk_ppi_details_es_objeto
    CHECK (jsonb_typeof(category_details) = 'object'),
  -- un item solicitado SIEMPRE tiene su cotizacion
  CONSTRAINT chk_ppi_requested_tiene_quote
    CHECK (item_status <> 'requested' OR quote_id IS NOT NULL),
  -- un item que aun no se solicita NO puede tener cotizacion
  CONSTRAINT chk_ppi_suggested_sin_quote
    CHECK (item_status <> 'suggested' OR quote_id IS NULL),
  -- trazabilidad del reemplazo y de la remocion
  CONSTRAINT chk_ppi_replaced_apunta
    CHECK (item_status <> 'replaced' OR replaced_by_item_id IS NOT NULL),
  CONSTRAINT chk_ppi_removed_fecha
    CHECK (item_status <> 'removed' OR removed_at IS NOT NULL),
  -- un item no puede reemplazarse a si mismo
  CONSTRAINT chk_ppi_no_autoreemplazo
    CHECK (replaced_by_item_id IS NULL OR replaced_by_item_id <> id)
);

COMMENT ON TABLE  public.party_proposal_items IS
  'sql/734 — un renglon por servicio de la propuesta. NO copia precio, total ni el estado de la cotizacion: quotes.status es la unica verdad y la condicion del servicio se DERIVA en v_party_proposal_item_state. group_id NULL significa HUECO (servicio pedido sin proveedor compatible todavia) y no bloquea a los demas.';
COMMENT ON COLUMN public.party_proposal_items.item_status IS
  'Ciclo de vida del renglon DENTRO del paquete, no de la cotizacion: suggested (propuesto o hueco) -> requested (ya tiene quote) ; replaced (sustituido, se conserva con replaced_by_item_id) ; removed (el cliente lo quito, deja de contar en el progreso).';
COMMENT ON COLUMN public.party_proposal_items.quote_id IS
  'Enlace 1-a-1 con la cotizacion individual. El indice unico ux_ppi_quote garantiza que una quote pertenece a un solo item: es la base de la idempotencia de "Cotizar mi fiesta" (etapa 5).';
COMMENT ON COLUMN public.party_proposal_items.category_details IS
  'Preferencias del cliente por categoria (campos askClient de CATEGORY_DETAIL_FIELDS). Se copian tal cual a quotes.category_details al solicitar.';


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 3 — INDICES
-- ═══════════════════════════════════════════════════════════════════════════

-- Una sola propuesta VIVA por evento. Una cerrada no estorba para rearmar.
CREATE UNIQUE INDEX ux_pp_event_viva
  ON public.party_proposals (event_id)
  WHERE status <> 'closed';

CREATE INDEX ix_pp_event   ON public.party_proposals (event_id);
CREATE INDEX ix_pp_status  ON public.party_proposals (status);

-- Orden visual de los servicios dentro de la propuesta
CREATE INDEX ix_ppi_proposal_pos ON public.party_proposal_items (proposal_id, position);

-- No se puede pedir dos veces el MISMO servicio (categoria + genero) en una
-- propuesta. El historial (replaced/removed) queda fuera del indice a
-- proposito, para que reemplazar y volver a intentar no choque.
CREATE UNIQUE INDEX ux_ppi_servicio_unico
  ON public.party_proposal_items (proposal_id, category, COALESCE(genre, ''))
  WHERE item_status IN ('suggested','requested');

-- -- ORDEN OBLIGATORIO PARA LA RPC DE REEMPLAZO (etapa 3) -------------------
-- Dentro de UNA transaccion y en este orden exacto:
--   1. v_nuevo := gen_random_uuid();
--   2. UPDATE party_proposal_items
--         SET item_status = 'replaced',
--             replaced_by_item_id = v_nuevo,     -- FK diferida: aun no existe
--             updated_at = now()
--       WHERE id = <item viejo>;
--      -> el viejo SALE del predicado de ux_ppi_servicio_unico
--      -> chk_ppi_replaced_apunta satisfecho (no es NULL)
--      -> CONSERVA su quote_id: el historial no se pierde
--   3. INSERT party_proposal_items (id, proposal_id, category, genre, group_id,
--                item_status, duration_hours, category_details, position)
--      VALUES (v_nuevo, ..., 'suggested', ...);
--      -> ahora el nuevo ENTRA al predicado y el viejo ya salio: sin choque
--   4. COMMIT -> se valida la FK diferida y el item nuevo ya existe
-- Invertir los pasos 2 y 3 FALLA. Queda documentado aqui para que la etapa 3
-- no lo redescubra a golpes.
-- Las cadenas A -> B -> C son legitimas: cada eslabon repite el patron. Lo
-- unico prohibido es que un item se apunte a si mismo
-- (chk_ppi_no_autoreemplazo).

-- CLAVE DE LA IDEMPOTENCIA: una cotizacion pertenece a un solo item.
-- Si "Cotizar mi fiesta" se dispara dos veces, el segundo intento no puede
-- re-enlazar una quote ya enlazada.
CREATE UNIQUE INDEX ux_ppi_quote
  ON public.party_proposal_items (quote_id)
  WHERE quote_id IS NOT NULL;

CREATE INDEX ix_ppi_group
  ON public.party_proposal_items (group_id)
  WHERE group_id IS NOT NULL;

-- Para listar rapido los huecos (servicios sin opcion) de una propuesta
CREATE INDEX ix_ppi_huecos
  ON public.party_proposal_items (proposal_id)
  WHERE item_status = 'suggested' AND group_id IS NULL;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 4 — ACL: deshacer los default privileges del esquema
-- ═══════════════════════════════════════════════════════════════════════════
-- Medido hoy: `postgres` concede por defecto `anon=rxtm` y
-- `authenticated=arwdDxtm` a toda tabla nueva de `public`. Eso incluye
-- TRUNCATE, que IGNORA RLS. Sin este paso, las dos tablas nacen con el mismo
-- agujero que sql/728 acabo de cerrar en 127 objetos.
--
-- Modelo de acceso elegido:
--   · anon            -> NADA.
--   · authenticated   -> SOLO SELECT, y filtrado por RLS (PASO 5).
--                        TODAS las escrituras iran por RPC SECURITY DEFINER
--                        en las etapas 3 y 5. Sin politicas de INSERT/UPDATE/
--                        DELETE, authenticated no puede escribir aunque algun
--                        dia alguien le conceda el privilegio por error:
--                        fail-closed por ausencia de politica.
--   · service_role    -> todo (es el backend).
--   · postgres        -> dueño, conserva todo.
REVOKE ALL ON public.party_proposals      FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.party_proposal_items FROM PUBLIC, anon, authenticated;

GRANT SELECT ON public.party_proposals      TO authenticated;
GRANT SELECT ON public.party_proposal_items TO authenticated;

GRANT ALL    ON public.party_proposals      TO service_role;
GRANT ALL    ON public.party_proposal_items TO service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 5 — RLS
-- ═══════════════════════════════════════════════════════════════════════════
-- La pertenencia se resuelve SIEMPRE por `events.client_id`, nunca por una
-- copia local del dueño: events es la fuente canonica tambien para esto.
ALTER TABLE public.party_proposals      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.party_proposal_items ENABLE ROW LEVEL SECURITY;

-- Solo hay politicas de SELECT. No existe NINGUNA politica de escritura: las
-- RPC SECURITY DEFINER son de `postgres`, que es el dueño de las tablas y por
-- tanto no pasa por RLS. Asi la unica puerta de escritura es una RPC auditada.

CREATE POLICY pp_select_dueno ON public.party_proposals
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.events e
    WHERE e.id = party_proposals.event_id
      AND e.client_id = auth.uid()
  ));

-- admin global: ve todas las propuestas
CREATE POLICY pp_select_admin ON public.party_proposals
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.role = 'admin'
  ));

-- admin_ops: SOLO su pais, con la misma regla que ya usa el resto del esquema
-- (country_code_of del estado del evento contra admin_ops_country de quien
-- consulta). Fail-closed: si admin_ops_country() es NULL -- porque quien
-- consulta no es admin_ops -- la comparacion es NULL y la fila no se ve.
-- NOTA DOCUMENTADA: country_code_of(NULL) devuelve 'MX' por diseno propio de
-- ese helper (default de la plataforma). Un evento cuyo event_estado no
-- resuelva en `states` queda por tanto visible para un admin_ops de MX. Es el
-- comportamiento que ya tiene el resto del sistema; no se inventa otro aqui.
CREATE POLICY pp_select_admin_ops ON public.party_proposals
  FOR SELECT TO authenticated
  USING (
    public.admin_ops_country(auth.uid()) IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.events e
      LEFT JOIN public.states    st ON lower(btrim(st.name)) = lower(btrim(e.event_estado))
      LEFT JOIN public.countries co ON co.id = st.country_id
      WHERE e.id = party_proposals.event_id
        AND public.country_code_of(co.name) = public.admin_ops_country(auth.uid())
    )
  );

CREATE POLICY ppi_select_dueno ON public.party_proposal_items
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.party_proposals pp
    JOIN public.events e ON e.id = pp.event_id
    WHERE pp.id = party_proposal_items.proposal_id
      AND e.client_id = auth.uid()
  ));

CREATE POLICY ppi_select_admin ON public.party_proposal_items
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = auth.uid()
      AND p.role = 'admin'
  ));

CREATE POLICY ppi_select_admin_ops ON public.party_proposal_items
  FOR SELECT TO authenticated
  USING (
    public.admin_ops_country(auth.uid()) IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.party_proposals pp
      JOIN public.events e ON e.id = pp.event_id
      LEFT JOIN public.states    st ON lower(btrim(st.name)) = lower(btrim(e.event_estado))
      LEFT JOIN public.countries co ON co.id = st.country_id
      WHERE pp.id = party_proposal_items.proposal_id
        AND public.country_code_of(co.name) = public.admin_ops_country(auth.uid())
    )
  );


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 6 — VISTAS DERIVADAS (aqui vive la unica definicion de "listo")
-- ═══════════════════════════════════════════════════════════════════════════
-- `security_invoker = true` (PG15+) es imprescindible: sin eso la vista
-- correria con los permisos de su dueño (postgres) y se SALTARIA el RLS de
-- las tablas base, dejando que cualquier autenticado viera las propuestas de
-- los demas. Con security_invoker, el RLS del PASO 5 aplica al que consulta.

-- 6.a condicion de CADA servicio, derivada de quotes.status
CREATE VIEW public.v_party_proposal_item_state
WITH (security_invoker = true) AS
SELECT
  i.id              AS item_id,
  i.proposal_id,
  i.category,
  i.genre,
  i.group_id,
  i.quote_id,
  i.item_status,
  i.duration_hours,
  i.position,
  CASE
    WHEN i.item_status = 'removed'                                          THEN 'historial_removido'
    WHEN i.item_status = 'replaced'                                         THEN 'historial_reemplazado'
    WHEN i.item_status = 'suggested' AND i.group_id IS NULL                 THEN 'sin_opcion'
    WHEN i.item_status = 'suggested'                                        THEN 'por_solicitar'
    WHEN q.status IN ('quoted','accepted')                                  THEN 'presentable'
    WHEN q.status IN ('rejected','expired','blocked_no_visa')               THEN 'requiere_accion'
    WHEN q.status = 'pending'                                               THEN 'esperando'
    ELSE 'indeterminado'
  END AS condicion,
  -- se expone el estado de la cotizacion para la UI, pero NO se almacena
  q.status AS quote_status
FROM public.party_proposal_items i
LEFT JOIN public.quotes q ON q.id = i.quote_id;

COMMENT ON VIEW public.v_party_proposal_item_state IS
  'sql/734 — condicion derivada de cada servicio. NO se guarda en ninguna columna: sale de un JOIN con quotes.status, asi que no puede desincronizarse. presentable = quoted/accepted; requiere_accion = rejected/expired/blocked_no_visa; sin_opcion = hueco sin proveedor.';

-- 6.b progreso X de Y y la condicion de "lista" de la propuesta completa
CREATE VIEW public.v_party_proposal_progress
WITH (security_invoker = true) AS
SELECT
  pp.id                      AS proposal_id,
  pp.event_id,
  pp.status                  AS proposal_status,
  pp.requested_at,
  pp.ready_notified_at,
  -- Y: los servicios que siguen requeridos (un removed/replaced ya no cuenta)
  count(s.item_id) FILTER (WHERE s.condicion IN ('presentable','requiere_accion','esperando')) AS requeridos,
  -- X: los que ya se pueden presentar al cliente
  count(s.item_id) FILTER (WHERE s.condicion = 'presentable')      AS presentables,
  count(s.item_id) FILTER (WHERE s.condicion = 'esperando')        AS esperando,
  count(s.item_id) FILTER (WHERE s.condicion = 'requiere_accion')  AS requieren_accion,
  -- los huecos van APARTE: no entran en Y y no bloquean la publicacion
  count(s.item_id) FILTER (WHERE s.condicion = 'sin_opcion')       AS sin_opcion,
  count(s.item_id) FILTER (WHERE s.condicion = 'por_solicitar')    AS por_solicitar,
  -- LISTA: hay al menos un servicio requerido y TODOS estan presentables.
  -- Un rejected/expired/blocked_no_visa lo impide a proposito: el cliente
  -- tiene que reemplazar o quitar ese servicio. Al quitarlo deja de ser
  -- requerido y la propuesta puede quedar lista.
  (
    count(s.item_id) FILTER (WHERE s.condicion IN ('presentable','requiere_accion','esperando')) > 0
    AND count(s.item_id) FILTER (WHERE s.condicion IN ('requiere_accion','esperando')) = 0
  ) AS esta_lista
FROM public.party_proposals pp
LEFT JOIN public.v_party_proposal_item_state s ON s.proposal_id = pp.id
GROUP BY pp.id, pp.event_id, pp.status, pp.requested_at, pp.ready_notified_at;

COMMENT ON VIEW public.v_party_proposal_progress IS
  'sql/734 — progreso X de Y derivado. requeridos = presentable+requiere_accion+esperando (los removed/replaced y los huecos NO cuentan). esta_lista = hay requeridos y ninguno esperando ni requiriendo accion. La publicacion conjunta (etapa 5) se apoya en esta columna: mientras esta_lista sea false la lectura no devuelve importes.';

-- Las vistas tambien heredan los default privileges: mismo cierre.
REVOKE ALL ON public.v_party_proposal_item_state FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.v_party_proposal_progress   FROM PUBLIC, anon, authenticated;
GRANT  SELECT ON public.v_party_proposal_item_state TO authenticated, service_role;
GRANT  SELECT ON public.v_party_proposal_progress   TO authenticated, service_role;


-- ═══════════════════════════════════════════════════════════════════════════
-- PASO 7 — POSTCONDICIONES
-- ═══════════════════════════════════════════════════════════════════════════
DO $p7$
DECLARE
  v_n INT;
  r   RECORD;
BEGIN
  -- 7.a los 4 objetos existen y las 2 tablas tienen RLS
  IF to_regclass('public.party_proposals') IS NULL
     OR to_regclass('public.party_proposal_items') IS NULL
     OR to_regclass('public.v_party_proposal_item_state') IS NULL
     OR to_regclass('public.v_party_proposal_progress') IS NULL THEN
    RAISE EXCEPTION 'Falta alguno de los 4 objetos de sql/734. Abortando.';
  END IF;
  SELECT count(*) INTO v_n FROM pg_class
   WHERE relnamespace='public'::regnamespace AND relkind='r'
     AND relname IN ('party_proposals','party_proposal_items') AND relrowsecurity;
  IF v_n <> 2 THEN RAISE EXCEPTION 'Solo % de 2 tablas nuevas tienen RLS. Abortando.', v_n; END IF;

  -- 7.b las vistas usan security_invoker (si no, se salta el RLS)
  FOR r IN SELECT c.relname, c.reloptions FROM pg_class c
            WHERE c.relnamespace='public'::regnamespace AND c.relkind='v'
              AND c.relname IN ('v_party_proposal_item_state','v_party_proposal_progress') LOOP
    IF NOT COALESCE(array_to_string(r.reloptions,',') LIKE '%security_invoker=true%', false) THEN
      RAISE EXCEPTION 'La vista % no tiene security_invoker=true: se saltaria el RLS. Abortando.', r.relname;
    END IF;
  END LOOP;

  -- 7.c anon NO tiene NINGUN privilegio sobre los 4 objetos
  SELECT count(DISTINCT (table_name, privilege_type)) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND grantee='anon'
     AND table_name IN ('party_proposals','party_proposal_items',
                        'v_party_proposal_item_state','v_party_proposal_progress');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'anon conserva % privilegios sobre los objetos nuevos. Abortando.', v_n;
  END IF;

  -- 7.d authenticated tiene SOLO SELECT (4 objetos x 1 privilegio = 4)
  SELECT count(DISTINCT (table_name, privilege_type)) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND grantee='authenticated'
     AND table_name IN ('party_proposals','party_proposal_items',
                        'v_party_proposal_item_state','v_party_proposal_progress');
  IF v_n <> 4 THEN
    RAISE EXCEPTION 'authenticated tiene % privilegios sobre los objetos nuevos, esperaba 4 (solo SELECT). Abortando.', v_n;
  END IF;
  SELECT count(DISTINCT (table_name, privilege_type)) INTO v_n
    FROM information_schema.role_table_grants
   WHERE table_schema='public' AND grantee='authenticated' AND privilege_type <> 'SELECT'
     AND table_name IN ('party_proposals','party_proposal_items',
                        'v_party_proposal_item_state','v_party_proposal_progress');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'authenticated tiene % privilegios distintos de SELECT (incluido TRUNCATE). Abortando.', v_n;
  END IF;

  -- 7.e NO hay politicas de escritura: la unica puerta sera una RPC SECDEF
  SELECT count(*) INTO v_n FROM pg_policies
   WHERE schemaname='public' AND tablename IN ('party_proposals','party_proposal_items')
     AND cmd <> 'SELECT';
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'Aparecieron % politicas de escritura. El diseño exige que no haya ninguna. Abortando.', v_n;
  END IF;
  -- 3 por tabla: dueno, admin global, admin_ops acotado por pais
  SELECT count(*) INTO v_n FROM pg_policies
   WHERE schemaname='public' AND tablename IN ('party_proposals','party_proposal_items');
  IF v_n <> 6 THEN
    RAISE EXCEPTION 'Hay % politicas y esperaba 6 (3 por tabla, solo SELECT). Abortando.', v_n;
  END IF;

  -- la FK del historial TIENE que ser diferible, o el reemplazo es imposible
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conrelid='public.party_proposal_items'::regclass
       AND contype='f' AND condeferrable AND condeferred
       AND conname ILIKE '%replaced_by_item_id%') THEN
    RAISE EXCEPTION 'La FK replaced_by_item_id no quedo DEFERRABLE INITIALLY DEFERRED: un reemplazo seria imposible dentro de una transaccion. Abortando.';
  END IF;

  -- 7.f indices y constraints presentes
  SELECT count(*) INTO v_n FROM pg_indexes
   WHERE schemaname='public' AND indexname IN
     ('ux_pp_event_viva','ix_pp_event','ix_pp_status','ix_ppi_proposal_pos',
      'ux_ppi_servicio_unico','ux_ppi_quote','ix_ppi_group','ix_ppi_huecos');
  IF v_n <> 8 THEN RAISE EXCEPTION 'Hay % de 8 indices esperados. Abortando.', v_n; END IF;

  -- 3 en party_proposals + 10 en party_proposal_items = 13
  SELECT count(*) INTO v_n FROM pg_constraint
   WHERE conrelid IN ('public.party_proposals'::regclass,'public.party_proposal_items'::regclass)
     AND contype='c';
  IF v_n <> 13 THEN RAISE EXCEPTION 'Hay % CHECK y esperaba 13. Abortando.', v_n; END IF;

  -- 7.g el modelo NO duplica los datos canonicos de events
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name IN ('party_proposals','party_proposal_items')
     AND column_name IN ('event_date','event_time','address','event_municipio','event_estado',
                         'guest_count','budget_max','budget_currency','client_id');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'El modelo duplica % columnas canonicas de events. events debe ser la unica fuente. Abortando.', v_n;
  END IF;

  -- 7.h el modelo NO copia el estado autoritativo ni el precio de quotes
  SELECT count(*) INTO v_n FROM information_schema.columns
   WHERE table_schema='public' AND table_name='party_proposal_items'
     AND (column_name LIKE '%price%' OR column_name LIKE '%total%'
          OR column_name LIKE '%amount%' OR column_name = 'quote_status');
  IF v_n <> 0 THEN
    RAISE EXCEPTION 'party_proposal_items tiene % columnas de precio o de estado de quote. Abortando.', v_n;
  END IF;

  -- 7.i NADA de los canarios se movio
  IF (SELECT count(*)::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND privilege_type='TRUNCATE' AND grantee IN ('anon','authenticated'))
     <> (SELECT v FROM _b734 WHERE k='truncate') THEN
    RAISE EXCEPTION 'TRUNCATE para anon/authenticated dejo de ser 0: las tablas nuevas nacieron abiertas. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM information_schema.role_table_grants
       WHERE table_schema='public' AND grantee='anon' AND privilege_type IN ('INSERT','UPDATE','DELETE'))
     <> (SELECT v FROM _b734 WHERE k='anon_writes') THEN
    RAISE EXCEPTION 'Las escrituras de anon cambiaron. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM pg_class
       WHERE relnamespace='public'::regnamespace AND relkind='r' AND NOT relrowsecurity)
     <> (SELECT v FROM _b734 WHERE k='sin_rls') THEN
    RAISE EXCEPTION 'Aparecio una tabla sin RLS. Abortando.';
  END IF;
  IF (SELECT count(*)::text FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
       WHERE ns.nspname='public' AND p.prosecdef AND has_function_privilege('anon', p.oid,'EXECUTE'))
     <> (SELECT v FROM _b734 WHERE k='secdef_anon') THEN
    RAISE EXCEPTION 'Cambio la superficie SECDEF alcanzable por anon. Abortando.';
  END IF;

  -- 7.j no se escribio ni se borro un solo dato
  IF (SELECT count(*)::text FROM public.events) <> (SELECT v FROM _b734 WHERE k='eventos')
     OR (SELECT count(*)::text FROM public.quotes) <> (SELECT v FROM _b734 WHERE k='quotes')
     OR (SELECT count(*)::text FROM public.groups) <> (SELECT v FROM _b734 WHERE k='grupos') THEN
    RAISE EXCEPTION 'Los datos existentes cambiaron. Abortando.';
  END IF;
  IF (SELECT count(*) FROM public.party_proposals) <> 0
     OR (SELECT count(*) FROM public.party_proposal_items) <> 0 THEN
    RAISE EXCEPTION 'Las tablas nuevas no estan vacias. Abortando.';
  END IF;

  RAISE NOTICE 'PASO 7 OK — 2 tablas con RLS, 2 vistas con security_invoker, anon=0 privilegios, authenticated=solo SELECT, 4 politicas solo SELECT, 8 indices, 12 CHECK, 0 duplicacion de events/quotes, canarios y datos intactos';
END
$p7$;

COMMIT;


-- ═══════════════════════════════════════════════════════════════════════════
-- QUE VIENE DESPUES (no es parte de esta migracion)
-- ═══════════════════════════════════════════════════════════════════════════
-- ETAPA 2 : generador read-only — sugiere proveedores sin persistir nada.
-- ETAPA 3 : RPC SECDEF para crear la propuesta y reemplazar/quitar items.
-- ETAPA 4 : pantalla de Propuesta (archivo nuevo, sin tocar HomeScreen).
-- ETAPA 5 : client_request_party_quotes — N quotes atomicas e idempotentes
--           (indice ux_ppi_quote), con pre-chequeo del anti-spam
--           `guard_quote_spam` (3 pendientes por grupo / 15 en 24 h) ANTES de
--           insertar, para que el trigger no marque un fraud_signal a un
--           cliente legitimo; y lectura con privacidad apoyada en
--           v_party_proposal_progress.esta_lista.
-- ETAPA 6 : banda del Explorador (toca HomeScreen.tsx, que hoy tiene WIP).
-- ETAPA 7 : modo seleccion para Cambiar/Agregar (toca GroupDetailScreen.tsx).
-- ═══════════════════════════════════════════════════════════════════════════
