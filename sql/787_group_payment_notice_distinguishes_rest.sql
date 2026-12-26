-- sql/787 — la notificación del segundo pago al grupo ya no dice "anticipo".
--
-- Hallazgo real 2026-12-22: en el flujo de anticipo (bank_transfer) el payout
-- se queda en 'held', así que la liquidación NO puede usar kind
-- 'final_settlement' (exige payout_status='released' y debita 'available').
-- Las dos transferencias al grupo — su parte del anticipo y después el resto
-- del efectivo — se registran las dos con kind='advance', que debita
-- 'pending', que es justo donde sql/775 abonó ese efectivo. Eso está bien.
--
-- Lo que estaba mal es el aviso: al grupo le llegaba "💵 Anticipo recibido"
-- también en el pago del resto, cuando ya no hay nada de anticipo en eso.
-- Se distingue por v_ya_pagado (lo que ya se le había transferido ANTES de
-- esta fila, calculado arriba en la misma función): si es > 0, este pago no
-- es el primero, y si además deja el saldo en cero, se le dice liquidado.
--
-- Sin cambios de dinero: sólo el texto del INSERT INTO notifications.

BEGIN;

DO $$
DECLARE
  v_src   text;
  v_nuevo text;
  v_viejo_md5 text;
  v_nuevo_md5 text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_viejo_md5
  FROM pg_proc WHERE proname = 'admin_register_group_payment'
    AND pronamespace = 'public'::regnamespace;
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe admin_register_group_payment. Abortando.';
  END IF;

  -- Título
  v_nuevo := replace(v_src,
    'CASE WHEN p_kind = ''advance'' THEN ''💵 Anticipo recibido'' ELSE ''✅ Pago realizado'' END,',
    'CASE WHEN p_kind <> ''advance'' THEN ''✅ Pago realizado''
         WHEN v_ya_pagado > 0 THEN ''💵 Pago recibido''
         ELSE ''💵 Anticipo recibido'' END,'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() del titulo no cambio nada — el texto no calzo exacto. Abortando.';
  END IF;

  -- Cuerpo de la rama 'advance'
  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    'THEN format(''Recibiste un anticipo de $%s %s para tu evento del %s.'', p_amount, v_res.currency_code, v_res.event_date)',
    'THEN CASE
        WHEN v_ya_pagado > 0 AND (v_ya_pagado + p_amount) >= COALESCE(v_res.group_earnings, 0)
          THEN format(''Te transferimos $%s %s de tu evento del %s. Con esto ya quedo liquidado — el comprobante esta en Mis Eventos.'', p_amount, v_res.currency_code, v_res.event_date)
        WHEN v_ya_pagado > 0
          THEN format(''Te transferimos $%s %s de tu evento del %s. El comprobante esta en Mis Eventos.'', p_amount, v_res.currency_code, v_res.event_date)
        ELSE format(''Recibiste un anticipo de $%s %s para tu evento del %s.'', p_amount, v_res.currency_code, v_res.event_date)
      END'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() del cuerpo no cambio nada — el texto no calzo exacto. Abortando.';
  END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.admin_register_group_payment(%s) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.admin_register_group_payment'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_nuevo_md5
  FROM pg_proc WHERE proname = 'admin_register_group_payment'
    AND pronamespace = 'public'::regnamespace;
  RAISE NOTICE 'md5 antes=% despues=%', v_viejo_md5, v_nuevo_md5;
  IF v_nuevo_md5 = v_viejo_md5 THEN
    RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo. Abortando.';
  END IF;
END $$;

COMMIT;
