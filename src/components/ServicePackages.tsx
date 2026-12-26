import React, { useEffect, useRef, useState } from 'react';
import { Alert, Image, Modal, Pressable, ScrollView, Text, View } from 'react-native';
import { useTranslation } from 'react-i18next';
import { COLORS as C, FONTS } from '../config/theme';
import { supabase } from '../config/supabase';
import { usePricingConfig } from '../hooks/usePricingConfig';
import { calcClientPrice } from '../utils/calculations';
import { packageMinimum, packageTimingIssue, readPackageTime, offersPackages, packageCurrency, safePackageText } from '../utils/servicePackages';
import { Images, Play, Package as PackageIcon } from 'lucide-react-native';
import VideoPlayer from './ui/VideoPlayer';

type Photo = { id: string; url: string };
type Package = {
  slot: string;
  name: string;
  price: number | null;
  includes_text: string | null;
  includes_alcohol: boolean;
  gallery_photo_id?: string | null;
  // sql/797: varias fotos y UN video por paquete.
  gallery_photo_ids?: string[] | null;
  video_id?: string | null;
};
const bold = { fontFamily: FONTS.bodySemiBold, color: C.text, fontSize: 14 };
const small = { fontFamily: FONTS.body, color: C.muted2, fontSize: 12, lineHeight: 17 };

function usePhotos(group: string, enabled: boolean, photoKeys = '') {
  const [photos, set] = useState<Photo[]>([]);
  useEffect(() => {
    let live = true;
    set([]);
    if (enabled) {
      const query = supabase.from('group_event_posts')
        .select('photos:group_event_photos!inner(id,url)')
        .eq('group_id', group)
        .eq('status', 'approved')
        .order('created_at', { ascending: false });
      const request = photoKeys ? query.in('photos.id', photoKeys.split(',')) : query.limit(30);
      void request.then(({ data }) => {
        if (live && data) set(data.flatMap(post => post.photos ?? []));
      });
    }
    return () => {
      live = false;
    };
  }, [enabled, group, photoKeys]);
  return photos;
}

// The optional gallery column may not yet be installed on this server.
export function usePackageGallery(enabled: boolean) {
  const [available, set] = useState(false);
  useEffect(() => {
    let live = true;
    if (!enabled) return;
    void supabase
      .from('service_packages')
      .select('gallery_photo_id')
      .limit(0)
      .then(({ error }) => {
        if (live) set(!error);
      });
    return () => {
      live = false;
    };
  }, [enabled]);
  return available;
}

export function PackagePhoto({
  group,
  value,
  change,
}: {
  group: string;
  value?: string | null;
  change: (id: string | null) => void;
}) {
  const [open, toggle] = useState(false);
  const photos = usePhotos(group, open);
  return (
    <View>
      <Pressable onPress={() => toggle(!open)} style={{ paddingVertical: 12 }}>
        <Text style={{ ...bold, color: C.green }}>
          {value ? 'Cambiar foto' : 'Elegir foto de la galería'}
        </Text>
      </Pressable>
      {/* Sin fotos aprobadas el carrete salía vacío y parecía que la opción no
          existía (reportado 2026-12-22). Aquí NO se sube una foto nueva a
          propósito: el paquete enlaza una foto que ya pasó por revisión, para
          que nadie publique una imagen sin aprobar colándola por el paquete. */}
      {open && photos.length === 0 && (
        <Text style={{ ...small, paddingBottom: 10 }}>
          Todavía no tienes fotos aprobadas. Sube fotos a tu galería y, en cuanto
          se aprueben, aquí las podrás elegir para este paquete.
        </Text>
      )}
      {open && (
        <ScrollView horizontal>
          <Pressable onPress={() => change(null)} style={{ padding: 10 }}>
            <Text style={small}>Usar foto de perfil</Text>
          </Pressable>
          {photos.map(p => (
            <Pressable
              key={p.id}
              accessibilityLabel="Elegir foto"
              onPress={() => {
                change(p.id);
                toggle(false);
              }}
            >
              <Image
                source={{ uri: p.url }}
                style={{
                  width: 56,
                  height: 56,
                  borderRadius: 10,
                  marginRight: 6,
                  borderWidth: value === p.id ? 2 : 0,
                  borderColor: C.green,
                }}
              />
            </Pressable>
          ))}
        </ScrollView>
      )}
      {open && <Text style={small}>Solo se muestran fotos aprobadas de tus publicaciones.</Text>}
    </View>
  );
}


// Videos aprobados del grupo, para el video opcional de cada paquete (sql/797).
// Se guarda junto al grupo al que pertenecen en vez de vaciar la lista al
// arrancar el efecto: asi no se pinta el video de otro proveedor por un
// instante y no hace falta un setState al entrar al efecto.
function useVideos(group: string, enabled: boolean) {
  const [data, set] = useState<{ g: string; list: Array<{ id: string; url: string }> }>({ g: '', list: [] });
  useEffect(() => {
    if (!enabled) return;
    let live = true;
    void supabase
      .from('group_videos')
      .select('id,url')
      .eq('group_id', group)
      .eq('status', 'approved')
      .then(({ data: filas }) => { if (live && filas) set({ g: group, list: filas as any }); });
    return () => { live = false; };
  }, [enabled, group]);
  return data.g === group ? data.list : [];
}

function PartyPhotos({ urls, en }: { urls: string[]; en: boolean }) {
  const [index, select] = useState(0);
  const current = urls[index] ? index : 0;
  return (
    <View style={{ gap: 8 }}>
      <Image resizeMode="contain" source={{ uri: urls[current] }}
        style={{ width: '100%', height: 240, borderRadius: 14, backgroundColor: C.card2 }} />
      {urls.length > 1 && <>
        <Text style={{ color: C.text, fontFamily: FONTS.bodyMedium, fontSize: 13 }}>
          {en ? 'Photo' : 'Foto'} {current + 1} / {urls.length}
        </Text>
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: 8 }}>
          {urls.map((uri, i) => (
            <Pressable key={uri + i} accessibilityRole="button" accessibilityState={{selected:i === current}}
              accessibilityLabel={(en ? 'Photo ' : 'Foto ') + (i+1)} onPress={() => select(i)}
              style={{ borderWidth: 2, borderRadius: 10, padding: 2, borderColor: current === i ? C.green : C.border }}>
              <Image source={{ uri }} style={{ width: 54, height: 48, borderRadius: 6 }} />
            </Pressable>
          ))}
        </ScrollView>
      </>}
    </View>
  );
}

export function ServicePackages({
  group,
  preview,
  photo,
  bar,
  party,
  selected,
  disabled,
  choose,
  onSelectionChange,
}: {
  group: string;
  preview?: boolean;
  photo?: string | null;
  bar?: boolean;
  party?: boolean;
  /** Nombres de los paquetes ya elegidos. Acepta uno suelto por compatibilidad. */
  selected?: string | string[];
  disabled?: boolean;
  /** Recibe la LISTA de lo elegido y la suma en neto del proveedor. */
  choose: (pkgs: Package[], totalNeto: number) => void;
  /**
   * Cuando la pantalla de arriba quiere pintar ELLA la barra de resumen
   * (flotando abajo, con Cancelar) en vez de que salga al final de la lista.
   * Si viene, aquí no se dibuja ningún resumen. Pedido 2026-12-25.
   */
  onSelectionChange?: (pkgs: Package[], totalNeto: number) => void;
}) {
  const { i18n } = useTranslation();
  const en = i18n.language.startsWith('en');
  const [currency, setCurrency] = useState<'MXN' | 'USD'>('MXN');
  const { markupRate } = usePricingConfig(currency);
  const [rows, setRows] = useState<Package[]>([]);
  const [detalle, setDetalle] = useState<Package | null>(null);
  // El cliente puede llevar VARIOS paquetes del mismo proveedor y se suman.
  // Lo ya elegido puede llegar como lista o como texto unido ("A + B"): no se
  // parte por " + ", se compara contra los nombres REALES, que es lo único que
  // aguanta un paquete llamado "Tacos + Postre".
  const textoElegido = Array.isArray(selected) ? selected.join(' | ') : (selected ?? '');
  const [marcados, setMarcados] = useState<string[]>([]);
  const ultimaFirma = useRef('');

  useEffect(() => {
    let live = true;
    setRows([]);
    setDetalle(null);
    void supabase
      .from('service_packages')
      .select('*, provider:groups!inner(genre,country)')
      .eq('group_id', group)
      .eq('is_active', true)
      .neq('slot', 'express')
      .order('slot')
      .then(({ data }) => {
        if (!live || !data?.length) return;
        const provider = Array.isArray(data[0].provider) ? data[0].provider[0] : data[0].provider;
        const code = packageCurrency(provider?.country);
        if (!code || !offersPackages(provider?.genre, provider?.country)) return;
        setCurrency(code);
        setRows(
          data.filter(p => p.name?.trim() && safePackageText(p.name + ' ' + (p.includes_text ?? ''))),
        );
      });
    return () => {
      live = false;
    };
  }, [group]);

  const necesitaFotos = rows.some(p => !!p.gallery_photo_id || (p.gallery_photo_ids?.length ?? 0) > 0);
  const photoKeys = party ? rows.flatMap(p => p.gallery_photo_ids?.length
    ? p.gallery_photo_ids : p.gallery_photo_id ? [p.gallery_photo_id] : []).join(',') : '';
  const photos = usePhotos(group, necesitaFotos, photoKeys);
  const videos = useVideos(group, rows.some(p => !!p.video_id));

  const firma = JSON.stringify([group, selected, rows.map(p => p.name)]);
  useEffect(() => {
    if (ultimaFirma.current === firma) return;
    ultimaFirma.current = firma;
    const names = rows.map(p => p.name);
    // Un nombre corto no debe marcar otro paquete, por ejemplo Básico y Básico Plus.
    if (Array.isArray(selected)) {
      setMarcados(names.filter(name => selected.includes(name)));
      return;
    }
    const resolve = (text: string, available: string[]): string[] | null => {
      if (!text) return [];
      if (available.includes(text)) return [text];
      for (const name of available) {
        if (!text.startsWith(name + ' + ')) continue;
        const rest = resolve(text.slice(name.length + 3), available.filter(n => n !== name));
        if (rest) return [name, ...rest];
      }
      return null;
    };
    setMarcados(resolve(textoElegido, names) ?? []);
  }, [firma]);

  const paquetesMarcados = rows.filter(p => marcados.includes(p.name));
  const totalNeto = paquetesMarcados.reduce((suma, p) => suma + Number(p.price ?? 0), 0);
  const totalCliente = calcClientPrice(totalNeto, markupRate);

  if (!rows.length && !textoElegido) return null;

  const fotosDe = (p: Package) => {
    const ids = (p.gallery_photo_ids?.length ? p.gallery_photo_ids : (p.gallery_photo_id ? [p.gallery_photo_id] : []));
    const urls = ids.map(id => photos.find(f => f.id === id)?.url).filter(Boolean) as string[];
    return urls.length || party ? urls : (photo ? [photo] : []);
  };
  const videoDe = (p: Package) => videos.find(v => v.id === p.video_id)?.url ?? null;

  // El aviso hacia arriba se manda AQUI, en el toque, no en un efecto: avisarle
  // al padre desde un efecto provoca un segundo render en cadena y el linter lo
  // marca con razon.
  const alternar = (p: Package) => {
    const siguiente = marcados.includes(p.name)
      ? marcados.filter(n => n !== p.name)
      : [...marcados, p.name];
    const issue = packageTimingIssue(rows.filter(r => siguiente.includes(r.name)));
    if (issue && !marcados.includes(p.name)) {
      Alert.alert(en ? 'Check the duration' : 'Revisa la duración', issue === 'range'
        ? (en ? 'Bookings require ' + packageMinimum + ' to 12 hours. Choose another package.' : 'La reserva admite de ' + packageMinimum + ' a 12 horas. Elige otro paquete.')
        : (en ? 'Select packages with the same duration.' : 'Quita el paquete anterior o elige opciones con la misma duración.'));
      return;
    }
    setMarcados(siguiente);
    if (party || onSelectionChange) {
      const elegidosAhora = rows.filter(r => siguiente.includes(r.name));
      (onSelectionChange ?? choose)(
        elegidosAhora,
        elegidosAhora.reduce((suma, r) => suma + Number(r.price ?? 0), 0),
      );
    }
  };

  const precioDe = (p: Package) =>
    p.price != null
      ? '$' + calcClientPrice(Number(p.price), markupRate).toLocaleString('es-MX') + ' ' + currency
      : en ? 'On request' : 'Por cotizar';

  const Grid = party ? ScrollView : View;
  return (
    <View style={{ gap: 8, marginVertical: 10 }}>
      <Text style={bold}>
        {en ? 'Packages' : 'Paquetes'}
        {party ? (en ? ' · optional' : ' · opcional') : ''}
      </Text>
      {party && <Text style={{ ...small, color: C.muted2, lineHeight: 17 }}>
        {preview
          ? en ? 'Tap a photo to preview. Choose this provider to add packages.' : 'Toca la foto para ver el paquete. Elige al proveedor para agregarlo.'
          : en ? 'Tap a photo for details. Select one or more packages below.' : 'Toca la foto para ver detalles. Puedes agregar varios paquetes.'}
      </Text>}
      {/* Una sola línea de ayuda, no dos apiladas. */}
      {!party && !preview && rows.length > 0 && (
        <Text style={small}>
          {en
            ? 'Tap a photo to see the package; tap “+ Add” to choose it.'
            : 'Toca la foto para ver el paquete; toca “+ Agregar” para elegirlo.'}
          {rows.length > 1
            ? en ? ' Pick as many as you want — they add up.' : ' Puedes elegir los que quieras: se suman.'
            : ''}
        </Text>
      )}

      {/* Rejilla de tarjetas CHICAS, tres por renglón y todas del mismo tamaño
          (pedido 2026-12-25). Nada de flexGrow: con un número impar de
          paquetes, el último se estiraba a lo ancho y se veía enorme.
          La tarjeta NO es un solo botón: la foto abre el detalle (fotos, video
          y qué incluye) y el pie elige. Antes el detalle solo abría dejando el
          dedo apretado y nadie lo descubría: se tocaba y únicamente marcaba
          para cotizar, así que las fotos no se veían (reportado 2026-12-26). */}
      <Grid {...(party ? { horizontal: true, showsHorizontalScrollIndicator: true,
          contentContainerStyle: { gap: 10, paddingBottom: 8 } }
          : { style: { flexDirection: 'row' as const, flexWrap: 'wrap' as const, gap: 8 } })}>
        {rows.map(p => {
          const active = marcados.includes(p.name);
          const fotos = fotosDe(p);
          const tieneVideo = !!videoDe(p);
          return (
            <View
              key={p.slot}
              style={{
                width: party ? 128 : '31.5%',
                borderRadius: 14,
                borderWidth: active ? 2 : 1,
                borderColor: active ? C.green : C.border,
                backgroundColor: C.card,
                overflow: 'hidden',
                opacity: disabled ? 0.6 : 1,
              }}
            >
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={
                  en ? `See ${p.name}` : `Ver ${p.name}`
                }
                onPress={() => setDetalle(p)}
                style={{ width: '100%', aspectRatio: party ? 1.55 : 1, backgroundColor: C.card2 }}
              >
                {fotos[0] || (party && photo) ? (
                  <Image source={{ uri: fotos[0] || photo! }} style={{ width: '100%', height: '100%' }} resizeMode="cover" />
                ) : (
                  <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center' }}>
                    <PackageIcon size={22} color={C.muted2} />
                  </View>
                )}
                <View
                  style={{
                    position: 'absolute', left: 5, bottom: 5, flexDirection: 'row', gap: 4,
                    backgroundColor: 'rgba(0,0,0,0.6)', borderRadius: 8, paddingHorizontal: 5, paddingVertical: 2,
                  }}
                >
                  {fotos.length > 1 && <><Images size={11} color="#fff" /><Text style={{ color: '#fff', fontSize: 11 }}>{fotos.length}</Text></>}
                  {tieneVideo && <Play size={11} color="#fff" fill="#fff" />}
                  <Text style={{ color: '#fff', fontSize: 9 }}>{en ? 'See' : 'Ver'}</Text>
                </View>
                {active && (
                  <View
                    style={{
                      position: 'absolute', top: 5, right: 5, width: 22, height: 22, borderRadius: 11,
                      backgroundColor: C.green, alignItems: 'center', justifyContent: 'center',
                    }}
                  >
                    <Text style={{ color: C.bg, fontSize: 12, fontFamily: FONTS.bodySemiBold }}>✓</Text>
                  </View>
                )}
              </Pressable>
              <Pressable
                accessibilityRole={preview ? 'button' : 'checkbox'}
                accessibilityState={{ checked: active }}
                accessibilityLabel={`${p.name}, ${precioDe(p)}`}
                disabled={disabled}
                onPress={() => (preview ? setDetalle(p) : alternar(p))}
                /* `flexGrow` solo en el carrusel de la fiesta, donde el botón
                   de abajo se empuja con marginTop:'auto'. En la rejilla NO:
                   las tarjetas de un renglón se estiran a la más alta, y con
                   flexGrow el sobrante se iba al pie, dejando un hueco oscuro
                   debajo del precio (reportado 2026-12-26). */
                style={{ paddingHorizontal: 7, paddingVertical: 7, gap: party ? 5 : 1, minHeight: 46, flexGrow: party ? 1 : 0 }}
              >
                {/* Dos renglones siempre, lleve el nombre uno o dos: así todas
                    las tarjetas miden igual por sí solas y no hay nada que
                    estirar ni hueco que rellenar. */}
                <Text
                  numberOfLines={2}
                  style={{ ...bold, fontSize: 11.5, lineHeight: 15, minHeight: 30 }}
                >
                  {p.name}{readPackageTime(p.includes_text).hours ? ' · ' + readPackageTime(p.includes_text).hours + ' h' : ''}
                </Text>
                <View style={{ flexDirection: 'row', alignItems: 'center', gap: 4 }}>
                  <Text style={{ ...bold, color: C.green, fontSize: 12, flex: 1 }}>{precioDe(p)}</Text>
                </View>
                {/* Botón visible en TODAS las tarjetas, no solo en el carrusel
                    de la fiesta. En la rejilla del perfil había únicamente un
                    círculo de 18 px junto al precio y nadie entendía que había
                    que tocar debajo de la foto para elegir el paquete
                    (reportado 2026-12-26). Dice «Agregar» y no «Cotizar»
                    porque se pueden llevar varios y se suman: quien cotiza es
                    el botón «Pedir cotización» de abajo. */}
                {!preview && (
                  <Text numberOfLines={1} style={{ ...bold, textAlign: 'center', marginTop: party ? 'auto' : 4,
                    paddingVertical: party ? 6 : 7, borderRadius: 8, fontSize: party ? 12 : 11.5,
                    borderWidth: active ? 0 : 1, borderColor: C.green,
                    color: active ? C.bg : C.green, backgroundColor: active ? C.green : 'transparent' }}>
                    {active ? (en ? '✓ Remove' : '✓ Quitar') : (en ? '+ Add' : '+ Agregar')}
                  </Text>
                )}
              </Pressable>
            </View>
          );
        })}
      </Grid>

      {/* Resumen al pie: SOLO cuando la pantalla de arriba no pinta el suyo. */}
      {!preview && !onSelectionChange && paquetesMarcados.length > 0 && (
        <View
          style={{
            borderRadius: 14, borderWidth: 1, borderColor: C.green,
            backgroundColor: 'rgba(0,230,118,0.10)', padding: 12, gap: 8,
          }}
        >
          <Text style={small}>
            {paquetesMarcados.length === 1
              ? en ? '1 package selected' : '1 paquete elegido'
              : `${paquetesMarcados.length} ${en ? 'packages selected' : 'paquetes elegidos'}`}
          </Text>
          <Text style={{ ...bold, fontSize: 18, color: C.green }}>
            {totalNeto > 0 && (!party || paquetesMarcados.every(p => Number(p.price) > 0))
              ? '$' + totalCliente.toLocaleString('es-MX') + ' ' + currency
              : en ? 'Price on request' : 'Por cotizar'}
          </Text>
          {party ? <Text style={{ ...small, color: C.text }}>{paquetesMarcados.map(p => p.name).join(' · ')}</Text> :
          <View style={{ flexDirection: 'row', gap: 8 }}>
            <Pressable
              disabled={disabled}
              onPress={() => setMarcados([])}
              style={{ paddingVertical: 13, paddingHorizontal: 16, borderRadius: 12, borderWidth: 1, borderColor: C.border, minHeight: 46, justifyContent: 'center' }}
            >
              <Text style={{ ...bold, color: C.muted2 }}>{en ? 'Cancel' : 'Cancelar'}</Text>
            </Pressable>
            <Pressable
              disabled={disabled}
              onPress={() => choose(paquetesMarcados, totalNeto)}
              style={{ flex: 1, paddingVertical: 13, borderRadius: 12, backgroundColor: C.green, opacity: disabled ? 0.5 : 1, minHeight: 46, justifyContent: 'center' }}
            >
              <Text style={{ ...bold, textAlign: 'center', color: C.bg }}>
                {en ? 'Request quote' : 'Pedir cotización'}
              </Text>
            </Pressable>
          </View>}
        </View>
      )}

      {!preview && !onSelectionChange && (
        <Pressable
          disabled={disabled}
          onPress={() => { setMarcados([]); choose([], 0); }}
          style={{ paddingVertical: 12, minHeight: 44, justifyContent: 'center' }}
        >
          <Text style={{ ...bold, color: C.green }}>
            {en ? 'Request a custom quote' : 'Prefiero una cotización personalizada'}
          </Text>
        </Pressable>
      )}

      {/* Detalle: fotos, video y todo lo que incluye. Abre al tocar la foto, y
          desde aquí se agrega o se quita de la selección. */}
      <Modal visible={!!detalle} transparent animationType="slide" onRequestClose={() => setDetalle(null)}>
        <Pressable style={{ flex: 1, backgroundColor: 'rgba(0,0,0,0.6)' }} onPress={() => setDetalle(null)} />
        <View style={{ maxHeight: '85%', backgroundColor: C.bg, borderTopLeftRadius: 20, borderTopRightRadius: 20, padding: 16, gap: 10 }}>
          {detalle && (
            <>
              <View style={{ flexDirection: 'row', alignItems: 'center', gap: 10 }}>
                <Text style={{ ...bold, fontSize: 17, flex: 1 }}>{detalle.name}</Text>
                <Pressable onPress={() => setDetalle(null)} hitSlop={10} style={{ minHeight: 44, justifyContent: 'center' }}>
                  <Text style={{ ...bold, color: C.muted2 }}>✕</Text>
                </Pressable>
              </View>
              <ScrollView style={{ flexShrink: 1 }} contentContainerStyle={{ gap: 10, paddingBottom: 6 }}>
                {party && !fotosDe(detalle).length && !videoDe(detalle) &&
                  <Text style={small}>{en ? 'No media available for this package.' : 'Sin fotos ni video disponibles para este paquete.'}</Text>}
                {party && fotosDe(detalle).length > 0 && <PartyPhotos urls={fotosDe(detalle)} en={en} />}
                {!party && fotosDe(detalle).length > 0 && (
                  <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: 8 }}>
                    {fotosDe(detalle).map((uri, i) => (
                      <Image key={i} source={{ uri }} style={{ width: 240, height: 180, borderRadius: 12 }} resizeMode="cover" />
                    ))}
                  </ScrollView>
                )}
                {!!videoDe(detalle) && (
                  <VideoPlayer uri={videoDe(detalle)!} nativeControls style={{ width: '100%', height: 200, borderRadius: 12, overflow: 'hidden' }} />
                )}
                <Text style={{ ...bold, color: C.green, fontSize: 18 }}>{precioDe(detalle)}</Text>
                {!!detalle.includes_text && <Text style={{ ...small, color: C.text, fontSize: 13 }}>{detalle.includes_text}</Text>}
                {bar && !detalle.includes_alcohol && (
                  <Text style={small}>{en ? 'You supply the drinks' : 'Tú pones las bebidas'}</Text>
                )}
                <Text style={small}>
                  {en ? 'Availability and travel costs require confirmation.' : 'Disponibilidad y traslado por confirmar.'}
                </Text>
              </ScrollView>
              {!preview && (
                <Pressable
                  disabled={disabled}
                  onPress={() => { alternar(detalle); setDetalle(null); }}
                  style={{
                    paddingVertical: 14, borderRadius: 12, minHeight: 48, justifyContent: 'center',
                    backgroundColor: marcados.includes(detalle.name) ? C.card2 : C.green,
                    borderWidth: marcados.includes(detalle.name) ? 1 : 0, borderColor: C.border,
                  }}
                >
                  <Text style={{ ...bold, textAlign: 'center', color: marcados.includes(detalle.name) ? C.text : C.bg }}>
                    {marcados.includes(detalle.name)
                      ? en ? 'Remove' : 'Quitar de mi selección'
                      : en ? 'Add' : 'Agregar a mi selección'}
                  </Text>
                </Pressable>
              )}
            </>
          )}
        </View>
      </Modal>
    </View>
  );
}
