import { categoryKeyForGenre, PROVIDER_CATEGORIES } from '../constants/providerCategories';

export type RoutePoint = { latitude: number; longitude: number };

export function serviceSymbol(genre?: string | null) {
  const value = genre?.trim() || '';
  if (/barra de mixología/i.test(value)) return 'drink';
  if (/café|postres/i.test(value)) return 'cake';
  if (/brincolines|inflables/i.test(value)) return 'party';
  if (/mesas|sillas/i.test(value)) return 'chair';
  if (/sonido|iluminación/i.test(value)) return 'speaker';
  if (/banda|tambora/i.test(value)) return 'drum';
  if (/mariachi|norteño|sierreño|rock/i.test(value)) return 'guitar';
  const category = PROVIDER_CATEGORIES.find(c => c.key === value)?.key ?? categoryKeyForGenre(value);
  switch (category) {
    case 'comida': return 'food';
    case 'renta': return 'truck';
    case 'luzSonido': return 'speaker';
    case 'fotografos': return 'camera';
    case 'terraza': return 'venue';
    case 'dj': return 'dj';
    case 'espectaculo': return 'party';
    case 'mc': case 'solista': case 'comediante': return 'mic';
    case 'grupo': return 'music';
    default: return 'service';
  }
}

// All paths are stored provider first. Only reverse the visual interpolation.
//
// La onda es triangular (sube y baja), no diente de sierra: con diente de
// sierra, al llegar al final se reinicia DE GOLPE al punto de partida, y ese
// brinco instantáneo (mucho más visible que el avance lento) se lee como "va
// al revés, hacia el proveedor" aunque el tramo lento sí vaya bien. Con onda
// triangular nunca hay brinco: avanza proveedor→cliente y regresa despacio,
// sin ningún salto. Confirmado en el celular 2026-12-21.
export function routePosition(route: readonly RoutePoint[], phase: number, client = false) {
  if (route.length < 2) return null;
  const t = phase - Math.floor(phase);
  const tri = t < 0.5 ? t * 2 : 2 - t * 2;
  const progress = 0.12 + 0.76 * tri;
  const index = (client ? 1 - progress : progress) * (route.length - 1);
  const i = Math.floor(index);
  const a = route[i], b = route[i + 1];
  return {latitude: a.latitude + (index - i) * (b.latitude - a.latitude),
    longitude: a.longitude + (index - i) * (b.longitude - a.longitude)};
}

// A common grid across screens avoids exposing the pin via a reversible id offset.
export function eventZone(latitude: number, longitude: number) {
  const grid = (value: number) => (Math.floor(value * 300) + 0.5) / 300;
  return {latitude: grid(latitude), longitude: grid(longitude)};
}
