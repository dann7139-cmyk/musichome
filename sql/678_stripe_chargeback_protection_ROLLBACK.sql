-- ROLLBACK de 678_stripe_chargeback_protection.sql

BEGIN;

DROP FUNCTION IF EXISTS public.admin_get_chargebacks();
DROP FUNCTION IF EXISTS public.handle_chargeback_closed(text, text);
DROP FUNCTION IF EXISTS public.handle_chargeback_created(text, text, numeric, text, text);
DROP TABLE IF EXISTS public.chargebacks;

ALTER TABLE public.wallet_transactions DROP CONSTRAINT IF EXISTS chk_wt_type;
ALTER TABLE public.wallet_transactions ADD CONSTRAINT chk_wt_type
  CHECK (type = ANY (ARRAY[
    'credit_pending','credit_available','release_to_available','debit_payout',
    'refund_dispute','adjustment','event_earning','extra_hour','withdrawal',
    'commission','refund','platform_income','debit_refund','ad_income',
    'bid_income','recommendation_income','commission_correction',
    'manual_advance','final_settlement','gift_income','gift_payout'
  ]));

COMMIT;
