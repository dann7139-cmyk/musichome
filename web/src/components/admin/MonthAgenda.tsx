"use client";

import { useMemo, useState } from "react";
import { calendarView, civilDate, entryTitle, fieldLabel, providerCount, type CalendarEntry, type Translate } from "@/shared/adminCalendar";
import type { useAdminCalendar } from "@/shared/useAdminCalendar";
import styles from "./MonthAgenda.module.css";

type Metric = "month" | "upcoming" | "confirmed" | "pending" | "legacy";
type Props = {
  cal: ReturnType<typeof useAdminCalendar>;
  locale: string;
  tr: Translate;
  open: (entry: CalendarEntry) => void;
};

const normalize = (text: string) => text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();

export default function MonthAgenda({ cal, locale, tr, open }: Props) {
  const en = locale === "en-US";
  const [metric, setMetric] = useState<Metric | null>(null);
  const [search, setSearch] = useState("");
  const [booking, setBooking] = useState("");
  const [payment, setPayment] = useState("");
  const [scope, setScope] = useState("");
  const [limit, setLimit] = useState(15);
  const { days, totals, today } = cal;
  const metrics: Metric[] = ["month", "upcoming", "confirmed", "pending"];
  if (totals.legacy) metrics.push("legacy");
  const query = normalize(search.trim());
  const entries = useMemo(() => Object.keys(days).sort().flatMap(day => days[day]), [days]);
  const options = useMemo(() => {
    const contracts = entries.flatMap(e => e.bookings);
    const distinct = (field: "status" | "payment_status") =>
      Array.from(new Set(contracts.map(b => b[field]).filter((v): v is string => !!v))).sort();
    return { booking: distinct("status"), payment: distinct("payment_status") };
  }, [entries]);
  const expanded = !!(metric || query || booking || payment || scope);
  const rows = useMemo(() => {
    if (!expanded) return [];
    return entries.filter(e => {
      if (scope === "day" && e.date !== cal.selected) return false;
      if (scope === "time" && e.time?.trim()) return false;
      if (scope === "city" && e.city?.trim()) return false;
      if (scope === "multi" && providerCount(e) < 2) return false;
      // Both conditions must describe the same contract in a multi-provider event.
      if ((booking || payment) && !e.bookings.some(b =>
        (!booking || b.status === booking) && (!payment || b.payment_status === payment))) return false;
      // Reuse the shared definition, including events with mixed booking states.
      if (metric && !calendarView([e], {}, today).totals[metric]) return false;
      return !query || normalize([entryTitle(e, tr), e.client, e.city, e.region, e.date,
        e.type && fieldLabel("type", e.type, tr)].join(" ")).includes(query);
    });
  }, [entries, today, metric, query, expanded, tr, booking, payment, scope, cal.selected]);
  const placeholder = en ? "Search events, clients or cities" : "Buscar evento, cliente o ciudad";
  const jump = en ? "Go to date" : "Ir a fecha";
  const close = () => {
    setSearch(""); setMetric(null); setLimit(15);
    setBooking(""); setPayment(""); setScope("");
  };

  return <section className={styles.agenda} aria-label={en ? "Monthly agenda" : "Agenda mensual"}>
    <div className={styles.metrics}>
      {metrics.map(key => <button key={key} type="button" data-metric={key}
        aria-pressed={metric === key} onClick={() => {
          setMetric(metric === key ? null : key);
          setLimit(15);
        }}>
        <span>{tr(key)}</span><strong>{totals[key]}</strong>
      </button>)}
    </div>
    <div className={styles.tools}>
      <label>
        <svg aria-hidden viewBox="0 0 24 24" width="19" height="19" fill="none" stroke="currentColor" strokeWidth="2">
          <circle cx="10" cy="10" r="7"/><path d="m15 15 6 6"/>
        </svg>
        <input type="search" aria-label={placeholder} placeholder={placeholder} value={search}
          onChange={e => { setSearch(e.target.value); setLimit(15); }} />
      </label>
      <label>{jump}<input type="date" min="1900-01-01" max="9999-12-31" value={cal.selected}
        onChange={e => {
          if (e.target.value && e.target.validity.valid) { cal.select(e.target.value); setLimit(15); }
        }} /></label>
    </div>
    <details className={styles.review}>
      <summary>{en ? "Review bookings and payments" : "Revisar reservas y pagos"}
        {(booking || payment || scope) && <span> · {[booking, payment, scope].filter(Boolean).length}</span>}
      </summary>
      <div>
        <label>{en ? "View" : "Vista"}
          <select value={scope} onChange={e => { setScope(e.target.value); setLimit(15); }}>
            <option value="">{en ? "Entire month" : "Todo el mes"}</option>
            <option value="day">{en ? "Selected day" : "Día seleccionado"}</option>
            <option value="multi">{en ? "Multiple providers" : "Varios proveedores"}</option>
            <option value="time">{en ? "Missing start time" : "Sin hora de inicio"}</option>
            <option value="city">{en ? "Missing city" : "Sin ciudad"}</option>
          </select>
        </label>
        {(["booking", "payment"] as const).map(field => <label key={field}>
          {field === "booking" ? (en ? "Booking status" : "Estado de reserva") : (en ? "Payment status" : "Estado de pago")}
          <select value={field === "booking" ? booking : payment} onChange={e => {
            (field === "booking" ? setBooking : setPayment)(e.target.value);
            setLimit(15);
          }}>
            <option value="">{tr("all")}</option>
            {Array.from(new Set([...options[field], field === "booking" ? booking : payment])).filter(Boolean)
              .map(value => <option key={value} value={value}>{fieldLabel(field, value, tr)}</option>)}
          </select>
        </label>)}
      </div>
      <p>{en ? "Filters apply to this list. Both statuses must match the same booking." :
        "Estos filtros solo cambian la lista. Ambos estados deben coincidir en la misma reserva."}</p>
    </details>
    {expanded && <>
      <div className={styles.caption}>
        <span role="status">{metric ? tr(metric) : tr("all")} · {rows.length}</span>
        <button type="button" onClick={close}>{en ? "Close list" : "Cerrar lista"} ×</button>
      </div>
      <div className={styles.results}>
        {!rows.length && <p>{tr("noMatches")}</p>}
        {rows.slice(0, limit).map(e => <button type="button" key={e.kind + e.id} onClick={() => {
          cal.select(e.date);
          open(e);
        }}>
          <time dateTime={e.date}>{civilDate(e.date).toLocaleDateString(locale, { day: "numeric", month: "short" })}
            <small>{e.time?.slice(0, 5)}</small></time>
          <span><b>{entryTitle(e, tr)}</b><small>{[e.client, e.city].filter(Boolean).join(" · ")}</small>
            {Array.from(new Set(e.bookings.filter(b =>
              (!booking || b.status === booking) && (!payment || b.payment_status === payment))
              .map(b => [
                b.status && (en ? "Booking · " : "Reserva · ") + fieldLabel("booking", b.status, tr),
                b.payment_status && (en ? "Payment · " : "Pago · ") + fieldLabel("payment", b.payment_status, tr),
              ].filter(Boolean).join(" / ")))).filter(Boolean).map(pair => <small key={pair}>{pair}</small>)}
          </span>
          <span>{e.status && fieldLabel("status", e.status, tr)}<small>{tr("providers")} · {providerCount(e)}</small></span>
          <span aria-hidden>›</span>
        </button>)}
        {rows.length > limit && <button type="button" onClick={() => setLimit(limit + 15)}>{tr("more")} ({rows.length - limit})</button>}
      </div>
    </>}
  </section>;
}
