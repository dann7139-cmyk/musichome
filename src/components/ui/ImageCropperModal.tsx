/**
 * ImageCropperModal — recorte con marco REAL + pellizcar para acercar/alejar
 * y arrastrar para reposicionar, antes de subir una imagen de anuncio.
 *
 * Petición real (2026-09-20): "quiero que aparezca el marco tal cual como
 * sale el anuncio... que pueda acercar la imagen o alejarla... para dejar
 * bien el anuncio y no se vea mal... poderla dejar al ras". Antes se usaba
 * el cropper nativo del picker (`allowsEditing` con `aspect` fijo) — no
 * mostraba el marco REAL de cada espacio (banner vs. perfil tienen relación
 * de aspecto distinta y dependiente del ancho de pantalla) y su UI de recorte
 * es muy limitada (sin pellizcar en muchos dispositivos).
 *
 * Hallazgo real (2026-09-20, mismo día): la primera versión usaba
 * react-native-gesture-handler + Reanimated (Gesture.Pinch/Pan) — la PRIMERA
 * vez que esa combinación se usaba en esta app para un gesto interactivo
 * (antes Reanimated solo animaba cosas por tiempo, nunca por gestos de
 * pantalla) y el usuario reportó "no puedo mover la imagen para hacerle más
 * zoom" — no se puede probar en un dispositivo real desde aquí, así que en
 * vez de perseguir a ciegas un problema de versiones/enlace nativo, se
 * reescribió con PanResponder — la API de gestos que trae React Native
 * DESDE SIEMPRE (sin librería aparte, sin plugin de Babel, cero riesgo de
 * desajuste de versiones) y rastreo manual del pellizco con los 2 dedos.
 *
 * El zoom nunca baja de "cubrir el marco completo" — no se puede dejar un
 * hueco vacío dentro del marco, siempre queda "al ras".
 */
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Dimensions,
  Modal,
  PanResponder,
  Pressable,
  StyleSheet,
  Text,
  View,
  Image as RNImage,
} from 'react-native';
import * as ImageManipulator from 'expo-image-manipulator';
import { Check, Move, X, ZoomIn } from 'lucide-react-native';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';

const { width: SCREEN_W, height: SCREEN_H } = Dimensions.get('window');
const MAX_USER_ZOOM = 4;
const OUTPUT_WIDTH  = 1200;

// Alto real (px) de cada espacio de anuncio tal cual se renderiza hoy en la
// app — fuente única para calcular el marco del recortador desde cualquier
// pantalla que suba/edite estas imágenes (CreateAdvertisementScreen.tsx,
// AdApprovalScreen.tsx). El ancho SIEMPRE es el ancho de contenido del
// dispositivo (pantalla - SPACING.xl a cada lado), calculado por quien
// llama con useWindowDimensions() — aquí solo vive el alto fijo.
//  · Banner Home: BannerAdCarousel.tsx — alto fijo 132.
//  · Anuncio en Perfil: GroupDetailScreen.tsx — alto fijo 170.
export const BANNER_HEIGHT_PX     = 132;
export const PROFILE_AD_HEIGHT_PX = 170;

export interface CroppedImage {
  uri:    string;
  width:  number;
  height: number;
}

interface Props {
  visible:      boolean;
  imageUri:     string | null;
  imageWidth:   number | null;   // px naturales (asset.width del picker)
  imageHeight:  number | null;
  aspectRatio:  number;          // ancho/alto REAL como se ve en la app
  frameLabel:   string;          // "Así se ve en tu Banner" / "...en el Perfil"
  onCancel:     () => void;
  onDone:       (result: CroppedImage) => void;
}

function dist(a: { pageX: number; pageY: number }, b: { pageX: number; pageY: number }): number {
  return Math.hypot(a.pageX - b.pageX, a.pageY - b.pageY);
}

export default function ImageCropperModal({
  visible, imageUri, imageWidth, imageHeight, aspectRatio, frameLabel, onCancel, onDone,
}: Props) {
  const [processing, setProcessing] = useState(false);

  // Marco: ancho disponible con margen lateral, alto derivado del aspect
  // ratio REAL (ya viene calculado por el llamador con el ancho de ESTE
  // dispositivo — mismo cálculo que hace la pantalla real del anuncio).
  const FRAME_W = Math.round(SCREEN_W - SPACING.xl * 2);
  const FRAME_H = Math.round(FRAME_W / aspectRatio);

  const imgW = imageWidth  && imageWidth  > 0 ? imageWidth  : 1000;
  const imgH = imageHeight && imageHeight > 0 ? imageHeight : 1000;
  // "Cover": la escala mínima con la que la imagen ya cubre el marco
  // completo, sin huecos — el usuario nunca puede bajar de aquí.
  const baseScale = Math.max(FRAME_W / imgW, FRAME_H / imgH);
  const maxScale  = baseScale * MAX_USER_ZOOM;

  // Estado visual (dispara el re-render) — el ref de abajo es la fuente de
  // verdad que usa el propio gesto mientras se mueve el dedo, así nunca lee
  // un valor "viejo" atrapado en el closure del PanResponder.
  const [, bump] = useState(0);
  const g = useRef({
    scale: baseScale, tx: 0, ty: 0,
    isPinch: false, startDist: 0, startScale: baseScale,
    lastX: null as number | null, lastY: null as number | null,
  }).current;

  const clampScale = (s: number) => Math.min(Math.max(s, baseScale), maxScale);
  const clampTx = (v: number, s: number) => {
    const max = Math.max(0, (imgW * s - FRAME_W) / 2);
    return Math.min(Math.max(v, -max), max);
  };
  const clampTy = (v: number, s: number) => {
    const max = Math.max(0, (imgH * s - FRAME_H) / 2);
    return Math.min(Math.max(v, -max), max);
  };

  // Reset cada vez que se abre con una imagen/relación de aspecto nueva
  useEffect(() => {
    if (visible) {
      g.scale = baseScale; g.tx = 0; g.ty = 0;
      g.isPinch = false; g.lastX = null; g.lastY = null;
      bump(n => n + 1);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [visible, imageUri, aspectRatio]);

  const panResponder = useMemo(() => PanResponder.create({
    onStartShouldSetPanResponder: () => true,
    onStartShouldSetPanResponderCapture: () => true,
    onMoveShouldSetPanResponder: () => true,
    onMoveShouldSetPanResponderCapture: () => true,

    onPanResponderGrant: (evt) => {
      const touches = evt.nativeEvent.touches;
      g.isPinch = touches.length === 2;
      g.startDist = g.isPinch ? dist(touches[0], touches[1]) : 0;
      g.startScale = g.scale;
      g.lastX = touches[0]?.pageX ?? null;
      g.lastY = touches[0]?.pageY ?? null;
    },

    onPanResponderMove: (evt) => {
      const touches = evt.nativeEvent.touches;

      if (touches.length === 2) {
        // Pellizcar con 2 dedos — acercar/alejar
        if (!g.isPinch) {
          g.isPinch = true;
          g.startDist = dist(touches[0], touches[1]);
          g.startScale = g.scale;
        }
        const newDist = dist(touches[0], touches[1]);
        const factor = g.startDist > 0 ? newDist / g.startDist : 1;
        g.scale = clampScale(g.startScale * factor);
        g.tx = clampTx(g.tx, g.scale);
        g.ty = clampTy(g.ty, g.scale);
        bump(n => n + 1);
        return;
      }

      // 1 dedo — arrastrar para reposicionar
      const touch = touches[0];
      if (!touch) return;
      if (g.isPinch || g.lastX == null || g.lastY == null) {
        // Se acaba de soltar un dedo (veníamos de pellizcar) — solo fija el
        // punto de partida, sin mover nada este cuadro (evita un salto).
        g.isPinch = false;
        g.lastX = touch.pageX;
        g.lastY = touch.pageY;
        return;
      }
      const dx = touch.pageX - g.lastX;
      const dy = touch.pageY - g.lastY;
      g.lastX = touch.pageX;
      g.lastY = touch.pageY;
      g.tx = clampTx(g.tx + dx, g.scale);
      g.ty = clampTy(g.ty + dy, g.scale);
      bump(n => n + 1);
    },

    onPanResponderRelease: () => {
      g.isPinch = false; g.lastX = null; g.lastY = null;
    },
    onPanResponderTerminate: () => {
      g.isPinch = false; g.lastX = null; g.lastY = null;
    },
    // Nunca cede el gesto a un padre (ScrollView, etc.) a media jalada
    onPanResponderTerminationRequest: () => false,
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }), [baseScale, maxScale, imgW, imgH, FRAME_W, FRAME_H]);

  const handleConfirm = async () => {
    if (!imageUri) return;
    setProcessing(true);
    try {
      const S = g.scale;
      // Ventana del marco expresada en coordenadas de la imagen MOSTRADA
      // (tamaño natural × S), luego convertida a píxeles NATURALES (÷S).
      const cropXDisp = (imgW * S - FRAME_W) / 2 - g.tx;
      const cropYDisp = (imgH * S - FRAME_H) / 2 - g.ty;
      const cropW = FRAME_W / S;
      const cropH = FRAME_H / S;
      const cropX = Math.max(0, Math.min(cropXDisp / S, imgW - cropW));
      const cropY = Math.max(0, Math.min(cropYDisp / S, imgH - cropH));

      const result = await ImageManipulator.manipulateAsync(
        imageUri,
        [
          { crop: { originX: cropX, originY: cropY, width: cropW, height: cropH } },
          { resize: { width: Math.min(OUTPUT_WIDTH, Math.round(cropW)) } },
        ],
        { compress: 0.85, format: ImageManipulator.SaveFormat.JPEG },
      );
      onDone({ uri: result.uri, width: result.width, height: result.height });
    } catch (e) {
      console.warn('[ImageCropperModal] Error al recortar:', (e as any)?.message);
      // Si el recorte falla, usar la imagen original tal cual — mejor eso
      // que dejar al usuario sin poder continuar.
      onDone({ uri: imageUri, width: imgW, height: imgH });
    } finally {
      setProcessing(false);
    }
  };

  if (!imageUri) return null;

  // onRequestClose (botón físico de atrás en Android): sin esto el back no
  // hacía nada aquí, y como quien abre este recortador deja su propia hoja
  // cerrada mientras tanto (ver pickFreeMediaInner en AdApprovalScreen),
  // conviene que SIEMPRE salga por onCancel para que esa hoja se reabra.
  return (
    <Modal visible={visible} animationType="fade" transparent={false} statusBarTranslucent onRequestClose={onCancel}>
      <View style={st.root}>
        <View style={st.header}>
          <Pressable style={st.headerBtn} onPress={onCancel} hitSlop={10}>
            <X size={20} color={COLORS.text} />
          </Pressable>
          <Text style={st.headerTitle} numberOfLines={1}>{frameLabel}</Text>
          <Pressable
            style={[st.headerBtn, st.headerBtnConfirm, processing && { opacity: 0.5 }]}
            onPress={handleConfirm}
            disabled={processing}
            hitSlop={10}
          >
            {processing
              ? <ActivityIndicator size="small" color={COLORS.bg} />
              : <Check size={20} color={COLORS.bg} />}
          </Pressable>
        </View>

        <View style={[st.stage, { height: SCREEN_H * 0.62 }]}>
          <View style={[st.frame, { width: FRAME_W, height: FRAME_H }]}>
            <View style={st.frameClip} {...panResponder.panHandlers}>
              {/* Hallazgo real (2026-09-22): antes el <Image> se dibujaba a su
                  tamaño NATURAL en píxeles (una foto de cámara moderna puede
                  ser 3000-4000 de lado) y se reducía después con
                  `transform: scale` — eso pide a la vista nativa componer una
                  superficie enorme en cada frame del pellizco/arrastre, y es
                  justo lo que se sentía "trabado" y con el zoom poco fino.
                  Ahora se dibuja ya al tamaño de "cover" (imgW/imgH ×
                  baseScale — el mismo tamaño que ocupa al abrir el
                  recortador) y el pellizco solo aplica un factor RELATIVO
                  (g.scale/baseScale, arranca en 1) encima de eso — visualmente
                  idéntico (misma matemática, solo cambia la unidad), pero la
                  vista nativa nunca es más grande de lo que realmente se ve. */}
              <RNImage
                source={{ uri: imageUri }}
                resizeMode="cover"
                style={{
                  width: imgW * baseScale,
                  height: imgH * baseScale,
                  transform: [
                    { translateX: g.tx },
                    { translateY: g.ty },
                    { scale: g.scale / baseScale },
                  ],
                }}
              />
            </View>
            <View style={st.frameBorder} pointerEvents="none" />
          </View>
        </View>

        <View style={st.hintRow}>
          <ZoomIn size={14} color={COLORS.muted2} />
          <Text style={st.hintText}>Pellizca con 2 dedos para acercar</Text>
          <View style={st.hintDivider} />
          <Move size={14} color={COLORS.muted2} />
          <Text style={st.hintText}>Arrastra con 1 dedo para mover</Text>
        </View>

        <Text style={st.frameCaption}>
          Así se ve exactamente en la app — la imagen siempre llena el marco, sin huecos.
        </Text>

        <Pressable
          style={[st.confirmBtn, processing && { opacity: 0.6 }]}
          onPress={handleConfirm}
          disabled={processing}
        >
          {processing
            ? <ActivityIndicator color={COLORS.bg} />
            : <Text style={st.confirmBtnText}>Usar este recorte</Text>}
        </Pressable>
      </View>
    </Modal>
  );
}

const st = StyleSheet.create({
  root: { flex: 1, backgroundColor: COLORS.bg, paddingTop: 50 },
  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.lg, marginBottom: 18,
  },
  headerBtn: {
    width: 40, height: 40, borderRadius: 20,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerBtnConfirm: { backgroundColor: COLORS.green, borderColor: COLORS.green },
  headerTitle: {
    flex: 1, textAlign: 'center', marginHorizontal: 10,
    fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text,
  },
  stage: { alignItems: 'center', justifyContent: 'center' },
  frame: {
    borderRadius: RADIUS.lg, overflow: 'hidden',
    backgroundColor: '#000',
  },
  frameClip: { flex: 1, overflow: 'hidden' },
  frameBorder: {
    position: 'absolute', top: 0, left: 0, right: 0, bottom: 0,
    borderWidth: 2, borderColor: COLORS.green, borderRadius: RADIUS.lg,
  },
  hintRow: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6,
    marginTop: 18,
  },
  hintText: { fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted2 },
  hintDivider: { width: 1, height: 12, backgroundColor: COLORS.border, marginHorizontal: 4 },
  frameCaption: {
    fontFamily: FONTS.body, fontSize: 11.5, color: COLORS.muted,
    textAlign: 'center', paddingHorizontal: SPACING.xl, marginTop: 8,
  },
  confirmBtn: {
    marginTop: 'auto', marginHorizontal: SPACING.xl, marginBottom: 30,
    backgroundColor: COLORS.green, borderRadius: RADIUS.lg,
    paddingVertical: 15, alignItems: 'center', justifyContent: 'center',
  },
  confirmBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 15, color: COLORS.bg },
});
