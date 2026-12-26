"use client";

/**
 * DepositsManager — anticipos por transferencia en el panel web, con las
 * MISMAS RPC que usa la pestaña "Anticipos" de FinancialScreen.tsx en la app
 * (sql/773 + sql/775). Nada de lógica propia: todo el dinero lo decide el
 * servidor.
 *
 * Tres bloques, en el orden en que se usan:
 *   3. Tu cuenta para recibir anticipos. Mientras esté incompleta, el cliente
 *      no ve siquiera la opción de pagar por transferencia.
 *   1. Comprobantes por revisar, con el desglose de cuánto te quedas y cuánto
 *      le das al proveedor. Ese desglose SOLO lo ve el admin.
 *   2. Efectivo del evento: quién lo cobra y el registro del cobro.
 *
 * MODELO, porque de aquí sale todo lo demás: la comisión se cobra COMPLETA del
 * anticipo, así que lo que se cobre en el evento es ÍNTEGRO del proveedor y el
 * proveedor nunca queda debiendo comisión.
 */

import { useCallback, useEffect, useRef, useState } from "react";
import { depositDate, depositLimit, depositPage, proofWarnings, recentCashFirst, reviewSummary } from "@/shared/adminDeposits";
import FieldTeam from "@/components/FieldTeam";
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
  transfer_discount?: number; original_total?: number;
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

export default function DepositsManager({ onCount }: { onCount: (count: number) => void }) {
  const [showCash, setShowCash] = useState(false);
  const [query, setQuery] = useState("");
  const [pageNumber, setPageNumber] = useState(1);
  const queueRef = useRef<HTMLElement>(null);
  const changePage = (next: number) => {
    setPageNumber(next);
    queueRef.current?.scrollIntoView({ block: "start" });
  };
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
  const [recentCash, setRecentCash] = useState<string | null>(null);
  const [reviewNotice, setReviewNotice] = useState("");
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
      supabase.rpc("admin_get_pending_deposit_proofs", { p_limit: depositLimit }),
      supabase.rpc("admin_get_pending_cash_collections", { p_limit: depositLimit }),
    ]);
    if ((b.data as { ok?: boolean })?.ok) setBank(b.data as BankInfo);
    if ((p.data as { ok?: boolean })?.ok) setProofs(((p.data as { items?: Proof[] }).items) ?? []);
    const items = (c.data as { ok?: boolean })?.ok ? (c.data as { items?: CashItem[] }).items ?? [] : null;
    if (items) setCash(items);
    setLoading(false);
    return items;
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
      setRecentCash(null);
      setReviewNotice("");
      const items = await load().catch(() => null);
      if (decision === "approve") {
        const result = data as { remaining?: number; platform_credited?: number; group_credited?: number };
        const details = [
          "Anticipo aprobado.",
          result.platform_credited != null && "Daricefy conserva " + money(result.platform_credited, proofModal.currency) + ".",
          result.group_credited != null && "Del anticipo, al proveedor le corresponden " + money(result.group_credited, proofModal.currency) + ".",
        ];
        if (result.remaining != null && Number(result.remaining) === 0) {
          details.push("El cliente ya no debe nada.");
        } else if (items?.some(it => it.reservation_id === proofModal.reservation_id && it.restante > 0)) {
          setRecentCash(proofModal.reservation_id);
          setQuery("");
          setShowCash(true);
          details.push("Elige quién cobra el saldo en la reserva destacada.");
        } else {
          details.push("Actualiza Efectivo para consultar el saldo pendiente.");
        }
        setReviewNotice(details.filter(Boolean).join(" "));
        changePage(1);
      } else if (!items) {
        setReviewNotice("Comprobante rechazado. Actualiza la lista de pendientes.");
      }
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

  useEffect(() => {
    if (!loading) onCount(proofs.length + cash.length);
  }, [onCount, loading, proofs.length, cash.length]);

  if (loading) return <Spinner />;
  const proofPage = depositPage(proofs, query, pageNumber);
  const summary = proofModal ? reviewSummary(proofModal, verificado) : null;
  const cashPage = depositPage(recentCashFirst(cash, recentCash), query, pageNumber);
  const page = showCash ? cashPage : proofPage;
  const count = showCash ? cash.length : proofs.length;

  return (
    <div className="space-y-6">
      <section ref={queueRef} className="min-w-0 scroll-mt-24 space-y-3">
        <div className="grid grid-cols-2 gap-1 rounded-xl border border-brand-border bg-brand-card p-1">
          {[false, true].map(isCash => (
            <button key={String(isCash)} aria-pressed={isCash === showCash}
              onClick={() => { setRecentCash(null); setReviewNotice(""); setShowCash(isCash); setPageNumber(1); setQuery(""); }}
              className={`min-h-11 rounded-lg px-2 text-sm font-semibold ${isCash === showCash ? "bg-brand-green/10 text-brand-green" : "text-brand-muted hover:text-white"}`}>
              {isCash ? "Efectivo" : "Por revisar"} · {isCash ? cash.length : proofs.length}
            </button>
          ))}
        </div>
        {reviewNotice && <p role="status" className="rounded-xl bg-brand-green/10 p-3 text-sm text-white">{reviewNotice}</p>}
        <p className="text-sm text-brand-muted">{showCash
          ? "Elige quién cobrará el efectivo del proveedor. Registra el cobro al terminar el evento."
          : "Comprobantes pendientes de verificación bancaria."}</p>
        {count > 0 && (
          <input type="search" aria-label="Buscar pendientes" className={inputCls} value={query}
            placeholder={showCash ? "Cliente, proveedor o fecha" : "Cliente, proveedor, folio o fecha"}
            onChange={event => { setQuery(event.target.value); setPageNumber(1); }} />
        )}
        {count >= depositLimit && <p className="text-xs text-brand-muted">Se muestran los primeros {depositLimit} pendientes. Actualiza después de revisarlos.</p>}
        {page.count === 0 ? (
          <EmptyBox icon="🧾" text={count ? "Sin coincidencias" : showCash ? "Sin efectivo pendiente por cobrar" : "Sin comprobantes por revisar"} />
        ) : !showCash ? (
          <div className="divide-y divide-brand-border overflow-hidden rounded-2xl border border-brand-border bg-brand-card">
            {proofPage.rows.map(d => (
              <button key={d.proof_id}
                onClick={() => { setProofModal(d); setVerificado(String(d.declared_amount)); setNota(""); }}
                className="flex w-full items-center gap-3 px-3 py-3 text-left hover:bg-brand-green/5 sm:px-4">
                <span className="grid min-w-0 flex-1 gap-1 sm:grid-cols-2 sm:items-center">
                  <span className="min-w-0">
                    <span className="block truncate text-sm font-semibold text-white">{d.client_name || "Cliente"}</span>
                    <span className="block truncate text-xs text-brand-muted">{d.group_name || "Proveedor"}</span>
                  </span>
                  <span className="break-words text-xs text-brand-muted">
                    {depositDate(d.event_date)}{d.folio && " · " + d.folio}
                    {proofWarnings(d).length > 0 && <span className="block text-yellow-400">Con observaciones</span>}
                  </span>
                </span>
                <span className="shrink-0 rounded-lg bg-brand-green/10 px-3 py-2 text-xs font-semibold text-brand-green">Revisar</span>
              </button>
            ))}
          </div>
        ) : (
          <div className="grid gap-3 lg:grid-cols-2">
            {cashPage.rows.map((it) => (
              <div key={it.reservation_id} className={`min-w-0 space-y-2 rounded-2xl border bg-brand-card p-4 ${recentCash === it.reservation_id ? "border-brand-green" : "border-brand-border"}`}>
                {recentCash === it.reservation_id && <p className="text-xs font-semibold text-brand-green">Anticipo aprobado</p>}
                <div className="flex items-center justify-between">
                  <p className="font-semibold text-white">{it.group_name ?? "Proveedor"}</p>
                  <span className="text-xs text-brand-muted">{depositDate(it.event_date)}</span>
                </div>
                <p className="text-xs text-brand-muted">{it.client_name ?? "Cliente"}</p>
                <p className="text-lg font-bold text-brand-green">Falta cobrar · {money(it.restante, it.currency)}</p>
                <p className="text-xs text-brand-muted">{it.collector === "admin"
                  ? "Cobra Daricefy. Entrega todo el efectivo al proveedor."
                  : "El proveedor cobra el saldo y se queda con todo el efectivo."}</p>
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
                    onClick={() => {
                      if (it.collector !== "admin" || window.confirm("¿Vas a cobrar personalmente? Si hay un trabajador asignado, perderá el encargo.")) {
                        void marcarCobrador(it, "admin");
                      }
                    }}
                    disabled={busyId === it.reservation_id}
                    className={`flex-1 rounded-lg px-3 py-1.5 text-xs font-medium disabled:opacity-50 ${it.collector === "admin" ? "bg-brand-green/10 text-brand-green" : "border border-brand-border text-brand-muted"}`}
                  >
                    Voy yo
                  </button>
                </div>

                <FieldTeam mode="cash" revision={it} key={it.collector} reservation={it.reservation_id}
                  refresh={async () => { await load(); }} />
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
        {page.pages > 1 && (
          <div className="flex items-center justify-between text-sm">
            <button disabled={page.page === 1} onClick={() => changePage(page.page - 1)} className="py-3 text-brand-green disabled:opacity-40">Anterior</button>
            <span className="text-brand-muted">{page.page} / {page.pages}</span>
            <button disabled={page.page === page.pages} onClick={() => changePage(page.page + 1)} className="py-3 text-brand-green disabled:opacity-40">Siguiente</button>
          </div>
        )}
      </section>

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
        {proofModal && summary && (
          <>
            <div className="mb-3 space-y-1.5 break-words text-sm text-brand-muted">
              <div className="flex items-start justify-between gap-2">
                <p className="min-w-0 font-semibold text-white">{proofModal.client_name || "Cliente"} · {proofModal.group_name || "Proveedor"}</p>
                <button type="button" disabled={revSaving} onClick={() => setProofModal(null)}
                  className="shrink-0 rounded-lg border border-brand-border px-3 py-2 text-xs font-medium text-white">
                  Cerrar
                </button>
              </div>
              <p>Evento · {depositDate(proofModal.event_date)}</p>
              <div className="space-y-2 rounded-xl bg-brand-bg p-3">
                {summary.event.map(([label, value], index) => (
                  <div key={label} className="flex flex-wrap justify-between gap-1">
                    <span>{label}</span>
                    <strong className={index === 2 ? "text-brand-green" : "text-white"}>{value}</strong>
                  </div>
                ))}
                {summary.warning && <p className="text-xs text-yellow-400">{summary.warning}</p>}
                {summary.split.length > 0 && (
                  <>
                    <p className="border-t border-brand-border pt-2 font-semibold text-white">Del anticipo, si lo apruebas</p>
                    {summary.split.map(([label, value]) => (
                      <div key={label} className="flex flex-wrap justify-between gap-1">
                        <span>{label}</span><strong className="text-white">{value}</strong>
                      </div>
                    ))}
                    <p className="text-xs leading-5">{summary.next}</p>
                  </>
                )}
              </div>
              {proofModal.folio && <p className="font-semibold text-brand-green">Concepto · {proofModal.folio}</p>}
              {proofModal.transfer_reference && <p>Rastreo · {proofModal.transfer_reference}</p>}
              <button onClick={() => void verComprobante(proofModal.receipt_path)}
                className="w-full rounded-lg border border-brand-border py-2.5 font-semibold text-brand-green">
                Ver comprobante
              </button>
              {proofWarnings(proofModal).map(msg => <p className="text-xs text-yellow-400" key={msg}>{msg}</p>)}
              <details className="space-y-1 py-1 text-xs">
                <summary className="cursor-pointer py-2 text-sm font-medium text-brand-green">Ver más detalles</summary>
                {proofModal.transferred_at && <p>Transferencia declarada · {depositDate(proofModal.transferred_at)}</p>}
                {proofModal.transfer_discount === 100 && proofModal.original_total != null &&
                  <p>Original {money(proofModal.original_total, proofModal.currency)} · Daricefy cubre $100 MXN si se aprueba.</p>}
                <p>Mínimo · {money(proofModal.minimo_requerido, proofModal.currency)}</p>
                <p>Total del proveedor · {proofModal.ganancia_proveedor == null ? "—" : money(proofModal.ganancia_proveedor, proofModal.currency)}</p>
                {proofModal.client_note && proofModal.client_note !== "daricefy:transfer100" && <p>Nota del cliente · {proofModal.client_note}</p>}
              </details>
              <p className="text-xs">El cliente reportó {money(proofModal.declared_amount, proofModal.currency)}. Comprueba el depósito en tu banco antes de aprobar.</p>
            </div>
            <label className={labelCls}>¿Cuánto recibiste en el banco? *</label>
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
