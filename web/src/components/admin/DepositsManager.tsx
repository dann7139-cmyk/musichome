"use client";

/**
 * DepositsManager — anticipos por transferencia en el panel web, con las
 * MISMAS RPC que usa la pestaña "Anticipos" de FinancialScreen.tsx en la app
 * (sql/773 + sql/775). Nada de lógica propia: todo el dinero lo decide el
 * servidor.
 *
 * Tres bloques, en el orden en que se usan:
 *   1. Tu cuenta para recibir anticipos. Mientras esté incompleta, el cliente
 *      no ve siquiera la opción de pagar por transferencia.
 *   2. Comprobantes por revisar, con el desglose de cuánto te quedas y cuánto
 *      le das al proveedor. Ese desglose SOLO lo ve el admin.
 *   3. Efectivo del evento: quién lo cobra y el registro del cobro.
 *
 * MODELO, porque de aquí sale todo lo demás: la comisión se cobra COMPLETA del
 * anticipo, así que lo que se cobre en el evento es ÍNTEGRO del proveedor y el
 * proveedor nunca queda debiendo comisión.
 */

import { useCallback, useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";
import { Spinner, EmptyBox, Modal, inputCls, labelCls } from "./ui";

interface Proof {
  proof_id: string; reservation_id: string; client_name: string | null;
  // sql/779. `folio` es la referencia que el cliente pone de concepto en su
  // transferencia; `transfer_reference` es la clave de rastreo que le da SU
  // banco. Son cosas distintas y las dos sirven para cotejar.
  folio: string | null;
  group_name: string | null; event_date: string | null;
  total_price: number; currency: string; declared_amount: number;
  minimo_requerido: number; cubre_el_minimo: boolean;
  ganancia_proveedor: number | null; mi_comision: number;
  me_quedo: number; le_doy: number; resto_por_cobrar: number;
  anticipo_cubre_comision: boolean; falta_ganancia_registrada: boolean;
  receipt_path: string; transfer_reference: string | null;
  transferred_at: string | null; client_note: string | null;
}

interface CashItem {
  reservation_id: string; group_name: string | null; client_name: string | null;
  event_date: string | null; total_price: number; deposit_amount: number;
  restante: number; currency: string; collector: string; ya_termino: boolean;
}

interface BankInfo {
  banco: string; clabe: string; titular: string; notas: string;
  porcentaje_minimo: number; completo: boolean;
}

const money = (n: number | null | undefined, currency = "MXN") =>
  `$${Number(n ?? 0).toLocaleString("es-MX", { minimumFractionDigits: 2 })} ${currency}`;

const fecha = (d: string | null) =>
  d ? new Date(d).toLocaleDateString("es-MX", { day: "2-digit", month: "short", year: "numeric" }) : "—";

export default function DepositsManager() {
  const [loading, setLoading] = useState(true);
  const [bank, setBank] = useState<BankInfo | null>(null);
  const [proofs, setProofs] = useState<Proof[]>([]);
  const [cash, setCash] = useState<CashItem[]>([]);
  const [busyId, setBusyId] = useState<string | null>(null);

  // Modal de la cuenta bancaria
  const [bankModal, setBankModal] = useState(false);
  const [bName, setBName] = useState("");
  const [bClabe, setBClabe] = useState("");
  const [bHolder, setBHolder] = useState("");
  const [bNotes, setBNotes] = useState("");
  const [bPct, setBPct] = useState("50");
  const [bSaving, setBSaving] = useState(false);

  // Modal de revisión del comprobante
  const [proofModal, setProofModal] = useState<Proof | null>(null);
  const [verificado, setVerificado] = useState("");
  const [nota, setNota] = useState("");
  const [revSaving, setRevSaving] = useState(false);

  // NO pone setLoading(true) de forma sincrona a proposito: hacerlo dentro del
  // cuerpo de un useEffect dispara `react-hooks/set-state-in-effect`. El estado
  // inicial ya es `true`, y cada accion tiene su propio indicador (busyId), asi
  // que el refresco posterior no necesita spinner global.
  const load = useCallback(async () => {
    const [b, p, c] = await Promise.all([
      supabase.rpc("admin_get_deposit_bank_details"),
      supabase.rpc("admin_get_pending_deposit_proofs", { p_limit: 50 }),
      supabase.rpc("admin_get_pending_cash_collections", { p_limit: 50 }),
    ]);
    if ((b.data as { ok?: boolean })?.ok) setBank(b.data as BankInfo);
    if ((p.data as { ok?: boolean })?.ok) setProofs(((p.data as { items?: Proof[] }).items) ?? []);
    if ((c.data as { ok?: boolean })?.ok) setCash(((c.data as { items?: CashItem[] }).items) ?? []);
    setLoading(false);
  }, []);

  useEffect(() => { void load(); }, [load]);

  // El comprobante vive en un bucket privado: se abre con URL firmada.
  const verComprobante = async (path: string) => {
    const { data } = await supabase.storage.from("deposit-proofs").createSignedUrl(path, 3600);
    if (data?.signedUrl) window.open(data.signedUrl, "_blank", "noopener");
    else alert("No se pudo abrir el comprobante.");
  };

  const guardarCuenta = async () => {
    setBSaving(true);
    try {
      const { data, error } = await supabase.rpc("admin_set_deposit_bank_details", {
        p_banco: bName.trim(),
        p_clabe: bClabe.trim(),
        p_titular: bHolder.trim(),
        p_notas: bNotes.trim() || null,
        p_min_pct: bPct.trim() ? Number(bPct) : null,
      });
      const err = (data as { ok?: boolean; error?: string })?.error ?? error?.message;
      if ((data as { ok?: boolean })?.ok !== true) {
        throw new Error(
          err === "clabe_invalid" ? "La CLABE debe tener 18 dígitos."
          : err === "bank_required" ? "Falta el banco."
          : err === "holder_required" ? "Falta el titular."
          : err === "percent_out_of_range" ? "El porcentaje debe estar entre 1 y 100."
          : err ?? "No se pudo guardar.",
        );
      }
      setBankModal(false);
      await load();
    } catch (e) {
      alert(e instanceof Error ? e.message : "Error desconocido");
    } finally {
      setBSaving(false);
    }
  };

  const revisar = async (decision: "approve" | "reject") => {
    if (!proofModal) return;
    if (decision === "reject" && !nota.trim()) {
      alert("Escribe el motivo: el cliente lo va a leer.");
      return;
    }
    const monto = Number(verificado);
    if (decision === "approve" && (!verificado || !Number.isFinite(monto) || monto <= 0)) {
      alert("Escribe el importe que verificaste en tu banco.");
      return;
    }
    setRevSaving(true);
    try {
      const { data, error } = await supabase.rpc("admin_review_deposit_proof", {
        p_proof_id: proofModal.proof_id,
        p_decision: decision,
        p_confirmed_amount: decision === "approve" ? monto : null,
        p_note: nota.trim() || null,
      });
      const err = (data as { ok?: boolean; error?: string })?.error ?? error?.message;
      if ((data as { ok?: boolean })?.ok !== true) {
        throw new Error(
          err === "below_minimum_deposit" ? "El importe no alcanza el mínimo del anticipo."
          : err === "deposit_below_commission" ? "El anticipo no alcanza a cubrir tu comisión."
          : err === "group_earnings_unknown" ? "La reserva no trae la ganancia del proveedor: no se puede repartir."
          : err === "already_paid" ? "Esa reserva ya está pagada."
          : err === "proof_already_reviewed" ? "Ese comprobante ya fue revisado."
          : err ?? "No se pudo registrar la revisión.",
        );
      }
      setProofModal(null); setVerificado(""); setNota("");
      await load();
    } catch (e) {
      alert(e instanceof Error ? e.message : "Error desconocido");
    } finally {
      setRevSaving(false);
    }
  };

  const marcarCobrador = async (it: CashItem, collector: "group" | "admin") => {
    setBusyId(it.reservation_id);
    try {
      const { data, error } = await supabase.rpc("admin_set_remaining_collector", {
        p_reservation_id: it.reservation_id,
        p_collector: collector,
        p_note: null,
      });
      if ((data as { ok?: boolean })?.ok !== true) {
        throw new Error((data as { error?: string })?.error ?? error?.message ?? "No se pudo guardar.");
      }
      await load();
    } catch (e) {
      alert(e instanceof Error ? e.message : "Error desconocido");
    } finally {
      setBusyId(null);
    }
  };

  const registrarCobro = async (it: CashItem, quien: "group" | "admin") => {
    const texto = quien === "admin"
      ? `Confirma que TÚ cobraste ${money(it.restante, it.currency)} en efectivo. Ese importe es del proveedor y queda pendiente de transferirle.`
      : `Confirma que el PROVEEDOR cobró ${money(it.restante, it.currency)} en efectivo. No te debe nada: tu comisión ya salió del anticipo.`;
    if (!window.confirm(texto)) return;

    setBusyId(it.reservation_id);
    try {
      const { data, error } = await supabase.rpc("register_event_cash_collection", {
        p_reservation_id: it.reservation_id,
        p_amount: Number(it.restante),
        p_collected_by_role: quien,
        p_note: null,
      });
      const err = (data as { ok?: boolean; error?: string })?.error ?? error?.message;
      if ((data as { ok?: boolean })?.ok !== true) {
        throw new Error(
          err === "already_collected" ? "Ese resto ya se había registrado."
          : err === "event_not_finished" ? "El evento todavía no termina."
          : err === "amount_must_equal_remaining" ? "El importe no coincide. Recarga la página."
          : err === "payout_blocked" ? "Esa reserva tiene el pago detenido."
          : err ?? "No se pudo registrar el cobro.",
        );
      }
      await load();
    } catch (e) {
      alert(e instanceof Error ? e.message : "Error desconocido");
    } finally {
      setBusyId(null);
    }
  };

  if (loading) return <Spinner />;

  return (
    <div className="space-y-6">
      {/* ── 1. Tu cuenta ── */}
      <section className="space-y-2">
        <h3 className="text-sm font-semibold text-white">Tu cuenta para recibir anticipos</h3>
        <p className="text-xs text-brand-muted">
          Es la cuenta que el cliente ve al pagar por transferencia. Mientras esté
          incompleta, esa forma de pago no le aparece.
        </p>
        <div className="space-y-2 rounded-2xl border border-brand-border bg-brand-card p-4">
          {bank?.completo ? (
            <>
              <p className="font-semibold text-white">{bank.banco}</p>
              <p className="text-xs text-brand-muted">CLABE ···{String(bank.clabe).slice(-4)}</p>
              <p className="text-xs text-brand-muted">{bank.titular}</p>
              <p className="text-xs text-brand-muted">
                Anticipo mínimo: {Number(bank.porcentaje_minimo)}% del total
              </p>
            </>
          ) : (
            <p className="rounded-lg bg-yellow-400/10 px-2.5 py-1.5 text-xs text-yellow-400">
              ⚠️ Falta capturar tu cuenta
            </p>
          )}
          <button
            onClick={() => {
              setBName(bank?.banco ?? ""); setBClabe(bank?.clabe ?? "");
              setBHolder(bank?.titular ?? ""); setBNotes(bank?.notas ?? "");
              setBPct(String(bank?.porcentaje_minimo ?? 50));
              setBankModal(true);
            }}
            className="rounded-lg border border-brand-border px-3 py-1.5 text-xs font-medium text-brand-muted"
          >
            {bank?.completo ? "Cambiar cuenta" : "Capturar cuenta"}
          </button>
        </div>
      </section>

      {/* ── 2. Comprobantes por revisar ── */}
      <section className="space-y-2">
        <h3 className="text-sm font-semibold text-white">Comprobantes por revisar</h3>
        <p className="text-xs text-brand-muted">
          Cotéjalos contra tu banco antes de aprobar. El importe que vale es el que
          tú verifiques, no el que el cliente escribió.
        </p>
        {proofs.length === 0 ? (
          <EmptyBox icon="🧾" text="Sin comprobantes por revisar" />
        ) : (
          <div className="grid gap-3 lg:grid-cols-2">
            {proofs.map((d) => (
              <div key={d.proof_id} className="space-y-2 rounded-2xl border border-brand-border bg-brand-card p-4">
                <div className="flex items-center justify-between">
                  <p className="font-semibold text-white">{d.client_name ?? "Cliente"}</p>
                  <span className="text-xs text-brand-muted">{fecha(d.event_date)}</span>
                </div>
                <p className="text-xs text-brand-muted">{d.group_name ?? "Proveedor"}</p>
                {/* sql/779 — es el concepto que el cliente puso en la
                    transferencia: con esto se cotejan los movimientos del
                    estado de cuenta contra un evento concreto. */}
                {d.folio && (
                  <p className="text-xs font-bold text-brand-green">Referencia: {d.folio}</p>
                )}
                <p className="text-lg font-bold text-white">{money(d.declared_amount, d.currency)}</p>
                <p className="text-xs text-brand-muted">
                  Total {money(d.total_price, d.currency)} · mínimo {money(d.minimo_requerido, d.currency)}
                </p>

                {/* Desglose: sólo lo ve el admin */}
                <div className="space-y-1 rounded-lg bg-brand-bg p-2.5 text-xs">
                  <div className="flex justify-between">
                    <span className="text-brand-muted">Ganancia del proveedor</span>
                    <span className="text-white">{money(d.ganancia_proveedor, d.currency)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="font-semibold text-brand-green">Me quedo</span>
                    <span className="font-semibold text-brand-green">{money(d.me_quedo, d.currency)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="font-semibold text-white">Le doy al proveedor</span>
                    <span className="font-semibold text-white">{money(d.le_doy, d.currency)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-brand-muted">Resto a cobrar en el evento</span>
                    <span className="text-brand-muted">{money(d.resto_por_cobrar, d.currency)}</span>
                  </div>
                  <p className="pt-1 text-[11px] text-brand-muted">Ese resto es completo del proveedor</p>
                </div>

                {!d.cubre_el_minimo && (
                  <p className="rounded-lg bg-yellow-400/10 px-2.5 py-1.5 text-xs text-yellow-400">
                    ⚠️ No alcanza el mínimo
                  </p>
                )}
                {d.falta_ganancia_registrada && (
                  <p className="rounded-lg bg-red-500/10 px-2.5 py-1.5 text-xs text-red-400">
                    ⚠️ La reserva no trae la ganancia del proveedor: no se puede aprobar
                  </p>
                )}
                {!d.anticipo_cubre_comision && !d.falta_ganancia_registrada && (
                  <p className="rounded-lg bg-yellow-400/10 px-2.5 py-1.5 text-xs text-yellow-400">
                    ⚠️ El anticipo no alcanza a cubrir tu comisión
                  </p>
                )}
                {d.transfer_reference && (
                  <p className="text-xs text-brand-muted">Referencia: {d.transfer_reference}</p>
                )}
                {d.client_note && <p className="text-xs italic text-brand-muted">“{d.client_note}”</p>}

                <div className="flex gap-2 pt-1">
                  <button
                    onClick={() => void verComprobante(d.receipt_path)}
                    className="rounded-lg border border-brand-border px-3 py-1.5 text-xs font-medium text-brand-muted"
                  >
                    Ver comprobante
                  </button>
                  <button
                    onClick={() => { setProofModal(d); setVerificado(String(d.declared_amount)); setNota(""); }}
                    className="rounded-lg bg-brand-green px-3 py-1.5 text-xs font-bold text-black"
                  >
                    Revisar
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </section>

      {/* ── 3. Efectivo del evento ── */}
      <section className="space-y-2">
        <h3 className="text-sm font-semibold text-white">Efectivo del evento</h3>
        <p className="text-xs text-brand-muted">
          Tu comisión ya la cobraste completa del anticipo, así que este efectivo es
          íntegro del proveedor. Elige quién lo cobra y, al terminar, regístralo.
        </p>
        {cash.length === 0 ? (
          <EmptyBox icon="💵" text="Sin efectivo pendiente" />
        ) : (
          <div className="grid gap-3 lg:grid-cols-2">
            {cash.map((it) => (
              <div key={it.reservation_id} className="space-y-2 rounded-2xl border border-brand-border bg-brand-card p-4">
                <div className="flex items-center justify-between">
                  <p className="font-semibold text-white">{it.group_name ?? "Proveedor"}</p>
                  <span className="text-xs text-brand-muted">{fecha(it.event_date)}</span>
                </div>
                <p className="text-xs text-brand-muted">{it.client_name ?? "Cliente"}</p>
                <p className="text-lg font-bold text-brand-green">{money(it.restante, it.currency)}</p>
                <p className="text-xs text-brand-muted">
                  Total {money(it.total_price, it.currency)} · anticipo {money(it.deposit_amount, it.currency)}
                </p>

                <div className="flex gap-2">
                  <button
                    onClick={() => void marcarCobrador(it, "group")}
                    disabled={busyId === it.reservation_id}
                    className={`flex-1 rounded-lg px-3 py-1.5 text-xs font-medium disabled:opacity-50 ${it.collector !== "admin" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}
                  >
                    Cobra el proveedor
                  </button>
                  <button
                    onClick={() => void marcarCobrador(it, "admin")}
                    disabled={busyId === it.reservation_id}
                    className={`flex-1 rounded-lg px-3 py-1.5 text-xs font-medium disabled:opacity-50 ${it.collector === "admin" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}
                  >
                    Voy yo
                  </button>
                </div>

                {it.ya_termino ? (
                  <div className="flex gap-2 pt-1">
                    <button
                      onClick={() => void registrarCobro(it, "admin")}
                      disabled={busyId === it.reservation_id}
                      className="flex-1 rounded-lg bg-brand-green px-3 py-1.5 text-xs font-bold text-black disabled:opacity-50"
                    >
                      Lo cobré yo
                    </button>
                    <button
                      onClick={() => void registrarCobro(it, "group")}
                      disabled={busyId === it.reservation_id}
                      className="flex-1 rounded-lg border border-brand-border px-3 py-1.5 text-xs font-medium text-brand-muted disabled:opacity-50"
                    >
                      Lo cobró el proveedor
                    </button>
                  </div>
                ) : (
                  <p className="text-[11px] text-brand-muted">
                    El cobro se registra cuando el evento termine
                  </p>
                )}
              </div>
            ))}
          </div>
        )}
      </section>

      {/* ── Modal: cuenta bancaria ── */}
      <Modal open={bankModal} onClose={() => setBankModal(false)} title="Cuenta para recibir anticipos">
        <p className="mb-3 text-xs text-brand-muted">
          Estos datos los ve el cliente al pagar. Si la CLABE está mal, el dinero se
          va a otra cuenta.
        </p>
        <label className={labelCls}>Banco *</label>
        <input className={inputCls} value={bName} onChange={(e) => setBName(e.target.value)} placeholder="Ej. BBVA" />
        <label className={`${labelCls} mt-3`}>CLABE (18 dígitos) *</label>
        <input className={inputCls} value={bClabe} onChange={(e) => setBClabe(e.target.value)} inputMode="numeric" maxLength={22} placeholder="012180012345678901" />
        <label className={`${labelCls} mt-3`}>Titular *</label>
        <input className={inputCls} value={bHolder} onChange={(e) => setBHolder(e.target.value)} placeholder="Nombre como aparece en el banco" />
        <label className={`${labelCls} mt-3`}>Indicación extra para el cliente</label>
        <input className={inputCls} value={bNotes} onChange={(e) => setBNotes(e.target.value)} placeholder="Ej. pon tu nombre en el concepto" />
        <label className={`${labelCls} mt-3`}>Anticipo mínimo (% del total)</label>
        <input className={inputCls} value={bPct} onChange={(e) => setBPct(e.target.value)} inputMode="numeric" maxLength={3} placeholder="50" />
        <div className="mt-4 flex gap-2">
          <button onClick={() => setBankModal(false)} className="flex-1 rounded-lg border border-brand-border py-2.5 text-sm text-brand-muted">Cancelar</button>
          <button onClick={() => void guardarCuenta()} disabled={bSaving} className="flex-1 rounded-lg bg-brand-green py-2.5 text-sm font-bold text-black disabled:opacity-50">
            {bSaving ? "Guardando…" : "Guardar"}
          </button>
        </div>
      </Modal>

      {/* ── Modal: revisar comprobante ── */}
      <Modal open={!!proofModal} onClose={() => setProofModal(null)} title="Revisar anticipo">
        {proofModal && (
          <>
            <p className="mb-3 text-xs text-brand-muted">
              {proofModal.client_name ?? "Cliente"} · total {money(proofModal.total_price, proofModal.currency)}
              <br />Declaró {money(proofModal.declared_amount, proofModal.currency)} · mínimo {money(proofModal.minimo_requerido, proofModal.currency)}
              {/* sql/779 — aquí es donde se escribe el importe verificado con
                  el banco abierto al lado, así que la referencia tiene que
                  estar a la vista en este mismo punto. */}
              {proofModal.folio && (
                <>
                  <br /><span className="font-bold text-brand-green">Referencia: {proofModal.folio}</span>
                  {proofModal.transfer_reference ? ` · rastreo ${proofModal.transfer_reference}` : ""}
                </>
              )}
            </p>

            {/* Se recalcula con lo que escribas abajo */}
            {(() => {
              const v = Number(verificado);
              const ok = !!verificado && Number.isFinite(v) && v > 0;
              const leDoy = ok ? Math.round((v - proofModal.mi_comision) * 100) / 100 : 0;
              const resto = ok ? Math.round((proofModal.total_price - v) * 100) / 100 : 0;
              return (
                <div className="mb-3 space-y-1 rounded-lg bg-brand-bg p-2.5 text-xs">
                  <div className="flex justify-between">
                    <span className="font-semibold text-brand-green">Me quedo</span>
                    <span className="font-semibold text-brand-green">{money(proofModal.mi_comision, proofModal.currency)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="font-semibold text-white">Le doy al proveedor</span>
                    <span className="font-semibold text-white">{ok ? money(leDoy, proofModal.currency) : "—"}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-brand-muted">Resto a cobrar en el evento</span>
                    <span className="text-brand-muted">{ok ? money(resto, proofModal.currency) : "—"}</span>
                  </div>
                  {ok && leDoy < 0 && (
                    <p className="pt-1 text-yellow-400">
                      ⚠️ Ese importe no cubre tu comisión de {money(proofModal.mi_comision, proofModal.currency)}
                    </p>
                  )}
                </div>
              );
            })()}

            <button
              onClick={() => void verComprobante(proofModal.receipt_path)}
              className="mb-3 w-full rounded-lg border border-brand-border py-2 text-xs font-medium text-brand-muted"
            >
              Ver el comprobante otra vez
            </button>

            <label className={labelCls}>Importe que verificaste en el banco *</label>
            <input className={inputCls} value={verificado} onChange={(e) => setVerificado(e.target.value)} inputMode="decimal" placeholder="Ej. 5000" />
            <label className={`${labelCls} mt-3`}>Nota (obligatoria si rechazas)</label>
            <input className={inputCls} value={nota} onChange={(e) => setNota(e.target.value)} placeholder="Ej. no encuentro el depósito" />

            <div className="mt-4 flex gap-2">
              <button onClick={() => void revisar("reject")} disabled={revSaving} className="flex-1 rounded-lg border border-yellow-400 py-2.5 text-sm font-medium text-yellow-400 disabled:opacity-50">
                Rechazar
              </button>
              <button onClick={() => void revisar("approve")} disabled={revSaving} className="flex-1 rounded-lg bg-brand-green py-2.5 text-sm font-bold text-black disabled:opacity-50">
                {revSaving ? "Guardando…" : "Aprobar"}
              </button>
            </div>
          </>
        )}
      </Modal>
    </div>
  );
}
