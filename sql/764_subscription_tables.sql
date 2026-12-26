\set ON_ERROR_STOP on
\set ON_ERROR_ROLLBACK off
-- (Las dos lineas de arriba son DELIBERADAMENTE las dos primeras del archivo,
-- antes de todo comentario, igual que en sql/762: asi ninguna insercion futura
-- en el encabezado puede quedar por delante de ellas y correr sin
-- ON_ERROR_STOP.)
-- ===========================================================================
-- sql/764 - RENOVACIONES STRIPE: LAS TRES TABLAS (FASE 1, ADITIVA)
-- ===========================================================================
--
-- EN REVISION - NO EJECUTAR hasta autorizacion explicita.
--
-- Crea UNICAMENTE tres tablas nuevas, sus restricciones, indices, RLS,
-- permisos y triggers guardianes:
--
--     public.subscription_service_map   (suscripcion de Stripe -> servicio)
--     public.subscription_receipts      (recibo por factura de renovacion)
--     public.subscription_incidents     (lo que no se puede identificar)
--
-- MIGRACION ADITIVA Y SIN LLAMANTES. Al terminar, las tres tablas existen y
-- NADIE las escribe: no hay funcion, trigger, politica ni edge function que
-- las toque. Son inertes hasta sql/765 y siguientes.
--
-- LO QUE ESTE ARCHIVO NO TOCA, dicho en claro
-- -------------------------------------------
--   NO toca payment_receipts: ni una columna, ni un CHECK, ni un indice.
--   NO toca admin_pending_receipts() ni resolve_payment_receipt().
--   NO toca ninguna funcion de reservas, ni confirm_reservation_payment_v2.
--   NO toca Plus ni su indice inverso suscripcion->servicio.
--   NO toca Conekta ni ninguna ruta de Conekta.
--   NO toca los retiros de grupos: withdrawals, group_wallets,
--      request_withdrawal, admin_complete_payout, admin_withdrawals_queue.
--   NO toca wallets ni wallet_transactions ni su indice idx_wt_reference_id.
--   NO toca renew_sponsored_subscription ni renew_recommendation_subscription.
--   NO toca stripe-webhook ni create-promo-subscription.
--   NO reactiva el anticipo del 50 %.
--   NO crea ninguna funcion SECURITY DEFINER (ver "SOBRE SECURITY DEFINER").
--   NO crea, elimina ni modifica NINGUNA extension (D-24).
--   NO concede ningun permiso a anon, authenticated ni service_role.
--   NO escribe, lee ni modifica ni una fila de dato existente.
--   NO llama a Stripe.
--
-- DECISIONES APROBADAS QUE ESTE ARCHIVO MATERIALIZA
-- -------------------------------------------------
--   D-17 (Opcion B)  Tablas PROPIAS, independientes de payment_receipts,
--                    porque admin_pending_receipts() barre por
--                    settlement_status con LEFT JOIN reservations y un recibo
--                    de suscripcion contaminaria la cola de reservas.
--   D-07             El periodo sale de la LINEA DE FACTURA, nunca de
--                    current_period_end. Aqui se refleja en que period_start y
--                    period_end son obligatorios SOLO para acreditar.
--   D-18             Estado terminal closed_no_credit.
--   D-19 (Opcion B)  subscription_service_map como indice inverso propio.
--   Punto 2 aprobado service_id UUID NOT NULL + kind + CLAVE FORANEA COMPUESTA.
--   Punto 3 aprobado service_map_conflict como tercer tipo de incidente.
--   Punto 4 aprobado dos indices unicos parciales: un solo mapeo activo por
--                    servicio.
--   D-20             service_id = advertisements.id (sponsored) y groups.id
--                    (rec). NUNCA recommendation_orders.id.
--   D-21 (opcion A)  missing_fields solo admite sponsored_ad_id, rec_group_id
--                    y rec_days; promo_sub_kind EXCLUIDO; rec_days por si solo
--                    no es identidad incompleta.
--   D-22 (opcion A)  recibos SOLO para billing_reason='subscription_cycle'.
--                    El primer cobro conserva integro su flujo actual.
--   D-23 (opcion A)  tres estados y ninguno mas: NO hay conciliacion manual
--                    de recibos en esta fase.
--   D-24             sin CREATE EXTENSION: gen_random_uuid() es nativo.
--   D-25             se conservan las 3 claves foraneas a profiles(id).
--   D-26 PENDIENTE   NO se anade la columna billing_reason: no se pudo
--                    demostrar sin acceder a Stripe que las facturas lleguen
--                    siempre con 'subscription_cycle'. Ver la seccion
--                    "D-26 PENDIENTE" mas abajo.
--
-- SOBRE LA CONCILIACION MANUAL DE RECIBOS (D-23)
-- ----------------------------------------------
-- NO esta contemplada en esta fase, y conviene saber por que no hace falta en
-- lugar de descubrirlo tarde. Un recibo a revision solo puede CERRARSE
-- (closed_no_credit); no existe pending_review -> credited. Con el dominio
-- actual de review_reason, los tres motivos son irrecuperables por su propia
-- naturaleza, no por una limitacion del esquema:
--
--   zero_amount           no hay importe que acreditar.
--   currency_unsupported  no hay libro mayor en esa moneda, y acreditarlo
--                         seria el "ELSE-como-MXN" que esta prohibido.
--   period_unresolved     sin periodo no se puede extender el servicio.
--
-- Para que un estado de conciliacion manual significara algo haria falta
-- PRIMERO un cuarto motivo: dinero cobrado, periodo valido, moneda soportada
-- y un fallo operativo. Hoy ese caso no llega a recibo, porque D-02 manda
-- lanzar excepcion y dejar que Stripe reintente. Ampliarlo exige un caso
-- operativo REAL y una decision posterior; no se adelanta aqui.
--
-- SOBRE LAS TRES CLAVES FORANEAS A profiles (D-25)
-- ------------------------------------------------
-- subscription_service_map.created_by, subscription_receipts.resolved_by y
-- subscription_incidents.resolved_by referencian profiles(id) SIN clausula
-- ON DELETE, es decir con NO ACTION. Consecuencia buscada y declarada: un
-- perfil que haya registrado un mapeo manual o resuelto un caso YA NO SE
-- PODRA BORRAR mientras esa fila exista. Es el mismo criterio de sql/521:85 y
-- es deliberado: la evidencia financiera dice QUIEN decidio, y ese quien no
-- puede desaparecer del registro.
--
-- LA GARANTIA CENTRAL
-- -------------------
-- "Un recibo no puede acreditar una suscripcion que corresponda a otro
-- servicio." Eso NO queda en manos del codigo: lo impone el esquema.
--
--   subscription_service_map  UNIQUE (stripe_subscription_id, kind, service_id)
--   subscription_receipts     FOREIGN KEY (stripe_subscription_id, kind,
--                                          service_id) -> ese UNIQUE
--
-- Las tres columnas son NOT NULL en las dos tablas. Eso es IMPRESCINDIBLE y no
-- es un detalle: una clave foranea compuesta con MATCH SIMPLE (el modo por
-- defecto) se cumple de forma TRIVIAL si cualquiera de sus columnas es NULL.
-- Con las dos columnas anulables ad_id/group_id del diseno anterior, un recibo
-- de tipo 'rec' habria tenido ad_id NULL y la clave foranea se habria
-- satisfecho VACIAMENTE. Por eso hay una sola columna service_id NOT NULL mas
-- kind, y no dos columnas anulables.
--
-- Consecuencia deliberada: el mapeo es OBLIGATORIO y ANTERIOR al recibo. El
-- orden de escritura en sql/765 sera siempre: asegurar el mapeo -> insertar el
-- recibo. Si el mapeo no se puede escribir porque hay CONFLICTO de servicio,
-- el recibo tampoco puede existir, y ese caso es una INCIDENCIA
-- (service_map_conflict), no un recibo. Es coherente: un conflicto de mapeo es
-- un problema de identidad del servicio.
--
-- QUE ES service_id, EXACTAMENTE (D-20)
-- ------------------------------------
--     kind = 'sponsored'  ->  service_id es advertisements.id
--     kind = 'rec'        ->  service_id es groups.id
--
-- La asimetria es real y esta leida del codigo, no supuesta:
--
--   - create-promo-subscription escribe en la metadata de la suscripcion
--     sponsored_ad_id (index.ts:170) y rec_group_id (index.ts:136). Para
--     Recomendado el identificador que viaja es el del GRUPO.
--   - renew_recommendation_subscription recibe p_group_id (sql/502:18-23);
--     renew_sponsored_subscription recibe p_ad_id (sql/497:101-105).
--
-- Y, lo decisivo: service_id NO PUEDE ser recommendation_orders.id, porque
-- sql/502:54-61 hace INSERT INTO recommendation_orders ... RETURNING id EN
-- CADA RENOVACION. Ese id es por FACTURA, no por servicio. Usarlo como
-- identidad daria un service_id distinto en cada cobro para la MISMA
-- stripe_subscription_id; como esa columna es clave primaria, el segundo
-- cobro se leeria como CONFLICTO DE SERVICIO y toda renovacion legitima de
-- Recomendado acabaria archivada como incidencia. Los indices de "un activo
-- por servicio" quedarian inertes y la auto-reparacion nunca convergeria.
--
-- POR QUE NO HAY CLAVE FORANEA A advertisements NI A groups
-- ---------------------------------------------------------
-- Regla del libro mayor: la evidencia financiera no se borra en cascada ni
-- vuelve imborrable el servicio. service_id es un identificador registrado, no
-- una referencia viva.
--
-- SOLO RENOVACIONES: EL PRIMER COBRO NO ENTRA AQUI (D-22, opcion A)
-- ------------------------------------------------------------------
-- Estas tablas registran UNICAMENTE facturas con
-- billing_reason = 'subscription_cycle'. El PRIMER cobro de una suscripcion
-- (billing_reason = 'subscription_create') NO produce recibo ni incidencia, y
-- conserva INTEGRO su recorrido actual.
--
-- Por que hay que separarlos. Verificado estaticamente sobre el codigo
-- vigente, en tres pasos:
--
--   1. create-promo-subscription deja el anuncio en 'pending_payment'
--      (index.ts:165 lo exige para poder cobrar).
--   2. El primer invoice.paid entra por el MISMO sitio que una renovacion
--      (stripe-webhook no mira billing_reason) y llama a
--      renew_sponsored_subscription, que en sql/497:132 toma la rama
--      v_first := (v_ad.status = 'pending_payment') y hace
--      UPDATE advertisements SET status = 'pending_review' ...
--      SIN FIJAR starts_at NI ends_at.
--   3. Las fechas las pone el admin al aprobar: approve_ad hace
--      SET status='active', starts_at=NOW(), ends_at=NOW()+v_days
--      (sql/667, aprobada despues de sql/499), contadas desde la APROBACION,
--      no desde el pago.
--
-- Es decir: en el primer cobro NO SE EXTIENDE NADA, porque el servicio aun no
-- esta aprobado. Y sr_estado_coherente exige extended_until para acreditar.
-- Un recibo de primer cobro seria, por tanto, imposible de marcar 'credited'
-- sin inventar una fecha de extension que el flujo real no tiene.
--
-- Que se conserva, dicho sin ambiguedad:
--   - El primer cobro sigue acreditando la wallet por la ruta de HOY: el
--     ciclo de administradores de sql/497 corre DESPUES del IF/ELSE, asi que
--     se ejecuta en las dos ramas. No se omite ningun ingreso.
--   - El anuncio sigue pasando a 'pending_review' y sigue esperando
--     approve_ad. El flujo de aprobacion administrativa de Destacados NO se
--     altera, NO se adelanta y NO se duplica.
--   - No se escribe recibo para ese cobro, asi que tampoco puede haber doble
--     registro del mismo ingreso entre la ruta vieja y la nueva.
--
-- Limite que esto deja abierto, y conviene que se lea aqui: mientras el
-- primer cobro siga por la ruta vieja, ARRASTRA SUS DEFECTOS (el credito
-- dentro del ciclo FOR sobre administradores). Corregir el primer cobro es
-- una etapa aparte y deliberada, no un olvido de esta.
--
-- D-26 PENDIENTE: por que D-22 queda como CONTRATO y no como RESTRICCION
-- ---------------------------------------------------------------------
-- Se considero anadir una columna billing_reason con
-- CHECK (billing_reason = 'subscription_cycle'), para que un recibo de primer
-- cobro fuera estructuralmente imposible en lugar de depender de que sql/765
-- se acuerde. QUEDA PENDIENTE, y no por falta de ganas: no se pudo demostrar
-- con evidencia suficiente, sin acceder a Stripe, que las facturas que vamos
-- a procesar lleguen SIEMPRE con ese valor.
--
-- Lo que se comprobo, en el codigo:
--   - billing_reason NO aparece NI UNA VEZ en todo el repositorio. El webhook
--     lee de la factura solo subscription, amount_paid, id y attempt_count;
--     ese campo no se lee nunca. El codigo por tanto NO aporta evidencia
--     sobre su valor real: no hay registro, log ni rama que dependa de el.
--   - Stripe documenta MAS valores que los dos que se asumian:
--     subscription_create, subscription_cycle, subscription_update,
--     subscription_threshold y manual. Un CHECK que solo admita
--     subscription_cycle convertiria cualquiera de los otros en un cobro SIN
--     recibo y SIN incidencia, es decir en otro camino silencioso, que es
--     precisamente lo que esta fase existe para eliminar.
--   - Y ese riesgo no es teorico en este proyecto: create-promo-subscription
--     reutiliza profiles.stripe_customer_id (index.ts:185-187), el MISMO
--     cliente de Stripe que usa create-plus-subscription (index.ts:107-111) y
--     el que abre create-portal-session (index.ts:76-80). El portal de Stripe
--     opera sobre el CLIENTE, no sobre una suscripcion, asi que un dueno que
--     tenga Plus y publicidad entra por PlusScreen a un portal donde tambien
--     estan sus suscripciones de publicidad. Si la configuracion del portal
--     en el panel de Stripe permite cambiar de plan, apareceran facturas con
--     billing_reason = 'subscription_update'. Esa configuracion NO se puede
--     verificar sin acceder a Stripe.
--
-- Conclusion: la separacion de D-22 se aplica como CONTRATO de sql/765, que
-- filtrara por billing_reason. Convertirla en restriccion de tabla exige
-- antes decidir que se hace con subscription_update y con manual, y eso pide
-- evidencia de produccion que hoy no se tiene.
--
-- SOBRE LA IDEMPOTENCIA Y EL INDICE PARCIAL (la leccion de idx_wt_reference_id)
-- ----------------------------------------------------------------------------
-- El ancla de idempotencia de las dos tablas de evidencia es
-- UNIQUE (provider, provider_payment_id), y es un indice unico COMPLETO, SIN
-- clausula WHERE. Eso es intencional y critico: sql/765 anclara con
-- "ON CONFLICT (provider, provider_payment_id) DO NOTHING ... RETURNING", y
-- ON CONFLICT solo puede inferir arbitros entre indices NO parciales (o
-- parciales cuyo predicado quede implicado por el del comando). El defecto que
-- esta fase corrige nace exactamente de ahi: las funciones de renovacion
-- vigentes usan ON CONFLICT (reference_id) contra idx_wt_reference_id, que SI
-- es parcial (WHERE reference_id IS NOT NULL, sql/164:13-15), y por eso no es
-- inferible (SQLSTATE 42P10).
--
-- Los DOS unicos indices parciales de este archivo son los de "un solo mapeo
-- activo por servicio", y NUNCA se usaran como arbitro de ON CONFLICT: su
-- unico trabajo es RECHAZAR. Queda escrito aqui para que nadie lo intente.
--
-- SOBRE SECURITY DEFINER
-- ----------------------
-- Este archivo NO crea ninguna funcion SECURITY DEFINER. Las cinco funciones
-- que crea son guardianes de trigger y son SECURITY INVOKER a proposito:
--
--   1. No necesitan privilegios ajenos: solo comparan OLD contra NEW y
--      lanzan excepcion. No leen ni escriben ninguna tabla.
--   2. sql/762 dejo la leccion por escrito: un guardian que quede
--      SECURITY DEFINER ve current_user = su propietario SIEMPRE. Estos
--      guardianes no consultan current_user justamente para no depender de
--      quien llama, pero mantenerlos INVOKER evita que un cambio futuro que
--      si lo consulte herede un bypass total.
--
-- Aun asi llevan SET search_path = pg_catalog, public, y ese search_path tiene
-- una razon concreta: sin fijarlo, pg_temp se busca PRIMERO para nombres de
-- relacion y el cuerpo quedaria expuesto a secuestro de esquema.
--
-- Las funciones SECURITY DEFINER del proyecto (renovacion, cola de admin,
-- resolutor) llegan en sql/765 y siguientes, con su propio search_path fijado,
-- referencias cualificadas con public. y EXECUTE revocado a authenticated.
--
-- SOBRE LOS PERMISOS DE LAS TRES TABLAS
-- -------------------------------------
-- Las tres quedan con REVOKE ALL para PUBLIC, anon, authenticated y
-- service_role, y SIN ningun GRANT. No es simbolico:
--
--   - sql/724 revoco los privilegios POR DEFECTO solo para anon. Una tabla
--     nueva en public creada por postgres SI puede nacer con permisos para
--     authenticated y service_role segun los ALTER DEFAULT PRIVILEGES
--     vigentes. El REVOKE explicito posterior es lo unico que lo cierra.
--   - service_role omite RLS, pero NO omite los permisos de tabla ni los
--     triggers. Con REVOKE ALL, service_role tampoco puede tocarlas.
--   - El acceso legitimo sera por RPC en sql/767, nunca por tabla.
--
-- Las politicas RLS de SELECT para admin se crean igualmente, como segunda
-- capa: si algun dia un GRANT accidental devolviera el acceso por tabla, la
-- politica seguiria limitando la lectura a administradores. Mismo criterio que
-- el trigger defensivo de sql/521:109-119.
--
-- CONTRATO DE EJECUCION
-- ---------------------
--   - Se ejecuta con psql o con un ejecutor que respete \set ON_ERROR_STOP.
--     Si se pega en un editor que ignore las meta-ordenes de psql, el BEGIN;
--     y el COMMIT; del cuerpo siguen haciendo el trabajo: cualquier error
--     dentro de la transaccion la aborta y el COMMIT no aplica nada.
--   - Idempotente por construccion: si las tres tablas ya existen con la
--     forma esperada, la precondicion 3 lo detecta y el archivo se detiene
--     sin tocar nada.
--   - Reversible con sql/764_subscription_tables_ROLLBACK.sql, que elimina
--     EXCLUSIVAMENTE los objetos creados aqui.
--   - No requiere ventana de mantenimiento: no bloquea ninguna tabla
--     existente. No hay ni un ALTER TABLE sobre tablas preexistentes.
-- ===========================================================================

-- ===========================================================================
-- PRECONDICIONES
-- ===========================================================================
DO $pre$
DECLARE
  v_existentes text;
BEGIN
  -- 1. Las dependencias minimas existen.
  IF to_regclass('public.profiles') IS NULL THEN
    RAISE EXCEPTION 'Pre 1: no existe public.profiles. Abortando.';
  END IF;

  -- 1b. VERSION MINIMA, declarada y comprobada aqui y no supuesta.
  --
  -- D-24 quito el CREATE EXTENSION pgcrypto apoyandose en que
  -- gen_random_uuid() esta en el NUCLEO desde PostgreSQL 13 y en que el
  -- proyecto ya exige 15 o superior. Pero esa exigencia la impone sql/734, no
  -- este archivo, y 764 no tiene forma de saber si sql/734 corrio. Sin esta
  -- comprobacion, la dependencia quedaria implicita: en una base mas antigua
  -- el fallo llegaria al crear la tabla, por un DEFAULT que no se puede
  -- resolver, y el mensaje no diria el motivo real.
  --
  -- Mismo patron y mismo umbral que sql/734:85-88.
  IF current_setting('server_version_num')::int < 150000 THEN
    RAISE EXCEPTION 'Pre 1b: sql/764 requiere PostgreSQL 15 o superior y esta base es la %. gen_random_uuid() se usa como DEFAULT de dos claves primarias y este archivo NO crea la extension pgcrypto (D-24). Abortando.',
      current_setting('server_version');
  END IF;

  -- 1c. auth.uid() TIENE QUE EXISTIR.
  --
  -- Las tres politicas RLS lo invocan, y CREATE POLICY resuelve la funcion AL
  -- CREARLA: en una base sin el esquema auth de Supabase, 764 fallaria a mitad
  -- de la transaccion. La dependencia es real y hasta ahora estaba implicita.
  --
  -- to_regprocedure devuelve NULL en lugar de lanzar error cuando el objeto o
  -- su esquema no existen, asi que es seguro preguntar. La firma va cualificada
  -- para no depender del search_path.
  IF to_regprocedure('auth.uid()') IS NULL THEN
    RAISE EXCEPTION 'Pre 1c: no existe auth.uid(). Las tres politicas RLS de este archivo la invocan y CREATE POLICY la resuelve al crearla. Si esta es una base de pruebas aislada, hace falta el esquema auth de Supabase antes de aplicar sql/764. Abortando.';
  END IF;

  -- 2. No se pisa nada: ninguna de las tres tablas debe existir ya.
  SELECT string_agg(t, ', ' ORDER BY t) INTO v_existentes
    FROM (VALUES ('subscription_service_map'),
                 ('subscription_receipts'),
                 ('subscription_incidents')) AS v(t)
   WHERE to_regclass('public.' || t) IS NOT NULL;
  IF v_existentes IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 2: ya existen estas tablas: %. Este archivo NO las modifica. Revisa si sql/764 ya se aplico. Abortando.', v_existentes;
  END IF;

  -- 3. Tampoco se pisa ninguno de los cinco nombres de funcion guardiana.
  SELECT string_agg(f, ', ' ORDER BY f) INTO v_existentes
    FROM (VALUES ('public.subscription_map_identity_guard()'),
                 ('public.subscription_receipt_guard()'),
                 ('public.subscription_incident_guard()'),
                 ('public.subscription_no_truncate()'),
                 ('public.subscription_touch_updated_at()')) AS v(f)
   WHERE to_regprocedure(f) IS NOT NULL;
  IF v_existentes IS NOT NULL THEN
    RAISE EXCEPTION 'Pre 3: ya existen estas funciones: %. Abortando.', v_existentes;
  END IF;

  RAISE NOTICE 'Precondiciones 1, 1b, 1c, 2 y 3 OK.';
END $pre$;

BEGIN;

-- D-24: este archivo NO crea ninguna extension. gen_random_uuid() esta en el
-- NUCLEO de PostgreSQL desde la version 13, y el proyecto ya exige 15 o
-- superior y lo hace cumplir: sql/734:85-88 aborta con
-- current_setting('server_version_num')::int < 150000, y esa migracion ya esta
-- aplicada. No se depende de pgcrypto.
--
-- El motivo de fondo no es el ahorro de una linea: una extension es un objeto
-- COMPARTIDO de toda la base, y CREATE EXTENSION IF NOT EXISTS no deja
-- constancia de si la creo o la encontro. Al no crearla, sql/764 no modifica
-- nada compartido y su rollback queda EXACTAMENTE simetrico.
--
-- Y queda dicho para que nadie lo intente al revertir: NO se elimina ni se
-- modifica ninguna extension existente. gen_random_uuid() aparece en mas de
-- 100 archivos de sql/, muchos como DEFAULT de clave primaria.

-- ===========================================================================
-- TABLA 1 DE 3 - subscription_service_map
-- El indice inverso suscripcion de Stripe -> servicio contratado.
-- Una fila por suscripcion de Stripe, PARA SIEMPRE. Nunca se borra, y su
-- identidad (stripe_subscription_id, kind, service_id) nunca cambia.
-- ===========================================================================
CREATE TABLE public.subscription_service_map (
  -- Identidad. Las tres columnas son INMUTABLES (trigger _00_ssm_identity).
  stripe_subscription_id TEXT        PRIMARY KEY,
  kind                   TEXT        NOT NULL,
  service_id             UUID        NOT NULL,

  -- Ciclo de vida. Lo UNICO que puede cambiar.
  status                 TEXT        NOT NULL DEFAULT 'active',
  canceled_at            TIMESTAMPTZ,
  superseded_at          TIMESTAMPTZ,
  superseded_by          TEXT,

  -- Procedencia del mapeo. Deja por escrito COMO se supo la correspondencia,
  -- que es la evidencia de la auto-reparacion progresiva.
  source                 TEXT        NOT NULL,

  notes                  TEXT,
  created_by             UUID        REFERENCES public.profiles(id),
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- El id de suscripcion de Stripe tiene forma conocida y no se acepta vacio
  -- ni con espacios alrededor. NULL-seguro: TEXT PRIMARY KEY ya es NOT NULL.
  --
  -- NOTA sobre 'sub\_%': el guion bajo se escapa para que sea un guion bajo
  -- LITERAL y no el comodin de un caracter de LIKE. Eso depende de
  -- standard_conforming_strings, que esta en 'on' por defecto desde
  -- PostgreSQL 9.1: con ese valor el literal es la cadena sub\_% y LIKE
  -- interpreta \ como su caracter de escape por defecto, asi que exige
  -- exactamente "sub_".
  --
  -- Si alguien ejecutara este archivo con standard_conforming_strings = off,
  -- el literal se convertiria en sub_% y el guion bajo pasaria a ser comodin:
  -- la restriccion quedaria MAS LAXA (aceptaria 'subX...'), nunca mas
  -- estricta. No se cambia la expresion a proposito: con la configuracion por
  -- defecto es correcta, y reescribirla con ESCAPE o con una expresion regular
  -- alteraria una restriccion ya revisada para cubrir un ajuste que este
  -- proyecto no usa.
  CONSTRAINT ssm_sub_id_forma CHECK (
    stripe_subscription_id = btrim(stripe_subscription_id)
    AND char_length(stripe_subscription_id) BETWEEN 4 AND 255
    AND stripe_subscription_id LIKE 'sub\_%'
  ),

  -- ATENCION, DEPENDENCIA NO AUTOMATICA (I-12, opcion A):
  -- La POSTCONDICION 8d/8e comprueba que los dos indices unicos parciales sean
  -- logicamente equivalentes a (status='active' AND kind=<tipo>) evaluandolos
  -- contra una TABLA DE VERDAD de 6 filas. Esa tabla es exhaustiva SOLO
  -- mientras kind conserve EXACTAMENTE estos DOS valores:
  --
  --       'sponsored'  y  'rec'
  --
  -- Si una migracion futura amplia este dominio, la tabla de verdad de Post
  -- 8d/8e DEJA DE SER EXHAUSTIVA y un predicado que difiera solo en el valor
  -- nuevo pasaria la comprobacion. Esa migracion DEBE actualizar tambien la
  -- tabla de verdad de Post 8d/8e.
  --
  -- Esto es una dependencia DOCUMENTAL. NO hay ninguna comprobacion
  -- automatica que la vigile, y no se puede haber: probar que ningun valor
  -- fuera de esta lista satisface el CHECK es una afirmacion universal sobre
  -- un tipo infinito, no demostrable por muestreo, y fijar el texto de la
  -- restriccion seria la misma fragilidad que este proyecto ya rechazo por
  -- escrito al descartar los md5 de cuerpos de funcion (sql/762).
  CONSTRAINT ssm_kind_dominio   CHECK (kind IN ('sponsored', 'rec')),

  -- ATENCION, DEPENDENCIA NO AUTOMATICA (I-12, opcion A):
  -- La misma advertencia de ssm_kind_dominio se aplica aqui. La tabla de
  -- verdad de Post 8d/8e es exhaustiva SOLO mientras status conserve
  -- EXACTAMENTE estos TRES valores:
  --
  --       'active'  ,  'canceled'  y  'superseded'
  --
  -- Toda migracion que anada un cuarto estado (por ejemplo 'paused') DEBE
  -- actualizar tambien la tabla de verdad de Post 8d/8e, que pasaria de 6 a
  -- 8 filas. Dependencia DOCUMENTAL, sin comprobacion automatica.
  CONSTRAINT ssm_status_dominio CHECK (status IN ('active', 'canceled', 'superseded')),

  -- 'renewal_metadata' es la auto-reparacion: el mapeo se aprendio de la
  -- metadata de una factura de renovacion, no de la contratacion.
  CONSTRAINT ssm_source_dominio CHECK (
    source IN ('create_promo_subscription', 'renewal_metadata', 'admin_manual')
  ),

  -- Un CASE exhaustivo, no una suma de implicaciones: con ELSE false ningun
  -- estado futuro entra sin decidir sus requisitos. Y todos los predicados son
  -- IS NULL / IS NOT NULL, que NUNCA valen NULL, asi que esta restriccion no
  -- puede quedar satisfecha por NULL (el fail-open clasico de los CHECK).
  CONSTRAINT ssm_estado_coherente CHECK (
    CASE status
      WHEN 'active' THEN
        canceled_at IS NULL AND superseded_at IS NULL AND superseded_by IS NULL
      WHEN 'canceled' THEN
        canceled_at IS NOT NULL AND superseded_at IS NULL AND superseded_by IS NULL
      WHEN 'superseded' THEN
        superseded_at IS NOT NULL AND superseded_by IS NOT NULL AND canceled_at IS NULL
      ELSE false
    END
  ),

  -- Nadie se sustituye a si mismo.
  CONSTRAINT ssm_no_autosustitucion CHECK (
    superseded_by IS NULL OR superseded_by <> stripe_subscription_id
  ),

  -- Destino de la CLAVE FORANEA COMPUESTA de subscription_receipts. Es
  -- redundante como unicidad (stripe_subscription_id ya es PRIMARY KEY), pero
  -- una clave foranea compuesta EXIGE una restriccion unica sobre exactamente
  -- esas tres columnas. No se borre: sin ella, la garantia central se cae.
  CONSTRAINT ssm_identidad_unica UNIQUE (stripe_subscription_id, kind, service_id)
);

-- La cadena historica de sustituciones. RESTRICT en las dos direcciones: el
-- historial no se borra ni se reencadena.
--
-- DEFERRABLE INITIALLY DEFERRED, y la razon es un atasco de orden real, no una
-- precaucion teorica. Sustituir una suscripcion exige hacer dos cosas en la
-- misma transaccion, y sin diferir esta clave foranea NINGUN orden funciona:
--
--   Si primero se INSERTA la suscripcion nueva: las dos quedan 'active' a la
--   vez para el mismo servicio, y el indice unico parcial
--   ssm_un_activo_<kind> rechaza la insercion. (Los indices unicos parciales
--   NO se pueden diferir: solo las RESTRICCIONES unicas admiten DEFERRABLE, y
--   una restriccion unica no admite WHERE.)
--
--   Si primero se marca la vieja 'superseded': ssm_estado_coherente exige
--   superseded_by NOT NULL, y apunta a una fila que todavia no existe, asi
--   que la clave foranea la rechaza. Y no se puede completar despues, porque
--   el guardian congela las filas en estado terminal.
--
-- Diferida, el orden correcto si funciona:
--   1. UPDATE de la vieja -> status='superseded', superseded_by='sub_nueva'
--      (la clave foranea no se comprueba todavia; la vieja sale del predicado
--      del indice parcial en este mismo momento)
--   2. INSERT de la nueva como 'active' (el indice parcial ya esta libre)
--   3. COMMIT: la clave foranea se comprueba y encuentra su destino
--
-- Contrapartida aceptada: una cadena mal encadenada no falla en el UPDATE,
-- falla en el COMMIT, y una excepcion en COMMIT no se puede capturar dentro de
-- la funcion. El resultado es que la peticion entera se aborta, que es
-- justamente el desenlace seguro.
ALTER TABLE public.subscription_service_map
  ADD CONSTRAINT ssm_superseded_by_fk
  FOREIGN KEY (superseded_by) REFERENCES public.subscription_service_map(stripe_subscription_id)
  ON UPDATE RESTRICT ON DELETE RESTRICT
  DEFERRABLE INITIALLY DEFERRED;

-- PUNTO 4 APROBADO: un solo mapeo ACTIVO por servicio.
-- Dos indices separados en lugar de uno sobre (kind, service_id) porque lo que
-- se quiere impedir es "dos suscripciones activas del MISMO servicio", y asi
-- queda explicito por tipo. Las filas 'canceled' y 'superseded' quedan fuera
-- del predicado: el historial puede acumular tantas como haga falta.
-- NUNCA se usan como arbitro de ON CONFLICT (ver el encabezado).
CREATE UNIQUE INDEX ssm_un_activo_sponsored
  ON public.subscription_service_map (service_id)
  WHERE status = 'active' AND kind = 'sponsored';

CREATE UNIQUE INDEX ssm_un_activo_rec
  ON public.subscription_service_map (service_id)
  WHERE status = 'active' AND kind = 'rec';

-- Busqueda servicio -> suscripciones (todas, incluido el historial).
CREATE INDEX ssm_servicio_idx ON public.subscription_service_map (kind, service_id);
CREATE INDEX ssm_status_idx   ON public.subscription_service_map (status);

-- ===========================================================================
-- TABLA 2 DE 3 - subscription_receipts
-- Un recibo por factura de renovacion. Identidad del servicio COMPLETA (si no
-- lo fuera, seria una incidencia, no un recibo).
-- ===========================================================================
CREATE TABLE public.subscription_receipts (
  id                     UUID        PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Ancla de idempotencia. provider_payment_id es el id de la FACTURA de
  -- Stripe (in_...), no el de la suscripcion ni el del evento: una misma
  -- factura reentregada N veces produce un unico recibo.
  provider               TEXT        NOT NULL,
  provider_payment_id    TEXT        NOT NULL,

  -- Identidad del servicio. Las tres columnas NOT NULL que forman la clave
  -- foranea compuesta. INMUTABLES (trigger _00_sr_guard).
  stripe_subscription_id TEXT        NOT NULL,
  kind                   TEXT        NOT NULL,
  service_id             UUID        NOT NULL,

  -- Dinero. En unidades minimas, como lo entrega Stripe: NUNCA se divide por
  -- 100 con division entera al guardar. La conversion a unidades mayores se
  -- hace donde haga falta y siempre con cast a numeric.
  amount_minor           BIGINT      NOT NULL,
  currency               TEXT        NOT NULL,

  -- D-07: periodo tomado de la LINEA DE FACTURA de la suscripcion, nunca de
  -- current_period_end. Anulable porque un recibo a revision puede existir
  -- precisamente porque el periodo no se pudo resolver; obligatorio para
  -- acreditar (ver sr_estado_coherente).
  period_start           TIMESTAMPTZ,
  period_end             TIMESTAMPTZ,

  status                 TEXT        NOT NULL,
  review_reason          TEXT,

  -- Acreditacion. wallet_reference es el reference_id con el que quedo el
  -- asiento en wallet_transactions ('sponsub_...' / 'recsub_...'): el puente
  -- al libro mayor, sin clave foranea (regla del libro mayor).
  credited_at            TIMESTAMPTZ,
  wallet_reference       TEXT,
  extended_until         TIMESTAMPTZ,

  -- D-18: cierre sin credito.
  resolved_by            UUID        REFERENCES public.profiles(id),
  resolved_at            TIMESTAMPTZ,
  resolution_note        TEXT,

  -- Trazas de Stripe. stripe_event_id es informativo: una reentrega de la
  -- misma factura llega con OTRO id de evento, por eso el ancla de
  -- idempotencia es la factura y no el evento.
  stripe_event_id        TEXT,

  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),

  -- Solo Stripe. Conekta NO entra aqui: no tiene suscripciones recurrentes en
  -- este proyecto y su ruta queda intacta. Ampliar este dominio seria una
  -- decision deliberada de otra migracion.
  CONSTRAINT sr_provider_dominio CHECK (provider IN ('stripe')),

  CONSTRAINT sr_payment_id_forma CHECK (
    provider_payment_id = btrim(provider_payment_id)
    AND char_length(provider_payment_id) BETWEEN 1 AND 255
  ),

  CONSTRAINT sr_sub_id_forma CHECK (
    stripe_subscription_id = btrim(stripe_subscription_id)
    AND char_length(stripe_subscription_id) BETWEEN 4 AND 255
  ),

  CONSTRAINT sr_kind_dominio CHECK (kind IN ('sponsored', 'rec')),

  -- Importe cero permitido A NIVEL DE TABLA (D-06/D-18 lo necesita para dejar
  -- constancia), pero imposible de ACREDITAR (ver sr_estado_coherente).
  -- Negativo nunca: un reembolso no es un recibo de renovacion.
  CONSTRAINT sr_amount_no_negativo CHECK (amount_minor >= 0),

  -- ISO-4217 en mayusculas. Deliberadamente NO se fija MXN: un recibo 'rec' en
  -- USD tiene que poder REGISTRARSE para quedar a revision. La regla D-09
  -- ("Recomendado solo MXN", porque recommendation_orders no declara moneda)
  -- es de la funcion de renovacion, no de la tabla: si fuera un CHECK, el
  -- cobro en USD no dejaria ni rastro.
  CONSTRAINT sr_currency_forma CHECK (currency ~ '^[A-Z]{3}$'),

  CONSTRAINT sr_periodo_ordenado CHECK (
    period_start IS NULL OR period_end IS NULL OR period_end > period_start
  ),

  CONSTRAINT sr_status_dominio CHECK (
    status IN ('credited', 'pending_review', 'closed_no_credit')
  ),

  -- Dominio de motivos. Los tres casos reales en los que la identidad del
  -- servicio esta COMPLETA pero algo impide acreditar:
  --   zero_amount          factura de importe cero (D-06)
  --   currency_unsupported moneda sin libro mayor; se bloquea INTEGRA, nunca
  --                        se trata como MXN ("prohibido el ELSE-como-MXN")
  --   period_unresolved    la linea de factura no trajo periodo (D-07)
  CONSTRAINT sr_review_reason_dominio CHECK (
    review_reason IS NULL
    OR review_reason IN ('zero_amount', 'currency_unsupported', 'period_unresolved')
  ),

  -- CASE exhaustivo con ELSE false. Todos los predicados son IS NULL /
  -- IS NOT NULL o comparaciones sobre columnas NOT NULL, de modo que ninguna
  -- rama puede evaluar a NULL y colarse por fail-open.
  CONSTRAINT sr_estado_coherente CHECK (
    CASE status
      -- Acreditado: hay dinero, hay periodo, hay asiento y no hay motivo de
      -- revision. Es IMPOSIBLE acreditar importe cero o sin periodo.
      WHEN 'credited' THEN
            amount_minor > 0
        AND period_start IS NOT NULL
        AND period_end   IS NOT NULL
        AND credited_at  IS NOT NULL
        AND wallet_reference IS NOT NULL AND btrim(wallet_reference) <> ''
        AND extended_until IS NOT NULL
        AND review_reason IS NULL
        AND resolved_by IS NULL AND resolved_at IS NULL AND resolution_note IS NULL
      -- A revision: identidad completa, motivo obligatorio, sin acreditacion
      -- y sin resolver.
      WHEN 'pending_review' THEN
            review_reason IS NOT NULL
        AND credited_at IS NULL AND wallet_reference IS NULL AND extended_until IS NULL
        AND resolved_by IS NULL AND resolved_at IS NULL AND resolution_note IS NULL
      -- D-18: cerrado sin credito. Exige quien, cuando y por que, con nota no
      -- vacia. La forma "IS NOT NULL AND btrim(...) <> ''" es obligatoria:
      -- btrim(NULL) <> '' vale NULL y un CHECK que evalua a NULL se considera
      -- SATISFECHO.
      WHEN 'closed_no_credit' THEN
            review_reason IS NOT NULL
        AND credited_at IS NULL AND wallet_reference IS NULL AND extended_until IS NULL
        AND resolved_by IS NOT NULL
        AND resolved_at IS NOT NULL
        AND resolution_note IS NOT NULL AND btrim(resolution_note) <> ''
      ELSE false
    END
  ),

  -- EL ANCLA DE IDEMPOTENCIA. Indice unico COMPLETO, sin WHERE, para que
  -- ON CONFLICT (provider, provider_payment_id) sea inferible en sql/765.
  CONSTRAINT sr_pago_unico UNIQUE (provider, provider_payment_id),

  -- LA GARANTIA CENTRAL, declarativa. Un recibo solo puede existir si la
  -- suscripcion YA esta mapeada a ESE servicio y ESE tipo. Las tres columnas
  -- son NOT NULL, asi que MATCH SIMPLE no puede cumplirse vaciamente.
  CONSTRAINT sr_servicio_mapeado_fk
    FOREIGN KEY (stripe_subscription_id, kind, service_id)
    REFERENCES public.subscription_service_map (stripe_subscription_id, kind, service_id)
    ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE INDEX sr_status_idx    ON public.subscription_receipts (status);
CREATE INDEX sr_servicio_idx  ON public.subscription_receipts (kind, service_id);
CREATE INDEX sr_sub_idx       ON public.subscription_receipts (stripe_subscription_id);
-- Cola de revision del admin (sql/767). Parcial a proposito: la cola solo
-- mira lo no terminal, y asi el indice no crece con el historico acreditado.
CREATE INDEX sr_cola_revision_idx
  ON public.subscription_receipts (created_at)
  WHERE status = 'pending_review';

-- ===========================================================================
-- TABLA 3 DE 3 - subscription_incidents
-- Incidencia <=> NO se puede identificar el servicio. Guarda el cuerpo del
-- evento que hoy el webhook descarta, para que el caso sea RECUPERABLE.
-- ===========================================================================
CREATE TABLE public.subscription_incidents (
  id                     UUID        PRIMARY KEY DEFAULT gen_random_uuid(),

  provider               TEXT        NOT NULL,
  provider_payment_id    TEXT        NOT NULL,

  incident_kind          TEXT        NOT NULL,

  -- Identidad PARCIAL por definicion: lo que se sepa, y nada inventado.
  stripe_subscription_id TEXT,
  kind                   TEXT,

  -- Solo para incomplete_identity: que falto exactamente.
  missing_fields         TEXT[],

  -- Solo para subscription_not_found: que contesto Stripe.
  stripe_http_status     INT,

  -- Solo para service_map_conflict: los DOS servicios en disputa. Esta es la
  -- evidencia que permite decidir despues cual era el correcto.
  claimed_service_id     UUID,   -- el que dice la metadata de la factura
  mapped_service_id      UUID,   -- el que ya tenia registrado el mapeo

  amount_minor           BIGINT,
  currency               TEXT,

  -- Evidencia recuperable. Obligatoria: una incidencia sin el cuerpo del
  -- evento no se puede resolver despues, y el defecto que esta fase corrige
  -- es precisamente que el webhook DESCARTA este JSONB.
  -- NOT NULL no basta: el JSON 'null' y una cadena sueltos son JSONB validos
  -- y no son evidencia de nada. De ahi si_payload_objeto, mas abajo.
  payload                JSONB       NOT NULL,
  stripe_event_id        TEXT,

  status                 TEXT        NOT NULL DEFAULT 'open',
  resolution_action      TEXT,
  resolved_by            UUID        REFERENCES public.profiles(id),
  resolved_at            TIMESTAMPTZ,
  resolution_note        TEXT,

  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),

  CONSTRAINT si_provider_dominio CHECK (provider IN ('stripe')),

  CONSTRAINT si_payment_id_forma CHECK (
    provider_payment_id = btrim(provider_payment_id)
    AND char_length(provider_payment_id) BETWEEN 1 AND 255
  ),

  -- PUNTO 3 APROBADO: service_map_conflict como tercer tipo.
  CONSTRAINT si_kind_dominio CHECK (
    incident_kind IN ('incomplete_identity', 'subscription_not_found', 'service_map_conflict')
  ),

  CONSTRAINT si_service_kind_dominio CHECK (kind IS NULL OR kind IN ('sponsored', 'rec')),

  CONSTRAINT si_http_rango CHECK (
    stripe_http_status IS NULL OR stripe_http_status BETWEEN 100 AND 599
  ),

  CONSTRAINT si_currency_forma CHECK (currency IS NULL OR currency ~ '^[A-Z]{3}$'),

  CONSTRAINT si_amount_no_negativo CHECK (amount_minor IS NULL OR amount_minor >= 0),

  -- El payload tiene que ser un OBJETO. 'null'::jsonb y '"texto"'::jsonb pasan
  -- el NOT NULL de la columna y no sirven como evidencia.
  CONSTRAINT si_payload_objeto CHECK (jsonb_typeof(payload) = 'object'),

  -- Dominio cerrado de campos ausentes (D-21, opcion A). Son los nombres
  -- REALES de la metadata de Stripe que escribe create-promo-subscription,
  -- leidos del codigo, no inventados:
  --
  --   sponsored_ad_id  advertisements.id  kind='sponsored'  (index.ts:170)
  --   rec_group_id     groups.id          kind='rec'        (index.ts:136)
  --   rec_days         '7' o '30'         kind='rec'        (index.ts:138)
  --
  -- NO figura promo_sub_kind, y es una DECISION, no un olvido: si ese campo
  -- falta, la suscripcion NO es de publicidad y el webhook cae a la rama de
  -- Plus. Incluirlo abriria expediente a cada factura de Plus.
  --
  -- Tampoco figuran ad_id, group_id ni rec_order_id:
  --   ad_id         es el nombre del parametro del CUERPO HTTP (index.ts:107),
  --                 no viaja en la metadata de la suscripcion;
  --   group_id      es el campo de PLUS, el que lee activate_plus;
  --   rec_order_id  no existe en ninguna parte.
  CONSTRAINT si_missing_fields_dominio CHECK (
    missing_fields IS NULL
    OR missing_fields <@ ARRAY['sponsored_ad_id', 'rec_group_id', 'rec_days']::text[]
  ),

  -- CASE exhaustivo: requisitos DISJUNTOS por tipo de incidencia. Cada rama
  -- exige sus campos y NIEGA los de las otras, para que el tipo no se pueda
  -- falsear a posteriori.
  -- cardinality() y no array_length(): array_length de un arreglo vacio
  -- devuelve NULL, y "NULL > 0" es NULL -> CHECK satisfecho por fail-open.
  -- cardinality devuelve 0. Y si missing_fields es NULL, el IS NOT NULL de la
  -- izquierda vale FALSE, y FALSE AND NULL = FALSE: la rama rechaza.
  CONSTRAINT si_tipo_coherente CHECK (
    CASE incident_kind
      WHEN 'incomplete_identity' THEN
        -- La suscripcion SIEMPRE se conoce aqui: promo_sub_kind sale de
        -- subData.metadata, y el webhook obtiene esa metadata USANDO subId
        -- (if (subId) { fetch(.../subscriptions/${subId}) }). No existe camino
        -- donde el tipo se conozca y el id de suscripcion no.
            stripe_subscription_id IS NOT NULL
        AND missing_fields IS NOT NULL AND cardinality(missing_fields) > 0
        -- D-21: tiene que faltar al menos UNO de los dos identificadores de
        -- SERVICIO. rec_days ausente por si solo NO es identidad incompleta:
        -- es la duracion del plan, y bajo D-07 el periodo sale de la LINEA DE
        -- FACTURA, asi que su ausencia no impide ni identificar ni acreditar.
        -- El operador && es seguro: si missing_fields fuera NULL, el
        -- IS NOT NULL de arriba vale FALSE y FALSE AND NULL = FALSE, asi que
        -- la rama rechaza en lugar de colarse por fail-open.
        AND (missing_fields && ARRAY['sponsored_ad_id', 'rec_group_id']::text[])
        -- EL CAMPO AUSENTE TIENE QUE CORRESPONDER AL TIPO. Sin esto se podia
        -- registrar kind='sponsored' declarando ausente rec_group_id, un campo
        -- que una suscripcion de Destacado NUNCA lleva: una incidencia mal
        -- clasificada. Lo mismo al reves, y tambien mezclando los dos.
        --
        -- Se ENUMERAN los arreglos permitidos con IGUALDAD en lugar de usar
        -- operadores de contencion, y es deliberado por dos razones:
        --   1. array_eq (el "=" de arreglos) es IMMUTABLE, requisito de todo
        --      CHECK, y no depende de la volatilidad de array_position.
        --   2. array_eq NUNCA devuelve NULL (compara elemento a elemento y
        --      trata los NULL como iguales entre si, no los propaga), asi que
        --      no depende de como traten los NULL los operadores <@ y &&.
        -- De paso cierra tres entradas de golpe: campos de otro tipo,
        -- elementos duplicados y elementos NULL. Ninguno figura en la lista.
        AND CASE kind
              WHEN 'sponsored' THEN
                missing_fields = ARRAY['sponsored_ad_id']::text[]
              WHEN 'rec' THEN
                missing_fields IN (ARRAY['rec_group_id']::text[],
                                   ARRAY['rec_group_id', 'rec_days']::text[],
                                   ARRAY['rec_days', 'rec_group_id']::text[])
              ELSE false
            END
        -- El tipo SIEMPRE se conoce en esta clase de incidencia: si
        -- promo_sub_kind falta o es desconocido NO se abre incidencia
        -- (se conserva el comportamiento actual), asi que llegar aqui implica
        -- que kind quedo resuelto. El CASE de arriba ya rechaza kind NULL por
        -- su ELSE false; esto lo deja explicito.
        AND kind IS NOT NULL
        AND stripe_http_status IS NULL
        AND claimed_service_id IS NULL AND mapped_service_id IS NULL
      WHEN 'subscription_not_found' THEN
            stripe_subscription_id IS NOT NULL
        AND stripe_http_status IS NOT NULL
        AND missing_fields IS NULL
        AND claimed_service_id IS NULL AND mapped_service_id IS NULL
      WHEN 'service_map_conflict' THEN
            stripe_subscription_id IS NOT NULL
        AND kind IS NOT NULL
        AND claimed_service_id IS NOT NULL
        AND mapped_service_id  IS NOT NULL
        AND claimed_service_id <> mapped_service_id
        AND missing_fields IS NULL
        AND stripe_http_status IS NULL
      ELSE false
    END
  ),

  CONSTRAINT si_status_dominio CHECK (status IN ('open', 'resolved', 'dismissed')),

  CONSTRAINT si_resolution_action_dominio CHECK (
    resolution_action IS NULL
    OR resolution_action IN (
         'mapped_manually',      -- se registro el mapeo correcto a mano
         'credited_by_receipt',  -- se reproceso y quedo acreditado
         'conflict_superseded',  -- el mapeo viejo se marco superseded
         'dismissed_not_ours',   -- la suscripcion no es de publicidad
         'dismissed_duplicate'   -- duplicado de otra incidencia
       )
  ),

  CONSTRAINT si_estado_coherente CHECK (
    CASE status
      WHEN 'open' THEN
            resolution_action IS NULL
        AND resolved_by IS NULL AND resolved_at IS NULL AND resolution_note IS NULL
      WHEN 'resolved' THEN
            resolution_action IS NOT NULL
        AND resolved_by IS NOT NULL
        AND resolved_at IS NOT NULL
        AND resolution_note IS NOT NULL AND btrim(resolution_note) <> ''
      WHEN 'dismissed' THEN
            resolution_action IS NOT NULL
        AND resolved_by IS NOT NULL
        AND resolved_at IS NOT NULL
        AND resolution_note IS NOT NULL AND btrim(resolution_note) <> ''
      ELSE false
    END
  ),

  -- Ancla de idempotencia, tambien COMPLETA y sin WHERE: una factura
  -- reentregada no multiplica incidencias.
  CONSTRAINT si_pago_unico UNIQUE (provider, provider_payment_id)
);

-- SIN clave foranea a subscription_service_map a proposito: una incidencia
-- existe JUSTAMENTE cuando el mapeo falta o esta en disputa. Exigirla seria
-- impedir registrar el problema.

CREATE INDEX si_status_idx ON public.subscription_incidents (status);
CREATE INDEX si_kind_idx   ON public.subscription_incidents (incident_kind);
CREATE INDEX si_sub_idx    ON public.subscription_incidents (stripe_subscription_id)
  WHERE stripe_subscription_id IS NOT NULL;
CREATE INDEX si_cola_idx   ON public.subscription_incidents (created_at)
  WHERE status = 'open';

-- ===========================================================================
-- GUARDIANES
-- Los CHECK impiden filas incoherentes. Estos triggers impiden HISTORIAS
-- incoherentes: que la identidad cambie, que un estado terminal se reabra, o
-- que la evidencia se borre.
--
-- Aplican a TODO EL MUNDO, incluido el propietario de la tabla y
-- service_role: service_role omite RLS, pero NO omite los triggers.
--
-- SECURITY INVOKER a proposito (ver "SOBRE SECURITY DEFINER" en el encabezado).
-- search_path fijado para que pg_temp no se busque primero.
-- ===========================================================================

-- --- 1. Identidad del mapeo: INMUTABLE -------------------------------------
CREATE FUNCTION public.subscription_map_identity_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  -- Lo UNICO que puede cambiar. Todo lo que no este aqui esta congelado.
  v_permitido text[] := ARRAY['status', 'canceled_at', 'superseded_at',
                              'superseded_by', 'notes', 'updated_at'];
  v_tocadas   text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'subscription_map: prohibido DELETE sobre % (suscripcion %). El mapeo es historial permanente: para retirar una suscripcion marcala canceled o superseded.',
      TG_TABLE_NAME, OLD.stripe_subscription_id;
  END IF;

  -- Una fila terminal queda CONGELADA por completo. Sin esto, un 'canceled'
  -- podria volver a 'active' y convivir con su sustituta.
  IF OLD.status <> 'active' THEN
    RAISE EXCEPTION 'subscription_map: la suscripcion % esta en estado terminal "%" y no admite cambios. Registra una suscripcion NUEVA en lugar de reabrir esta.',
      OLD.stripe_subscription_id, OLD.status;
  END IF;

  -- Comparacion OLD/NEW por claves, el patron de la CAPA 4 de
  -- guard_reservation_columns. IS DISTINCT FROM y no <>: con <>, un cambio
  -- hacia o desde NULL daria NULL y pasaria sin detectarse.
  SELECT string_agg(k, ', ' ORDER BY k) INTO v_tocadas
    FROM jsonb_object_keys(to_jsonb(NEW)) AS k
   WHERE (to_jsonb(NEW) -> k) IS DISTINCT FROM (to_jsonb(OLD) -> k)
     AND k <> ALL (v_permitido);

  IF v_tocadas IS NOT NULL THEN
    RAISE EXCEPTION 'subscription_map: la identidad y la procedencia del mapeo son inmutables. Intento de cambiar: %. Suscripcion %. Si el servicio registrado es incorrecto, marca esta fila superseded y registra una fila NUEVA; no la reescribas.',
      v_tocadas, OLD.stripe_subscription_id;
  END IF;

  RETURN NEW;
END $$;

CREATE TRIGGER _00_ssm_identity
  BEFORE UPDATE OR DELETE ON public.subscription_service_map
  FOR EACH ROW EXECUTE FUNCTION public.subscription_map_identity_guard();

-- --- 2. Recibos: solo se cierran, nunca se reescriben ----------------------
CREATE FUNCTION public.subscription_receipt_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_permitido text[] := ARRAY['status', 'resolved_by', 'resolved_at',
                              'resolution_note', 'updated_at'];
  v_tocadas   text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'subscription_receipts: prohibido DELETE (recibo %, factura %). Es evidencia financiera.',
      OLD.id, OLD.provider_payment_id;
  END IF;

  -- 'credited' y 'closed_no_credit' son TERMINALES. Un recibo acreditado no
  -- se puede desacreditar: eso se corrige con un movimiento nuevo en el libro
  -- mayor, no borrando el rastro.
  IF OLD.status <> 'pending_review' THEN
    RAISE EXCEPTION 'subscription_receipts: el recibo % esta en estado terminal "%" y no admite cambios.',
      OLD.id, OLD.status;
  END IF;

  -- D-18: la unica transicion posible. En particular NO se permite
  -- pending_review -> credited, y es deliberado: acreditar exige periodo e
  -- importe, y ambos estan congelados. Un caso a revision se cierra, no se
  -- rescata reescribiendo su importe.
  IF NEW.status <> OLD.status AND NEW.status <> 'closed_no_credit' THEN
    RAISE EXCEPTION 'subscription_receipts: desde pending_review solo se admite closed_no_credit; se intento "%" (recibo %).',
      NEW.status, OLD.id;
  END IF;

  SELECT string_agg(k, ', ' ORDER BY k) INTO v_tocadas
    FROM jsonb_object_keys(to_jsonb(NEW)) AS k
   WHERE (to_jsonb(NEW) -> k) IS DISTINCT FROM (to_jsonb(OLD) -> k)
     AND k <> ALL (v_permitido);

  IF v_tocadas IS NOT NULL THEN
    RAISE EXCEPTION 'subscription_receipts: el importe, la moneda, el periodo, el servicio y la acreditacion son inmutables. Intento de cambiar: %. Recibo %.',
      v_tocadas, OLD.id;
  END IF;

  RETURN NEW;
END $$;

CREATE TRIGGER _00_sr_guard
  BEFORE UPDATE OR DELETE ON public.subscription_receipts
  FOR EACH ROW EXECUTE FUNCTION public.subscription_receipt_guard();

-- --- 3. Incidencias: la evidencia no se toca -------------------------------
CREATE FUNCTION public.subscription_incident_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_permitido text[] := ARRAY['status', 'resolution_action', 'resolved_by',
                              'resolved_at', 'resolution_note', 'updated_at'];
  v_tocadas   text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'subscription_incidents: prohibido DELETE (incidencia %, factura %). El payload es la unica evidencia del caso.',
      OLD.id, OLD.provider_payment_id;
  END IF;

  IF OLD.status <> 'open' THEN
    RAISE EXCEPTION 'subscription_incidents: la incidencia % esta en estado terminal "%" y no admite cambios.',
      OLD.id, OLD.status;
  END IF;

  SELECT string_agg(k, ', ' ORDER BY k) INTO v_tocadas
    FROM jsonb_object_keys(to_jsonb(NEW)) AS k
   WHERE (to_jsonb(NEW) -> k) IS DISTINCT FROM (to_jsonb(OLD) -> k)
     AND k <> ALL (v_permitido);

  IF v_tocadas IS NOT NULL THEN
    RAISE EXCEPTION 'subscription_incidents: el payload y los datos del caso son inmutables. Intento de cambiar: %. Incidencia %.',
      v_tocadas, OLD.id;
  END IF;

  RETURN NEW;
END $$;

CREATE TRIGGER _00_si_guard
  BEFORE UPDATE OR DELETE ON public.subscription_incidents
  FOR EACH ROW EXECUTE FUNCTION public.subscription_incident_guard();

-- --- 4. TRUNCATE: prohibido en las tres tablas -----------------------------
-- Cierra un agujero real que los guardianes de fila NO cubren: TRUNCATE no
-- dispara triggers FOR EACH ROW, asi que sin esto un TRUNCATE borraria toda la
-- evidencia financiera sin que ninguno de los tres guardianes se enterara.
-- El REVOKE deja a anon, authenticated y service_role sin el privilegio, pero
-- el PROPIETARIO de la tabla lo conserva siempre y no se le puede revocar.
--
-- Esto NO estorba al rollback: sql/764_subscription_tables_ROLLBACK.sql usa
-- DROP TABLE, que no es TRUNCATE y no dispara este trigger.
CREATE FUNCTION public.subscription_no_truncate()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  RAISE EXCEPTION 'subscription_no_truncate: prohibido TRUNCATE sobre %. Es evidencia financiera de cobros reales. Si de verdad hay que descartarla, retira este trigger de forma deliberada y deja constancia.',
    TG_TABLE_NAME;
END $$;

CREATE TRIGGER _00_ssm_no_truncate BEFORE TRUNCATE ON public.subscription_service_map
  FOR EACH STATEMENT EXECUTE FUNCTION public.subscription_no_truncate();
CREATE TRIGGER _00_sr_no_truncate  BEFORE TRUNCATE ON public.subscription_receipts
  FOR EACH STATEMENT EXECUTE FUNCTION public.subscription_no_truncate();
CREATE TRIGGER _00_si_no_truncate  BEFORE TRUNCATE ON public.subscription_incidents
  FOR EACH STATEMENT EXECUTE FUNCTION public.subscription_no_truncate();

-- --- 5. updated_at ---------------------------------------------------------
-- Nombre con _99_ para que corra DESPUES de los guardianes: PostgreSQL dispara
-- los triggers BEFORE por orden de nombre. Que esta funcion escriba updated_at
-- despues de la validacion es inofensivo porque updated_at esta en las tres
-- listas de permitidos.
CREATE FUNCTION public.subscription_touch_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END $$;

CREATE TRIGGER _99_ssm_touch BEFORE UPDATE ON public.subscription_service_map
  FOR EACH ROW EXECUTE FUNCTION public.subscription_touch_updated_at();
CREATE TRIGGER _99_sr_touch  BEFORE UPDATE ON public.subscription_receipts
  FOR EACH ROW EXECUTE FUNCTION public.subscription_touch_updated_at();
CREATE TRIGGER _99_si_touch  BEFORE UPDATE ON public.subscription_incidents
  FOR EACH ROW EXECUTE FUNCTION public.subscription_touch_updated_at();

-- ===========================================================================
-- PERMISOS
-- Primero REVOKE ALL a todos: una tabla nueva en public puede NACER con
-- permisos para authenticated y service_role segun los ALTER DEFAULT
-- PRIVILEGES vigentes (sql/724 solo cerro los de anon).
-- Despues NINGUN GRANT. El acceso legitimo sera por RPC en sql/767.
-- ===========================================================================
-- PUBLIC no es un rol, es un pseudo-rol que siempre existe: se revoca directo.
REVOKE ALL ON TABLE public.subscription_service_map FROM PUBLIC;
REVOKE ALL ON TABLE public.subscription_receipts    FROM PUBLIC;
REVOKE ALL ON TABLE public.subscription_incidents   FROM PUBLIC;

-- Los tres roles de Supabase SI pueden no existir: en una base de pruebas
-- aislada reconstruida a mano, nombrarlos en un REVOKE abortaria la migracion
-- con 'role "anon" does not exist' y 764 no se podria ni ensayar. to_regrole
-- resuelve el nombre sin lanzar error, igual que hace la postcondicion 3.
--
-- Este bloque SOLO REVOCA. No hay un GRANT en ninguna de sus ramas, y un rol
-- ausente significa exactamente que no hay nada que revocarle.
DO $rev$
DECLARE
  v_rol text;
  v_t   text;
BEGIN
  FOREACH v_rol IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
    IF to_regrole(v_rol) IS NULL THEN
      RAISE NOTICE 'REVOKE: el rol "%" no existe en esta base; no hay nada que revocarle.', v_rol;
      CONTINUE;
    END IF;
    FOREACH v_t IN ARRAY ARRAY['subscription_service_map',
                               'subscription_receipts',
                               'subscription_incidents'] LOOP
      EXECUTE format('REVOKE ALL ON TABLE public.%I FROM %I', v_t, v_rol);
    END LOOP;
  END LOOP;
END $rev$;

-- ===========================================================================
-- RLS
-- Segunda capa, no la primera: con REVOKE ALL nadie llega por tabla. Estas
-- politicas existen para que un GRANT accidental futuro no abra la lectura a
-- cualquiera. Mismo criterio defensivo que sql/521:109-119.
--
-- Deliberadamente SIN "FORCE ROW LEVEL SECURITY": forzarla aplicaria RLS
-- tambien al propietario, y las funciones SECURITY DEFINER de sql/765 y
-- sql/767 (propiedad de postgres) dejarian de poder escribir.
--
-- Deliberadamente SIN politicas de INSERT, UPDATE ni DELETE: ninguna ruta
-- directa escribe estas tablas, nunca.
-- ===========================================================================
ALTER TABLE public.subscription_service_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_receipts    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_incidents   ENABLE ROW LEVEL SECURITY;

CREATE POLICY ssm_admin_select ON public.subscription_service_map
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.role = 'admin')
  );

CREATE POLICY sr_admin_select ON public.subscription_receipts
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.role = 'admin')
  );

CREATE POLICY si_admin_select ON public.subscription_incidents
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.role = 'admin')
  );

-- ===========================================================================
-- DOCUMENTACION EN LA PROPIA BASE
-- ===========================================================================
COMMENT ON TABLE public.subscription_service_map IS
  'sql/764 (D-19 Opcion B). Indice inverso suscripcion de Stripe -> servicio '
  'contratado. Una fila por suscripcion, permanente. Identidad '
  '(stripe_subscription_id, kind, service_id) INMUTABLE por trigger. Nunca se '
  'borra: una suscripcion se retira marcandola canceled o superseded. '
  'Destino de la clave foranea compuesta de subscription_receipts.';
COMMENT ON COLUMN public.subscription_service_map.service_id IS
  'D-20: advertisements.id si kind=sponsored; groups.id si kind=rec. '
  'NUNCA recommendation_orders.id: sql/502 inserta una orden NUEVA en CADA '
  'renovacion, asi que ese id es por factura y no por servicio. '
  'Sin clave foranea a proposito (regla del libro mayor).';
COMMENT ON COLUMN public.subscription_service_map.source IS
  'Como se supo la correspondencia. renewal_metadata = auto-reparacion: se '
  'aprendio de la metadata de una factura de renovacion, sin consultar Stripe.';
COMMENT ON COLUMN public.subscription_service_map.superseded_by IS
  'La suscripcion que sustituyo a esta. Permite que una factura TARDIA de la '
  'suscripcion anterior se resuelva por SU PROPIA fila, que sigue apuntando al '
  'servicio correcto.';

COMMENT ON TABLE public.subscription_receipts IS
  'sql/764 (D-17 Opcion B). Recibo por factura de renovacion de Destacados y '
  'Recomendados. INDEPENDIENTE de payment_receipts, que no se modifica: '
  'admin_pending_receipts() barre por settlement_status con LEFT JOIN '
  'reservations y un recibo de suscripcion contaminaria la cola de reservas. '
  'Idempotencia por UNIQUE (provider, provider_payment_id), indice COMPLETO '
  'para que ON CONFLICT lo pueda inferir.';
COMMENT ON COLUMN public.subscription_receipts.amount_minor IS
  'Unidades minimas, tal como las entrega Stripe. No dividir por 100 con '
  'division entera: usar cast a numeric.';
COMMENT ON COLUMN public.subscription_receipts.period_start IS
  'D-07: de la LINEA DE FACTURA de la suscripcion, nunca de '
  'current_period_end. Obligatorio para acreditar.';
COMMENT ON COLUMN public.subscription_receipts.wallet_reference IS
  'reference_id del asiento en wallet_transactions (sponsub_... / recsub_...). '
  'Puente al libro mayor, sin clave foranea.';

COMMENT ON TABLE public.subscription_incidents IS
  'sql/764. Incidencia <=> NO se puede identificar el servicio. Conserva en '
  'payload el cuerpo del evento que el webhook descarta hoy, para que el caso '
  'sea recuperable. Sin clave foranea al mapeo a proposito: una incidencia '
  'existe justamente cuando el mapeo falta o esta en disputa.';
COMMENT ON COLUMN public.subscription_incidents.incident_kind IS
  'incomplete_identity: la metadata no trae el servicio. '
  'subscription_not_found: Stripe no reconoce la suscripcion. '
  'service_map_conflict: la suscripcion ya mapea a OTRO servicio; no se '
  'acredita y quedan registrados los dos servicios en disputa.';

-- ===========================================================================
-- POSTCONDICIONES
-- Por PROPIEDADES, no por md5: el md5 del cuerpo de una funcion depende de
-- como lo envie el ejecutor (saltos de linea), asi que fijar un md5 esperado
-- crearia fallos espurios segun la herramienta. Lo que importa son estas
-- propiedades, y se comprueban todas.
-- ===========================================================================
DO $post$
DECLARE
  v_n     int;
  v_rol   text;
  v_priv  text;
  v_t     text;
  v_oid   oid;
  v_falla text;
  v_def   text;
  v_ok    boolean;
BEGIN
  -- 1. Las tres tablas existen.
  FOREACH v_t IN ARRAY ARRAY['subscription_service_map', 'subscription_receipts', 'subscription_incidents'] LOOP
    IF to_regclass('public.' || v_t) IS NULL THEN
      RAISE EXCEPTION 'Post 1: no se creo public.%. Abortando.', v_t;
    END IF;

    -- 2. RLS activa, y NO forzada (forzarla romperia las SECDEF de sql/765).
    IF NOT (SELECT c.relrowsecurity FROM pg_class c WHERE c.oid = to_regclass('public.' || v_t)) THEN
      RAISE EXCEPTION 'Post 2: % quedo SIN RLS. Abortando.', v_t;
    END IF;
    IF (SELECT c.relforcerowsecurity FROM pg_class c WHERE c.oid = to_regclass('public.' || v_t)) THEN
      RAISE EXCEPTION 'Post 2b: % quedo con FORCE ROW LEVEL SECURITY; las funciones SECURITY DEFINER no podrian escribirla. Abortando.', v_t;
    END IF;

    -- 3. NINGUN privilegio efectivo para anon, authenticated ni service_role.
    --
    -- Lo que esto comprueba, con precision: has_table_privilege devuelve el
    -- privilegio EFECTIVO, que incluye el heredado por PERTENENCIA A ROL. Por
    -- eso es la comprobacion correcta y no una consulta a relacl: detecta
    -- tambien el acceso que llega por ser miembro de otro rol.
    --
    -- Y por eso mismo, si esta postcondicion dispara, la causa puede NO ser
    -- un REVOKE insuficiente: si el privilegio llega por pertenencia a un rol
    -- con permisos (el propietario, por ejemplo), no hay nada concedido
    -- directamente que revocar y el REVOKE no puede arreglarlo. En ese caso
    -- hay que mirar las pertenencias de rol de la base, no este archivo.
    --
    -- El rol puede no existir en una base de pruebas; to_regrole lo resuelve
    -- sin lanzar error. El cast a name es obligatorio: con un text sin
    -- calificar, has_table_privilege queda ambiguo entre su forma por nombre
    -- y su forma por oid.
    FOREACH v_rol IN ARRAY ARRAY['anon', 'authenticated', 'service_role'] LOOP
      IF to_regrole(v_rol) IS NOT NULL THEN
        FOREACH v_priv IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] LOOP
          IF has_table_privilege(v_rol::name, ('public.' || v_t)::text, v_priv) THEN
            RAISE EXCEPTION 'Post 3: % conserva el privilegio EFECTIVO % sobre %. Revisa si viene de un GRANT directo (lo cierra el REVOKE) o de una PERTENENCIA A ROL (eso el REVOKE no lo puede cerrar). Abortando.', v_rol, v_priv, v_t;
          END IF;
        END LOOP;
      END IF;
    END LOOP;

    -- 4. Ni para PUBLIC (grantee 0 en la ACL).
    SELECT count(*) INTO v_n
      FROM pg_class c, aclexplode(c.relacl) a
     WHERE c.oid = to_regclass('public.' || v_t) AND a.grantee = 0;
    IF v_n > 0 THEN
      RAISE EXCEPTION 'Post 4: % conserva % privilegios para PUBLIC. Abortando.', v_t, v_n;
    END IF;

    -- 5. Exactamente una politica, de SELECT.
    SELECT count(*) INTO v_n FROM pg_policy pol WHERE pol.polrelid = to_regclass('public.' || v_t);
    IF v_n <> 1 THEN
      RAISE EXCEPTION 'Post 5: % tiene % politicas y se esperaba 1 (solo SELECT para admin). Abortando.', v_t, v_n;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policy pol
                    WHERE pol.polrelid = to_regclass('public.' || v_t) AND pol.polcmd = 'r') THEN
      RAISE EXCEPTION 'Post 5b: la politica de % no es de SELECT. Abortando.', v_t;
    END IF;
  END LOOP;

  -- 6. LA GARANTIA CENTRAL: la clave foranea compuesta existe, apunta al
  --    UNIQUE de tres columnas del mapeo, y sus tres columnas son NOT NULL
  --    (sin eso, MATCH SIMPLE se cumpliria vaciamente y la garantia se cae).
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conname = 'sr_servicio_mapeado_fk'
       AND contype = 'f'
       AND conrelid   = to_regclass('public.subscription_receipts')
       AND confrelid  = to_regclass('public.subscription_service_map')
       AND cardinality(conkey) = 3) THEN
    RAISE EXCEPTION 'Post 6: falta la clave foranea compuesta sr_servicio_mapeado_fk de 3 columnas. Un recibo podria acreditar un servicio distinto del mapeado. Abortando.';
  END IF;

  SELECT string_agg(a.attname, ', ' ORDER BY a.attname) INTO v_falla
    FROM pg_attribute a
   WHERE a.attrelid = to_regclass('public.subscription_receipts')
     AND a.attname IN ('stripe_subscription_id', 'kind', 'service_id')
     AND NOT a.attnotnull;
  IF v_falla IS NOT NULL THEN
    RAISE EXCEPTION 'Post 6b: estas columnas del recibo admiten NULL: %. Con MATCH SIMPLE la clave foranea compuesta se cumpliria vaciamente. Abortando.', v_falla;
  END IF;

  SELECT string_agg(a.attname, ', ' ORDER BY a.attname) INTO v_falla
    FROM pg_attribute a
   WHERE a.attrelid = to_regclass('public.subscription_service_map')
     AND a.attname IN ('stripe_subscription_id', 'kind', 'service_id')
     AND NOT a.attnotnull;
  IF v_falla IS NOT NULL THEN
    RAISE EXCEPTION 'Post 6c: estas columnas del mapeo admiten NULL: %. Abortando.', v_falla;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
     WHERE conname = 'ssm_identidad_unica' AND contype = 'u'
       AND conrelid = to_regclass('public.subscription_service_map')
       AND cardinality(conkey) = 3) THEN
    RAISE EXCEPTION 'Post 6d: falta el UNIQUE de 3 columnas ssm_identidad_unica, destino de la clave foranea. Abortando.';
  END IF;

  -- 6e. Y la clave foranea apunta a ESE unique, no a otro. Sin esta
  --     comprobacion, 6 y 6d podrian pasar apuntando a sitios distintos.
  IF NOT EXISTS (
    SELECT 1
      FROM pg_constraint fk, pg_constraint uq
     WHERE fk.conname = 'sr_servicio_mapeado_fk'
       AND fk.conrelid = to_regclass('public.subscription_receipts')
       AND uq.conname = 'ssm_identidad_unica'
       AND uq.conrelid = to_regclass('public.subscription_service_map')
       AND fk.conindid = uq.conindid) THEN
    RAISE EXCEPTION 'Post 6e: la clave foranea compuesta no apunta a ssm_identidad_unica. Abortando.';
  END IF;

  -- 6f. La clave foranea del RECIBO es INMEDIATA. Importa: asi, intentar
  --     escribir un recibo sin mapeo falla en el propio INSERT, dentro de la
  --     funcion, donde se puede capturar y convertir en incidencia. Si fuera
  --     diferida, fallaria en el COMMIT y ya no habria nada que hacer.
  IF EXISTS (SELECT 1 FROM pg_constraint
              WHERE conname = 'sr_servicio_mapeado_fk'
                AND conrelid = to_regclass('public.subscription_receipts')
                AND condeferrable) THEN
    RAISE EXCEPTION 'Post 6f: sr_servicio_mapeado_fk quedo DEFERRABLE y debe ser inmediata. Abortando.';
  END IF;

  -- 6g. La del historial del mapeo es DIFERIDA, y sin eso la sustitucion de
  --     una suscripcion es imposible en cualquier orden (ver el comentario de
  --     ssm_superseded_by_fk).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint
                  WHERE conname = 'ssm_superseded_by_fk'
                    AND conrelid = to_regclass('public.subscription_service_map')
                    AND condeferrable AND condeferred) THEN
    RAISE EXCEPTION 'Post 6g: ssm_superseded_by_fk no quedo DEFERRABLE INITIALLY DEFERRED. Sustituir una suscripcion seria imposible. Abortando.';
  END IF;

  -- 7. Las dos anclas de idempotencia son indices unicos COMPLETOS, no
  --    parciales. Si fueran parciales, ON CONFLICT no los podria inferir y
  --    sql/765 fallaria con 42P10, que es exactamente el defecto que esta
  --    fase corrige. Se comprueba con su tabla: los nombres de restriccion son
  --    unicos por tabla, no por esquema.
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint con JOIN pg_index i ON i.indexrelid = con.conindid
     WHERE con.conname = 'sr_pago_unico' AND con.contype = 'u'
       AND con.conrelid = to_regclass('public.subscription_receipts')
       AND i.indisunique AND i.indpred IS NULL AND i.indexprs IS NULL
       AND cardinality(con.conkey) = 2) THEN
    RAISE EXCEPTION 'Post 7: sr_pago_unico no quedo como indice unico COMPLETO de 2 columnas. ON CONFLICT no podria inferirlo (42P10). Abortando.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint con JOIN pg_index i ON i.indexrelid = con.conindid
     WHERE con.conname = 'si_pago_unico' AND con.contype = 'u'
       AND con.conrelid = to_regclass('public.subscription_incidents')
       AND i.indisunique AND i.indpred IS NULL AND i.indexprs IS NULL
       AND cardinality(con.conkey) = 2) THEN
    RAISE EXCEPTION 'Post 7b: si_pago_unico no quedo como indice unico COMPLETO de 2 columnas. Abortando.';
  END IF;

  -- 8. PUNTO 4 APROBADO: los dos indices unicos PARCIALES de "un activo por
  --    servicio".
  --    NO basta con comprobar "es unico y tiene predicado": un indice unico
  --    parcial sobre OTRA columna o con OTRO predicado pasaria ese filtro y no
  --    protegeria nada. Aqui se comprueba la DEFINICION real: la tabla, que la
  --    clave sea una sola columna, que esa columna sea service_id, y que el
  --    predicado restrinja a status activo Y al tipo que le toca.
  FOREACH v_t IN ARRAY ARRAY['ssm_un_activo_sponsored', 'ssm_un_activo_rec'] LOOP
    IF to_regclass('public.' || v_t) IS NULL THEN
      RAISE EXCEPTION 'Post 8: no se creo el indice %. Abortando.', v_t;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM pg_index i
       WHERE i.indexrelid = to_regclass('public.' || v_t)
         AND i.indrelid   = to_regclass('public.subscription_service_map')
         AND i.indisunique
         AND i.indpred   IS NOT NULL
         AND i.indexprs  IS NULL
         AND i.indnkeyatts = 1) THEN
      RAISE EXCEPTION 'Post 8b: % no quedo como indice UNICO PARCIAL de una sola columna sobre subscription_service_map. Abortando.', v_t;
    END IF;
    -- indkey es un int2vector de base CERO: indkey[0] es la primera columna.
    IF NOT EXISTS (
      SELECT 1 FROM pg_index i
       JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = i.indkey[0]
       WHERE i.indexrelid = to_regclass('public.' || v_t)
         AND a.attname = 'service_id') THEN
      RAISE EXCEPTION 'Post 8c: la columna clave de % no es service_id. Dos suscripciones activas podrian apuntar al mismo servicio. Abortando.', v_t;
    END IF;
  END LOOP;

  -- 8d/8e. EQUIVALENCIA LOGICA del predicado, no parecido textual.
  --
  -- Por que NO basta buscar subcadenas en la definicion del indice: estos
  -- tres predicados contienen "status = 'active'" Y "kind = 'sponsored'" y son
  -- logicamente OTRA COSA, asi que pasarian una comprobacion por subcadena:
  --
  --   status = 'active' OR kind = 'sponsored'
  --       -> indexa un superconjunto; la unicidad rechazaria filas legitimas.
  --   status = 'active' AND kind = 'sponsored' AND created_at > '...'
  --       -> DEJA CONVIVIR dos mapeos activos del mismo servicio fuera de ese
  --          rango, que es exactamente lo que el indice debia impedir.
  --   NOT (status = 'active' AND kind = 'sponsored')
  --       -> invertido: protege justo las filas que no hay que proteger.
  --
  -- Lo que se hace en su lugar: EVALUAR el predicado real contra una TABLA DE
  -- VERDAD EXHAUSTIVA. status tiene 3 valores posibles y kind 2 (los fijan
  -- ssm_status_dominio y ssm_kind_dominio), asi que las 6 combinaciones son
  -- TODO el dominio declarado: si el predicado coincide con lo esperado en las
  -- 6, es logicamente equivalente al que se quiso crear. No se lee ni se
  -- escribe ni una fila de ninguna tabla: las 6 filas son un VALUES.
  --
  -- COALESCE(p.pred, false) no es decorativo: el predicado de un indice
  -- parcial que evalua a NULL EXCLUYE la fila, igual que si fuera falso, y sin
  -- ese COALESCE la comparacion daria NULL y bool_and la IGNORARIA. Seria un
  -- fail-open dentro de la propia postcondicion.
  --
  -- El texto del predicado sale de pg_get_expr, es decir del CATALOGO, sobre
  -- un indice creado por este mismo archivo unas lineas antes y dentro de esta
  -- misma transaccion. No es entrada de usuario.
  --
  -- ATENCION, LIMITE DE ESTA COMPROBACION (I-12, opcion A):
  -- La exhaustividad de la tabla de verdad NO es una propiedad del universo:
  -- depende de que los dominios de las dos columnas sigan siendo EXACTAMENTE
  -- estos, los que fija este mismo archivo:
  --
  --       status  ->  'active', 'canceled', 'superseded'   (ssm_status_dominio)
  --       kind    ->  'sponsored', 'rec'                   (ssm_kind_dominio)
  --
  -- 3 x 2 = las 6 filas de abajo. CUALQUIER migracion futura que amplie uno de
  -- esos dos dominios DEBE ampliar tambien esta tabla de verdad; si no lo hace,
  -- un predicado que difiera unicamente en el valor nuevo coincidiria en las 6
  -- combinaciones antiguas y esta postcondicion lo aprobaria.
  --
  -- La dependencia es DOCUMENTAL y se deja escrita tambien junto a las dos
  -- restricciones de dominio. NO existe comprobacion automatica que la vigile,
  -- y deliberadamente no se anade ninguna: demostrar que ningun valor fuera de
  -- esas listas satisface el CHECK es una afirmacion universal sobre un tipo
  -- infinito, no demostrable por muestreo, y las alternativas (comparar el
  -- texto de pg_get_constraintdef o inspeccionar conbin) clavarian el formato
  -- del deparser, la misma fragilidad que este proyecto ya rechazo por escrito
  -- al descartar los md5 de cuerpos de funcion (sql/762). Una heuristica aqui
  -- se leeria como una prueba sin serlo, y eso es peor que una advertencia.
  --
  -- Y hay una razon de fondo: lo que esta dependencia vigila es el
  -- comportamiento de una migracion FUTURA. Las postcondiciones de sql/764
  -- corren UNA sola vez, al aplicarse, cuando los dominios son todavia los que
  -- este archivo acaba de crear. Ninguna comprobacion de aqui dentro puede
  -- observar lo que hara sql/8xx.
  FOREACH v_t IN ARRAY ARRAY['sponsored', 'rec'] LOOP
    v_def := pg_get_expr(
               (SELECT i.indpred FROM pg_index i
                 WHERE i.indexrelid = to_regclass('public.ssm_un_activo_' || v_t)),
               to_regclass('public.subscription_service_map'));
    IF v_def IS NULL THEN
      RAISE EXCEPTION 'Post 8d: ssm_un_activo_% se quedo sin predicado. Abortando.', v_t;
    END IF;

    BEGIN
      EXECUTE format($q$
        SELECT COALESCE(bool_and(
                 COALESCE(p.pred, false) = (v.status = 'active' AND v.kind = %L)
               ), false)
          FROM (VALUES ('active'::text,  'sponsored'::text),
                       ('active',        'rec'),
                       ('canceled',      'sponsored'),
                       ('canceled',      'rec'),
                       ('superseded',    'sponsored'),
                       ('superseded',    'rec')
               ) AS v(status, kind),
               LATERAL (SELECT (%s) AS pred) p
      $q$, v_t, v_def) INTO v_ok;
    EXCEPTION WHEN OTHERS THEN
      -- Nunca se traga el error: si el predicado menciona cualquier columna
      -- ajena a status y kind, no se puede resolver aqui y se aborta, porque
      -- un predicado asi tampoco es el aprobado.
      RAISE EXCEPTION 'Post 8d: no se pudo EVALUAR el predicado de ssm_un_activo_% (SQLSTATE %): %. Lo mas probable es que mencione columnas ajenas a status y kind. Predicado: %. Abortando.',
        v_t, SQLSTATE, SQLERRM, v_def;
    END;

    -- IS NOT TRUE y no "NOT v_ok": si v_ok fuera NULL, "NOT NULL" vale NULL,
    -- el IF lo trata como falso y la comprobacion se SALTARIA EN SILENCIO, que
    -- es una aceptacion incorrecta. Hoy no puede pasar, porque la consulta es
    -- un agregado sin WHERE ni GROUP BY (devuelve siempre una fila) y el valor
    -- va envuelto en COALESCE. Pero entonces la seguridad dependeria de la
    -- forma de la consulta y no del punto donde se decide: anadir un WHERE en
    -- una revision futura reabriria el hueco sin que nada avisara. Es la misma
    -- disciplina que este archivo aplica a los CHECK.
    IF v_ok IS NOT TRUE THEN
      RAISE EXCEPTION 'Post 8e: el predicado de ssm_un_activo_% NO es logicamente equivalente a (status=''active'' AND kind=''%''): discrepa en al menos una de las 6 combinaciones del dominio, o no se pudo determinar. Dos suscripciones activas podrian apuntar al mismo servicio. Predicado: %. Abortando.',
        v_t, v_t, v_def;
    END IF;
  END LOOP;

  -- 9. Los guardianes: existen, son SECURITY INVOKER y llevan search_path.
  FOREACH v_t IN ARRAY ARRAY['public.subscription_map_identity_guard()',
                             'public.subscription_receipt_guard()',
                             'public.subscription_incident_guard()',
                             'public.subscription_no_truncate()',
                             'public.subscription_touch_updated_at()'] LOOP
    v_oid := to_regprocedure(v_t);
    IF v_oid IS NULL THEN
      RAISE EXCEPTION 'Post 9: no se creo %. Abortando.', v_t;
    END IF;
    IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = v_oid) THEN
      RAISE EXCEPTION 'Post 9b: % quedo SECURITY DEFINER y debe ser INVOKER. Abortando.', v_t;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p
                    WHERE p.oid = v_oid
                      AND 'search_path=pg_catalog, public' = ANY (p.proconfig)) THEN
      RAISE EXCEPTION 'Post 9c: % quedo sin SET search_path = pg_catalog, public. Abortando.', v_t;
    END IF;
  END LOOP;

  -- 10. Los tres guardianes estan montados, habilitados, BEFORE y cubriendo
  --     UPDATE y DELETE.
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                  WHERE t.tgrelid = to_regclass('public.subscription_service_map')
                    AND t.tgname = '_00_ssm_identity' AND NOT t.tgisinternal
                    AND t.tgenabled = 'O'
                    AND (t.tgtype & 2) <> 0 AND (t.tgtype & 16) <> 0 AND (t.tgtype & 8) <> 0
                    AND t.tgfoid = to_regprocedure('public.subscription_map_identity_guard()')) THEN
    RAISE EXCEPTION 'Post 10: _00_ssm_identity no quedo habilitado como BEFORE UPDATE OR DELETE. La identidad del mapeo seria mutable. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                  WHERE t.tgrelid = to_regclass('public.subscription_receipts')
                    AND t.tgname = '_00_sr_guard' AND NOT t.tgisinternal
                    AND t.tgenabled = 'O'
                    AND (t.tgtype & 2) <> 0 AND (t.tgtype & 16) <> 0 AND (t.tgtype & 8) <> 0
                    AND t.tgfoid = to_regprocedure('public.subscription_receipt_guard()')) THEN
    RAISE EXCEPTION 'Post 10b: _00_sr_guard no quedo habilitado como BEFORE UPDATE OR DELETE. Abortando.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                  WHERE t.tgrelid = to_regclass('public.subscription_incidents')
                    AND t.tgname = '_00_si_guard' AND NOT t.tgisinternal
                    AND t.tgenabled = 'O'
                    AND (t.tgtype & 2) <> 0 AND (t.tgtype & 16) <> 0 AND (t.tgtype & 8) <> 0
                    AND t.tgfoid = to_regprocedure('public.subscription_incident_guard()')) THEN
    RAISE EXCEPTION 'Post 10c: _00_si_guard no quedo habilitado como BEFORE UPDATE OR DELETE. Abortando.';
  END IF;

  -- 10d. Los tres guardianes de TRUNCATE, habilitados y FOR EACH STATEMENT.
  --      Bit 32 = TRUNCATE; sin el bit 1 (ROW), es de sentencia.
  SELECT count(*) INTO v_n
    FROM pg_trigger t
   WHERE t.tgrelid IN (to_regclass('public.subscription_service_map'),
                       to_regclass('public.subscription_receipts'),
                       to_regclass('public.subscription_incidents'))
     AND NOT t.tgisinternal AND t.tgenabled = 'O'
     AND (t.tgtype & 32) <> 0 AND (t.tgtype & 2) <> 0 AND (t.tgtype & 1) = 0
     AND t.tgfoid = to_regprocedure('public.subscription_no_truncate()');
  IF v_n <> 3 THEN
    RAISE EXCEPTION 'Post 10d: hay % guardianes de TRUNCATE habilitados y se esperaban 3. Un TRUNCATE borraria la evidencia sin disparar ningun guardiano de fila. Abortando.', v_n;
  END IF;

  -- 11. Que el PRIMER trigger BEFORE de cada tabla sea un guardiano _00_.
  --
  --     Alcance exacto de esta comprobacion, para no atribuirle mas de lo que
  --     hace: verifica el PRIMERO, no el orden completo. Que todos los _00_
  --     precedan a los _99_ no lo garantiza esta consulta, lo garantizan los
  --     NOMBRES: PostgreSQL dispara los BEFORE en orden alfabetico y '0' < '9'
  --     en cualquier colacion. Esta postcondicion sirve para detectar que
  --     alguien monte un trigger BEFORE nuevo que se cuele por delante de los
  --     guardianes.
  --
  --     Se compara con COLLATE "default" y no "C" porque esa es la ordenacion
  --     que usa el propio disparador (mismo criterio que sql/762, Post 12).
  SELECT string_agg(v, ', ') INTO v_falla FROM (
    SELECT min(t.tgname COLLATE "default") AS v
      FROM pg_trigger t
     WHERE t.tgrelid IN (to_regclass('public.subscription_service_map'),
                         to_regclass('public.subscription_receipts'),
                         to_regclass('public.subscription_incidents'))
       AND NOT t.tgisinternal AND (t.tgtype & 2) <> 0
     GROUP BY t.tgrelid
  ) q WHERE q.v NOT LIKE '\_00\_%';
  IF v_falla IS NOT NULL THEN
    RAISE EXCEPTION 'Post 11: en alguna tabla el primer trigger BEFORE no es un guardiano _00_: %. Abortando.', v_falla;
  END IF;

  -- 12. Que ninguna funcion de public mencione literalmente estas tablas,
  --     salvo los CINCO guardianes de este archivo.
  --
  --     Alcance exacto, y es importante no confundirlo con "la migracion es
  --     inerte": esto es una HEURISTICA DE TEXTO sobre pg_proc.prosrc, no una
  --     comprobacion de dependencias. PostgreSQL NO registra dependencias del
  --     cuerpo de una funcion plpgsql: se resuelve al ejecutar, no al crear,
  --     asi que pg_depend no sirve para esto y no hay alternativa catalogada.
  --     Lo que SI detecta es el caso para el que esta puesta: que sql/765 o
  --     sql/767 ya se hubieran aplicado, porque nombran las tablas
  --     literalmente. Una funcion que armara el nombre por concatenacion se le
  --     escaparia, y lo que vive fuera de la base (edge functions, la app,
  --     trabajos de pg_cron) queda fuera de su alcance por completo.
  --
  --     Los cinco guardianes se excluyen por nombre porque dos de ellos SI
  --     mencionan las tablas: en sus propios mensajes de error.
  SELECT string_agg(p.proname, ', ' ORDER BY p.proname) INTO v_falla
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.prosrc ~ 'subscription_(receipts|incidents|service_map)'
     AND p.proname NOT IN ('subscription_map_identity_guard', 'subscription_receipt_guard',
                           'subscription_incident_guard', 'subscription_no_truncate',
                           'subscription_touch_updated_at');
  IF v_falla IS NOT NULL THEN
    RAISE EXCEPTION 'Post 12: estas funciones mencionan las tablas nuevas en su cuerpo: %. sql/764 se aplica SIN llamantes; revisa si sql/765 o sql/767 ya estan aplicadas. Abortando.', v_falla;
  END IF;

  -- 13. Nada de lo protegido se toco. payment_receipts conserva su forma y
  --     sus triggers, y ninguna tabla nueva le cuelga una clave foranea.
  IF to_regclass('public.payment_receipts') IS NULL THEN
    RAISE EXCEPTION 'Post 13: desaparecio payment_receipts. Abortando.';
  END IF;
  SELECT count(*) INTO v_n
    FROM pg_constraint
   WHERE contype = 'f'
     AND confrelid = to_regclass('public.payment_receipts')
     AND conrelid IN (to_regclass('public.subscription_receipts'),
                      to_regclass('public.subscription_incidents'),
                      to_regclass('public.subscription_service_map'));
  IF v_n > 0 THEN
    RAISE EXCEPTION 'Post 13b: hay % claves foraneas de las tablas nuevas hacia payment_receipts. No debe haber ninguna. Abortando.', v_n;
  END IF;

  RAISE NOTICE 'Postcondiciones 1-13 OK. Tres tablas creadas, inertes, sin permisos para anon/authenticated/service_role.';
  RAISE NOTICE 'Garantia central activa: un recibo NO puede acreditar un servicio distinto del mapeado.';
END $post$;

COMMIT;

-- ===========================================================================
-- DESPUES DE APLICAR
-- ===========================================================================
-- 1. Las tres tablas quedan VACIAS e INERTES. Ninguna ruta de la aplicacion
--    cambia de comportamiento. Las renovaciones siguen exactamente como
--    estaban: este archivo no corrige todavia ningun defecto, solo construye
--    el sitio donde la correccion va a apoyarse.
--
-- 2. No hay nada que verificar en la aplicacion ni en el panel: no se expuso
--    ni una columna nueva a ningun cliente.
--
-- 3. LIMITES DECLARADOS de esta migracion, para que nadie los descubra tarde:
--
--    a) pending_review -> credited NO existe (D-23). Un recibo a revision solo
--       puede cerrarse (closed_no_credit, D-18). Acreditar exige importe y
--       periodo, y los dos son inmutables. Consecuencia real: un cobro en una
--       moneda sin libro mayor, o una factura sin periodo en su linea, se
--       cobro en Stripe y NO se acreditara nunca en wallets; quedara
--       registrado y cerrado con justificacion. Es deliberado: la alternativa
--       era permitir reescribir importes o periodos de evidencia financiera.
--       No hay conciliacion manual; el porque esta en el encabezado.
--
--    a2) El PRIMER cobro de cada suscripcion sigue por la ruta de HOY y
--       arrastra sus defectos (D-22). No se registra recibo para el, no se
--       altera el paso a 'pending_review' ni la aprobacion con approve_ad, y
--       no se duplica su ingreso. Corregir el primer cobro es una etapa
--       aparte y deliberada.
--
--    b) El propietario de las tablas sera el rol con el que se aplique esta
--       migracion (postgres en produccion). NO es verificable de forma
--       estatica: no hay ni un OWNER TO en todo sql/. Las funciones SECURITY
--       DEFINER de sql/765 deben quedar con ESE MISMO propietario, o no
--       podran escribir las tablas.
--
--    c) El mapeo NO se rellena con el historico. Se aprende hacia adelante,
--       factura por factura (source = 'renewal_metadata'), sin consultar
--       Stripe. Las suscripciones vivas creadas antes de sql/765 no tendran
--       mapeo hasta que llegue su siguiente factura. Las que llegaron sin
--       metadata resoluble quedaran como incidencia, nunca como credito a
--       ciegas.
--
--    d) La SUSTITUCION de una suscripcion tiene UN SOLO orden posible, y
--       sql/765 tendra que respetarlo: primero el UPDATE de la vieja a
--       'superseded' apuntando al id de la nueva, y DESPUES el INSERT de la
--       nueva. Al reves, el indice unico parcial lo rechaza. El porque esta
--       escrito completo junto a ssm_superseded_by_fk.
--
--    e) R-5 sigue abierto y AJENO a este archivo: el webhook esta fijado a la
--       version de API 2023-10-16 y la API actual sustituyo inv.subscription
--       por inv.parent. Subir el pin rompe publicidad Y Plus. No se toca aqui.
--
-- 4. Siguiente paso: sql/765 (funciones de renovacion atomicas). NO
--    autorizado todavia.
-- ===========================================================================
