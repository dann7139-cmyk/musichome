// El servidor es quien asigna Express. Una solicitud con ventana Express
// no debe reaparecer en el carrusel general al rechazarla o al vencer.
export function generalRequest(row: {express_window_until?: string | null}) {
  return row.express_window_until == null;
}

export function activeDispatch(row: {expires_at?: string | null}, now = Date.now()) {
  return !!row.expires_at && Date.parse(row.expires_at) > now;
}

export function eventRegion(pick: {city: string; municipio: string; estado: string}, city: string, state: string) {
  return {
    city: pick.city.trim() || pick.municipio.trim() || city.trim(),
    state: pick.estado.trim() || state.trim(),
  };
}

export type RequestDispatch = { id: string; request_id: string; expires_at: string };

export function visibleRequests<T extends {id: string; express_window_until?: string | null}>(
  requests: T[], assigned: RequestDispatch[], now = Date.now(),
) {
  const live = new Map(assigned.filter(d => activeDispatch(d, now)).map(d => [d.request_id, d]));
  return requests.flatMap(row => {
    const dispatch = live.get(row.id);
    if (!dispatch && !generalRequest(row)) return [];
    return [{...row, dispatchId: dispatch?.id, dispatchExpiresAt: dispatch?.expires_at}];
  });
}

// Las cotizaciones directas y las solicitudes abiertas usan tablas distintas.
export function requestCards<Q extends {id: string; kind: string}, D extends {id: string; request_id: string}>(
  scheduled: Q[], dispatches: D[], highlight?: string | null,
) {
  const assigned = new Set(dispatches.map(d => d.request_id));
  const cards = [
    ...scheduled.filter(q => q.kind !== 'request' || !assigned.has(q.id))
      .map(item => ({key: item.kind + ':' + item.id, id: item.id, item, dispatch: null})),
    ...dispatches.map(dispatch => ({key: 'express:' + dispatch.id, id: dispatch.request_id, item: null, dispatch})),
  ];
  const index = cards.findIndex(c => c.id === highlight);
  if (index > 0) cards.unshift(...cards.splice(index, 1));
  return cards;
}
