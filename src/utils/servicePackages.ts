import { categoryKeyForGenre, splitGenres, FLAT_RATE_CATEGORIES } from '../constants/providerCategories';
import { validatePublicText } from './textValidation';
import { containsBlockedContact } from './phoneFilter';

export const packageCategories = [...Array.from(FLAT_RATE_CATEGORIES), 'fotografos', 'espectaculo', 'luzSonido'];

export function soundService(genre?: string | null) {
  const parts = splitGenres(genre);
  return parts.length === 1 && categoryKeyForGenre(parts[0]) === 'luzSonido';
}

export function soundExtraIssue(prices: string[]) {
  return prices.some(text => text.trim() && (!/^\d+(?:[.,]\d{1,2})?$/.test(text.trim()) ||
    !Number.isFinite(Number(text.replace(',', '.'))) || Number(text.replace(',', '.')) <= 0))
    ? 'Escribe un precio positivo por extensión o deja la opción vacía.' : '';
}

// The current timer and server reserve 15 break minutes per added hour.
export function soundExtraLimit(freeHours: number) {
  return freeHours >= 2.5 ? 2 : freeHours >= 1.25 ? 1 : 0;
}

export function isPackageBooking(quote: any): boolean {
  return !!(quote?.preset_package_name || Number(quote?.preset_package_price) > 0 ||
    (Array.isArray(quote?.package_options) && quote.package_options.length > 0) ||
    (quote?.category_details?.Paquete && quote.category_details.package_provider === quote.group_id));
}

export function packageCurrency(country?: string | null) {
  const value = country?.trim() ?? '';
  if (/^(us|usa|estados unidos|united states( of america)?)$/i.test(value)) return 'USD';
  if (!value || /^(mx|m[eé]xico)$/i.test(value)) return 'MXN';
  return null;
}

export function offersPackages(genre?: string | null, country?: string | null) {
  const genres = splitGenres(genre);
  return (
    packageCurrency(country) !== null &&
    genres.length > 0 &&
    genres.every(g => packageCategories.includes(categoryKeyForGenre(g) ?? ''))
  );
}

// Store an explicit, human-readable header in the existing public description.
// Never infer a duration from quantities in free text.
const durationHeader = /^Duración del paquete: ([1-9]|1[0-2]) h(?:\n|$)/;
export function readPackageTime(text?: string | null) {
  const value = text ?? '';
  return { hours: durationHeader.exec(value)?.[1] ?? '', includes_text: value.replace(durationHeader, '') };
}

export function packageDescription(pkg: { hours?: string; includes_text: string }) {
  return [pkg.hours && 'Duración del paquete: ' + pkg.hours + ' h', pkg.includes_text.trim()]
    .filter(Boolean).join('\n');
}

// Several services may run concurrently. Do not add their hours together.
// The linked server supports short service packages. Opt out on older servers.
export const packageMinimum = process.env.EXPO_PUBLIC_SHORT_PACKAGES === 'false' ? 3 : 1;
export function validPackageHours(hours: number) {
  return Number.isInteger(hours) && hours >= packageMinimum && hours <= 12;
}

export function packageTimingIssue(items: Array<{ includes_text?: string | null }>) {
  const values = items.map(item => readPackageTime(item.includes_text).hours).filter(Boolean).map(Number);
  if (values.some(h => !validPackageHours(h))) return 'range';
  return new Set(values).size > 1 ? 'different' : null;
}

export function packageHours(items: Array<{ includes_text?: string | null }>) {
  if (packageTimingIssue(items)) return null;
  for (const item of items) {
    const hours = readPackageTime(item.includes_text).hours;
    if (hours) return Number(hours);
  }
  return null;
}

export function packageEnd(start: string, hours: number) {
  const match = /^(\d{1,2}):([0-5]\d)/.exec(start);
  if (!match || Number(match[1]) > 23) return '';
  const end = Number(match[1]) + hours;
  return String(end % 24).padStart(2, '0') + ':' + match[2] + (end >= 24 ? ' (+1)' : '');
}

export function safePackageText(text: string) {
  const normalized = text.normalize('NFKC').replace(/[\u200B-\u200D\uFEFF]/g, '');
  // Chat rejects even "150 personas". Allow quantities with units, while
  // rejecting a phone split across the package name and description.
  const quantities =
    /\b\d{1,4}\s*(?=personas?|invitados?|horas?|hrs?|mesas?|sillas?|piezas?|porciones?|tacos?|vasos?|guests?|people|hours?)/gi;
  return (
    validatePublicText(normalized).valid &&
    (normalized.match(/\d/g) ?? []).length < 10 &&
    !containsBlockedContact(normalized.replace(quantities, ' ')) &&
    !/@/.test(normalized)
  );
}

export function packageError(pkg: { hours?: string; name: string; includes_text: string; price: string }) {
  if (pkg.hours && (!/^[1-9]\d?$/.test(pkg.hours) || !validPackageHours(Number(pkg.hours)))) return 'Indica de ' + packageMinimum + ' a 12 horas completas.';
  if (packageDescription(pkg).length > 300) return 'Acorta la descripción para incluir la duración.';
  if (!pkg.hours && readPackageTime(pkg.includes_text.trim()).hours) return 'Usa el campo de duración.';
  if (!pkg.hours && !pkg.name.trim() && !pkg.includes_text.trim() && !pkg.price.trim()) return '';
  if (!pkg.name.trim()) return 'Escribe el nombre del paquete.';
  if (!safePackageText(pkg.name + ' ' + pkg.includes_text))
    return 'Quita teléfonos, enlaces o datos de contacto.';
  if (pkg.price && (!/^\d{1,8}(\.\d{1,2})?$/.test(pkg.price) || Number(pkg.price) <= 0))
    return 'Usa un precio positivo con hasta dos decimales.';
  return '';
}

export function partyPackageHours(original: number | null, group: string | null,
  choice: {group: string; hours?: number | null} | null | undefined, savedPackage: boolean) {
  if (choice && choice.group === group && choice.hours && validPackageHours(choice.hours)) return choice.hours;
  if (original != null && original < 3 && (choice !== undefined || !savedPackage || !validPackageHours(original))) return null;
  return original;
}

export function packageDetails(
  details: Record<string, string | string[]>,
  groupId: string | null,
  // `names` puede traer VARIOS paquetes del mismo proveedor: el cliente los
  // suma (pedido 2026-12-23). Se guardan unidos con " + " porque `Paquete` se
  // le muestra al proveedor como texto, y asi nada de lo que ya lo lee cambia.
  choice?: { group: string; names: string[] } | { group: string; name: string } | null,
) {
  const next = { ...details };
  if (choice !== undefined) {
    delete next.Paquete;
    delete next.package_provider;
    const names = choice ? ('names' in choice ? choice.names : [choice.name]) : [];
    if (choice && choice.group === groupId && names.length > 0) {
      next.Paquete = names.join(' + ');
      next.package_provider = choice.group;
    }
  }
  if (!groupId || next.package_provider !== groupId) {
    delete next.Paquete;
    delete next.package_provider;
  }
  return next;
}
