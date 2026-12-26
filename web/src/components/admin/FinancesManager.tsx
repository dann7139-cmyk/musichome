"use client";

/**
 * FinancesManager — paridad con las piezas de FinancialScreen.tsx de la
 * app que la web AÚN no cubría (petición real 2026-09-18: "déjalo listo
 * todo como lo veo en mi app"). El resto de FinancialScreen (pagos
 * pendientes por reserva, retiros, resumen de ingresos) YA vive en
 * Operación → Pagos y en Resumen — no se duplica aquí, solo lo que
 * faltaba: reembolsos manuales a clientes y el desglose financiero por
 * evento. Mismas RPC exactas que usa la app.
 */

import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";
import { Spinner, EmptyBox, Modal, inputCls, labelCls } from "./ui";
import { depositLimit } from "@/shared/adminDeposits";
import DepositsManager from "./DepositsManager";

interface Refund {
  id: string; reservation_id: string; client_id: string; folio: string | null;
  client_name: string | null; client_phone: string | null; country: string | null;
  state: string | null; city: string | null; currency: string; payment_method: string | null;
  amount: number; clabe: string | null; account_holder: string | null; bank_name: string | null;
  due_date: string | null; status: string; transfer_reference: string | null;
  api_error: string | null; created_at: string;
}

interface EventFin {
  reservation_id: string; event_date: string; group_name: string | null;
  event_total: number; platform_fee: number; stripe_fee: number; mercadopago_fee: number;
  net_platform_profit: number; artists_payout: number; created_at: string;
}

// Contracargos bancarios reales (Stripe charge.dispute.*) — petición real
// 2026-09-22: "que pasa si un cliente paga a meses pero le pone que cargo
// no reconocido". Distinto de "Reembolsos a clientes" de arriba (esos son
// voluntarios); esto es cuando el banco le regresa el dinero al cliente sin
// avisar. sql/678.
interface Chargeback {
  id: string; reservation_id: string | null; group_id: string | null;
  group_name: string | null; folio: string | null; event_date: string | null;
  country: string; amount: number; currency: string; reason: string | null;
  status: string; wallet_reversed: number; event_cancelled: boolean;
  created_at: string; resolved_at: string | null;
  // sql/680 — el cliente se bloquea solo al entrar el contracargo; desde aquí
  // se libera con un clic si resultó legítimo (tarjeta clonada, error del banco).
  client_id: string | null; client_name: string | null; client_blocked: boolean;
}

const money = (n: number | null | undefined, currency = "MXN") =>
  `$${Number(n ?? 0).toLocaleString("es-MX", { minimumFractionDigits: 2 })} ${currency}`;

export default function FinancesManager() {
  const [tab, setTab] = useState<"refunds" | "events" | "chargebacks" | "deposits">("refunds");
  const [refunds, setRefunds] = useState<Refund[]>([]);
  const [events, setEvents] = useState<EventFin[]>([]);
  const [chargebacks, setChargebacks] = useState<Chargeback[]>([]);
  const [depositsPending, setDepositsPending] = useState(0);
  const [days, setDays] = useState(30);
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [sendModal, setSendModal] = useState<Refund | null>(null);
  const [reference, setReference] = useState("");
  const [receiptFile, setReceiptFile] = useState<File | null>(null);
  const [sending, setSending] = useState(false);

  const loadRefunds = async () => {
    const { data, error } = await supabase.rpc("admin_manual_refund_queue");
    if (error) console.error("[FinancesManager] refunds", error.message);
    setRefunds((data as Refund[]) ?? []);
  };
  const loadEvents = async () => {
    const { data, error } = await supabase.rpc("get_admin_event_financials", { p_days: days, p_limit: 100 });
    if (error) console.error("[FinancesManager] events", error.message);
    setEvents((data as EventFin[]) ?? []);
  };
  const loadChargebacks = async () => {
    const { data, error } = await supabase.rpc("admin_get_chargebacks");
    if (error) console.error("[FinancesManager] chargebacks", error.message);
    setChargebacks((data as Chargeback[]) ?? []);
  };

  // sql/773 + sql/775 — solo el CONTEADO, para poder avisar en la píldora sin
  // tener que abrir la pestaña. DepositsManager vuelve a pedir los mismos
  // datos cuando se abre, porque ahí sí necesita cada renglón completo; aquí
  // basta saber cuántos esperan.
  const loadDepositCounts = async () => {
    const [proofs, cash] = await Promise.all([
      supabase.rpc("admin_get_pending_deposit_proofs", { p_limit: depositLimit }),
      supabase.rpc("admin_get_pending_cash_collections", { p_limit: depositLimit }),
    ]);
    if (proofs.error) console.error("[FinancesManager] deposit proofs", proofs.error.message);
    if (cash.error) console.error("[FinancesManager] pending cash", cash.error.message);
    setDepositsPending(
      ((proofs.data?.items as unknown[] | undefined)?.length ?? 0) +
      ((cash.data?.items as unknown[] | undefined)?.length ?? 0),
    );
  };

  useEffect(() => {
    setLoading(true);
    Promise.all([loadRefunds(), loadEvents(), loadChargebacks(), loadDepositCounts()]).then(() => setLoading(false));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  useEffect(() => { loadEvents(); }, [days]);

  const markProcessing = async (r: Refund) => {
    setBusyId(r.id);
    const { data } = await supabase.rpc("admin_process_manual_refund", { p_refund_id: r.id, p_action: "processing" });
    setBusyId(null);
    if ((data as any)?.ok === false) { window.alert((data as any)?.error ?? "No se pudo procesar."); return; }
    loadRefunds();
  };

  const openSend = (r: Refund) => { setSendModal(r); setReference(""); setReceiptFile(null); };

  // Bloquear / desbloquear al cliente del contracargo (sql/680).
  const toggleClientBlock = async (c: Chargeback) => {
    if (!c.client_id) return;
    const nombre = c.client_name ?? "este cliente";
    if (c.client_blocked) {
      if (!window.confirm(`¿Desbloquear a ${nombre}? Volverá a poder reservar y pedir Express.`)) return;
    } else {
      if (!window.confirm(`¿Bloquear a ${nombre}? No podrá reservar ni pedir Express hasta que lo liberes.`)) return;
    }
    setBusyId(c.id);
    const { data, error } = await supabase.rpc("admin_set_client_blocked", {
      p_client_id: c.client_id,
      p_blocked: !c.client_blocked,
      p_reason: c.client_blocked ? null : `Contracargo ${c.folio ?? c.id}`,
    });
    setBusyId(null);
    if (error || (data as any)?.ok === false) {
      window.alert((data as any)?.error === "not_admin" ? "No tienes permiso." : (data as any)?.error ?? error?.message ?? "No se pudo cambiar.");
      return;
    }
    loadChargebacks();
  };

  const completeRefund = async () => {
    if (!sendModal) return;
    if (!reference.trim()) { window.alert("Escribe la referencia de la transferencia."); return; }
    setSending(true);
    try {
      let receiptPath: string | null = null;
      if (receiptFile) {
        receiptPath = `${sendModal.client_id}/${sendModal.id}.jpg`;
        const { error: upErr } = await supabase.storage.from("refund-receipts").upload(receiptPath, receiptFile, { contentType: receiptFile.type, upsert: true });
        if (upErr) throw new Error("No se pudo subir el comprobante: " + upErr.message);
      }
      const { data, error } = await supabase.rpc("admin_process_manual_refund", {
        p_refund_id: sendModal.id, p_action: "sent", p_transfer_reference: reference.trim(), p_receipt_path: receiptPath,
      });
      if (error || (data as any)?.ok === false) throw new Error((data as any)?.error ?? error?.message ?? "No se pudo completar.");
      window.alert("Reembolso marcado como enviado — el cliente fue notificado.");
      setSendModal(null); loadRefunds();
    } catch (e: any) {
      window.alert(e?.message ?? "No se pudo completar.");
    } finally {
      setSending(false);
    }
  };

  if (loading) return <Spinner />;

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap gap-2">
        <button onClick={() => setTab("refunds")} className={`rounded-full px-3 py-1.5 text-xs font-medium ${tab === "refunds" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}>
          💸 Reembolsos a clientes{refunds.filter((r) => r.status === "pending").length > 0 ? ` · ${refunds.filter((r) => r.status === "pending").length}` : ""}
        </button>
        <button onClick={() => setTab("events")} className={`rounded-full px-3 py-1.5 text-xs font-medium ${tab === "events" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}>
          📊 Desglose por evento
        </button>
        <button onClick={() => setTab("chargebacks")} className={`rounded-full px-3 py-1.5 text-xs font-medium ${tab === "chargebacks" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}>
          🚨 Contracargos{chargebacks.filter((c) => c.status === "created").length > 0 ? ` · ${chargebacks.filter((c) => c.status === "created").length}` : ""}
        </button>
        <button onClick={() => setTab("deposits")} className={`rounded-full px-3 py-1.5 text-xs font-medium ${tab === "deposits" ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}>
          🧾 Anticipos{depositsPending > 0 ? ` · ${depositsPending}` : ""}
        </button>
      </div>

      {/* sql/773 + sql/775 — vive en su propio componente para no engordar este
          archivo; usa exactamente las mismas RPC que la app. */}
      {tab === "deposits" && <DepositsManager onCount={setDepositsPending} />}

      {tab === "refunds" && (
        refunds.length === 0 ? <EmptyBox icon="💸" text="Sin reembolsos pendientes" /> : (
          <div className="grid gap-3 lg:grid-cols-2">
            {refunds.map((r) => (
              <div key={r.id} className="space-y-2 rounded-2xl border border-brand-border bg-brand-card p-4">
                <div className="flex items-center justify-between">
                  <p className="font-semibold text-white">{r.client_name ?? "Cliente"}</p>
                  <span className={`rounded-full px-2.5 py-1 text-xs font-medium ${r.status === "sent" ? "bg-brand-green/15 text-brand-green" : r.status === "processing" ? "bg-blue-400/15 text-blue-400" : "bg-yellow-400/15 text-yellow-400"}`}>
                    {r.status === "sent" ? "Enviado" : r.status === "processing" ? "En proceso" : "Pendiente"}
                  </span>
                </div>
                {r.folio && <p className="text-xs text-brand-muted">Folio {r.folio}</p>}
                <p className="text-lg font-bold text-brand-green">{money(r.amount, r.currency)}</p>
                <p className="text-xs text-brand-muted">📞 {r.client_phone ?? "—"} · {[r.city, r.state, r.country].filter(Boolean).join(", ")}</p>
                {r.clabe && (
                  <div className="rounded-lg bg-brand-bg p-2.5 text-xs">
                    <p className="text-white">{r.account_holder ?? "—"}</p>
                    <p className="text-brand-muted">{r.bank_name ?? "—"} · CLABE {r.clabe}</p>
                  </div>
                )}
                {r.due_date && <p className="text-[11px] text-brand-muted">Vence: {new Date(r.due_date).toLocaleDateString("es-MX")}</p>}
                {r.api_error && <p className="rounded-lg bg-red-500/10 px-2.5 py-1.5 text-xs text-red-400">⚠️ {r.api_error}</p>}
                {r.status !== "sent" && (
                  <div className="flex gap-2 pt-1">
                    {r.status === "pending" && (
                      <button onClick={() => markProcessing(r)} disabled={busyId === r.id} className="rounded-lg border border-blue-400 px-3 py-1.5 text-xs font-medium text-blue-400 disabled:opacity-50">
                        {busyId === r.id ? "…" : "Marcar en proceso"}
                      </button>
                    )}
                    <button onClick={() => openSend(r)} className="rounded-lg bg-brand-green px-3 py-1.5 text-xs font-bold text-black">
                      Marcar como enviado
                    </button>
                  </div>
                )}
              </div>
            ))}
          </div>
        )
      )}

      {tab === "events" && (
        <div className="space-y-3">
          <div className="flex flex-wrap gap-2">
            {[7, 30, 90].map((d) => (
              <button key={d} onClick={() => setDays(d)} className={`rounded-full px-3 py-1.5 text-xs font-medium ${days === d ? "bg-brand-green text-black" : "border border-brand-border text-brand-muted"}`}>
                Últimos {d}d
              </button>
            ))}
          </div>
          {events.length === 0 ? <EmptyBox icon="📊" text="Sin eventos en este rango" /> : (
            <div className="overflow-x-auto rounded-2xl border border-brand-border bg-brand-card">
              <table className="w-full text-sm">
                <thead>
                  <tr className="border-b border-brand-border text-left text-xs uppercase tracking-wide text-brand-muted">
                    <th className="px-4 py-3">Grupo</th>
                    <th className="px-4 py-3">Fecha</th>
                    <th className="px-4 py-3">Total</th>
                    <th className="px-4 py-3">Comisión</th>
                    <th className="px-4 py-3">Fees</th>
                    <th className="px-4 py-3">Ganancia neta</th>
                    <th className="px-4 py-3">Al grupo</th>
                  </tr>
                </thead>
                <tbody>
                  {events.map((e) => (
                    <tr key={e.reservation_id} className="border-b border-brand-border last:border-0">
                      <td className="px-4 py-3 font-medium text-white">{e.group_name ?? "—"}</td>
                      <td className="px-4 py-3 text-brand-muted">{new Date(e.event_date).toLocaleDateString("es-MX")}</td>
                      <td className="px-4 py-3 text-white">{money(e.event_total)}</td>
                      <td className="px-4 py-3 text-brand-green">{money(e.platform_fee)}</td>
                      <td className="px-4 py-3 text-red-400">{money((e.stripe_fee ?? 0) + (e.mercadopago_fee ?? 0))}</td>
                      <td className="px-4 py-3 font-semibold text-brand-green">{money(e.net_platform_profit)}</td>
                      <td className="px-4 py-3 text-brand-muted">{money(e.artists_payout)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      {tab === "chargebacks" && (
        chargebacks.length === 0 ? <EmptyBox icon="🚨" text="Sin contracargos" /> : (
          <div className="grid gap-3 lg:grid-cols-2">
            {chargebacks.map((c) => (
              <div key={c.id} className="space-y-2 rounded-2xl border border-brand-border bg-brand-card p-4">
                <div className="flex items-center justify-between">
                  <p className="font-semibold text-white">{c.group_name ?? "Sin reserva asociada"}</p>
                  <span className={`rounded-full px-2.5 py-1 text-xs font-medium ${
                    c.status === "created" ? "bg-yellow-400/15 text-yellow-400"
                    : c.status === "won" ? "bg-brand-green/15 text-brand-green"
                    : c.status === "lost" ? "bg-red-500/15 text-red-400"
                    : "bg-blue-400/15 text-blue-400"
                  }`}>
                    {c.status === "created" ? "Recibido" : c.status === "won" ? "Ganado" : c.status === "lost" ? "Perdido" : c.status}
                  </span>
                </div>
                {c.folio && <p className="text-xs text-brand-muted">Folio {c.folio}</p>}
                <p className="text-lg font-bold text-red-400">{money(c.amount, c.currency)}</p>
                {c.wallet_reversed > 0 && (
                  <p className="text-xs text-brand-muted">Se ajustó al grupo: {money(c.wallet_reversed, c.currency)}</p>
                )}
                <p className="text-xs text-brand-muted">
                  {c.event_cancelled ? "❌ Evento cancelado" : "⚠️ Evento ya había pasado — solo se ajustó el saldo"}
                  {c.event_date ? ` · ${new Date(c.event_date).toLocaleDateString("es-MX")}` : ""}
                </p>
                {c.reason && <p className="text-[11px] text-brand-muted">Motivo (Stripe): {c.reason}</p>}
                <p className="text-[11px] text-brand-muted">{new Date(c.created_at).toLocaleString("es-MX")} · {c.country}</p>

                {c.client_id && (
                  <div className="mt-2 flex items-center justify-between gap-2 rounded-xl border border-brand-border bg-brand-card2 px-3 py-2">
                    <div className="min-w-0">
                      <p className="truncate text-xs font-medium text-white">{c.client_name ?? "Cliente"}</p>
                      <p className="text-[11px] text-brand-muted">
                        {c.client_blocked ? "🔒 Bloqueado — no puede reservar" : "✅ Activo — puede reservar"}
                      </p>
                    </div>
                    <button
                      onClick={() => toggleClientBlock(c)}
                      disabled={busyId === c.id}
                      className={`shrink-0 rounded-lg px-3 py-1.5 text-xs font-bold disabled:opacity-50 ${
                        c.client_blocked ? "bg-brand-green text-black" : "border border-red-500/40 text-red-400"
                      }`}
                    >
                      {busyId === c.id ? "…" : c.client_blocked ? "Desbloquear" : "Bloquear"}
                    </button>
                  </div>
                )}
              </div>
            ))}
          </div>
        )
      )}

      <Modal open={!!sendModal} onClose={() => setSendModal(null)} title="Marcar reembolso como enviado">
        <p className="mb-4 text-xs text-brand-muted">Ya hiciste la transferencia desde tu banco — registra la referencia para avisarle al cliente.</p>
        <label className={labelCls}>Referencia de la transferencia</label>
        <input className={`${inputCls} mb-3`} value={reference} onChange={(e) => setReference(e.target.value)} placeholder="Ej. folio bancario" />
        <label className={labelCls}>Comprobante (opcional)</label>
        <input type="file" accept="image/*" onChange={(e) => setReceiptFile(e.target.files?.[0] ?? null)} className="mb-4 block w-full text-sm text-brand-muted" />
        <div className="flex gap-3">
          <button onClick={() => setSendModal(null)} className="flex-1 rounded-lg border border-brand-border py-2.5 text-sm text-brand-muted">Cancelar</button>
          <button onClick={completeRefund} disabled={sending} className="flex-1 rounded-lg bg-brand-green py-2.5 text-sm font-bold text-black disabled:opacity-50">
            {sending ? "…" : "Confirmar envío"}
          </button>
        </div>
      </Modal>
    </div>
  );
}
