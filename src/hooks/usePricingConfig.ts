// La tabla tiene prioridad. El respaldo MXN corresponde al lanzamiento.
import { useEffect, useState } from 'react';
import { supabase } from '../config/supabase';
import {
  PRICING_FALLBACK, PRICING_DEFAULTS,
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

  if (error || !data || data.length === 0) {
    if (error) console.warn('[pricing_config]', error.message, '— usando respaldo por moneda');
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
  // Respaldo POR MONEDA. Antes solo MXN tenía el suyo y todo lo demás caía en
  // PRICING_FALLBACK, que es un 20% plano: con USD ya en 15%, eso habría hecho
  // que un fallo de lectura cotizara dólares al 20% mientras la tabla dice 15%.
  // Ahora cada moneda cae en su propia fila de PRICING_DEFAULTS, y
  // PRICING_FALLBACK queda solo para una moneda que ni siquiera esté ahí.
  const fallback = PRICING_DEFAULTS[currency] ?? PRICING_FALLBACK;
  const [cfg, setCfg] = useState<PricingConfig>(
    () => cache?.[currency] ?? fallback,
  );

  useEffect(() => {
    let vivo = true;

    if (cache) {
      setCfg(cache[currency] ?? fallback);
      return;
    }

    // Una sola peticion aunque varias pantallas monten a la vez.
    enVuelo = enVuelo ?? fetchConfig();
    enVuelo
      .then(c => {
        cache = c;
        if (vivo) setCfg(c[currency] ?? fallback);
      })
      .catch(() => { if (vivo) setCfg(fallback); })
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
