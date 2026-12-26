type Data = Record<string, unknown>;
export function quoteDestination(role: string | null | undefined, data: Data) {
  const quoteId = typeof data.quote_id === 'string' ? data.quote_id.trim() : '';
  if (role === 'admin' || role === 'admin_ops') {
    if (data.party_followup) return { screen: 'Notifications', params: undefined };
    if (data.screen === 'AdminManagedQuotes') {
      return { screen: 'AdminManagedQuotes', params: {quoteId: quoteId || undefined} };
    }
    return null;
  }
  if (!['client', 'group', 'talent'].includes(role ?? '')) return null;
  if (data.screen === 'PartyResult' && typeof data.event_id === 'string' && data.event_id.trim()) {
    return { screen: 'PartyResult', params: {eventId: data.event_id.trim()} };
  }
  if (data.type === 'quote_received' && !data.party_followup && data.screen !== 'AdminManagedQuotes') {
    return quoteId ? {screen: 'ClientQuoteDetail', params: {quoteId}}
      : {screen: 'ClientReservations', params: undefined};
  }
  return null;
}
