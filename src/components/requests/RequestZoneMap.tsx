/**
 * RequestZoneMap — mapa de zona aproximada compartido entre las tarjetas
 * de solicitud del grupo (ExpressCard y ScheduledRequestCard).
 *
 * Extraído del MapSection de ExpressCard SIN cambios de comportamiento.
 * IMPORTANTE: no agregar provider={PROVIDER_GOOGLE} ni quitar liteMode —
 * se intentó (Lote M) y rompió el render del mapa en el dispositivo del
 * usuario; decisión de producto 2026-07-04: el mapa se queda con el
 * provider default de la plataforma aunque los colores difieran del
 * EARTH_STYLE de las pantallas de detalle. La animación vale más.
 *
 * Con userLocation muestra la ruta grupo→zona con instrumentos animados;
 * sin él, solo el círculo de zona. El offset de privacidad (~±220 m + radio
 * 310 m) lo calcula el caller con privacyOffsetZone de utils/mapUtils —
 * la dirección exacta NUNCA pasa por aquí.
 */
import ServiceRoute, {ServiceIcon} from './ServiceRoute';
import React from 'react';
import { useIsFocused } from '@react-navigation/native';
import { Image, Platform, StyleSheet, Text, View } from 'react-native';
import MapView, { Circle, Marker, Polyline } from 'react-native-maps';

import { COLORS, FONTS } from '../../config/theme';
import { EARTH_STYLE } from '../../constants/mapStyle';
import { cameraForPoints, isUsablePoint, mapRegionForPoints } from '../../utils/mapUtils';

// 2026-12-22: se probó acercar el punto lejano con clampDistanceKm (existía,
// nunca se usaba) para que la tarjeta no se viera tan alejada con el
// proveedor en otra ciudad. Se quitó a propósito: mostrar al proveedor cerca
// del evento cuando no lo está es mentir sobre dónde está — peor que un mapa
// alejado. Si algún día hace falta acotar el zoom, que sea en la cámara
// (altitud/zoom máximo), nunca moviendo el punto real que se dibuja.

export const MAP_H = 170;

export const EVENT_LABELS: Record<string, string> = {
  fiesta_privada: 'Fiesta privada',
  boda:           'Boda',
  cumpleanos:     'Cumpleaños',
  graduacion:     'Graduación',
  empresarial:    'Empresarial',
  otro:           'Evento',
};

export function fmtDate(d: string) {
  // ⚠️ 'YYYY-MM-DD' a secas se parsea como medianoche UTC → en México
  // (UTC-6) se pintaba UN DÍA ANTES del que pidió el cliente. Anclamos a
  // mediodía local para que la fecha mostrada sea SIEMPRE la solicitada.
  try {
    const iso = /^\d{4}-\d{2}-\d{2}$/.test(d) ? `${d}T12:00:00` : d;
    return new Date(iso).toLocaleDateString('es-MX', { weekday: 'short', day: 'numeric', month: 'short' });
  }
  catch { return d; }
}

interface RequestZoneMapProps {
  genre?: string | null;
  client?: boolean;
  mapId:          string;
  center:         { latitude: number; longitude: number } | null;
  userLocation?:  { latitude: number; longitude: number } | null;
  groupPhotoUrl?: string | null;
  centerPhotoUrl?: string | null;  // foto de quien esta en `center`: en la
                                    // pantalla del grupo es la del cliente; en
                                    // la del cliente es la suya propia (su
                                    // evento SIEMPRE es `center`). Opcional —
                                    // sin ella, `center` solo muestra el
                                    // circulo de zona, como antes.
  zoneLabelRight?: number;   // corre el chip "Zona aproximada" cuando la tarjeta pone una X encima
  typeLabel?:      string;   // chip arriba-izquierda: "⚡ Express" / "📅 Programada".
                             // Sin chip de género: el grupo ya sabe su género — si la
                             // solicitud le llegó es porque el cliente pidió ese género.
}

const RequestZoneMap = React.memo(function RequestZoneMap({
  mapId, genre, client, center, userLocation, groupPhotoUrl, centerPhotoUrl, zoneLabelRight = 10, typeLabel,
}: RequestZoneMapProps) {
  // El mapa nativo SOLO vive mientras su pantalla esta al frente. React
  // Navigation deja montadas las pantallas por las que ya pasaste, asi que
  // tras un rato en la app habia decenas de MKMapView vivos a la vez; iOS deja
  // de encuadrar los nuevos y los pinta en vista mundial, con los puntos
  // encimados. Es exactamente el "al principio jala bien y despues falla" que
  // se reporto tres veces (2026-12-22). Al salir de la pantalla se libera, y al
  // volver se vuelve a dibujar.
  const enPantalla = useIsFocused();

  if (!center) return (
    <View style={[s.mapWrap, {alignItems: 'center', justifyContent: 'center', gap: 6}]} pointerEvents="none">
      <ServiceIcon genre={genre} size={24} />
      {typeLabel && <Text style={s.typeTx}>{typeLabel}</Text>}
      <Text style={[s.zoneLabelTx, {fontSize: 12}]}>Zona sin coordenadas disponibles</Text>
    </View>
  );
  // Una coordenada inservible (0,0, NaN o fuera de rango) encuadraba el mapa
  // entre el evento y la nada, dejando todo encimado en el centro. Si el punto
  // del proveedor no sirve, se dibuja solo la zona del evento — que es cierto —
  // en vez de una ruta inventada (2026-12-22).
  const routeFrom = isUsablePoint(userLocation) ? userLocation! : null;

  if (!enPantalla) return (
    <View style={[s.mapWrap, {alignItems: 'center', justifyContent: 'center', gap: 6}]} pointerEvents="none">
      <ServiceIcon genre={genre} size={24} />
      {typeLabel && <Text style={s.typeTx}>{typeLabel}</Text>}
      <Text style={[s.zoneLabelTx, {fontSize: 12}]}>Zona aprox.</Text>
    </View>
  );

  // ── Map config ─────────────────────────────────────────────────────────────
  const region = routeFrom ? mapRegionForPoints(routeFrom, center) : null;
  let mapProps: object;
  if (Platform.OS === 'ios') {
    mapProps = { camera: routeFrom
      ? cameraForPoints(routeFrom, center)
      : { center: { latitude: center.latitude, longitude: center.longitude }, pitch: 0, heading: 0, altitude: 9000 } };
  } else if (region) {
    mapProps = { initialRegion: region };
  } else {
    mapProps = {
      initialRegion: { latitude: center.latitude, longitude: center.longitude, latitudeDelta: 0.072, longitudeDelta: 0.072 },
      liteMode: true as true,
    };
  }

  return (
    <View style={s.mapWrap}>
      <MapView
        /* El `key` remonta el mapa nativo entero cuando cambia. Con las
           coordenadas crudas, cualquier temblor del GPS (metros) remontaba
           TODOS los mapas visibles; tras un rato en la app, iOS deja de
           encuadrar los mapas nuevos y los pinta en vista mundial, con los
           puntos encimados. Redondeado a 3 decimales (~110 m) un evento
           distinto sigue teniendo su propio mapa, pero el temblor ya no
           remonta nada (2026-12-22). */
        key={[mapId, center.latitude.toFixed(3), center.longitude.toFixed(3),
              routeFrom?.latitude.toFixed(3), routeFrom?.longitude.toFixed(3)].join(':')}
        style={StyleSheet.absoluteFill}
        customMapStyle={EARTH_STYLE}
        scrollEnabled={false}
        zoomEnabled={false}
        rotateEnabled={false}
        pitchEnabled={false}
        pointerEvents="none"
        {...mapProps}
      >
        <Circle center={center} radius={310} strokeColor="rgba(0,230,118,0.65)" fillColor="rgba(0,230,118,0.13)" strokeWidth={2} />
        {centerPhotoUrl && (
          <Marker coordinate={center} anchor={{ x: 0.5, y: 0.5 }} tracksViewChanges={false}>
            <View style={s.groupMarker}>
              <Image source={{ uri: centerPhotoUrl }} style={s.groupMarkerImg} />
            </View>
          </Marker>
        )}
        {routeFrom && (
          <>
            <Polyline coordinates={[routeFrom, center]} strokeColor={COLORS.green} strokeWidth={2} />
            <Marker coordinate={routeFrom} anchor={{ x: 0.5, y: 0.5 }} tracksViewChanges={false}>
              <View style={s.groupMarker}>
                {groupPhotoUrl
                  ? <Image source={{ uri: groupPhotoUrl }} style={s.groupMarkerImg} />
                  : <View style={s.groupMarkerFallback} />}
              </View>
            </Marker>
            <ServiceRoute path={[routeFrom, center]} genre={genre} client={client} />
          </>
        )}
      </MapView>

      <View style={[s.zoneLabel, { right: zoneLabelRight }]} pointerEvents="none">
        <Text style={s.zoneLabelTx}>Zona aprox.</Text>
      </View>
      {typeLabel ? (
        <View style={s.typeChip} pointerEvents="none">
          <ServiceIcon genre={genre} size={12} />
          <Text style={s.typeTx}>{typeLabel}</Text>
        </View>
      ) : null}
    </View>
  );
}, (prev, next) =>
  prev.genre === next.genre && prev.client === next.client &&
  prev.center?.latitude === next.center?.latitude && prev.center?.longitude === next.center?.longitude &&
  prev.mapId         === next.mapId         &&
  prev.groupPhotoUrl === next.groupPhotoUrl &&
  prev.centerPhotoUrl === next.centerPhotoUrl &&
  prev.zoneLabelRight === next.zoneLabelRight &&
  prev.typeLabel     === next.typeLabel     &&
  // Redondeado igual que el `key`: un cambio de GPS de metros no tiene por qué
  // repintar el mapa ni reaplicar la camara en iOS (2026-12-22).
  near(prev.userLocation?.latitude,  next.userLocation?.latitude)  &&
  near(prev.userLocation?.longitude, next.userLocation?.longitude)
);

function near(a?: number | null, b?: number | null) {
  if (a == null || b == null) return a == null && b == null;
  return Math.abs(a - b) < 0.001;
}

export default RequestZoneMap;

const s = StyleSheet.create({
  mapWrap: { height: MAP_H, overflow: 'hidden', borderBottomWidth: 1, borderBottomColor: 'rgba(0,230,118,0.10)' },

  zoneLabel:   { position: 'absolute', top: 10, right: 10, backgroundColor: 'rgba(0,0,0,0.60)', borderRadius: 20, paddingHorizontal: 8, paddingVertical: 4, borderWidth: 1, borderColor: 'rgba(255,255,255,0.10)' },
  zoneLabelTx: { fontFamily: FONTS.body, fontSize: 9, color: 'rgba(255,255,255,0.55)', letterSpacing: 0.3 },
  typeChip: { position: 'absolute', top: 10, left: 10, flexDirection: 'row', alignItems: 'center', gap: 4, backgroundColor: 'rgba(0,0,0,0.72)', borderRadius: 20, paddingHorizontal: 8, paddingVertical: 4, borderWidth: 1, borderColor: 'rgba(0,230,118,0.28)' },
  typeTx:   { fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.green, letterSpacing: 0.4, textTransform: 'uppercase' },

  groupMarker:        { width: 34, height: 34, borderRadius: 17, overflow: 'hidden', borderWidth: 2.5, borderColor: COLORS.green },
  groupMarkerImg:     { width: '100%', height: '100%' },
  groupMarkerFallback:{ width: '100%', height: '100%', backgroundColor: COLORS.green },
  instrEmoji:         { fontSize: 15 },
});
