// ARCHIVO GENERADO — NO EDITAR A MANO.
// Fuente canonica: shared/useAdminCalendar.ts
// Regenerar con:   npm run sync:shared   (desde web/)
// El porque de la copia esta en web/scripts/sync-shared.mjs

import { useCallback, useEffect, useMemo, useState } from 'react';
import { calendarView, dateKey, loadMonth, moveMonth, type Filters } from './adminCalendar';

export function useCalendarRead<T>(read: (signal: AbortSignal) => Promise<T>, enabled: boolean, account?: string) {
  const [revision, setRevision] = useState(0);
  const [result, setResult] = useState<{ read: typeof read; revision: number; account?: string; value?: T; error?: boolean }>();
  useEffect(() => {
    setResult(undefined);
    if (!enabled) return;
    const controller = new AbortController();
    const { signal } = controller;
    read(signal).then(value => {
      if (!signal.aborted) setResult({ read, revision, account, value });
    }).catch(() => {
      if (!signal.aborted) {
        setResult({ read, revision, account, error: true });
        controller.abort();
      }
    });
    return () => controller.abort();
  }, [read, revision, enabled, account]);
  const current = enabled && result?.read === read && result.revision === revision && result.account === account ? result : undefined;
  return { value: current?.value, failed: !!current?.error, loading: !current,
    refresh: () => setRevision(n => n + 1) };
}
export function useAdminCalendar(db: Parameters<typeof loadMonth>[0], enabled: boolean, account?: string) {
  const [today, setToday] = useState(() => dateKey(new Date()));
  const [selected, select] = useState(today);
  const [filters, setFilters] = useState<Filters>({});
  const month = selected.slice(0, 7);
  useEffect(() => {
    if (!enabled) return;
    let timer: ReturnType<typeof setTimeout>;
    function tick() {
      const now = new Date();
      setToday(dateKey(now));
      timer = setTimeout(tick, new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1).getTime() - now.getTime());
    }
    tick();
    return () => clearTimeout(timer);
  }, [enabled]);
  const read = useCallback((signal: AbortSignal) => loadMonth(db, month, signal), [db, month]);
  const query = useCalendarRead(read, enabled, account);
  const view = useMemo(() => calendarView(query.value ?? [], filters, today), [query.value, filters, today]);
  return { ...query, ...view, today, selected, select, month, filters, setFilters,
    goToday: () => select(dateKey(new Date())), changeMonth: (n: number) => select(moveMonth(month, n)) };
}
