/**
 * BreakSummary — explica cuánto de una contratación es MÚSICA y cuánto DESCANSO.
 *
 * ── POR QUÉ EXISTE ────────────────────────────────────────────────────────
 * «3 horas» no son 3 horas de música. Con el tipo de descanso A —que es el
 * DEFAULT de la columna `quotes.break_type`— son 2 h 15 de música y 30 min en
 * dos pausas. El cliente tiene derecho a saberlo ANTES de pagar, y hasta ahora
 * solo lo veía durante el evento, en LiveEventScreen.
 *
 * ── UNA SOLA ARITMÉTICA ───────────────────────────────────────────────────
 * No calcula nada: llama a `resumirDescansos`, que SUMA los segmentos de
 * `generateBreakSchedule` — la misma distribución que el servidor genera con
 * `event_break_boundaries`, verificada segmento a segmento. Por eso este
 * componente no puede contradecir al motor.
 *
 * Importa porque ya pasó: el texto de `BREAK_OPTIONS` en EventTimerScreen
 * calcula la música a mano con `60h − 15(h−1)` y da 15 min de MÁS. Ese texto
 * NO se toca aquí (va con el temporizador, que es otra etapa); este componente
 * existe para que lo nuevo no herede el error.
 *
 * ── LO QUE NO AFIRMA ──────────────────────────────────────────────────────
 * `break_type` llega en 'A' por DEFAULT DE COLUMNA, no porque nadie lo haya
 * acordado: el proveedor solo puede elegirlo el día del evento, en
 * EventTimerScreen, y sus pantallas de respuesta a cotización ni lo mencionan.
 * Así que con `confirmado={false}` (el valor por omisión) el bloque dice que
 * está PENDIENTE. Nunca presenta el default como un acuerdo.
 *
 * ── A QUIÉN APLICA ────────────────────────────────────────────────────────
 * Solo a `BREAK_CAPABLE_CATEGORIES` (grupo, solista, dj, espectáculo). Para
 * comida, renta, fotografía, Luz y Sonido, comediante y MC devuelve `null`:
 * trabajan corrido y explicarles tandas de músico sería falso.
 */
import React from 'react';
import { StyleSheet, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { COLORS, FONTS, RADIUS } from '../../config/theme';
import { resumirDescansos } from '../../utils/calculations';
import { categoryCanHaveBreaks } from '../../constants/providerCategories';

export interface BreakSummaryProps {
  /** Horas contratadas. Sin esto no hay nada que explicar. */
  contractHours: number | null | undefined;
  /** 'A' | 'B' | 'D'. Si no llega, se asume el default de la columna ('A'). */
  breakType: string | null | undefined;
  /** Categoría del servicio: decide si los descansos aplican. */
  categoryKey: string | null | undefined;
  /**
   * `true` solo si el PROVEEDOR confirmó estas condiciones. Hoy ninguna
   * pantalla puede afirmarlo, así que se deja en `false` y el bloque lo
   * muestra como pendiente. No poner `true` sin un dato real detrás.
   */
  confirmado?: boolean;
  /**
   * `true` para una sola línea informativa, sin cifras — para pantallas donde
   * el servicio todavía no tiene un tipo de descanso asociado (el armador de
   * la fiesta, antes de cotizar).
   */
  compacto?: boolean;
  /** Horas extra ya añadidas, si las hubiera. */
  extraHours?: number;
}

export default function BreakSummary({
  contractHours,
  breakType,
  categoryKey,
  confirmado = false,
  compacto = false,
  extraHours = 0,
}: BreakSummaryProps) {
  const { t } = useTranslation();

  // Requisito duro: nunca explicar tandas a quien trabaja corrido.
  if (!categoryCanHaveBreaks(categoryKey)) return null;

  // En modo compacto no hacen falta las horas: es solo el aviso de que parte
  // del tiempo puede ser descanso.
  if (compacto) {
    return <Text style={s.notaSuelta}>{t('breaks.mayHaveBreaks')}</Text>;
  }

  if (contractHours == null) return null;

  // El default de la columna es 'A'; si no llega nada, eso es lo que habría.
  const resumen = resumirDescansos(contractHours, breakType || 'A', extraHours);
  if (!resumen) return null;

  /** Minutos → "2 h 15 min" / "3 h" / "45 min", traducible. */
  const fmt = (min: number): string => {
    if (min < 60) return t('breaks.mOnly', { minutos: min });
    const h = Math.floor(min / 60);
    const m = min % 60;
    return m === 0
      ? t('breaks.hOnly', { horas: h })
      : t('breaks.hm', { horas: h, minutos: m });
  };

  return (
    <View style={s.caja}>
      <Text style={s.titulo}>{t('breaks.title')}</Text>

      <View style={s.fila}>
        <Text style={s.etiquetaFuerte}>{t('breaks.music')}</Text>
        <Text style={s.valorFuerte}>{fmt(resumen.musicaMin)}</Text>
      </View>

      <View style={s.fila}>
        <Text style={s.etiqueta}>{t('breaks.rest')}</Text>
        <Text style={s.valor}>
          {resumen.numDescansos === 0
            ? t('breaks.restNone')
            : t('breaks.restPauses', {
                count: resumen.numDescansos,
                tiempo: fmt(resumen.descansoMin),
              })}
        </Text>
      </View>

      <View style={s.separador} />

      <View style={s.fila}>
        <Text style={s.etiqueta}>{t('breaks.total')}</Text>
        <Text style={s.valor}>{fmt(resumen.totalMin)}</Text>
      </View>

      <Text style={s.nota}>
        {confirmado ? t('breaks.confirmed') : t('breaks.notConfirmed')}
      </Text>
    </View>
  );
}

const s = StyleSheet.create({
  caja: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingVertical: 10, paddingHorizontal: 12,
    marginTop: 10, marginBottom: 10,
  },
  titulo: {
    fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted,
    letterSpacing: 0.4, textTransform: 'uppercase', marginBottom: 9,
  },
  fila: {
    flexDirection: 'row', alignItems: 'center',
    justifyContent: 'space-between', gap: 10, paddingVertical: 2.5,
  },
  etiqueta: {
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, flexShrink: 1,
  },
  etiquetaFuerte: {
    fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text, flexShrink: 1,
  },
  valor: {
    fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, textAlign: 'right',
  },
  valorFuerte: {
    fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text, textAlign: 'right',
  },
  separador: { height: 1, backgroundColor: COLORS.border, marginVertical: 8 },
  nota: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    marginTop: 9, lineHeight: 15.5,
  },
  notaSuelta: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    marginTop: 8, lineHeight: 16,
  },
});
