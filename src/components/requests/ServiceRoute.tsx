import React, {useEffect, useState} from 'react';
import {AccessibilityInfo, AppState, StyleSheet, View} from 'react-native';
import {Marker} from 'react-native-maps';
import {CakeSlice, Camera, Armchair, Drum, Guitar, Headphones, House, MapPin,
  Martini, Mic, Music2, PartyPopper, Speaker, Truck, Utensils} from 'lucide-react-native';
import {routePosition, RoutePoint, serviceSymbol} from '../../utils/serviceRoute';
import {COLORS} from '../../config/theme';

const icons = {cake: CakeSlice, camera: Camera, chair: Armchair, drum: Drum, guitar: Guitar,
  dj: Headphones, venue: House, service: MapPin, drink: Martini, mic: Mic, music: Music2,
  party: PartyPopper, speaker: Speaker, truck: Truck, food: Utensils};

export function ServiceIcon({genre, size = 15, color = COLORS.green}: {
  genre?: string | null; size?: number; color?: string;
}) {
  const Icon = icons[serviceSymbol(genre)];
  return <Icon size={size} color={color} strokeWidth={2.25} />;
}

export default function ServiceRoute({path, genre, client = false}: {
  path: readonly RoutePoint[]; genre?: string | null; client?: boolean;
}) {
  const symbol = serviceSymbol(genre);
  const [ready, setReady] = useState('');
  useEffect(() => {
    // Android snapshots the marker before its SVG is ready on the first frame.
    const timeout = setTimeout(() => setReady(symbol), 500);
    return () => clearTimeout(timeout);
  }, [symbol]);
  // El primer cuarto del ciclo de ida y vuelta es el centro del recorrido.
  const [phase,setPhase] = useState(0.25);
  useEffect(() => {
    let alive = true, reduced = true, active = AppState.currentState === 'active';
    let timer: ReturnType<typeof setInterval> | undefined;
    const sync = () => {
      if (timer) clearInterval(timer);
      if (!active || reduced) { setPhase(0.25); return; }
      const start = Date.now();
      timer = setInterval(() => setPhase((Date.now() - start) / 4400), 80);
    };
    const app = AppState.addEventListener('change', state => {active = state === 'active'; sync();});
    const motion = AccessibilityInfo.addEventListener('reduceMotionChanged', value => {reduced = value; sync();});
    AccessibilityInfo.isReduceMotionEnabled().then(value => {
      if (alive) {reduced = value; sync();}
    }).catch(() => {});
    return () => {alive = false; if (timer) clearInterval(timer); app.remove(); motion.remove();};
  }, []);
  const point = routePosition(path, phase, client);
  if (!point) return null;
  return <Marker key={symbol} coordinate={point} anchor={{x: 0.5,y: 0.5}}
    tracksViewChanges={ready !== symbol} zIndex={4} tappable={false}>
    <View collapsable={false} style={s.badge}>
      <ServiceIcon genre={genre} />
    </View>
  </Marker>;
}
const s = StyleSheet.create({
  badge: {width: 27, height: 27, borderRadius: 14, backgroundColor: '#061E17',
    alignItems: 'center', justifyContent: 'center', borderWidth: 1.5, borderColor: COLORS.green},
});
