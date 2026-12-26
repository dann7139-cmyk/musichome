import React from 'react';
import { Text, View, StyleSheet } from 'react-native';
import { useTranslation } from 'react-i18next';
import { COLORS, FONTS } from '../../config/theme';

type Terms = {
  currency?: string;
  transfer_discount?: number;
  total_price?: number;
  transfer_total?: number;
  minimo?: number;
};

// Only display a price issued by the deposit instructions RPC.
export function hasTransferOffer(terms?: Terms | null) {
  return terms?.currency === 'MXN' && Number(terms.transfer_discount) === 100
    && Number(terms.minimo) > 0 && Number(terms.minimo) <= Number(terms.transfer_total)
    && Math.round(Number(terms.total_price) * 100) - Math.round(Number(terms.transfer_total) * 100) === 10000;
}

export default function TransferSavings({ terms }: { terms: Terms }) {
  const { i18n } = useTranslation();
  if (!hasTransferOffer(terms)) return null;
  const en = i18n.language.startsWith('en');
  const amount = (n: number) => '$' + n.toLocaleString(en ? 'en-US' : 'es-MX', { maximumFractionDigits: 2 });
  const total = Number(terms.transfer_total);
  const due = Number(terms.minimo);
  return <View style={s.box}>
    <Text style={s.title}>{en ? 'Save $100 MXN on your deposit' : 'Ahorra $100 MXN en tu anticipo'}</Text>
    <Text style={s.copy}>{en ? 'Original price' : 'Precio original'} · {amount(Number(terms.total_price))}</Text>
    <Text style={s.copy}>{en ? 'Daricefy discount' : 'Descuento de Daricefy'} · −$100</Text>
    <Text style={s.title}>{en ? 'New total' : 'Total con descuento'} · {amount(total)} MXN</Text>
    <Text style={s.copy}>{en ? 'Transfer today' : 'Transfiere hoy'} · {amount(due)}</Text>
    <Text style={s.copy}>{en ? 'Due at the event' : 'El día del evento'} · {amount(total - due)}</Text>
    <Text style={s.hint}>{en
      ? 'Once per event. The balance shown assumes the minimum deposit. Subject to bank verification.'
      : 'Una vez por evento. El saldo mostrado supone el anticipo mínimo. Sujeto a verificación bancaria.'}</Text>
  </View>;
}

const s = StyleSheet.create({
  box: { padding: 14, borderRadius: 14, backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.green, gap: 5, marginVertical: 8 },
  title: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.green },
  copy: { fontFamily: FONTS.body, fontSize: 14, color: COLORS.text },
  hint: { fontFamily: FONTS.body, fontSize: 12, lineHeight: 17, color: COLORS.muted2 },
});
