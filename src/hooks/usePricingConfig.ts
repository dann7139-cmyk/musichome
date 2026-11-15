// Lee la configuracion de precio de la BD (tabla `pricing_config`, sql/683).
//
// POR QUE ESTO EXISTE Y NO SON CONSTANTES EN DURO:
// El grupo cotiza escribiendo quotes.total_amount DIRECTO desde JS, sin pasar
// por el servidor (QuoteDetailScreen / ProposeRequestScreen). El concierge
// cotiza por RPC, en SQL. Son dos implementaciones del mismo precio, y si no
// leen el mismo numero se separan.
//
// Con esto, el numero vive en UN solo lugar (la tabla) y las dos lo leen. Mover
// el piso de $250 a $300 es un UPDATE, no una migracion ni una actualizacion
// de la app.
//
// Y lo mas importante: si la tabla todavia no existe (sql/683 sin correr), el
// hook devuelve PRICING_FALLBACK, que es EXACTAMENTE el comportamiento de hoy
// (20% plano, sin piso). Asi la app nunca cobra distinto que el servidor, sin
// importar en que orden se apliquen las cosas.

import { useEffect, useState } from 'react';
import { supabase } from '../config/supabase';
import {
  PRICING_FALLBACK,
  type PricingConfig,
} from '../utils/calculations';

type Cache = Record<string, PricingConfig>;

// Cache a nivel de modulo: se pide una vez por sesion, no una vez por pantalla.
let cache: Cache | null = null;
let enVuelo: Promise<Cache> | null = null;

async function fetchConfig(): Promise<Cache> {
  const { data, error } = await supabase
    .from('pricing_config')
    .select('currency_code, stripe_pct, stripe_fixed, stripe_tax, hourly_floor_net, markup_rate, max_markup_rate');

  // Tabla inexistente, sin permiso, o sin red → respaldo. Nunca se revienta la
  // pantalla de cotizacion por esto: sin config se cobra como siempre.
  if (error || !data || data.length === 0) {
    if (error) console.warn('[pricing_config]', error.message, '— usando 20% plano');
    return {};
  }

  const out: Cache = {};
  for (const row of data as any[]) {
    out[row.currency_code] = {
      stripePct:      Number(row.stripe_pct),
      stripeFixed:    Number(row.stripe_fixed),
      stripeTax:      Number(row.stripe_tax),
      hourlyFloorNet: Number(row.hourly_floor_net),
      markupRate:     Number(row.markup_rate),
      maxMarkupRate:  Number(row.max_markup_rate),
    };
  }
  return out;
}

/** Devuelve la config de la moneda pedida. Mientras carga —y si algo falla—
 *  devuelve el respaldo, que es el comportamiento actual (20% plano). */
export function usePricingConfig(currency = 'MXN'): PricingConfig {
  const [cfg, setCfg] = useState<PricingConfig>(
    () => cache?.[currency] ?? PRICING_FALLBACK,
  );

  useEffect(() => {
    let vivo = true;

    if (cache) {
      setCfg(cache[currency] ?? PRICING_FALLBACK);
      return;
    }

    // Una sola peticion aunque varias pantallas monten a la vez.
    enVuelo = enVuelo ?? fetchConfig();
    enVuelo
      .then(c => {
        cache = c;
        if (vivo) setCfg(c[currency] ?? PRICING_FALLBACK);
      })
      .catch(() => { if (vivo) setCfg(PRICING_FALLBACK); })
      .finally(() => { enVuelo = null; });

    return () => { vivo = false; };
  }, [currency]);

  return cfg;
}

/** Para volver a pedirla despues de cambiar los numeros en la BD. */
export function resetPricingConfigCache(): void {
  cache = null;
  enVuelo = null;
}
