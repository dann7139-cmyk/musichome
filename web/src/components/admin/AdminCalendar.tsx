"use client";

import { useCallback, useState } from "react";
import { supabase } from "@/lib/supabase";
// Copias generadas de los modulos que se comparten con la app movil. La fuente
// canonica vive en la raiz del repositorio; aqui se importan desde dentro de
// web/ porque el despliegue sube solo esta carpeta y un import hacia arriba
// falla en Vercel. Ver web/scripts/sync-shared.mjs.
import i18n from "@/shared/adminCalendarI18n.json";
import { calendarCountries, canChangeCollector, canRegisterCash, civilDate, countryFlag, needsAdminPrice, detailLines, entryLines, entryTitle, fieldLabel, filterKeys, loadDetail, loadTally, monthCells, owedToProvider, providerLines, type CalendarEntry, type Provider, type Translate } from "@/shared/adminCalendar";
import { useAdminCalendar, useCalendarRead } from "@/shared/useAdminCalendar";
import MonthAgenda from "./MonthAgenda";
import { Modal, inputCls, labelCls } from "./ui";

const panel = "rounded-2xl border border-brand-border bg-brand-card p-4 sm:p-5";
const button = "min-h-11 rounded-xl border border-brand-border bg-brand-card2 px-3 py-2 text-sm font-semibold text-brand-text hover:border-brand-green";

function Facts({ rows }: { rows: [string, string][] }) {
  return <dl className="mt-2 space-y-1 text-sm">{rows.map(([label, value], i) =>
    <div key={i} className="flex flex-wrap justify-between gap-x-3">
      <dt className="text-brand-muted">{label}</dt><dd className="break-words text-brand-text">{value}</dd>
    </div>)}</dl>;
}
function DayList({ entries, tr, locale, open }: { entries: CalendarEntry[]; tr: Translate; locale: string; open: (entry: CalendarEntry) => void }) {
  const [limit, setLimit] = useState(25);
  return <div className="space-y-3">{entries.slice(0, limit).map(e => {
    const lines = entryLines(e, tr, locale);
    return <article key={e.kind + e.id} className="rounded-xl border border-brand-border bg-brand-card2 p-4">
      <p className="text-xs font-semibold text-brand-green">{lines.when}</p>
      <h4 className="mt-1 text-lg font-bold">{entryTitle(e, tr)}</h4>
      {(e.name || e.kind === "reservation") && e.type && <p className="text-sm">{fieldLabel("type", e.type, tr)}</p>}
      <Facts rows={lines.facts} /><button className={button + " mt-3"} onClick={() => open(e)}>{tr("detail")} ›</button>
    </article>;
  })}
    {entries.length > limit && <button className={button} onClick={() => setLimit(n => n + 25)}>{tr("more")} ({entries.length - limit})</button>}
  </div>;
}
/**
 * sql/775 + sql/780 — El administrador elige aquí mismo si va él a cobrar el
 * resto en efectivo, sin cruzarse a Finanzas → Anticipos.
 *
 * Es la única escritura de todo el calendario, que por lo demás sigue siendo
 * de lectura. canChangeCollector replica las guardas del RPC para no dibujar
 * un botón que el servidor vaya a rechazar, pero igual se lee la respuesta:
 * entre que se pinta y se pulsa, alguien pudo registrar el cobro desde otra
 * pantalla.
 */
function CollectorPicker({ p, tr, onDone }: { p: Provider; tr: Translate; onDone: () => void }) {
  const [saving, setSaving] = useState(false);
  const [failed, setFailed] = useState<string | null>(null);
  const current = p.deposit?.collector ?? "group";

  const choose = async (collector: "group" | "admin") => {
    if (saving) return;
    setSaving(true);
    setFailed(null);
    const { data, error } = await supabase.rpc("admin_set_remaining_collector", {
      p_reservation_id: p.reservation_id,
      p_collector: collector,
    });
    setSaving(false);
    if (error || !data?.ok) {
      setFailed(String(data?.detalle ?? data?.error ?? error?.message ?? ""));
      return;
    }
    onDone();
  };

  return <div className="mt-3 border-t border-brand-border pt-3">
    <p className="text-xs font-semibold text-brand-muted">{tr("collectorChange")}</p>
    <div className="mt-2 flex gap-2">
      {(["group", "admin"] as const).map(opt => (
        <button
          key={opt}
          type="button"
          disabled={saving}
          aria-pressed={current === opt}
          onClick={() => choose(opt)}
          className={`min-h-11 flex-1 rounded-xl border px-3 py-2 text-sm font-semibold disabled:opacity-50 ${
            current === opt
              ? "border-brand-green bg-brand-green/15 text-brand-green"
              : "border-brand-border bg-brand-card2 text-brand-muted hover:border-brand-green"
          }`}
        >
          {opt === "admin" ? tr("collectorMeGo") : tr("collector.group")}
        </button>
      ))}
    </div>
    {failed && <p role="alert" className="mt-2 text-xs text-red-400">{tr("collectorFailed")} {failed}</p>}
  </div>;
}

/**
 * sql/775 + sql/786 — registrar que el resto en efectivo ya se cobró, aquí
 * mismo. Quién cobró sale del plan ya elegido arriba (collector), que es
 * justo para lo que sirve ese selector.
 */
function RegisterCash({ p, tr, locale, onDone }: { p: Provider; tr: Translate; locale: string; onDone: () => void }) {
  const [saving, setSaving] = useState(false);
  if (!canRegisterCash(p)) return null;
  const d = p.deposit!;
  const monto = Number(d.remaining);
  const quienCobro: "group" | "admin" = d.collector === "admin" ? "admin" : "group";
  const currency = p.booking?.currency_code ?? p.currency_code ?? "";

  const save = async () => {
    if (!window.confirm(`${tr("cashConfirmTitle")} ${monto.toLocaleString(locale)} ${currency}`)) return;
    setSaving(true);
    try {
      const { data, error } = await supabase.rpc("register_event_cash_collection", {
        p_reservation_id: p.reservation_id, p_amount: monto,
        p_collected_by_role: quienCobro, p_note: null,
      });
      if (error || (data as any)?.ok === false) {
        const err = (data as any)?.error ?? error?.message;
        throw new Error(
          err === "already_collected"             ? tr("cashAlready")
          : err === "event_not_finished"          ? tr("cashNotStarted")
          : err === "amount_must_equal_remaining" ? tr("cashAmountMismatch")
          : err === "not_authorized"              ? tr("restricted")
          : err ?? tr("cashFailed"),
        );
      }
      window.alert(tr("cashRegistered"));
      onDone();
    } catch (e: any) {
      window.alert(tr("cashFailed") + " " + (e.message ?? ""));
    } finally {
      setSaving(false);
    }
  };

  return <button type="button" onClick={save} disabled={saving}
    className="mt-2 min-h-11 w-full rounded-xl border-2 border-brand-green bg-brand-green/15 px-3 py-2 text-sm font-bold text-brand-green disabled:opacity-50">
    {saving ? "…" : `💵 ${tr("registerCash")} · ${monto.toLocaleString(locale)} ${currency}`}
  </button>;
}

/**
 * Pedido 2026-12-22: "el calendario es donde me guío mejor" — dar al grupo
 * su parte REAL del anticipo (sql/773 solo la anota en pending_balance, no
 * es la transferencia) sin cruzarse a Finanzas. Mismo RPC y mismo bucket que
 * FinancesManager/AdminOpsPanel ya usan para esto — nada nuevo en el servidor.
 */
function AdvancePayment({ p, tr, locale, onDone }: { p: Provider; tr: Translate; locale: string; onDone: () => void }) {
  const owed = owedToProvider(p);
  const [open, setOpen] = useState(false);
  const [amount, setAmount] = useState(String(owed ?? ""));
  const [file, setFile] = useState<File | null>(null);
  const [saving, setSaving] = useState(false);

  if (!owed || owed <= 0) return null;

  const groupId = p.booking?.group_id ?? "sin-grupo";
  const currency = p.booking?.currency_code ?? p.currency_code ?? "";
  // Ya hubo una entrega: lo que queda ya no es "el anticipo", es el resto.
  const titulo = Number(p.deposit?.transferred_to_group ?? 0) > 0 ? tr("payRest") : tr("giveAdvance");

  const save = async () => {
    const numAmount = parseFloat(amount);
    if (!amount || Number.isNaN(numAmount) || numAmount <= 0) { window.alert(tr("advanceInvalidAmount")); return; }
    if (!file) { window.alert(tr("advanceMissingReceipt")); return; }
    setSaving(true);
    try {
      const receiptPath = `${groupId}/advance_${p.reservation_id}_${Date.now()}.jpg`;
      const { error: upErr } = await supabase.storage.from("refund-receipts")
        .upload(receiptPath, file, { contentType: file.type, upsert: true });
      if (upErr) throw new Error(upErr.message);
      const { data, error } = await supabase.rpc("admin_register_group_payment", {
        p_reservation_id: p.reservation_id, p_amount: numAmount, p_kind: "advance",
        p_receipt_path: receiptPath, p_transferred_at: new Date().toISOString(),
      });
      if (error || (data as any)?.ok === false) {
        // Los códigos del RPC no se le enseñan crudos al administrador.
        const err = (data as any)?.error ?? error?.message;
        throw new Error(
          err === "exceeds_group_earnings"       ? tr("advanceExceeds")
          : err === "insufficient_wallet_bucket" ? tr("advanceAlreadyPaid")
          : err === "payout_status_not_eligible" ? tr("advanceNotEligible")
          : err === "receipt_required"           ? tr("advanceMissingReceipt")
          : err === "not_admin"                  ? tr("restricted")
          : err ?? tr("advanceFailed"),
        );
      }
      window.alert(tr("advanceRegistered"));
      setOpen(false); setFile(null); onDone();
    } catch (e: any) {
      window.alert(tr("advanceFailed") + " " + (e.message ?? ""));
    } finally {
      setSaving(false);
    }
  };

  return <>
    <button type="button" onClick={() => { setAmount(String(owed)); setOpen(true); }}
      className="mt-3 min-h-11 w-full rounded-xl bg-brand-green px-3 py-2 text-sm font-bold text-black">
      💵 {titulo} · {owed.toLocaleString(locale)} {currency}
    </button>
    <Modal open={open} onClose={() => setOpen(false)} title={titulo}>
      <label className={labelCls}>{tr("amount")}</label>
      <input className={`${inputCls} mb-3`} value={amount} onChange={(e) => setAmount(e.target.value)} inputMode="decimal" />
      <label className={labelCls}>{tr("advanceReceipt")}</label>
      <input type="file" accept="image/*" onChange={(e) => setFile(e.target.files?.[0] ?? null)} className="mb-4 block w-full text-sm text-brand-muted" />
      <div className="flex gap-3">
        <button onClick={() => setOpen(false)} className="flex-1 rounded-lg border border-brand-border py-2.5 text-sm text-brand-muted">{tr("cancel")}</button>
        <button onClick={save} disabled={saving} className="flex-1 rounded-lg bg-brand-green py-2.5 text-sm font-bold text-black disabled:opacity-50">
          {saving ? "…" : tr("save")}
        </button>
      </div>
    </Modal>
  </>;
}

/**
 * Conteo de TODA la historia, lo que la vista del mes no puede responder:
 * cuántos eventos van desde el primero, cuántos ya se hicieron y cuántos les
 * faltan por tocar a los proveedores. Se pide solo cuando el resumen está
 * abierto, y no depende del mes que se esté viendo.
 */
function Tally({ today, tr, locale }: { today: string; tr: Translate; locale: string }) {
  const read = useCallback((signal: AbortSignal) => loadTally(supabase, today, signal), [today]);
  const query = useCalendarRead(read, true);
  const v = query.value;
  return <section className="rounded-xl border border-brand-border bg-brand-card p-3">
    <p className="text-xs font-bold text-brand-green">{tr("tallyTitle")}</p>
    {query.loading && <p role="status" className="mt-1 text-sm">{tr("loading")}</p>}
    {query.failed && <p role="alert" className="mt-1 text-sm">
      {tr("error")} <button className={button} onClick={query.refresh}>{tr("retry")}</button>
    </p>}
    {v && <dl className="mt-2 flex flex-wrap gap-x-5 gap-y-1 text-sm">
      {([["tallyTotal", v.total], ["tallyDone", v.done], ["tallyUpcoming", v.upcoming]] as const).map(([k, n]) =>
        <div key={k} className="flex gap-2">
          <dt className="text-brand-muted">{tr(k)}</dt><dd className="font-bold text-brand-text">{n}</dd>
        </div>)}
      {v.firstDate && <div className="flex gap-2">
        <dt className="text-brand-muted">{tr("tallyFirst")}</dt>
        <dd className="text-brand-text">{civilDate(v.firstDate).toLocaleDateString(locale, { day: "numeric", month: "long", year: "numeric" })}</dd>
      </div>}
    </dl>}
  </section>;
}

function Detail({ item, tr, locale, close }: { item: CalendarEntry; tr: Translate; locale: string; close: () => void }) {
  const read = useCallback((signal: AbortSignal) => loadDetail(supabase, item.kind, item.id, signal), [item.kind, item.id]);
  const query = useCalendarRead(read, true);
  const d = query.value;
  const lines = d && detailLines(d, tr, locale);
  return <section className={panel}>
    <button autoFocus className={button} onClick={close}>‹ {tr("back")}</button>
    {query.loading && <p role="status" className="mt-3">{tr("loading")}</p>}
    {query.failed && <div role="alert" className="mt-3">{tr("error")} <button className={button} onClick={query.refresh}>{tr("retry")}</button></div>}
    {d === null && <p>{tr("notFound")}</p>}
    {d && lines && <>
      <h2 className="mt-4 text-xl font-bold">{entryTitle(d.entry, tr)}</h2>
      <p className="text-brand-green">{lines.when}</p>
      {(d.entry.name || d.entry.kind === "reservation") && d.entry.type && <p>{fieldLabel("type", d.entry.type, tr)}</p>}
      {d.address && <p>{d.address}</p>}
      <Facts rows={lines.facts} />
      {d.sound?.needs_review && <p className="my-3 rounded-xl bg-brand-card2 p-3">
        {tr("soundReview")} · {[d.sound.max_needs_sound && tr("equipment." + d.sound.max_needs_sound, d.sound.max_needs_sound), ...(d.sound.requested_by ?? [])].filter(Boolean).join(" · ")}</p>}
      <h3 className="my-4 font-bold">{tr("contractsAndQuotes")} · {d.providers.length}</h3>
      <div className="grid gap-3 md:grid-cols-2">{d.providers.map(p => <article key={p.reservation_id} className={panel}>
        <h4 className="font-semibold">{p.group_name || "—"}</h4>
        {/* Una fiesta se cotiza en lote: hasta que el último servicio no tenga
            precio, el cliente no ve ni un peso. Por eso aquí se marca cuáles
            son de fiesta y cuáles siguen esperando precio (2026-12-22). */}
        {p.party && <p className="text-xs font-semibold text-brand-green">{tr("partyBadge", "🎉 Arma mi fiesta")}</p>}
        <Facts rows={providerLines(p, tr, locale)} />
        {needsAdminPrice(p) && <p className="mt-2 rounded-xl border border-brand-green/25 bg-brand-green/10 p-3 text-xs text-brand-muted">
          {p.party ? tr("partyWaiting", "El cliente no ve ningún precio hasta que todos los servicios coticen.") + " " : ""}
          {tr("setPriceWhere", "Ponle precio en Operación › Cotizaciones que manejo.")}
        </p>}
        {canChangeCollector(p) && <CollectorPicker p={p} tr={tr} onDone={query.refresh} />}
        <AdvancePayment p={p} tr={tr} locale={locale} onDone={query.refresh} />
        <RegisterCash p={p} tr={tr} locale={locale} onDone={query.refresh} />
      </article>)}</div>
    </>}
  </section>;
}

export default function AdminCalendar() {
  const [language, setLanguage] = useState<"es" | "en">("es");
  const tr: Translate = (key, fallback) => {
    let value: unknown = language === "en" ? i18n.en : i18n.es;
    for (const part of key.split(".")) value = (value as Record<string, unknown> | undefined)?.[part];
    return typeof value === "string" ? value : fallback ?? key;
  };
  const locale = language === "en" ? "en-US" : "es-MX";
  const cal = useAdminCalendar(supabase, true);
  const [detail, setDetail] = useState<CalendarEntry | null>(null);
  const [openPanel, setOpenPanel] = useState<"filters" | "summary" | null>(null);
  const rows = cal.days[cal.selected] ?? [];
  const ready = !cal.loading && !cal.failed;
  const activeFilters = Object.values(cal.filters).filter(Boolean).length;
  return <div lang={language} className="space-y-4 text-brand-text">
    <header className="flex flex-wrap items-center justify-between gap-3">
      <h2 className="text-xl font-bold">{tr("headerTitle")}</h2>
      <div className="flex gap-2">
        <select aria-label={tr("language")} className={button} value={language} onChange={e => setLanguage(e.target.value as "en" | "es")}>
          <option value="es">Español</option><option value="en">English</option>
        </select>
        {!detail && <button className={button} onClick={cal.refresh}>{tr("refresh")}</button>}
      </div>
    </header>
    {detail ? <Detail item={detail} tr={tr} locale={locale} close={() => setDetail(null)} /> : <>
      {/* Cambiar de país sin abrir filtros: el mismo calendario, parado en los
          eventos de EE. UU. o Canadá (pedido 2026-12-22). Los tres se muestran
          siempre, aunque ese mes esté vacío allá. */}
      <div className="flex flex-wrap items-center gap-2" role="group" aria-label={tr("country")}>
        <button className={button + (!cal.filters.country ? " border-brand-green text-brand-green" : "")}
          aria-pressed={!cal.filters.country}
          onClick={() => cal.setFilters({ ...cal.filters, country: "" })}>🌎 {tr("all")}</button>
        {calendarCountries.map(c => <button key={c}
          className={button + (cal.filters.country === c ? " border-brand-green text-brand-green" : "")}
          aria-pressed={cal.filters.country === c}
          onClick={() => cal.setFilters({ ...cal.filters, country: c })}>
          {countryFlag[c]} {fieldLabel("country", c, tr)}
        </button>)}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        <button className={button} onClick={cal.goToday}>{tr("today")}</button>
        <button className={button} aria-expanded={openPanel === "filters"} onClick={() => setOpenPanel(openPanel === "filters" ? null : "filters")}>
          {tr("filters")}{activeFilters > 0 && ` (${activeFilters})`}
        </button>
        <button className={button} aria-expanded={openPanel === "summary"} onClick={() => setOpenPanel(openPanel === "summary" ? null : "summary")}>{tr("summary")}</button>
      </div>
      {ready && openPanel !== "summary" && <MonthAgenda key={cal.month} cal={cal} tr={tr} locale={locale} open={setDetail} />}
      {ready && openPanel === "summary" && <dl className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:flex">{(["month","today","upcoming","confirmed","pending","legacy"] as const).map(key =>
        (key !== "legacy" || cal.totals.legacy > 0) && (key !== "today" || cal.month === cal.today.slice(0, 7)) &&
        <div key={key} className="flex-1 rounded-xl border border-brand-border bg-brand-card p-3">
          <dt className="text-xs text-brand-muted">{tr(key)}</dt><dd className="mt-1 text-xl font-bold">{cal.totals[key]}</dd>
        </div>)}</dl>}
      {/* El histórico va en su propio bloque debajo del resumen del mes, para
          que no se confunda un número con el otro: arriba es este mes, aquí es
          desde que existe la plataforma. */}
      {openPanel === "summary" && <Tally today={cal.today} tr={tr} locale={locale} />}
      {openPanel === "filters" && <fieldset className="flex flex-wrap items-end gap-2 rounded-xl border border-brand-border p-3">
        <legend className="px-2 text-sm font-semibold">{tr("filters")}</legend>
        {filterKeys.map(k => <label key={k} className="flex min-w-32 flex-1 flex-col gap-1 text-xs text-brand-muted">
          {tr(k)}<select value={cal.filters[k] || ""} className={button + " w-full"} onChange={e => cal.setFilters({ ...cal.filters, [k]: e.target.value })}>
            <option value="">{tr("all")}</option>
            {Array.from(new Set([...(cal.filters[k] ? [cal.filters[k]!] : []), ...cal.options[k]])).map(v => <option key={v} value={v}>{fieldLabel(k, v, tr)}</option>)}
          </select></label>)}
        <button className={button} disabled={!activeFilters} onClick={() => cal.setFilters({})}>{tr("clear")}</button>
      </fieldset>}
      <div className="grid items-start gap-4 lg:grid-cols-2">
        <section className="min-w-0 rounded-2xl border border-brand-border bg-brand-card px-2 py-4 sm:p-5">
          <div className="mb-4 flex items-center justify-between gap-2">
            <button className={button} aria-label={tr("previous")} onClick={() => cal.changeMonth(-1)}>‹</button>
            <h3 className="text-center text-lg font-bold">{civilDate(cal.month).toLocaleDateString(locale, {month:"long", year:"numeric"})}</h3>
            <button className={button} aria-label={tr("next")} onClick={() => cal.changeMonth(1)}>›</button>
          </div>
          <div className="grid grid-cols-7 gap-x-0.5 gap-y-1 text-center sm:gap-x-1">
            {["sun","mon","tue","wed","thu","fri","sat"].map(d => <span key={d} className="pb-2 text-xs font-semibold text-brand-muted">{tr("daysShort." + d)}</span>)}
            {monthCells(cal.month).map((key, i) => {
              if (!key) return <span key={i} />;
              const list = cal.days[key] ?? [];
              const count = list.filter(e => e.kind === "event").length;
              const legacy = list.length > count;
              return <button key={key} aria-label={[key, ready && (tr("event") + " " + count), legacy && tr("legacy")].filter(Boolean).join(", ")}
                aria-pressed={key === cal.selected} aria-current={key === cal.today ? "date" : undefined}
                className={"relative flex min-h-14 min-w-0 flex-col items-center justify-center gap-0.5 rounded-lg border " +
                  (key === cal.selected ? "border-brand-green bg-brand-green/15" : list.length ? "border-brand-green/40" : "border-transparent")}
                onClick={() => cal.select(key)}>
                {key === cal.today && <span aria-hidden className="absolute right-1.5 top-1.5 h-1 w-1 rounded-full bg-amber-500" />}
                <span className="text-base font-semibold leading-5 tabular-nums">{Number(key.slice(8))}</span>
                <span className="flex min-h-4 items-center">{!!list.length && <span className="rounded-full bg-brand-green/15 px-1.5 text-[10px] font-bold leading-4 text-brand-green">{count || ""}{legacy ? "◇" : ""}</span>}</span>
              </button>;
            })}
          </div>
          {cal.totals.legacy > 0 && <p className="mt-2 text-xs text-brand-muted">{tr("legacyMark")}</p>}
        </section>
        <section className={panel} aria-live="polite">
          <h3 className="mb-3 font-bold capitalize">{civilDate(cal.selected).toLocaleDateString(locale, {weekday:"long", day:"numeric", month:"long"})}</h3>
          {cal.loading && <p role="status">{tr("loading")}</p>}
          {cal.failed && <div role="alert">{tr("error")} <button className={button} onClick={cal.refresh}>{tr("retry")}</button></div>}
          {ready && !rows.length && <p className="text-sm text-brand-muted">{tr(cal.totals.month + cal.totals.legacy ? "emptyDay" : activeFilters ? "noMatches" : "emptyMonth")}</p>}
          <DayList key={cal.selected} entries={rows} tr={tr} locale={locale} open={setDetail} />
        </section>
      </div>
    </>}
  </div>;
}
