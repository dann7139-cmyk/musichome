export function quoteEntryIssue(form: {
  price: string; travel: string; extra: string[]; flat: boolean; boxedIn: boolean;
  arrival?: string; notesWarning: boolean; members: string[];
}) {
  const {price, travel, extra, flat, boxedIn, arrival, notesWarning, members} = form;
  if (!price.trim()) return flat ? 'Escribe el precio total del servicio.' : 'Escribe tu precio por hora.';
  const required = !flat && !boxedIn;
  if ([price, travel, ...members, ...(required ? extra : [])].some(text =>
    text && (!/^\d+(?:\.\d{0,2})?$/.test(text) || !Number.isFinite(Number(text)))))
    return 'Revisa los importes. Usa hasta dos decimales y escribe los miles sin separadores.';
  if (!(Number(price) > 0)) return 'El precio debe ser mayor que cero.';
  if (arrival !== undefined && !arrival) return 'Selecciona la hora de llegada.';
  if (notesWarning) return 'Retira los datos de contacto de las notas.';
  if (required && extra.some(text => !text.trim())) return 'Completa los tres precios de horas extra.';
  return '';
}

export function addressReady(address: string, city: string, state: string) {
  return address.trim().length >= 3 && !!city.trim() && !!state.trim();
}
