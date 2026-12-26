-- sql/791 — "Arma mi fiesta" visible para el Admin: en las cotizaciones que
-- maneja y en el calendario.
--
-- Pedido 2026-12-22: "si yo manejo los grupos, que me aparezca que es sobre
-- arma mi fiesta y de uno por uno marco el precio que me dijeron" + "que lo vea
-- en el calendario como los otros eventos y ahí maneje todos los movimientos".
--
-- Al auditarlo salieron dos huecos de VISIBILIDAD (el mecanismo ya servía):
--
--   1. admin_get_concierge_quotes no decía nada de fiestas. El Admin le ponía
--      precio a ciegas, sin saber que esa cotización es parte de un lote y que
--      el cliente no verá NI UN PESO hasta que el último servicio tenga precio.
--      Se agregan party_event_id, party_total y party_pending.
--
--   2. admin_get_event_detail (el detalle del calendario) solo traía las
--      cotizaciones 'pending' y 'quoted'. En una fiesta, el proveedor que YA
--      contestó queda en 'party_answered' hasta que se publica el lote — o sea
--      que desaparecía del calendario justo después de responder, y el Admin
--      veía menos proveedores de los que tiene el evento. Se agrega ese estado
--      (la etiqueta "Respondida, esperando a los demás" ya existía en i18n),
--      más dos banderas para la interfaz: `concierge` (el grupo lo maneja
--      Daricefy, así que el precio lo pone el Admin) y `party`.
--
-- Las dos son funciones de LECTURA; no se toca ni el publicado en lote ni el
-- dinero.

BEGIN;

-- ── 1. Contexto de fiesta en las cotizaciones que maneja el Admin ────────────
DO $$
DECLARE
  v_src text; v_nuevo text; v_md5_antes text; v_md5_despues text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_md5_antes FROM pg_proc
  WHERE proname = 'admin_get_concierge_quotes' AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN RAISE EXCEPTION 'Precondicion: no existe admin_get_concierge_quotes.'; END IF;

  v_nuevo := replace(v_src,
    '        ''created_at'',          q.created_at',
    '        ''created_at'',          q.created_at,
        ''party_event_id'',      pp.event_id,
        ''party_total'',         cnt.total,
        ''party_pending'',       cnt.pendientes'
  );
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'replace campos: el texto no calzo exacto.'; END IF;

  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    '    LEFT JOIN profiles p  ON p.id  = q.client_id',
    '    LEFT JOIN profiles p  ON p.id  = q.client_id
    LEFT JOIN party_proposal_items pit ON pit.quote_id = q.id AND pit.item_status = ''requested''
    LEFT JOIN party_proposals pp ON pp.id = pit.proposal_id AND pp.status = ''requested''
    LEFT JOIN LATERAL (
      SELECT count(*) AS total,
             count(*) FILTER (WHERE q2.status = ''pending'') AS pendientes
      FROM party_proposal_items i2
      JOIN quotes q2 ON q2.id = i2.quote_id
      WHERE i2.proposal_id = pp.id AND i2.item_status = ''requested''
    ) cnt ON pp.id IS NOT NULL'
  );
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'replace joins: el texto no calzo exacto.'; END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.admin_get_concierge_quotes(%s) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.admin_get_concierge_quotes'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_md5_despues FROM pg_proc
  WHERE proname = 'admin_get_concierge_quotes' AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'concierge_quotes md5 antes=% despues=%', v_md5_antes, v_md5_despues;
  IF v_md5_despues = v_md5_antes THEN RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo.'; END IF;
END $$;

-- ── 2. El calendario deja de perder al proveedor que ya respondió ────────────
DO $$
DECLARE
  v_src text; v_nuevo text; v_md5_antes text; v_md5_despues text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_md5_antes FROM pg_proc
  WHERE proname = 'admin_get_event_detail' AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN RAISE EXCEPTION 'Precondicion: no existe admin_get_event_detail.'; END IF;

  v_nuevo := replace(v_src,
    'WHERE q3.event_id = e.id AND q3.status IN (''pending'', ''quoted'')',
    'WHERE q3.event_id = e.id AND q3.status IN (''pending'', ''quoted'', ''party_answered'')');
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'replace status: el texto no calzo exacto.'; END IF;

  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    '          ''has_own_sound'', g3.has_sound,',
    '          ''has_own_sound'', g3.has_sound,
          ''concierge'', COALESCE(g3.concierge_mode, false),
          ''party'', EXISTS (SELECT 1 FROM public.party_proposal_items pi
                             WHERE pi.quote_id = q3.id AND pi.item_status = ''requested''),');
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'replace campos: el texto no calzo exacto.'; END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.admin_get_event_detail(%s) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.admin_get_event_detail'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_md5_despues FROM pg_proc
  WHERE proname = 'admin_get_event_detail' AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'event_detail md5 antes=% despues=%', v_md5_antes, v_md5_despues;
  IF v_md5_despues = v_md5_antes THEN RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo.'; END IF;
END $$;

COMMIT;
