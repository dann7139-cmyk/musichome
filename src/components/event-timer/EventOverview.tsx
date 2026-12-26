import React from 'react';
import {Image, StyleSheet, Text, View} from 'react-native';
import EventCardSummary from '../EventCardSummary';
import {COLORS, FONTS, RADIUS} from '../../config/theme';
import {paymentCaption} from '../../utils/eventCardDetails';

interface OverviewProps {
  reservation: {
    client?: {full_name?: string; avatar_url?: string};
    group?: {name?: string; profile_image?: string};
    event_request_id?: string;
    event_type?: string;
    status?: string;
    payment_status?: string;
    total_price?: number | string | null;
    currency_code?: string;
  };
  role: 'client' | 'group' | 'talent' | 'viewer';
  date?: string | null;
  time?: string | null;
  hours?: number | string | null;
  kind?: string | null;
  folio?: string | null;
  running: boolean;
  onBreak: boolean;
  completed: boolean;
  arrived: boolean;
  currency?: string | null;
}

function progress(p: OverviewProps) {
  if (p.running) return p.onBreak
    ? {label:'En descanso', variant:'blue' as const}
    : {label:'En curso', variant:'green' as const};
  if (p.completed) return {label:'Finalizado', variant:'muted' as const};
  if (p.reservation.status === 'cancelled') return {label:'Cancelado', variant:'red' as const};
  if (p.arrived) return {label:'En el lugar', variant:'blue' as const};
  return {label:'Sin iniciar', variant:'orange' as const};
}

// Solo presentación. Ningún dato de esta tarjeta alimenta el temporizador.
export default React.memo(function EventOverview(p: OverviewProps) {
  const r = p.reservation;
  const owner = p.role === 'group';
  const viewer = p.role === 'viewer';
  const name = viewer ? 'Evento' : owner ? r.client?.full_name : r.group?.name;
  const photo = viewer ? null : owner ? r.client?.avatar_url : r.group?.profile_image;
  const currency = r.currency_code || p.currency;
  const total = p.role === 'client' && currency && r.total_price != null &&
    String(r.total_price).trim() && Number.isFinite(Number(r.total_price))
    ? `$${Number(r.total_price).toLocaleString('es-MX', {maximumFractionDigits:2})} ${currency}` : null;
  const payment = owner || p.role === 'client' ? paymentCaption(r.payment_status) : null;

  return (
    <View style={s.card}>
      <EventCardSummary
        avatar={photo ? <Image source={{uri:photo}} style={s.avatar} /> :
          <View style={s.avatar}><Text style={s.initial}>{name?.trim().charAt(0).toUpperCase() || '•'}</Text></View>}
        roleLabel={viewer ? undefined : owner ? 'CLIENTE' : 'PROVEEDOR'}
        name={name || (owner ? 'Cliente' : 'Proveedor')}
        status={progress(p)}
        origin={r.event_request_id ? 'Express' : 'Programada'}
        date={p.date ?? undefined} time={p.time} hours={p.hours}
        kind={p.kind ?? r.event_type} folio={p.folio}
        price={total} payment={payment} pending={r.payment_status === 'deposit_pending'}
      />
    </View>
  );
});

const s = StyleSheet.create({
  card: {width:'100%', borderWidth:1, borderColor:COLORS.border, borderRadius:RADIUS.lg,
    backgroundColor:COLORS.card, marginBottom:14},
  avatar: {width:46, height:46, borderRadius:23, alignItems:'center', justifyContent:'center',
    backgroundColor:COLORS.card2, borderColor:'rgba(0,230,118,0.25)', borderWidth:1},
  initial: {fontFamily:FONTS.bodySemiBold, color:COLORS.green, fontSize:18},
});
