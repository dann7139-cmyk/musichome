type DateFields = {event_time?: string | null};

function clockMinutes(time?: string | null) {
  const match = /^(\d{1,2}):([0-5]\d)(?::[0-5]\d(?:\.\d+)?)?$/.exec(time?.trim() ?? '');
  if (!match || +match[1] > 23) return null;
  return +match[1] * 60 + +match[2];
}

export function byStartTime(a: DateFields, b: DateFields) {
  return (clockMinutes(a.event_time) ?? 1440) - (clockMinutes(b.event_time) ?? 1440);
}

export function eventSchedule(date?: string, time?: string | null, hours?: number | string | null) {
  const minutes = clockMinutes(time);
  const day = date && /^\d{4}-\d{2}-\d{2}$/.test(date) ? new Date(date + 'T12:00:00') : null;
  const dateText = day && Number.isFinite(day.getTime())
    ? day.toLocaleDateString('es-MX', {weekday:'short', day:'numeric', month:'short', year:'numeric'}).replace(/\./g, '')
    : 'Fecha por confirmar';
  const start = minutes == null ? 'Hora por confirmar'
    : `${Math.floor(minutes / 60) % 12 || 12}:${String(minutes % 60).padStart(2, '0')} ${minutes < 720 ? 'AM' : 'PM'}`;
  const duration = Number(hours);
  return {date: dateText[0].toUpperCase() + dateText.slice(1), start,
    duration: Number.isFinite(duration) && duration > 0 ? duration + ' h' : null};
}

export function eventKind(value?: string | null) {
  const text = value?.trim().replace(/_/g,' ').replace(/\s+/g,' ');
  if (!text) return null;
  const names: Record<string,string> = {cumpleanos:'Cumpleaños', xv:'XV años', xv_anos:'XV años',
    graduacion:'Graduación', reunion:'Reunión', bautizo:'Bautizo', otro:'Evento'};
  return names[text.toLowerCase().replace(/ /g,'_')] ?? text.charAt(0).toUpperCase() + text.slice(1);
}

export function paymentCaption(status?: string | null) {
  if (status === 'deposit_paid') return 'Anticipo confirmado';
  if (status === 'deposit_pending') return 'Transferencia en revisión';
  if (status === 'paid' || status === 'fully_paid') return 'Pago confirmado';
  return null;
}
