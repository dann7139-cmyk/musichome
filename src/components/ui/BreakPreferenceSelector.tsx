/**
 * BreakPreferenceSelector — el proveedor declara su modalidad HABITUAL de
 * descansos, para que el cliente sepa cuánta música recibe ANTES de contratar.
 *
 * ── LAS MODALIDADES NO SE DEFINEN AQUÍ ────────────────────────────────────
 * A, B y D existen tal cual en `generateBreakSchedule` y en
 * `event_break_boundaries`. Este componente solo las MUESTRA. Las cifras de
 * cada tarjeta salen de `resumirDescansos`, que suma los segmentos de esa
 * misma función: ninguna fórmula se reescribe aquí.
 *
 * ── TODAVÍA NO GUARDA NADA ────────────────────────────────────────────────
 * `groups.default_break_type` NO existe aún en la base. Hasta que esa columna
 * y la RPC del catálogo comercial estén aplicadas, este bloque se monta con
 * `disabled` y no escribe: enseña las tres modalidades con sus números reales
 * y dice con todas sus letras que la elección llega después.
 *
 * Es deliberado: un selector que acepta un toque y no persiste sería mentirle
 * al proveedor. Las props `value`/`onChange` ya están listas para el día en
 * que exista el soporte, sin tocar el diseño.
 *
 * ── A QUIÉN SE LE MUESTRA ─────────────────────────────────────────────────
 * Solo a `BREAK_CAPABLE_CATEGORIES` (grupo, solista, dj, espectáculo). Quien
 * lo monta aplica la compuerta; este componente no adivina categorías.
 *
 * ── POR QUÉ 3 HORAS DE EJEMPLO ────────────────────────────────────────────
 * El perfil del grupo no tiene "horas contratadas" — eso vive en cada
 * cotización. Se ilustra con una contratación de 3 h y se dice que es un
 * ejemplo, en vez de inventar una duración que parezca un compromiso.
 */
import React from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';
import { COLORS, FONTS, RADIUS } from '../../config/theme';
import { resumirDescansos } from '../../utils/calculations';

/** Las tres modalidades que existen hoy, en el orden en que se le explican. */
const MODALIDADES: { tipo: 'A' | 'B' | 'D'; titulo: string }[] = [
  { tipo: 'A', titulo: 'Descanso cada hora' },
  { tipo: 'B', titulo: 'Un solo descanso' },
  { tipo: 'D', titulo: 'Sin descansos' },
];

export interface BreakPreferenceSelectorProps {
  /** Modalidad declarada, o `null` si el proveedor no ha elegido ninguna. */
  value: 'A' | 'B' | 'D' | null;
  /** Se llamará cuando exista soporte de guardado. */
  onChange?: (tipo: 'A' | 'B' | 'D') => void;
  /**
   * `true` (lo de hoy) → solo informativo, sin toques. Cuando la columna y la
   * RPC estén aplicadas, se monta sin esta prop y el selector queda vivo.
   */
  disabled?: boolean;
  /** Horas de la contratación de ejemplo. 3 h por omisión. */
  horasEjemplo?: number;
  /**
   * `false` cuando la pantalla ya pone su propio encabezado de sección (por
   * ejemplo «Cómo trabajo»), para no apilar dos títulos.
   */
  conTitulo?: boolean;
}

export default function BreakPreferenceSelector({
  value,
  onChange,
  disabled = false,
  horasEjemplo = 3,
  conTitulo = true,
}: BreakPreferenceSelectorProps) {
  /** Minutos → "2 h 15 min" / "3 h" / "45 min". */
  const fmt = (min: number): string => {
    if (min === 0) return 'sin descansos';
    if (min < 60) return `${min} min`;
    const h = Math.floor(min / 60);
    const m = min % 60;
    return m === 0 ? `${h} h` : `${h} h ${m} min`;
  };

  return (
    <View>
      {conTitulo && <Text style={s.titulo}>Mis descansos habituales</Text>}
      <Text style={s.intro}>
        Así sabrá el cliente cuánta música recibe antes de contratarte. El día
        del evento lo confirmas con él antes de iniciar el temporizador.
      </Text>

      {MODALIDADES.map(m => {
        const r = resumirDescansos(horasEjemplo, m.tipo);
        const activo = value === m.tipo;
        return (
          <Pressable
            key={m.tipo}
            style={[s.tarjeta, activo && s.tarjetaActiva, disabled && s.tarjetaInerte]}
            accessibilityRole="radio"
            accessibilityState={{ checked: activo, disabled }}
            accessibilityLabel={m.titulo}
            disabled={disabled || !onChange}
            onPress={() => onChange?.(m.tipo)}
          >
            <Text style={[s.tarjetaTitulo, activo && s.tarjetaTituloActivo]}>
              {m.titulo}
            </Text>
            {r && (
              <Text style={s.tarjetaCifras}>
                {`En ${horasEjemplo} h contratadas: ${fmt(r.musicaMin)} de música`}
                {r.numDescansos > 0
                  ? ` · ${fmt(r.descansoMin)} en ${r.numDescansos} ${r.numDescansos === 1 ? 'pausa' : 'pausas'}`
                  : ''}
                {` · evento ${fmt(r.totalMin)}`}
              </Text>
            )}
          </Pressable>
        );
      })}

      {disabled && (
        <Text style={s.notaInerte}>
          Pronto podrás elegir tu modalidad aquí. Por ahora Daricefy la deduce
          de tu categoría y tú la confirmas con el cliente al llegar al evento.
        </Text>
      )}
    </View>
  );
}

const s = StyleSheet.create({
  titulo: {
    fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text,
    marginTop: 18, marginBottom: 4,
  },
  intro: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2,
    lineHeight: 16, marginBottom: 10,
  },
  tarjeta: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingVertical: 10, paddingHorizontal: 12, marginBottom: 8,
  },
  tarjetaActiva: { borderColor: COLORS.green, backgroundColor: COLORS.greenMuted },
  // Inerte: se lee igual de bien, pero sin insinuar que se puede pulsar.
  tarjetaInerte: { opacity: 0.85 },
  tarjetaTitulo: {
    fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.text,
  },
  tarjetaTituloActivo: { color: COLORS.green },
  tarjetaCifras: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2,
    marginTop: 4, lineHeight: 15.5,
  },
  notaInerte: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    lineHeight: 15.5, marginTop: 2, marginBottom: 4,
  },
});
