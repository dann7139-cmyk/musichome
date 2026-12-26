# Índice maestro — historial SQL recuperado

**Origen:** rama local `chore/sql-migrations-535-599` · **Recuperado:** 2026-12-08
**85 archivos · 810 KB · verificación de integridad 85/85 coincidentes**

## ⛔ NADA DE ESTA CARPETA SE EJECUTA

Todos estos archivos **ya están aplicados en producción**. Esta carpeta es
**historial auditable**, no una cola de ejecución. La carpeta activa de
migraciones sigue siendo `sql/` y **no recibió ningún archivo de esta recuperación**.

## Cómo leer las columnas de verificación

| Columna | Significado |
|---|---|
| `sha256` / `bytes` | Hash del **archivo recuperado**, sobre el blob tal como lo almacena Git (LF). Reproducible con `git show` o `git cat-file blob`. |
| `verificacion` | Resultado de la comparación contra **producción** (`md5(prosrc)` vs `pg_proc`, auditoría del 2026-08-21). |
| `vigencia` | **`sin verificar` en todos los casos.** Ser el número más alto del repositorio NO implica ser la versión viva en producción. |

Estados posibles: `verificado` (12) · `verificado_con_nota` (2) · `no_verificado` (71) · `discrepancia` (0).

> **La verificación contra producción cubrió 14 de 85 archivos, no los 85.**
> La auditoría delimita su alcance a 535-556 y excluye el bloque base de P1F.

### Los dos casos con nota

`535_p1f_hardening.sql` y `538_fix_settle_group_cancellation_amount.sql`:
funcionalmente idénticos a producción, pero **el archivo local tiene comentarios
que producción no tiene** (1 línea y 7 líneas respectivamente). Byte a byte NO
coinciden con `prosrc`. Por eso **no se edita ningún archivo de esta carpeta**:
añadirles una cabecera repetiría exactamente este problema.

## Inventario

| Archivo | Carpeta | ¿Ejecutable? | bytes | verificacion | vigencia | sha256 |
|---|---|---|---|---|---|---|
| `255_design_review.md` | documentacion | N/A (documento) | 16949 | `no_verificado` | `sin verificar` | `9342732f4364546e7c0ae71bf9ec668a65e6b0472b37c3fc9a05f850cf1bf734` |
| `535b_p1f_hardening_part2.sql` | aplicado | No | 18030 | `no_verificado` | `sin verificar` | `6b605794a0a87b9ddc8c274c49d445ec9e3b82e346b777fe68249e3cdb7d1fbd` |
| `535c_p1f_hardening_part3.sql` | aplicado | No | 22990 | `no_verificado` | `sin verificar` | `c7cb796d79683b7ddad614e66dd4cc853a9870fc06c138310faa3919b0b7bf17` |
| `535d_p1f_hardening_part4.sql` | aplicado | No | 13252 | `no_verificado` | `sin verificar` | `7f59714117d615b2623a2f43f9600eeb57d8488fb05565064e04d8bb56119bdc` |
| `535_p1f_hardening.sql` | aplicado | No | 23379 | `verificado_con_nota` | `sin verificar` | `a42b3dbeefb14e0ac9f2d7d4519353448951deabe38b2577f314b93836f9421d` |
| `535_p1f_hardening_ROLLBACK.sql` | rollback | Solo emergencia | 22900 | `no_verificado` | `sin verificar` | `0c16e19ba7744dac3dafdf7d23c868843b97d31d9ae19bf262c92536b017f514` |
| `536_p1f_hardening_tests.sql` | qa-autorevertible | No (inocuo: se autorevierte) | 13856 | `no_verificado` | `sin verificar` | `787917c5b18f6100a4d4e9badf9a88358530d3bcd3fb1c66403371a4616f927c` |
| `537_p1f_financial_regression_tests.sql` | qa-autorevertible | No (inocuo: se autorevierte) | 68972 | `no_verificado` | `sin verificar` | `5b414a5cd15ea0f040bdfe4d0109b6bf5af594506975f61bad192eba45395bab` |
| `538_fix_settle_group_cancellation_amount.sql` | aplicado | No | 10021 | `verificado_con_nota` | `sin verificar` | `3e7c1eabb8c57ff21a4f3eb33a88a6232bc0faceae4c5e570e4a1e424262423a` |
| `538_fix_settle_group_cancellation_amount_ROLLBACK.sql` | rollback | Solo emergencia | 7951 | `no_verificado` | `sin verificar` | `d0694db488b439c4eccec95fe834bef634558c7b1ab6df577c8a098128d6a703` |
| `539_p1f_client_claims_and_notifications.sql` | aplicado | No | 10451 | `verificado` | `sin verificar` | `5c24f499bc035388b6ee97256e1a6674bb53026164ee92a6c3f8a3c3754d7b1c` |
| `539_p1f_client_claims_and_notifications_ROLLBACK.sql` | rollback | Solo emergencia | 7216 | `no_verificado` | `sin verificar` | `4733dca1b48ab873d96223a955c7dbc41cb72582a18b9fce24c21239af495406` |
| `540_p1f_client_claims_tests.sql` | qa-autorevertible | No (inocuo: se autorevierte) | 8072 | `no_verificado` | `sin verificar` | `3da141e8a300f942ee0aeeeabb2ab8444902a9841e369a48c8eb836d8f9fd6af` |
| `541_extra_hour_currency_aware.sql` | aplicado | No | 23806 | `verificado` | `sin verificar` | `649e22229d805595159915a47663697847540b17326eb92ed83c03817ff3b0c3` |
| `542_fix_request_withdrawal_personal_wallet.sql` | aplicado | No | 7670 | `verificado` | `sin verificar` | `8acd0531d91467f60d3e842c91ba0c17043900eb7adb3e3a58ab7313feb1bf5d` |
| `543_fix_admin_refund_withdrawal.sql` | aplicado | No | 6186 | `verificado` | `sin verificar` | `84f3043ed99fc3ae108df257db0ee321780226822bb047805a9c4d160e886d92` |
| `544_merge_credit_extra_hour_earnings.sql` | aplicado | No | 14607 | `no_verificado` | `sin verificar` | `4bc7c992737cb1d7a63a163c124f621c1029955fe61f397d5fe7ce5220fdba5d` |
| `545_credit_approve_extra_hour_payment_atomic.sql` | aplicado | No | 13961 | `no_verificado` | `sin verificar` | `9285ee11327889ec05a3ceab96259b64bb43fbdf6ab56a5f9bb42e3c41b180b3` |
| `546_fix_referral_reward_group_wallet.sql` | aplicado | No | 7706 | `verificado` | `sin verificar` | `f05e9cfbb16d7bb3051329a66de18af4453d473b21f747491f076336ca42f817` |
| `547_fix_wallet_transactions_promo_income.sql` | aplicado | No | 24689 | `verificado` | `sin verificar` | `fabc16d7b258707c47435f04ab6cf3df72984442cecf978c08fc88480d9acb2d` |
| `548_backfill_mp_ad_income_abril2026.sql` | backfill-aplicado | **NO — ya aplicado, no repetible** | 10880 | `verificado` | `sin verificar` | `3003f01212acbf62e884d9e36dd9acc507f1fa5ec156d72a72f5266dc1992b48` |
| `549_start_event_server_clock.sql` | aplicado | No | 3976 | `verificado` | `sin verificar` | `f735b4ac9902c3a1cec375d187618f1105c9737c31423c99f4b6b59eda1ced42` |
| `550_fix_extra_hour_double_credit.sql` | aplicado | No | 17451 | `verificado` | `sin verificar` | `25c4983165363fbc9d5d6353b6551f7d8b2fa3c8232e6d5ef61d201e8201f3ea` |
| `551_fix_group_confirm_extra_hours_payout_status.sql` | aplicado | No | 15919 | `verificado` | `sin verificar` | `87380919aebcdf97dffba3b000ec644f5c1d57fdd173a33d06fa0249c4b402c8` |
| `552_fix_confirm_cash_extra_payment.sql` | aplicado | No | 9486 | `no_verificado` | `sin verificar` | `a61b3e561b6c80aadb183555652d944a9709804e4e40cbad934a1b90baa62d8b` |
| `553_qa_plan_extra_hours_fixes.sql` | qa-plan | **NO — sí deja cambios** | 27207 | `no_verificado` | `sin verificar` | `2a7a79f0996f075ac9bf4eba854216d93af0b77198e770d01df6f2be10309a89` |
| `554_fix_confirm_cash_extra_payment_idempotency.sql` | aplicado | No | 10993 | `verificado` | `sin verificar` | `deb8592b61f48e910a33eed5a06d689f94aa2ad43b37d0b61ac55a86f8039535` |
| `555_extra_hours_regression_tests.sql` | qa-autorevertible | No (inocuo: se autorevierte) | 30805 | `no_verificado` | `sin verificar` | `db5c9b74369c1696e3330f1562ffa7378c1bc4e9367522845caf1035074b55af` |
| `556_max_3_groups_per_event.sql` | aplicado | No | 12907 | `verificado` | `sin verificar` | `e940afcc0a790f88be364b2a879b93f8fe9e349e5b024c94381b9fce15034d09` |
| `557_fix_get_group_reviews_type.sql` | aplicado | No | 2955 | `no_verificado` | `sin verificar` | `d3ed5511d5ed4401f44117083c50924ef0e95b393226fbf73b055b4db5a76f79` |
| `558_group_event_photos.sql` | aplicado | No | 4612 | `no_verificado` | `sin verificar` | `04f7d66adea57ed52ab1ae584e5ac09feaa8528ee9a1d595cf533f5945630536` |
| `559_group_event_photo_likes_comments.sql` | aplicado | No | 3946 | `no_verificado` | `sin verificar` | `88c6da81f117c25638bc8639121c9257433f4207565ef8425dea8377c09ebcf9` |
| `560_get_group_completed_events_count.sql` | aplicado | No | 1403 | `no_verificado` | `sin verificar` | `e00e118d56d717ee5fcb779c59d76e595c5cd8cb1d5efe11f8b28154a05e0f55` |
| `561_group_event_posts_multi_photo.sql` | aplicado | No | 8455 | `no_verificado` | `sin verificar` | `acbf1f2e223a87f0b01666a0b99826d79e77881e611cb8120f0c9ebd6aac6979` |
| `562_group_event_post_comment_likes.sql` | aplicado | No | 1551 | `no_verificado` | `sin verificar` | `be6054c7a612993a597d712a755989a15edb5a99d01072d5918f615fe7c9733a` |
| `563_group_follows.sql` | aplicado | No | 2204 | `no_verificado` | `sin verificar` | `c42bfaad7784ac9436902f8f5263888bf850207d189eae39d22e81d461ecca4f` |
| `564_fix_job_invitations_and_similar_groups.sql` | aplicado | No | 5951 | `no_verificado` | `sin verificar` | `09cecaad7411c7756ba5f380db549838a1090f54a24d21c9f55c382111dc6b3b` |
| `565_comment_replies.sql` | aplicado | No | 1085 | `no_verificado` | `sin verificar` | `b9a90bf6e49b95adbc3bb6f67a4269f78891d8bceba1bd0200a2cb1b3e1e112d` |
| `566_gifts_schema.sql` | aplicado | No | 6825 | `no_verificado` | `sin verificar` | `4c7f9e5d5e8325c97e7c2117e4496afac8ed360c055a6b5cfe4511a643dd796a` |
| `567_gift_payment_credit.sql` | aplicado | No | 4980 | `no_verificado` | `sin verificar` | `6c6c1224877cf7e90f6668b8757610b9bc4d3cfddc180780daf95b94cddb1de6` |
| `568_gift_notifications.sql` | aplicado | No | 7929 | `no_verificado` | `sin verificar` | `2b3baf5b2bcd89e4dca1ffced25e6848fe3a3c3ad01fe6004580d7dbbb58e377` |
| `569_gift_thank_you.sql` | aplicado | No | 6980 | `no_verificado` | `sin verificar` | `68aca5c4a01231a93122d44673c6ab8d6b28b1bcd7c545fe6b7050aa28fe12d8` |
| `570_gift_realtime.sql` | datos-catalogo | No | 875 | `no_verificado` | `sin verificar` | `81946f5265cd813f6880650ab25f7c5ee689740c803aa1b09ed0f88bc0e0aa2b` |
| `571_plus_gates_photos_and_gifts.sql` | aplicado | No | 3125 | `no_verificado` | `sin verificar` | `d2fea800da28bf1e88841f7f3433ee67ed265f719a6e294cde622af5c39ef385` |
| `572_admin_grant_plus_notify.sql` | aplicado | No | 3909 | `no_verificado` | `sin verificar` | `f9beb876667434c5c2223fc6f0336a49c2aa5dd93235522ce1ec492f59a5717b` |
| `573_gift_catalog_simbolos.sql` | aplicado | No | 8411 | `no_verificado` | `sin verificar` | `7e1d13313f77af30edcd119648e9fd80b68f1749a4d8ad79ba1f2099a1c09a1e` |
| `574_remove_corazon_gift.sql` | datos-catalogo | No | 682 | `no_verificado` | `sin verificar` | `26f08827892c0860a9f5ec6c8c55aab70e319e0b57a6d57a97a43f6e82f00123` |
| `575_gift_custom_amount_notification.sql` | aplicado | No | 7342 | `no_verificado` | `sin verificar` | `7b5a7403f9a01c424175f189c7968d58ee613c72aa32f24ba51c64f44d2227c2` |
| `576_gift_surprise_reveal.sql` | aplicado | No | 7233 | `no_verificado` | `sin verificar` | `b9ad4885549c6232e41f1c1dc3a90bbf7e488ac598bc35dc319827edd03ad96b` |
| `577_gift_sender_confirmation.sql` | aplicado | No | 8520 | `no_verificado` | `sin verificar` | `c18102707cbe40f9392ed796dd4e62aa1efec92e121e5eeb135ba8262a725106` |
| `578_gift_thankyou_from_group.sql` | aplicado | No | 9371 | `no_verificado` | `sin verificar` | `67adf9824cc457e0919b0b8fc62f272a08609b6e5481087cd3e52ea585ab5042` |
| `579_wallet_transactions_allow_gift_income.sql` | aplicado | No | 1256 | `no_verificado` | `sin verificar` | `8dfb5015c6b5c7f10a0676507399e7a8d907ea2656df20c45ae3bfe1d1bbeb6c` |
| `580_gift_notification_destinations.sql` | aplicado | No | 9357 | `no_verificado` | `sin verificar` | `0b2d7adf742ef639e59d72582020141d3d4f9ed05b65c43653607b3a8aef6bc2` |
| `581_gift_wallet_description.sql` | aplicado | No | 9550 | `no_verificado` | `sin verificar` | `867536041265255bd1d7236d57009cbde1aa849022cf72543300e92b13ae2678` |
| `582_gift_event_tip.sql` | aplicado | No | 10071 | `no_verificado` | `sin verificar` | `8a0bb1c7dc0c9f85ef48deccafb3028ce52588300f0ce446fac7970e79f716c1` |
| `583_update_free_ad.sql` | aplicado | No | 4622 | `no_verificado` | `sin verificar` | `3bc54791971ee274484ea2f38fbe3be31fbc917704e6c776ede94a18988deaf4` |
| `585_shared_event_id.sql` | aplicado | No | 28165 | `no_verificado` | `sin verificar` | `3ad4c5a7ab0a6231fcb72795a3503865a182eb3a501b6e24c9fd42ce6eefd807` |
| `585_shared_event_id_ROLLBACK.sql` | rollback | Solo emergencia | 7175 | `no_verificado` | `sin verificar` | `11b2c2441d00ada5837fd402efb96b3c265777c634c906dbb591a9a7a5d78832` |
| `587_food_category.sql` | datos-catalogo | No | 1479 | `no_verificado` | `sin verificar` | `d387f5bc6315463ba0997b10bd86410c195eb15d527b60c6dbb887331100ec8a` |
| `587_food_category_ROLLBACK.sql` | rollback | Solo emergencia | 565 | `no_verificado` | `sin verificar` | `a57b0328d5a0e634364ec6076baea4bd6e2e7ac0bb2250043fc31052f0141a88` |
| `588_admin_expediente_event_id.sql` | aplicado | No | 7629 | `no_verificado` | `sin verificar` | `e5f1b4857f18821a6144ff20ba445dca3f3fb4fb9210cee4447320a8bd35725d` |
| `588_admin_expediente_event_id_ROLLBACK.sql` | rollback | Solo emergencia | 6548 | `no_verificado` | `sin verificar` | `2de87b8f39e035c7ef3f5eabc503ae904cdfeed183a030539acb13a627cb2479` |
| `589_admin_events_review_queue.sql` | aplicado | No | 8609 | `no_verificado` | `sin verificar` | `903788709c5ed1b01ac76d6a8938143140c2f2dfbabe061108a57236a2573d8a` |
| `589_admin_events_review_queue_ROLLBACK.sql` | rollback | Solo emergencia | 2078 | `no_verificado` | `sin verificar` | `f2937f8d8e708d75f6963e8bcb00acf9db18ad7523ca5b252bc2c7e90459780a` |
| `590_fix_needs_review_threshold.sql` | aplicado | No | 5088 | `no_verificado` | `sin verificar` | `d37ccd51cc9eff2a69bda07b6c8bd46942cbcc43fd73cef1f927bf3222441abe` |
| `590_fix_needs_review_threshold_ROLLBACK.sql` | rollback | Solo emergencia | 3838 | `no_verificado` | `sin verificar` | `438dbea75baed79db0bd35636ba04bfc325a49f0220269fe452e38a287901502` |
| `591_group_sound_coordination.sql` | aplicado | No | 20453 | `no_verificado` | `sin verificar` | `cf0d87c61c2abf711e825d0ff952f29f14ae2528652a4cb624b7a075ceb656a3` |
| `591_group_sound_coordination_ROLLBACK.sql` | rollback | Solo emergencia | 7898 | `no_verificado` | `sin verificar` | `fb92184c2a4745145a351c0a3945e70096dbc9167c55a0a65a592d02c34f2bab` |
| `592_fix_booking_client_id_check.sql` | aplicado | No | 6057 | `no_verificado` | `sin verificar` | `3a4f2ba3ad652464793f25b599c3106c6196d386861cdf78151403da4a286a5a` |
| `592_fix_booking_client_id_check_ROLLBACK.sql` | rollback | Solo emergencia | 3649 | `no_verificado` | `sin verificar` | `b1a2453cdd16db54d1fbbd3162ecb9296cf1049c2c2e78fbaeb9a65914b7e408` |
| `593_client_accept_quote_atomic.sql` | aplicado | No | 8975 | `no_verificado` | `sin verificar` | `273196b071d28e60a1dca01b3d8bd0a4babf16746c49a2951c8f8071a0524b09` |
| `593_client_accept_quote_atomic_ROLLBACK.sql` | rollback | Solo emergencia | 647 | `no_verificado` | `sin verificar` | `3d547e6db3b9a8b9764828a8b450005c8ab38636e6c8509db1c955d3c21e2110` |
| `594_admin_event_review_notify_and_phones.sql` | aplicado | No | 9927 | `no_verificado` | `sin verificar` | `2cf14f82a6834ef93583a020f406900b4ed67fbfaa2b4b2abf3eb4e8e5582501` |
| `594_admin_event_review_notify_and_phones_ROLLBACK.sql` | rollback | Solo emergencia | 3085 | `no_verificado` | `sin verificar` | `0a20b396e06f3ecd93c37019a1c560d73afd0bf5a569882f1484da6e332ec574` |
| `595_unique_group_names.sql` | datos-catalogo | No | 1359 | `no_verificado` | `sin verificar` | `d054cad757523de0b921cf43c50deb8cc5719c6f0e4082c01e5671b3c6643cc4` |
| `595_unique_group_names_ROLLBACK.sql` | rollback | Solo emergencia | 198 | `no_verificado` | `sin verificar` | `6c74510f8e6a6f61f676a290127b8c5885261970396f8602937ed60d0d48da59` |
| `596_event_provider_time_conflicts.sql` | aplicado | No | 10096 | `no_verificado` | `sin verificar` | `bf2fcf002f2911d0740a17e217c68d3332e81e13c809272c6f01e7618452e244` |
| `596_event_provider_time_conflicts_ROLLBACK.sql` | rollback | Solo emergencia | 526 | `no_verificado` | `sin verificar` | `c38ae6ce342fb2f8678f7489a2d15d36d7d9406193ba65b61487bcbcff086e5c` |
| `597_referral_reward_currency_aware.sql` | aplicado | No | 11386 | `no_verificado` | `sin verificar` | `f8843d3bcef2c6648971d85cb32c282100652bb7c33dc617ac170bd7420dfc54` |
| `597_referral_reward_currency_aware_ROLLBACK.sql` | rollback | Solo emergencia | 2615 | `no_verificado` | `sin verificar` | `a2902058089c8e3257a40d367bebbc38dcde52b37a7a797f714e322ecab59546` |
| `598_referral_stats_currency_aware.sql` | aplicado | No | 2582 | `no_verificado` | `sin verificar` | `b159115188152fcd6ed7210798e20cc5f4e6d919f4901850a912eb3e32d00a12` |
| `598_referral_stats_currency_aware_ROLLBACK.sql` | rollback | Solo emergencia | 1473 | `no_verificado` | `sin verificar` | `ad5f4adcfc172fbfe4fc907cba26694e9bf809be9ff68efb3581ab04127a7c5d` |
| `599_referral_client_discount.sql` | aplicado | No | 30890 | `no_verificado` | `sin verificar` | `ff7e34d91be186fe6892fa4cfa8bb4aa0e3a436547fd8b5aab1fdb49b0cc14f0` |
| `599_referral_client_discount_ROLLBACK.sql` | rollback | Solo emergencia | 7624 | `no_verificado` | `sin verificar` | `b11e8aa72a1bca0cf2a6bb945650ce93f6a7dbddb21ee68593c7d16b682d4481` |
| `INSTRUCCIONES_SUPABASE.md` | documentacion | N/A (documento) | 3917 | `no_verificado` | `sin verificar` | `efd2452a722283a146ca28092495308027804a5c57764d1814404770ed2c2ffc` |

## Vigencia — 14 funciones redefinidas DESPUÉS

Estos 85 archivos definen **47 funciones distintas**. De ellas, **14 fueron
redefinidas más tarde** en el rango 600-764 de la rama de trabajo, así que la
versión que aquí se conserva es **historia, no la vigente**:

| Función | Redefinida después por |
|---|---|
| `approve_extra_hour_payment_atomic` | `sql/652` |
| `confirm_extra_hour_stripe_payment` | `sql/652` |
| `client_accept_quote` | `sql/603` → `sql/757` |
| `client_accept_proposal` | `sql/603` → `sql/758` |
| `create_booking_with_event` | `sql/603` → `sql/686` |
| `enforce_max_groups_per_shared_event` | `sql/686` |
| `resolve_shared_event_id` | `sql/686` |
| `confirm_gift_payment` | `sql/616` → `sql/617` → `sql/642` |
| `admin_get_pending_group_payments` | `sql/629` → `sql/642` |
| `client_get_event_time_conflicts` | `sql/673` → `sql/681` |
| `update_free_ad` | `sql/656` → `sql/667` |
| `admin_grant_plus` | `sql/664` |
| `client_get_my_events` | `sql/685` |
| `group_request_payment` | `sql/631` |

Las **otras 33** quedan como la definición **más alta del repositorio** — y eso
**no las hace vigentes**. Un `CREATE OR REPLACE` ejecutado fuera del repositorio
seguiría siendo invisible, y está demostrado que eso ocurre.

## AUSENTE — requiere extracción de producción

Esta recuperación **NO completa la reconstrucción del esquema**. Siguen faltando
**5 piezas** que no existen en ninguna de las cuatro ramas locales:

| Pieza | Invocada desde | Estado |
|---|---|---|
| `lock_express_dispatch` | `src/screens/group/IncomingExpressScreen.tsx:673` | Ausente de las 4 ramas |
| `heartbeat_express_lock` | `src/screens/group/IncomingExpressScreen.tsx:695` | Ausente de las 4 ramas |
| `view_express_dispatch` | `src/screens/group/IncomingExpressScreen.tsx:545` | Ausente de las 4 ramas |
| `ignore_express_dispatch` | `src/context/ExpressContext.tsx:238` | Ausente de las 4 ramas |
| `CREATE TRIGGER trigger_calculate_commission` | trigger de `reservations` | **Ausente.** `sql/599:51-57` solo lo menciona en un comentario: de ahí se sabe que **comparte cuerpo** con los otros dos triggers de comisión, pero **su evento es DESCONOCIDO** (no se sabe si es solo `INSERT` o también `UPDATE`, ni con qué lista de columnas). **No se infiere ni se inventa.** |

### Cobertura tras esta recuperación

| Comprobación | Antes | Después |
|---|---|---|
| RPC con definición local (de 213 invocadas) | 10 faltaban | **4 faltan** |
| Los 14 triggers de `reservations` listados en `sql/746:144-151` | 1 faltaba | **1 sigue faltando** |
| `group_gifts` · `gift_id` · firmas de 4 argumentos | faltaban | **resueltos** |

## Procedencia y método

- **Extracción:** `git show chore/sql-migrations-535-599:<ruta> > <destino>`, un archivo a la vez.
- **Por qué NO `git checkout`:** el repositorio tiene `core.autocrlf = true` y no hay
  `.gitattributes`, así que un checkout habría escrito CRLF y los hashes no habrían
  coincidido. `git show` y `git cat-file blob` devuelven el blob crudo (LF) — verificado:
  ambos producen el mismo SHA-256.
- **Sin cambio de rama, sin merge, sin cherry-pick, sin tocar el índice de Git.**
- **Reverificación futura:** hazla con `git show`/`git cat-file`, no sobre el archivo del
  árbol de trabajo, por la misma razón del `autocrlf`.
