import React, {useEffect, useState} from 'react';
import {View} from 'react-native';
import * as Location from 'expo-location';
import {supabase} from '../../config/supabase';
import {eventCardCenter, requestMapCenter} from '../../utils/mapUtils';
import type {RoutePoint} from '../../utils/serviceRoute';
import RequestZoneMap from './RequestZoneMap';

// Una notificación puede traer solo la reserva. Resolver la zona por separado
// para que la falta de datos del mapa no bloquee la confirmación del evento.
export default function ReservationZoneMap({reservation, clientPhoto}: {
  reservation: {id: string; quote_id?: string | null; event_request_id?: string | null;
    group?: {genre?: string; profile_image?: string} | null};
  clientPhoto?: string | null;
}) {
  const [origin, setOrigin] = useState<RoutePoint | null>(null);
  const [extra, setExtra] = useState<{center: RoutePoint | null; genre?: string; photo?: string}>();
  useEffect(() => {
    let live = true;
    Location.getForegroundPermissionsAsync().then(async ({granted}) => {
      if (!live || !granted) return;
      const pos = await Location.getLastKnownPositionAsync({maxAge: 300000});
      if (live && pos) setOrigin({latitude:pos.coords.latitude, longitude:pos.coords.longitude});
    }).catch(() => {});
    const load = async () => {
      const {data} = await supabase.from('reservations')
        .select('id,group:groups!group_id(genre,profile_image),quote:quotes!quote_id(latitude,longitude,event_municipio),event_request:event_requests!event_request_id(genre,latitude,longitude,event_lat,event_lng,location_city,location_municipio)')
        .eq('id', reservation.id).maybeSingle();
      if (!live || !data) return;
      const first = <T,>(value: T | T[] | null) => Array.isArray(value) ? value[0] : value;
      const group = first(data.group), request = first(data.event_request), quote = first(data.quote);
      setExtra({center: eventCardCenter({quote,event_request:request}) ?? requestMapCenter(request) ?? requestMapCenter(quote),
        genre: request?.genre || group?.genre, photo: group?.profile_image});
    };
    void load().catch(() => {});
    return () => { live = false; };
  }, [reservation.id]);
  const center = eventCardCenter(reservation) ?? extra?.center;
  if (!center) return null;
  return (
    <View style={{overflow:'hidden', borderRadius:12, marginBottom:12}}>
      <RequestZoneMap mapId={reservation.id} center={center} userLocation={origin}
        genre={extra?.genre || reservation.group?.genre} centerPhotoUrl={clientPhoto}
        groupPhotoUrl={extra?.photo || reservation.group?.profile_image}
        typeLabel={reservation.event_request_id ? 'Express' : 'Evento'} />
    </View>
  );
}
