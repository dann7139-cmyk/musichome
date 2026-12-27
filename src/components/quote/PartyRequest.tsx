import React, { useRef, useState } from 'react';
import { Alert, Pressable, Text, TextInput, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { supabase } from '../../config/supabase';
import { COLORS } from '../../config/theme';
import Button from '../ui/Button';

type Props = {
  eventId: string;
  version: string | null;
  guests?: number;
  partyType?: string;
  enabled: boolean;
  sending: boolean;
  setSending: (value: boolean) => void;
  onSent: () => void;
};

export default function PartyRequest(props: Props) {
  const { t, i18n } = useTranslation();
  const en = i18n.language.startsWith('en');
  const [guests, setGuests] = useState(String(props.guests ?? ''));
  const [values, setValues] = useState<Record<string,string>>({eventTypes: props.partyType ?? ''});
  const busy = useRef(false);
  const fields: [string,string,string[]][] = [
    ['eventTypes', en ? 'Event' : 'Evento', ['fiesta_privada','boda','cumpleanos','graduacion','empresarial','otro']],
    ['coveredOptions', en ? 'Covered venue?' : '¿El lugar está techado?', ['si','no','no_se']],
    ['venueSizes', en ? 'Venue size' : 'Tamaño del lugar', ['patio_pequeno','salon_mediano','jardin_grande','escenario_profesional']],
    ['soundOptions', en ? 'Sound' : 'Sonido para las presentaciones', ['no_group_brings','si_50','si_100','si_200','si_300']],
  ];
  const send = async () => {
    if (busy.current || !props.enabled || !props.version) return;
    busy.current = true;
    props.setSending(true);
    try {
      const { data, error } = await supabase.rpc('client_request_party_quotes', {
        p_event_id: props.eventId, p_version: props.version, p_guests: Number(guests),
        p_covered: values.coveredOptions, p_size: values.venueSizes,
        p_sound: values.soundOptions, p_type: values.eventTypes,
      });
      if (error || !data) throw error;
      // Confirmar SIEMPRE que se envió. Antes solo se navegaba a PartyResult
      // sin decir nada: el cliente apretaba "pedir cotizaciones" y no sabía si
      // había funcionado — solo salía un aviso cuando FALLABA (reportado
      // 2026-12-27). El aviso se cierra y entonces se navega, para que no se
      // pierda detrás del cambio de pantalla.
      Alert.alert(
        en ? 'Request sent' : '¡Listo, ya se envió!',
        en
          ? 'Your providers were notified. We will let you know as soon as they all reply.'
          : 'Ya les avisamos a tus proveedores. Te avisamos en cuanto todos respondan.',
        [{ text: en ? 'OK' : 'Entendido', onPress: () => props.onSent() }],
        { cancelable: false },
      );
    } catch (error) {
      const reason = (error as {message?: string})?.message;
      // `party_details` y `party_changed` los lanza client_request_party_quotes
      // y son los dos que un cliente de verdad va a encontrarse. Sin mensaje
      // propio caían en el genérico "vuelve a abrir tu fiesta", que no le dice
      // qué arreglar: en el primero le falta un dato del evento, y en el
      // segundo su borrador cambió desde que se cargó la pantalla.
      const message = reason === 'party_limit' ? (en ? 'Daily quote limit reached.' : 'Llegaste al límite diario de solicitudes.')
        : reason === 'party_provider' ? (en ? 'Review provider availability.' : 'Revisa los proveedores disponibles.')
        : reason === 'party_details'
          ? (en ? 'Your party is missing details: check the address, the city and state, the date and the number of guests.'
                : 'A tu fiesta le faltan datos: revisa la dirección, el municipio y estado, la fecha y el número de invitados.')
        : reason === 'party_changed'
          ? (en ? 'Your party changed while this screen was open. Reopen it and send again.'
                : 'Tu fiesta cambió mientras tenías esta pantalla abierta. Vuelve a abrirla y envía de nuevo.')
        : en ? 'Reopen your party to check its status before retrying.' : 'Vuelve a abrir tu fiesta para consultar el estado antes de reintentar.';
      Alert.alert(en ? 'Unable to confirm submission' : 'No se pudo confirmar el envío', message);
    } finally {
      busy.current = false;
      props.setSending(false);
    }
  };
  return <View style={{ gap: 14, marginVertical: 20 }} pointerEvents={props.sending ? 'none' : 'auto'}>
    <Text style={{ color: COLORS.text }}>{en ? 'Guests' : 'Invitados'}</Text>
    <TextInput keyboardType="number-pad" maxLength={6} value={guests}
      onChangeText={value => setGuests(value.replace(/\D/g,''))}
      style={{ color: COLORS.text, backgroundColor: COLORS.card, padding: 12, borderRadius: 12 }} />
    {fields.filter(([key]) => key !== 'eventTypes' || !props.partyType).map(([key,label,options]) => <View key={key} style={{ gap: 8 }}>
      <Text style={{ color: COLORS.text }}>{label}</Text>
      <View style={{ flexDirection: 'row', flexWrap: 'wrap', gap: 8 }}>
        {options.map(option => <Pressable key={option} accessibilityRole="radio"
          accessibilityState={{ checked: values[key] === option }}
          onPress={() => setValues(prev => ({ ...prev, [key]: option }))}
          style={{ padding: 12, borderRadius: 12, backgroundColor: COLORS.card }}>
          <Text style={{ color: values[key] === option ? COLORS.green : COLORS.muted2 }}>
            {t('quoteFormScreen.' + key + '.' + option)}
          </Text>
        </Pressable>)}
      </View>
    </View>)}
    <Text style={{ color: COLORS.muted2 }}>{props.enabled
      ? en ? 'Request all prices together. No charge.' : 'Se pedirán todos los precios juntos. Sin cobro.'
      : en ? 'Choose a provider for every service and wait for saving.' : 'Elige un proveedor por servicio y espera a que se guarde.'}</Text>
    <Button label={en ? 'Request party quotes' : 'Cotizar mi fiesta'} onPress={send}
      disabled={props.sending || !props.enabled || !Number(guests) || fields.some(([key]) => !values[key])} />
  </View>;
}
