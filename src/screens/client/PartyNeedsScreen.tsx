// ─────────────────────────────────────────────────────────────────────────────
// PartyNeedsScreen — "¿Qué necesitas para tu fiesta?"
//
// Segundo paso de "Arma mi fiesta". Viene DESPUÉS de PartyBuilderScreen, que
// se queda dedicado únicamente a los datos básicos del evento (tipo, fecha,
// ubicación, hora, invitados, presupuesto). Aquí el cliente elige QUÉ
// servicios necesita — nunca dentro de PartyBuilder.
//
// Flujo:  Home → Arma mi fiesta → PartyBuilder → [esta pantalla]
//         y en una etapa posterior → Propuesta → Cotizar mi fiesta
//
// ── Reutiliza, no reinventa ─────────────────────────────────────────────────
//   · PROVIDER_CATEGORIES — las 11 categorías REALES del catálogo. No se
//     inventa otro catálogo ni se oculta una categoría porque hoy tenga cero
//     proveedores: si está en el catálogo se puede seleccionar, y después el
//     generador podrá responder 'sin_opcion' para ella.
//   · CATEGORY_DETAIL_FIELDS — las preferencias que YA existen por categoría,
//     con el mismo filtro `askClient !== false` que usa QuoteFormScreen: los
//     campos que el proveedor configura en su perfil no se le preguntan al
//     cliente.
//   · El selector de género aparece solo si la categoría tiene más de uno,
//     igual que EventCategoryPickerScreen.
//   · Header de FORMULARIO y chips con el mismo vocabulario visual de
//     PartyBuilderScreen / QuoteFormScreen. Sin librerías nuevas.
//
// ── Lo que NO hace (V1) ─────────────────────────────────────────────────────
// Estado 100 % local. No llama a client_suggest_party (sql/738), no crea
// party_proposals ni party_proposal_items, no manda cotizaciones, no crea
// reservaciones, no cobra y no escribe NADA en la base. `slot_no` es siempre
// 1: la UX de servicios repetidos ("Música 1", "Música 2") todavía no existe.
// ─────────────────────────────────────────────────────────────────────────────
import { ArrowLeft, Check, ChevronRight, Compass } from 'lucide-react-native';
import React, { useMemo, useState } from 'react';
import {
  Alert,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Text,
  TextInput,
  View,
  StyleSheet,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTranslation } from 'react-i18next';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import Button from '../../components/ui/Button';
import {
  PROVIDER_CATEGORIES,
  CATEGORY_DETAIL_FIELDS,
  type CategoryDetailField,
} from '../../constants/providerCategories';

// Las etiquetas de i18n ya traen el emoji dentro ("🎵 Grupo musical"), pero
// `terraza` no lo trae. Se recorta el prefijo no alfanumérico y el emoji se
// pinta por separado desde PROVIDER_CATEGORIES, así las 11 tarjetas quedan
// con el icono en el mismo lugar. Sin escapes \p{...}: Hermes no los necesita.
const LEADING_SYMBOLS = /^[^A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9]+/;
const cleanLabel = (s: string) => s.replace(LEADING_SYMBOLS, '');

// Para el TÍTULO de la tarjeta se recorta el paréntesis de la etiqueta real:
// "Renta (mesas, sillas, brincolines, carpas)" son 42 caracteres que en un
// iPhone pequeño ocupan 3 líneas y estiran toda la fila de la cuadrícula. No
// es otro catálogo: se deriva de la misma etiqueta de PROVIDER_CATEGORIES, y
// el detalle completo sigue visible al seleccionarla (y en los géneros, donde
// "Renta de brincolines" aparece con su nombre entero).
const PARENTHETICAL = /\s*\([^)]*\)\s*$/;
const cardLabel = (s: string) => cleanLabel(s).replace(PARENTHETICAL, '');

// `slot_no` fijo en V1 — ver cabecera.
const SLOT_NO = 1;

type Seleccion = {
  genero: string | null;
  detalles: Record<string, string | string[]>;
};

export default function PartyNeedsScreen({ navigation, route }: any) {
  const { t } = useTranslation();

  // Contexto que viene de PartyBuilder. Se conserva intacto para poder
  // pasárselo a EventCategoryPicker en la salida secundaria.
  const eventId: string | undefined      = route?.params?.eventId;
  const eventDate: string | undefined    = route?.params?.eventDate;
  const eventAddress: string | undefined = route?.params?.eventAddress;

  // categoría -> selección. Ausente = no seleccionada.
  const [sel, setSel] = useState<Record<string, Seleccion>>({});

  const elegidas = useMemo(() => Object.keys(sel), [sel]);
  const total    = elegidas.length;

  const toggleCategoria = (key: string, generos: string[]) => {
    setSel(prev => {
      const next = { ...prev };
      if (next[key]) {
        delete next[key];
      } else {
        // Con un solo género no hay nada que preguntar: se asume ese.
        next[key] = { genero: generos.length === 1 ? generos[0] : null, detalles: {} };
      }
      return next;
    });
  };

  const setGenero = (key: string, genero: string) => {
    setSel(prev => (prev[key] ? { ...prev, [key]: { ...prev[key], genero } } : prev));
  };

  const setDetalle = (key: string, campo: string, valor: string | string[]) => {
    setSel(prev =>
      prev[key]
        ? { ...prev, [key]: { ...prev[key], detalles: { ...prev[key].detalles, [campo]: valor } } }
        : prev);
  };

  const toggleMulti = (key: string, campo: string, opcion: string) => {
    setSel(prev => {
      if (!prev[key]) return prev;
      const actual = prev[key].detalles[campo];
      const lista  = Array.isArray(actual) ? actual : [];
      const nueva  = lista.includes(opcion)
        ? lista.filter(x => x !== opcion)
        : [...lista, opcion];
      return { ...prev, [key]: { ...prev[key], detalles: { ...prev[key].detalles, [campo]: nueva } } };
    });
  };

  // Lo que en la siguiente etapa se le mandará a client_suggest_party. Se
  // construye aquí para que el resumen muestre datos reales y no un texto
  // inventado, pero NO se envía a ningún lado todavía.
  const servicios = useMemo(
    () => elegidas.map(key => ({
      categoria:        key,
      genero:           sel[key].genero,
      slot_no:          SLOT_NO,
      category_details: sel[key].detalles,
    })),
    [elegidas, sel]);

  const continuar = () => {
    if (total === 0) return;
    // La pantalla de propuesta es la siguiente etapa. No se simula un
    // resultado ni se llama al generador todavía.
    Alert.alert(t('partyNeeds.nextStageTitle'), t('partyNeeds.nextStageBody', { count: total }));
  };

  const explorarSolo = () => {
    // Salida secundaria: el flujo tradicional sigue intacto y recibe el mismo
    // contexto que recibía antes desde PartyBuilder.
    navigation.navigate('EventCategoryPicker', { eventId, eventDate, eventAddress });
  };

  // ── Preferencias de una categoría, en versión simple ──────────────────────
  const renderDetalles = (key: string) => {
    const campos: CategoryDetailField[] = (CATEGORY_DETAIL_FIELDS[key] ?? [])
      // Mismo criterio que QuoteFormScreen: askClient:false lo configura el
      // proveedor en su perfil y al cliente no se le pregunta.
      .filter(f => f.askClient !== false);
    if (campos.length === 0) return null;

    return (
      <View style={s.detalles}>
        {campos.map(campo => {
          const valor = sel[key].detalles[campo.key];

          if (campo.type === 'chips' || campo.type === 'multiChips') {
            const multi = campo.type === 'multiChips';
            const lista = Array.isArray(valor) ? valor : [];
            return (
              <View key={campo.key} style={s.campo}>
                <Text style={s.campoLabel}>{t(campo.labelKey)}</Text>
                <View style={s.chipGrid}>
                  {(campo.options ?? []).map(op => {
                    const activo = multi ? lista.includes(op.key) : valor === op.key;
                    return (
                      <Pressable
                        key={op.key}
                        style={[s.chip, activo && s.chipActive]}
                        accessibilityRole={multi ? 'checkbox' : 'radio'}
                        accessibilityState={{ checked: activo }}
                        onPress={() => (multi
                          ? toggleMulti(key, campo.key, op.key)
                          : setDetalle(key, campo.key, valor === op.key ? '' : op.key))}
                      >
                        <Text style={[s.chipText, activo && s.chipTextActive]}>{t(op.labelKey)}</Text>
                      </Pressable>
                    );
                  })}
                </View>
              </View>
            );
          }

          return (
            <View key={campo.key} style={s.campo}>
              <Text style={s.campoLabel}>{t(campo.labelKey)}</Text>
              <TextInput
                style={s.input}
                value={typeof valor === 'string' ? valor : ''}
                onChangeText={v => setDetalle(key, campo.key, v)}
                placeholder={campo.placeholderKey ? t(campo.placeholderKey) : undefined}
                placeholderTextColor={COLORS.muted}
                keyboardType={campo.type === 'number' ? 'number-pad' : 'default'}
                multiline={campo.type === 'text'}
              />
            </View>
          );
        })}
      </View>
    );
  };

  return (
    <View style={s.root}>
      <SafeAreaView edges={['top']} style={s.header}>
        <Pressable style={s.backBtn} hitSlop={6} onPress={() => navigation.goBack()}>
          <ArrowLeft size={20} color={COLORS.text} />
        </Pressable>
        <View style={{ flex: 1 }}>
          <Text style={s.headerTitle}>{t('partyNeeds.headerTitle')}</Text>
          <Text style={s.headerSub}>
            {total === 0
              ? t('partyNeeds.headerSubEmpty')
              : t('partyNeeds.headerSubCount', { count: total })}
          </Text>
        </View>
      </SafeAreaView>

      <KeyboardAvoidingView style={{ flex: 1 }} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
        <ScrollView contentContainerStyle={s.scroll} keyboardShouldPersistTaps="handled">
          <Text style={s.lead}>{t('partyNeeds.lead')}</Text>

          <View style={s.grid}>
            {PROVIDER_CATEGORIES.map(cat => {
              const activa = !!sel[cat.key];
              return (
                <Pressable
                  key={cat.key}
                  style={({ pressed }) => [s.cat, activa && s.catActive, pressed && s.catPressed]}
                  accessibilityRole="checkbox"
                  accessibilityState={{ checked: activa }}
                  accessibilityLabel={cleanLabel(t(cat.labelKey))}
                  onPress={() => toggleCategoria(cat.key, cat.genres)}
                >
                  <View style={s.catTop}>
                    <Text style={s.catEmoji}>{cat.emoji}</Text>
                    {activa && (
                      <View style={s.catCheck}>
                        <Check size={11} color={COLORS.bg} strokeWidth={3} />
                      </View>
                    )}
                  </View>
                  <Text style={[s.catLabel, activa && s.catLabelActive]}>
                    {cardLabel(t(cat.labelKey))}
                  </Text>
                </Pressable>
              );
            })}
          </View>

          {/* Detalle de cada categoría elegida: género (si hay más de uno) y
              sus preferencias reales. Aparece debajo de la cuadrícula para no
              reordenarla mientras el cliente va eligiendo. */}
          {elegidas.map(key => {
            const cat = PROVIDER_CATEGORIES.find(c => c.key === key);
            if (!cat) return null;
            const variosGeneros = cat.genres.length > 1;
            const tieneCampos   = (CATEGORY_DETAIL_FIELDS[key] ?? [])
              .some(f => f.askClient !== false);
            if (!variosGeneros && !tieneCampos) return null;

            return (
              <View key={key} style={s.bloque}>
                <Text style={s.bloqueTitle}>
                  {cat.emoji}  {cleanLabel(t(cat.labelKey))}
                </Text>

                {variosGeneros && (
                  <View style={s.campo}>
                    <Text style={s.campoLabel}>{t('partyNeeds.genreLabel')}</Text>
                    <View style={s.chipGrid}>
                      {cat.genres.map(g => {
                        const activo = sel[key].genero === g;
                        return (
                          <Pressable
                            key={g}
                            style={[s.chip, activo && s.chipActive]}
                            accessibilityRole="radio"
                            accessibilityState={{ checked: activo }}
                            onPress={() => setGenero(key, g)}
                          >
                            <Text style={[s.chipText, activo && s.chipTextActive]}>{g}</Text>
                          </Pressable>
                        );
                      })}
                    </View>
                  </View>
                )}

                {renderDetalles(key)}
              </View>
            );
          })}

          {/* Resumen: lo que se le pedirá al generador en la siguiente etapa */}
          {total > 0 && (
            <View style={s.resumen}>
              <Text style={s.resumenTitle}>{t('partyNeeds.summaryTitle')}</Text>
              {servicios.map(sv => {
                const cat = PROVIDER_CATEGORIES.find(c => c.key === sv.categoria);
                return (
                  <Text key={sv.categoria} style={s.resumenLinea}>
                    ·  {cleanLabel(t(cat?.labelKey ?? sv.categoria))}
                    {sv.genero ? ` — ${sv.genero}` : ''}
                  </Text>
                );
              })}
            </View>
          )}

          <Button
            label={t('partyNeeds.continue')}
            onPress={continuar}
            disabled={total === 0}
          />
          <Text style={s.footerNote}>{t('partyNeeds.continueNote')}</Text>

          {/* Salida secundaria — el flujo tradicional sigue disponible */}
          <Pressable style={s.alterna} onPress={explorarSolo} accessibilityRole="button">
            <Compass size={16} color={COLORS.muted2} />
            <Text style={s.alternaTx}>{t('partyNeeds.exploreAlone')}</Text>
            <ChevronRight size={16} color={COLORS.muted2} />
          </Pressable>
        </ScrollView>
      </KeyboardAvoidingView>
    </View>
  );
}

const s = StyleSheet.create({
  root: { flex: 1, backgroundColor: COLORS.bg },

  // Header de FORMULARIO (theme.ts): botón de regreso enmarcado, título a la
  // izquierda bodySemiBold 16 + subtítulo 12.
  header: {
    flexDirection: 'row', alignItems: 'center', gap: 12,
    paddingHorizontal: SPACING.lg, paddingBottom: 12,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: RADIUS.md,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text },
  headerSub:   { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginTop: 1 },

  scroll: { paddingHorizontal: SPACING.lg, paddingBottom: 48 },
  lead: {
    fontFamily: FONTS.body, fontSize: 13.5, color: COLORS.muted2,
    lineHeight: 19, marginBottom: 18,
  },

  // Cuadrícula de categorías — se adapta sola: en iPhone pequeño caben 2 por
  // fila, en grande 3, sin medir el ancho de pantalla.
  grid: { flexDirection: 'row', flexWrap: 'wrap', gap: 10, marginBottom: 6 },
  cat: {
    minWidth: 96, flexGrow: 1, flexBasis: '30%',
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 12, paddingTop: 10, paddingBottom: 12,
  },
  catActive:  { backgroundColor: 'rgba(0,230,118,0.10)', borderColor: COLORS.green },
  catPressed: { opacity: 0.6, transform: [{ scale: 0.98 }] },
  catTop: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    minHeight: 24, marginBottom: 6,
  },
  catEmoji: { fontSize: 20 },
  catCheck: {
    width: 18, height: 18, borderRadius: 9, backgroundColor: COLORS.green,
    alignItems: 'center', justifyContent: 'center',
  },
  catLabel:       { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2, lineHeight: 16 },
  catLabelActive: { fontFamily: FONTS.bodySemiBold, color: COLORS.green },

  // Bloque de preferencias por categoría elegida
  bloque: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginTop: 14,
  },
  bloqueTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, marginBottom: 12 },
  detalles:    { gap: 0 },
  campo:       { marginBottom: 14 },
  campoLabel:  { fontFamily: FONTS.bodyMedium, fontSize: 12.5, color: COLORS.muted2, marginBottom: 8 },

  // Chips — mismo vocabulario que PartyBuilderScreen / QuoteFormScreen
  chipGrid: { flexDirection: 'row', gap: 8, flexWrap: 'wrap' },
  chip: {
    paddingHorizontal: 14, paddingVertical: 9, borderRadius: RADIUS.full,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  chipActive:     { backgroundColor: 'rgba(0,230,118,0.12)', borderColor: COLORS.green },
  chipText:       { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  chipTextActive: { color: COLORS.green },

  input: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 11, minHeight: 44,
    fontFamily: FONTS.body, fontSize: 14, color: COLORS.text,
    textAlignVertical: 'top',
  },

  resumen: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 14, marginTop: 18, marginBottom: 18, gap: 4,
  },
  resumenTitle:  { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text, marginBottom: 4 },
  resumenLinea:  { fontFamily: FONTS.body, fontSize: 12.5, color: COLORS.muted2, lineHeight: 18 },

  footerNote: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    marginTop: 10, textAlign: 'center', lineHeight: 16,
  },

  alterna: {
    flexDirection: 'row', alignItems: 'center', gap: 8,
    marginTop: 22, paddingVertical: 14, paddingHorizontal: 14,
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
  },
  alternaTx: { flex: 1, fontFamily: FONTS.bodyMedium, fontSize: 13.5, color: COLORS.text },
});
