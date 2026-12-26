import React from 'react';
import {Pressable, StyleSheet, Text, View} from 'react-native';
import {CalendarDays, ChevronRight, Clock, MapPin, Timer} from 'lucide-react-native';
import {COLORS, FONTS} from '../config/theme';
import {eventKind, eventSchedule} from '../utils/eventCardDetails';
import Badge from './ui/Badge';

interface SummaryProps {
  avatar: React.ReactNode;
  name: string;
  roleLabel?: string;
  status: React.ComponentProps<typeof Badge>;
  onProfile?: () => void;
  date?: string;
  time?: string | null;
  hours?: number | string | null;
  kind?: string | null;
  origin?: string;
  address?: string | null;
  folio?: string | null;
  price?: string | null;
  payment?: string | null;
  pending?: boolean;
  countdown?: string | null;
}

export default function EventCardSummary(p: SummaryProps) {
  const when = eventSchedule(p.date, p.time, p.hours);
  const kind = eventKind(p.kind);
  return (
    <View style={s.content}>
      <View style={s.identity}>
        {p.avatar}
        <View style={s.person}>
          {!!p.roleLabel && <Text style={s.role}>{p.roleLabel}</Text>}
          <Text style={s.name} numberOfLines={2}>{p.name}</Text>
          {p.onProfile && (
            <Pressable accessibilityRole="button" accessibilityLabel={`Ver perfil de ${p.name}`}
              hitSlop={6} style={s.profile} onPress={e => {e.stopPropagation(); p.onProfile?.();}}>
              <Text style={s.link}>Ver perfil</Text>
              <ChevronRight size={14} color={COLORS.green} />
            </Pressable>
          )}
        </View>
      </View>
      <View style={s.tags}>
        <Badge {...p.status} dot />
        {(kind || p.origin) && <Text style={s.kind}>{[kind,p.origin].filter(Boolean).join(' · ')}</Text>}
      </View>
      <View style={s.schedule}>
        <View style={s.cell}>
          <CalendarDays size={15} color={COLORS.green} />
          <Text style={s.primary}>{when.date}</Text>
        </View>
        <View style={s.cell}>
          <Clock size={15} color={COLORS.green} />
          <Text style={s.primary}>{[when.start,when.duration].filter(Boolean).join(' · ')}</Text>
        </View>
      </View>
      {!!p.address && (
        <View style={s.line}>
          <MapPin size={15} color={COLORS.muted2} />
          <Text style={s.detail} numberOfLines={3}>{p.address}</Text>
        </View>
      )}
      {!!p.countdown && (
        <View style={s.line}>
          <Timer size={15} color={COLORS.green} />
          <Text style={s.countdown}>Inicia en {p.countdown}</Text>
        </View>
      )}
      {(p.price || p.payment) && (
        <View style={s.payment}>
          {!!p.price && <View style={s.total}><Text style={s.label}>Total</Text><Text style={s.amount}>{p.price}</Text></View>}
          {!!p.payment && <Text style={[s.caption, p.pending && {color:COLORS.orange}]}>{p.payment}</Text>}
        </View>
      )}
      {!!p.folio && <Text style={s.folio}>Folio · {p.folio}</Text>}
    </View>
  );
}

const s = StyleSheet.create({
  content: {padding: 15, gap: 11},
  identity: {flexDirection:'row', alignItems:'center', gap:12},
  person: {flex:1, minWidth:0},
  role: {fontFamily:FONTS.bodySemiBold, fontSize:11, letterSpacing:0.9, color:COLORS.green, marginBottom:3},
  name: {color:COLORS.text, fontFamily:FONTS.bodySemiBold, fontSize:18, lineHeight:23},
  profile: {flexDirection:'row', alignSelf:'flex-start', alignItems:'center', paddingVertical:3},
  link: {color:COLORS.green, fontFamily:FONTS.bodyMedium, fontSize:13},
  tags: {flexDirection:'row', alignItems:'center', flexWrap:'wrap', gap:8},
  kind: {color:'#bbc5c0', fontFamily:FONTS.bodyMedium, fontSize:13, flexShrink:1},
  schedule: {flexDirection:'row', flexWrap:'wrap', gap:10, padding:11, borderRadius:12, backgroundColor:'rgba(255,255,255,0.055)'},
  cell: {flexDirection:'row', alignItems:'center', gap:7, flexGrow:1, maxWidth:'100%'},
  primary: {fontFamily:FONTS.bodySemiBold, fontSize:13, color:COLORS.text, flexShrink:1, fontVariant:['tabular-nums']},
  line: {flexDirection:'row', alignItems:'center', gap:8},
  detail: {color:'#bbc5c0', fontFamily:FONTS.body, fontSize:13, lineHeight:19, flex:1},
  countdown: {fontFamily:FONTS.bodyMedium, fontSize:13, color:COLORS.green, flex:1, fontVariant:['tabular-nums']},
  payment: {gap:5, paddingTop:10, borderTopColor:'rgba(255,255,255,0.10)', borderTopWidth:1},
  total: {flexDirection:'row', alignItems:'center', justifyContent:'space-between', gap:6, flexWrap:'wrap'},
  label: {fontSize:13, color:'#bbc5c0', fontFamily:FONTS.bodyMedium},
  amount: {fontSize:18, color:COLORS.text, fontFamily:FONTS.bodySemiBold, fontVariant:['tabular-nums']},
  caption: {fontSize:13, lineHeight:18, color:COLORS.green, fontFamily:FONTS.bodyMedium},
  folio: {fontSize:11, color:'#a1ada6', fontFamily:FONTS.bodyMedium, letterSpacing:0.4},
});
