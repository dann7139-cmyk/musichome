import React, { useCallback, useState } from 'react';
import { Alert, ScrollView, Text, View } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useFocusEffect } from '@react-navigation/native';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { COLORS } from '../../config/theme';
import Button from '../../components/ui/Button';

type Result = {
  ready: boolean;
  items: { name: string; id: string; status: string; amount: number; currency: string }[];
  totals: Record<string,number> | null;
};

export default function PartyResultScreen({ navigation, route }: any) {
  const { i18n } = useTranslation();
  const en = i18n.language.startsWith('en');
  const eventId = route.params.eventId;
  const [result, setResult] = useState<Result | null>(null);
  const [failed, setFailed] = useState(false);
  const [refresh, setRefresh] = useState(0);
  const [choices, setChoices] = useState<{ quote: string; options: { group_id: string; nombre: string }[] }>();
  const [busy, setBusy] = useState(false);
  async function replace(quote: string, group?: string) {
    setBusy(true);
    try {
      const { data, error } = await supabase.rpc('client_party_replacement', {
        p_quote: quote, p_group: group ?? null,
      });
      if (error) throw error;
      if (group && data?.ok) {
        setChoices(undefined);
        setRefresh(n => n + 1);
      } else if (Array.isArray(data)) {
        setChoices({ quote, options: data });
      }
    } catch {
      Alert.alert(en ? 'Refresh and try again.' : 'Actualiza y vuelve a intentarlo.');
    } finally {
      setBusy(false);
    }
  }
  useFocusEffect(useCallback(() => {
    let active = true;
    let timer: ReturnType<typeof setTimeout>;
    async function read() {
      try {
        const { data, error } = await supabase.rpc('client_party_result', { p_event_id: eventId });
        if (!active) return;
        if (error || !data?.items?.length) throw error;
        setResult(data);
        setFailed(false);
        if (!data.ready) timer = setTimeout(read, 30000);
      } catch {
        if (active) { setFailed(true); setResult(null); }
      }
    }
    void read();
    return () => { active = false; clearTimeout(timer); };
  }, [eventId, refresh]));
  const money = (value: number, currency: string) =>
    value.toLocaleString(en ? 'en-US' : 'es-MX', {minimumFractionDigits: 2}) + ' ' + currency;
  return <SafeAreaView style={{ flex: 1, backgroundColor: COLORS.bg }}>
    <ScrollView contentContainerStyle={{ padding: 20, gap: 16 }}>
      <Button label={en ? 'Back' : 'Volver'} onPress={() => navigation.goBack()} variant="outline" />
      <Text style={{ color: COLORS.text, fontSize: 22 }}>{en ? 'My party' : 'Mi fiesta'}</Text>
      {!result && <Text style={{ color: COLORS.text }}>{failed
        ? en ? 'Unable to load quotes.' : 'No se pudieron consultar las cotizaciones.'
        : en ? 'Loading…' : 'Consultando…'}</Text>}
      {result && !result.ready && <Text style={{ color: COLORS.muted2 }}>{en
        ? 'Prices appear once all services respond.' : 'Verás los precios cuando todos los servicios hayan cotizado.'}</Text>}
      {result?.items.map(item => <View key={item.id} style={{ padding: 16, gap: 10, borderRadius: 14, backgroundColor: COLORS.card }}>
        <Text style={{ color: COLORS.text }}>{item.name}</Text>
        {result.ready ? <Button label={money(item.amount,item.currency)}
          onPress={() => navigation.navigate('ClientQuoteDetail', { quoteId: item.id })} />
          : <Text style={{ color: COLORS.muted2 }}>{item.status === 'pending'
            ? en ? 'Waiting' : 'Esperando respuesta'
            : item.status === 'party_answered' ? en ? 'Answered' : 'Respondió'
            : en ? 'Review required' : 'Requiere revisión'}</Text>}
        {!result.ready && ['expired','rejected','blocked_no_visa'].includes(item.status) && <>
          <Button disabled={busy} label={en ? 'Find alternatives' : 'Buscar alternativas'}
            onPress={() => replace(item.id)} />
          {choices?.quote === item.id && (choices.options.length
            ? choices.options.map(option => <Button key={option.group_id} disabled={busy}
              label={(en ? 'Request quote from ' : 'Pedir cotización a ') + option.nombre}
              onPress={() => replace(item.id, option.group_id)} />)
            : <Text style={{ color: COLORS.muted2 }}>{en ? 'No alternatives available.' : 'Sin alternativas disponibles.'}</Text>)}
        </>}
      </View>)}
      {result?.ready && Object.entries(result.totals ?? {}).map(([currency,amount]) =>
        <Text key={currency} style={{ color: COLORS.green, fontSize: 20 }}>Total {money(amount,currency)}</Text>)}
      <Button label={en ? 'Refresh' : 'Actualizar'} onPress={() => setRefresh(n => n + 1)} variant="outline" />
    </ScrollView>
  </SafeAreaView>;
}
