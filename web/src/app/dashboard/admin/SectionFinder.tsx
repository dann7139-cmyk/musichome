"use client";

import { useEffect, useRef, useState } from "react";
import SectionIcon from "@/components/admin/SectionIcon";
import styles from "./AdminDesk.module.css";

export const descriptions = {
  overview: "Revisa la actividad de hoy, las reservas y las tareas que requieren atención.",
  calendar: "Busca eventos por fecha, cliente o ciudad y consulta las contrataciones de cada evento.",
  ops: "Gestiona verificaciones, solicitudes de proveedores, retiros y cotizaciones de conserjería.",
  stats: "Consulta las tendencias de actividad y el rendimiento de la plataforma.",
  ads: "Revisa los anuncios y las campañas pendientes de aprobación.",
  groups: "Encuentra proveedores y consulta sus perfiles y su estado de verificación.",
  users: "Busca las cuentas registradas y consulta sus roles.",
  reservations: "Consulta las últimas contrataciones por proveedor, cliente, fecha y estado.",
  media: "Revisa las fotos y los videos publicados por los proveedores.",
  map: "Localiza proveedores por zona y consulta su distribución en el mapa.",
  talents: "Consulta perfiles de talento y oportunidades de trabajo.",
  reports: "Compara la actividad de eventos por país y periodo.",
  finances: "Consulta la información financiera, los pagos y los anticipos.",
};
type Key = keyof typeof descriptions;
type Item = { key: Key; label: string; badge?: number };
const normalize = (v: string) => v.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase();

export default function SectionFinder({ tabs, go }: { tabs: Item[]; go: (key: Key) => void }) {
  const modal = useRef<HTMLDialogElement>(null);
  const input = useRef<HTMLInputElement>(null);
  const [text, setText] = useState("");
  function show() {
    setText("");
    modal.current?.showModal();
    input.current?.focus();
  }
  useEffect(() => {
    function shortcut(e: KeyboardEvent) {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k" && !e.altKey) {
        e.preventDefault();
        show();
      }
    }
    window.addEventListener("keydown", shortcut);
    return () => window.removeEventListener("keydown", shortcut);
  }, []);
  const words = normalize(text.trim()).split(/\s+/);
  const results = tabs.filter(t => words.every(w => normalize(t.label + " " + descriptions[t.key]).includes(w)))
    .sort((a, b) => Number(normalize(b.label).includes(normalize(text.trim()))) -
      Number(normalize(a.label).includes(normalize(text.trim()))));
  function choose(key: Key) {
    modal.current?.close();
    go(key);
  }
  return <>
    <button type="button" className={styles.find} onClick={show} aria-haspopup="dialog">
      <SectionIcon name="search" /> Buscar sección <kbd>Ctrl K</kbd>
    </button>
    <dialog ref={modal} className={styles.modal} aria-label="Buscar sección" onClick={e => {
      if (e.target === modal.current) modal.current.close();
    }}>
      <div>
        <div className="flex items-center gap-3 border-b border-brand-border px-4">
          <SectionIcon name="search"/>
          <input ref={input} aria-label="Buscar sección" placeholder="Buscar sección o tarea" className="h-14 min-w-0 flex-1 bg-transparent"
            value={text} onChange={e => setText(e.target.value)}
            onKeyDown={e => { if (e.key === "Enter" && results.length) choose(results[0].key); }}/>
          <button className="h-11 w-11 text-xl" aria-label="Cerrar" onClick={() => modal.current?.close()}>×</button>
        </div>
        <div className="max-h-[55vh] overflow-y-auto p-2">
          {!results.length && <p className="p-4 text-sm">Sin resultados. Prueba con otra palabra.</p>}
          {results.map(t => <button key={t.key} onClick={() => choose(t.key)}
            className="flex w-full items-center gap-4 rounded-xl p-3 text-left hover:bg-brand-card2 focus:bg-brand-card2">
            <SectionIcon name={t.key}/>
            <span className="flex-1 text-sm font-semibold">{t.label}
              <span className="mt-1 block text-xs font-normal text-brand-muted">{descriptions[t.key]}</span>
            </span>
          </button>)}
        </div>
      </div>
    </dialog>
  </>;
}
