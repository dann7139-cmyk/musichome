import { ArrowLeft, BellOff, CheckCheck } from 'lucide-react-native';
import * as WebBrowser from 'expo-web-browser';
import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Linking,
  Animated,
  Easing,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import Particles from '../../components/ui/Particles';
import { quoteDestination } from '../../utils/quoteDestinations';
import { useAuth } from '../../context/AuthContext';
import { reviveAllExpressDispatches } from '../../context/ExpressContext';
import { openScheduledQuotes } from '../../components/requests/ScheduledQuotesCarousel';
import { openForRequestNotification } from '../../utils/notificationRouting';
import { reviveClientProposals } from '../../context/ClientProposalContext';

interface Notification {
  id: string;
  user_id: string;
  type: 'reservation' | 'payment' | 'review' | 'verification' | 'system' |
        'booking_received' | 'booking_accepted' | 'booking_confirmed' |
        'booking_rejected' | 'booking_auto_cancelled' |
        'booking_expired_no_payment' | 'deposit_received' | 'payment_received' |
        'event_completed' | 'event_finalized' | 'event_reminder_24h' | 'payment_released' |
        // Recordatorios de evento (crons) + auto-inicio
        'event_reminder_morning' | 'event_reminder_1h' | 'event_reminder_2h' |
        'event_reminder_15m' | 'event_upcoming_24h' | 'event_auto_started' |
        'break_starting_soon' | 'break_ending_soon' | 'break_started' | 'break_ended' |
        'job_invitation' |
        'new_quote_request' | 'quote_received' | 'quote_accepted' | 'quote_cancelled' | 'chat' |
        'booking' |
        // Marketing (grupos)
        'ad_space_available' | 'high_demand' | 'no_ads_in_city' | 'first_ad_reminder' |
        // Re-engagement (clientes)
        'new_city_groups' | 'group_nearby' |
        // Otros
        'financial' | 'admin_alert' | 'dispute_opened' | 'dispute_received' |
        'event_started' | 'booking_cancelled' |
        // Competencia de bids
        'bid_displaced' | 'bid_expiring_soon' | 'bid_expiry_reminder' |
        // Anuncios
        'ad_approved' | 'ad_rejected' | 'ad_payment_confirmed' | 'ad_expiring_soon' | 'ad_expired' |
        // Zona / demanda express
        'zone_demand' | 'express_dispatch' | 'new_proposal' |
        // Admin / pagos / KYC
        'payout' | 'wallet' | 'fraud_alert' |
        // Cotización enviada a integrantes del grupo (dueño mandó precio al cliente)
        'quote_sent_to_client' |
        // Proximidad al evento
        'request_expired_proximity' | 'quote_expired_proximity' |
        // Horas extra
        'extra_hours_offer' |
        'extra_hour_proposed' | 'extra_hour_approved_by_client' | 'extra_hour_payment_confirmed' |
        'extra_hour_requested' | 'extra_hour_rejected' | 'extra_hour_rejected_by_client' |
        'extra_hour_payment_required' |
        'extra_hour_expired' |           // solicitud venció por timeout (cliente/grupo)
        'extra_hour_payment_expired' |   // cliente no pagó en 20 min (grupo recibe)
        // Disputas (cliente/grupo/admin — sql 184/425/427)
        'dispute' |
        // Calificaciones recibidas
        'review_received' |
        // sql/591 — coordinación de equipo grande entre grupos del mismo evento
        'sound_coordination_needed';
  title: string;
  message?: string;
  body?: string;
  data?: Record<string, unknown>;
  reference_id: string | null;
  is_read: boolean;
  created_at: string;
}

const TYPE_ICONS: Record<string, string> = {
  reservation: '🎉',
  booking_received: '🎉',
  booking_accepted: '✅',
  booking_confirmed: '🎉',
  booking_rejected: '❌',
  booking_auto_cancelled: '⏰',
  booking_expired_no_payment: '⏰',
  deposit_received: '💰',
  payment_received: '💰',
  event_completed: '🎵',
  event_reminder_24h: '🔔',
  payment_released: '💰',
  payment: '💰',
  review: '⭐',
  verification: '✅',
  system: '🔔',
  job_invitation:   '🎵',
  new_quote_request: '📋',
  quote_received:    '📋',
  quote_accepted:    '✅',
  quote_cancelled:   '❌',
  chat:              '💬',
  booking:           '⚡',
  // Proximidad al evento
  request_expired_proximity: '⏱',
  quote_expired_proximity:   '⏱',
  // Marketing
  ad_space_available: '🔥',
  high_demand:        '⚡',
  no_ads_in_city:     '🚀',
  first_ad_reminder:  '📢',
  // Re-engagement
  new_city_groups:    '🎶',
  group_nearby:       '📍',
  // Competencia
  bid_displaced:      '📉',
  bid_expiring_soon:  '⚠️',
  bid_expiry_reminder:'⏰',
  // Anuncios
  ad_approved:        '⭐',
  ad_rejected:        '❌',
  ad_payment_confirmed:'💰',
  ad_expiring_soon:   '⚠️',
  ad_expired:         '❌',
  // Zona / demanda express
  zone_demand:        '📍',
  // Otros
  financial:          '💳',
  admin_alert:        '🚨',
  dispute_opened:     '⚖️',
  dispute_received:   '⚖️',
  event_started:      '🎤',
  booking_cancelled:  '❌',
  // Horas extra
  extra_hour_proposed:           '⏰',
  extra_hour_approved_by_client: '✅',
  extra_hour_payment_confirmed:  '💳',
  extra_hour_requested:          '⏰',
  extra_hour_rejected:           '❌',
  extra_hour_payment_required:   '💳',
  extra_hour_expired:            '⏰',
  extra_hour_payment_expired:    '⏰',
};

export default function NotificationsScreen({ navigation }: any) {
  const { profile: authProfile } = useAuth();
  const role = authProfile?.role ?? null;

  const [notifications, setNotifications] = useState<Notification[]>([]);
  const [loading, setLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);

  useEffect(() => {
    fetchNotifications();
  }, []);

  const onRefresh = async () => {
    setRefreshing(true);
    await fetchNotifications();
    setRefreshing(false);
  };

  const fetchNotifications = async () => {
    setLoading(true);
    const { data: sessionData } = await supabase.auth.getSession();
    if (!sessionData.session) {
      setLoading(false);
      return;
    }

    // Obtener notificaciones
    const { data, error } = await supabase
      .from('notifications')
      .select('*')
      .eq('user_id', sessionData.session.user.id)
      .order('created_at', { ascending: false })
      .limit(50);

    if (data) setNotifications(data);
    setLoading(false);
  };

  const markAsRead = async (notif: Notification) => {
    if (notif.is_read) {
      // Ya está leída, solo navegar
      handleNavigation(notif);
      return;
    }

    // Marcar como leída en la BD
    await supabase
      .from('notifications')
      .update({ is_read: true })
      .eq('id', notif.id);

    // Actualizar estado local
    setNotifications(prev =>
      prev.map(n => (n.id === notif.id ? { ...n, is_read: true } : n))
    );

    // Navegar
    handleNavigation(notif);
  };

  const handleNavigation = async (notif: Notification) => {
    // Reservation ID can come from old reference_id or new data.reservation_id (JSONB)
    const reservationId =
      notif.reference_id ??
      (notif.data?.reservation_id as string | undefined) ??
      null;

    const goToReservation = async (asGroup: boolean) => {
      if (reservationId) {
        const { data: reservation } = await supabase
          .from('reservations')
          .select('*, client:profiles(full_name, phone), group:groups(id, name, genre, city, profile_image, owner_id)')
          .eq('id', reservationId)
          .single();

        if (reservation) {
          if (role === 'talent') {
            // Integrante: ver detalle en modo lectura para confirmar asistencia
            navigation.navigate('GroupReservationDetail', { reservation, readOnly: true });
          } else if (asGroup) {
            navigation.navigate('GroupConfirmBooking', { reservation });
          } else {
            // Cliente: ir a la lista de reservas
            navigation.navigate('ClientReservations');
          }
          return;
        }
      }
      // Fallback to list
      if (role === 'talent') {
        // No hacer nada extra, el usuario ya está en la app
      } else if (asGroup) {
        navigation.navigate('GroupReservations');
      } else {
        navigation.navigate('ClientReservations');
      }
    };

    if (notif.data?.party_followup && (role === 'admin' || role === 'admin_ops')) {
      const { data, error } = await supabase.rpc('party_followup_contact', { p_quote: notif.data.quote_id });
      const phone = typeof data === 'string' ? data.replace(/[^+0-9]/g, '') : '';
      if (error || !phone) Alert.alert('Seguimiento', 'La solicitud ya se atendió o el teléfono no está disponible.');
      else Alert.alert('Llamar al proveedor', phone, [
        { text: 'Cancelar', style: 'cancel' },
        { text: 'Llamar', onPress: () => void Linking.openURL('tel:' + phone).catch(() => Alert.alert('No se pudo iniciar la llamada')) },
      ]);
      return;
    }
    const target = quoteDestination(role, {...notif.data, type: notif.type});
    if (target) {
      navigation.navigate(target.screen, target.params);
      return;
    }
    if (notif.data?.screen === 'PartyResult' || notif.data?.screen === 'AdminManagedQuotes') return;
    switch (notif.type) {
      // ── Legacy type ────────────────────────────────────────────────────────
      case 'reservation':
        // Avisos de tránsito/puntualidad/rush (sql 473-477): al grupo lo
        // llevan directo al temporizador del evento, no a confirmar reserva
        if (role === 'group' && notif.data?.screen === 'EventTimer' && reservationId) {
          const { data: tRes } = await supabase
            .from('reservations')
            .select('*, client:profiles(full_name, phone), group:groups(id, name, genre, city, profile_image, owner_id)')
            .eq('id', reservationId)
            .single();
          if (tRes) { navigation.navigate('EventTimer', { reservation: tRes }); break; }
        }
        await goToReservation(role === 'group');
        break;

      // ── Disputas (cliente/grupo/admin) ────────────────────────────────────
      case 'dispute':
        if (role === 'admin') navigation.navigate('AdminDisputes');
        else if (role === 'group') navigation.navigate('GroupReservations');
        else await goToReservation(false);
        break;

      // ── New booking flow types ─────────────────────────────────────────────
      case 'booking_received':
        // Group received a new booking request
        await goToReservation(true);
        break;

      case 'booking_accepted':
        // Client received payment prompt
        await goToReservation(false);
        break;

      case 'booking_confirmed':
      case 'booking_rejected':
      case 'booking_auto_cancelled':
      case 'booking_expired_no_payment':
        await goToReservation(role === 'group');
        break;

      case 'event_completed':
        if (role === 'client' && reservationId) {
          const { data: resComp } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resComp) {
            navigation.navigate('EventTimer' as any, { reservation: resComp, readOnly: true, userRole: 'client' });
          } else {
            await goToReservation(false);
          }
        } else {
          await goToReservation(role === 'group');
        }
        break;

      case 'event_finalized':
        if (reservationId) {
          const { data: resFin } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone, avatar_url), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resFin) {
            navigation.navigate('EventTimer' as any, {
              reservation: resFin,
              ...(role === 'client' ? { readOnly: true, userRole: 'client' } : {}),
            });
          } else {
            await goToReservation(role === 'group');
          }
        }
        break;

      case 'review_received':
        if (reservationId) {
          const { data: resRev } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone, avatar_url), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resRev) {
            const extraParams =
              role === 'client'  ? { readOnly: true, userRole: 'client' }  :
              role === 'talent'  ? { readOnly: true, userRole: 'talent' }  :
              {};
            navigation.navigate('EventTimer' as any, { reservation: resRev, ...extraParams });
          } else {
            await goToReservation(role === 'group');
          }
        }
        break;

      case 'chat':
        // 💬 Chat interno del grupo (direct_messages, sql/481): 1:1 o grupal
        if (notif.data?.dm && notif.data?.group_id) {
          navigation.navigate('GroupChat' as any, {
            groupId: notif.data.group_id,
            mode:    notif.data.chat_mode === 'general' ? 'general' : 'dm',
            ...(notif.data.peer_id ? { peerId: notif.data.peer_id } : {}),
          });
          break;
        }
        // La pantalla Chat solo existe en los stacks de grupo y cliente
        if (reservationId && role !== 'talent') {
          const { data: resChat } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone, avatar_url), group:groups!group_id(id, name, genre, city, profile_image, owner_id)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resChat) {
            navigation.navigate('Chat' as any, {
              reservation: resChat,
              senderRole: role === 'client' ? 'client' : 'group',
            });
            break;
          }
        }
        await goToReservation(role === 'group');
        break;

      // ── Recordatorios de evento + auto-inicio/nudge ────────────────────────
      case 'event_reminder_24h':
      case 'event_reminder_morning':
      case 'event_reminder_1h':
      case 'event_reminder_2h':
      case 'event_reminder_15m':
      case 'event_auto_started':
      case 'break_starting_soon':
      case 'break_started':
      case 'break_ending_soon':
      case 'break_ended':
      case 'extra_hour_rejected_by_client': {
        if (reservationId) {
          const { data: resRem } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone, avatar_url), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resRem) {
            // Cliente → mismo destino que el banner del Home: EventTimer readOnly
            navigation.navigate('EventTimer' as any, {
              reservation: resRem,
              ...(role === 'client' ? { readOnly: true, userRole: 'client' } :
                  role === 'talent' ? { readOnly: true, userRole: 'talent' } : {}),
            });
            break;
          }
        }
        await goToReservation(role === 'group');
        break;
      }

      case 'event_upcoming_24h':
        // 24h antes no hay nada "en vivo": lista/dashboard según rol
        if (role === 'group') {
          navigation.navigate('GroupHome' as any);
        } else if (role === 'client') {
          navigation.navigate('ClientReservations' as any);
        } else {
          await goToReservation(false);
        }
        break;

      case 'deposit_received':
      case 'payment_received':
        await goToReservation(role === 'group');
        break;

      case 'payment_released':
        if (role === 'group') {
          navigation.navigate('GroupEarnings');
        } else {
          await goToReservation(false);
        }
        break;

      // ── Other types ────────────────────────────────────────────────────────
      case 'payment': {
        // Reembolso manual ENVIADO → abrir el comprobante directo (el evento
        // ya se ocultó de Mis Eventos al completarse el reembolso).
        const receiptPath = notif.data?.receipt_path as string | undefined;
        if (receiptPath) {
          const { data: signed } = await supabase.storage
            .from('refund-receipts')
            .createSignedUrl(receiptPath, 3600);
          if (signed?.signedUrl) { await WebBrowser.openBrowserAsync(signed.signedUrl); break; }
        }
        // Anticipo aprobado / efectivo cobrado (sql/773, sql/775): el aviso
        // dice "te transferimos a tu Wallet" — llevar ahí, no al detalle de
        // la reserva. Los avisos de reembolso/payout de abajo no traen este
        // screen, así que no les afecta.
        if (notif.data?.screen === 'Wallet') {
          navigation.navigate('Wallet');
          break;
        }
        // Cliente (reembolso emitido) → su reserva en Mis Eventos;
        // grupo (payout) → su reserva. Antes el cliente no ruteaba a nada.
        await goToReservation(role === 'group');
        break;
      }

      case 'review':
        if (role === 'group') {
          navigation.navigate('GroupReservations');
        }
        break;

      case 'verification':
        if (role === 'admin') {
          navigation.navigate('AdminVerifications');
        } else if (role === 'group') {
          navigation.navigate('GroupVerification');
        }
        break;

      case 'job_invitation':
        if (role === 'talent') {
          // Bolsa is a tab inside TalentHome, not a root stack screen
          navigation.navigate('TalentHome', { screen: 'Bolsa' });
        } else if (role === 'group') {
          navigation.navigate('GroupSentInvitations');
        }
        break;

      // ── Cotizaciones ───────────────────────────────────────────────────────
      case 'new_quote_request': {
        // Pendiente → carrusel 📅 sobre el dashboard. Ya respondida/expirada →
        // directo al detalle (el carrusel solo muestra pendientes y el tap
        // quedaría muerto). Sin quote_id o sin fila → lista de cotizaciones.
        if (role !== 'group' && role !== 'talent') break;
        const qId = notif.data?.quote_id as string | undefined;
        if (qId) {
          const { data: qData } = await supabase
            .from('quotes')
            .select('*, client:profiles!client_id(full_name, avatar_url)')
            .eq('id', qId)
            .maybeSingle();
          // Pedido 2026-12-22: "me meto a la notificación y tarda en cargar el
          // evento". Antes, una solicitud PENDIENTE no abría su detalle: pasaba
          // por el dashboard y abría el carrusel encima, o sea cargaba una
          // pantalla entera de más antes de enseñar lo que se tocó. La fila ya
          // está en la mano aquí, así que se abre directo. El carrusel sigue
          // siendo el camino desde el dashboard, que es donde sirve.
          if (qData) {
            navigation.navigate('GroupQuoteDetail', { quote: qData });
            break;
          }
          navigation.navigate('GroupQuotes');
          break;
        }
        if (role === 'group') {
          void openScheduledQuotes(qId);
          navigation.navigate('GroupHome');
        } else {
          navigation.navigate('GroupQuotes');
        }
        break;
      }

      case 'quote_sent_to_client': {
        if (role !== 'group' && role !== 'talent') break;
        // Integrante del grupo: el dueño envió el precio al cliente — ver detalle
        const qStcId = notif.data?.quote_id as string | undefined;
        if (qStcId) {
          const { data: qData } = await supabase
            .from('quotes')
            .select('*, client:profiles!client_id(full_name, avatar_url)')
            .eq('id', qStcId)
            .single();
          if (qData) {
            navigation.navigate('GroupQuoteDetail', { quote: qData });
          } else {
            navigation.navigate('GroupQuotes');
          }
        } else {
          navigation.navigate('GroupQuotes');
        }
        break;
      }

      case 'sound_coordination_needed': {
        // sql/591 — grupo sin equipo grande: otro proveedor de su mismo
        // evento ya lo tiene. Mismo patrón exacto que 'new_quote_request'
        // — va directo al detalle de SU PROPIA cotización, donde ya vive
        // el banner con el nombre/teléfono del otro grupo.
        const scId = notif.data?.quote_id as string | undefined;
        if (scId) {
          const { data: qData } = await supabase
            .from('quotes')
            .select('*, client:profiles!client_id(full_name, avatar_url)')
            .eq('id', scId)
            .maybeSingle();
          if (qData) { navigation.navigate('GroupQuoteDetail', { quote: qData }); break; }
        }
        navigation.navigate('GroupQuotes');
        break;
      }

      case 'quote_accepted':
      case 'quote_cancelled': {
        // Grupo/integrante: ir al detalle de la cotización
        const qaId = notif.data?.quote_id as string | undefined;
        if (qaId) {
          const { data: qData } = await supabase
            .from('quotes')
            .select('*, client:profiles!client_id(full_name, avatar_url)')
            .eq('id', qaId)
            .single();
          if (qData) {
            navigation.navigate('GroupQuoteDetail', { quote: qData });
          } else {
            navigation.navigate('GroupQuotes');
          }
        } else {
          navigation.navigate('GroupQuotes');
        }
        break;
      }

      case 'new_proposal': {
        // Grupo cotizó la solicitud express → cliente ve el carousel Uber-style
        if (role === 'client') {
          void reviveClientProposals();
          navigation.navigate('Home');
        }
        break;
      }

      case 'booking': {
        if (role === 'talent') {
          // Eventos tab inside TalentHome, not a root stack screen
          navigation.navigate('TalentHome', { screen: 'Eventos' });
        } else if (role === 'group') {
          if (notif.data?.screen === 'OpenRequests') {
            // Ola de solicitud — exprés o programada: el helper consulta la
            // solicitud real y abre el carrusel correcto
            void openForRequestNotification(notif.data?.request_id as string | undefined);
            navigation.navigate('GroupHome');
          } else {
            // Solicitud express disponible → abrir dashboard con carousel Uber-style
            void reviveAllExpressDispatches();
            navigation.navigate('GroupHome');
          }
        } else {
          // Cliente: mostrar carousel de propuestas Uber-style
          void reviveClientProposals();
          navigation.navigate('Home');
        }
        break;
      }

      // ── Marketing (grupos) ─────────────────────────────────────────────────
      case 'ad_space_available':
      case 'high_demand':
      case 'no_ads_in_city':
      case 'first_ad_reminder':
        navigation.navigate('AdvertisingPackages');
        break;

      // ── Re-engagement (clientes) ───────────────────────────────────────────
      case 'new_city_groups':
      case 'group_nearby':
        // Lleva al explorador de grupos — "Explorar" es un tab DENTRO de
        // "Home" (ClientTabs), no una ruta del stack raíz. navigate('Explorar')
        // a secas no hacía nada porque esta pantalla vive en el stack raíz,
        // sibling de "Home", no dentro de él (mismo bug de EventCategoryPicker,
        // hallazgo real 2026-09-03). Estos 2 tipos son solo de cliente.
        navigation.navigate('Home', { screen: 'Explorar' });
        break;

      case 'bid_displaced':
      case 'bid_expiring_soon':
      case 'bid_expiry_reminder':
        navigation.navigate('Bidding');
        break;

      // ── Zona / demanda express ─────────────────────────────────────────────
      case 'zone_demand': {
        const reqId = notif.data?.event_request_id as string | undefined;
        navigation.navigate('OpenRequests', reqId ? { requestId: reqId } : undefined);
        break;
      }

      case 'express_dispatch': {
        if (navigation.canGoBack()) navigation.goBack();
        break;
      }

      // ── Anuncios ───────────────────────────────────────────────────────────
      case 'ad_payment_confirmed':
      case 'ad_approved':
      case 'ad_expiring_soon':
      case 'ad_expired':
        navigation.navigate('AdvertisingPackages');
        break;

      // ── Disputas / operativo ──────────────────────────────────────────────
      case 'dispute_opened':
      case 'dispute_received':
        if (role === 'admin') {
          navigation.navigate('AdminDisputes');
        } else {
          await goToReservation(role === 'group');
        }
        break;

      case 'event_started':
        await goToReservation(role === 'group');
        break;

      case 'booking_cancelled':
        await goToReservation(role === 'group');
        break;

      // ── Admin: retiros → cola de Transfers del panel financiero ──────────
      case 'payout':
      case 'wallet':
        if (role === 'admin') {
          navigation.navigate('AdminFinancial', { initialTab: 'transfers' });
        } else if (role === 'group') {
          navigation.navigate('Wallet');
        }
        break;

      // ── Admin: fraude — sin pantalla dedicada, usa AdminDisputes como proxy
      case 'fraud_alert':
        if (role === 'admin') {
          navigation.navigate('AdminDisputes');
        }
        break;

      // ── Proximidad al evento ────────────────────────────────────────────────
      case 'request_expired_proximity':
        // Al cliente: lleva al flujo Express (Solicitar grupo ahora)
        if (role === 'client') {
          navigation.navigate('OpenRequest' as any);
        }
        break;

      case 'quote_expired_proximity':
        // Al grupo: lleva a sus reservas
        if (role === 'group') {
          navigation.navigate('GroupReservations');
        }
        break;

      // ── Horas extra ──────────────────────────────────────────────────────────
      case 'extra_hour_proposed':
      case 'extra_hours_offer':
        // Al cliente: llevar al EventTimer readonly para ver/pagar la propuesta integrada
        if (role === 'client' && reservationId) {
          const { data: resProp } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone, avatar_url), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resProp) {
            navigation.navigate('EventTimer' as any, { reservation: resProp, readOnly: true, userRole: 'client' });
          } else {
            await goToReservation(false);
          }
        }
        break;

      case 'extra_hour_requested':
        console.log('[Notif] extra_hour_requested — role:', role, '| reservationId:', reservationId);
        // Al grupo: cliente solicitó hora extra → abrir EventTimer con la reserva cargada
        if (role === 'group' && reservationId) {
          const { data: resExtra } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resExtra) {
            navigation.navigate('EventTimer' as any, { reservation: resExtra });
          } else {
            navigation.navigate('GroupReservations' as any);
          }
        }
        break;

      case 'extra_hour_approved_by_client':
        // Al grupo: cliente pagó las horas extra → abrir EventTimer con la reserva cargada
        if (role === 'group' && reservationId) {
          const { data: resApproved } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resApproved) {
            navigation.navigate('EventTimer' as any, { reservation: resApproved });
          } else {
            navigation.navigate('GroupReservations' as any);
          }
        }
        break;

      case 'extra_hour_payment_required':
        // Al cliente: grupo aceptó las horas extra con Stripe → pagar ahora en EventTimer
        if (role === 'client' && reservationId) {
          const { data: resPayNow } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resPayNow) {
            navigation.navigate('EventTimer' as any, { reservation: resPayNow, readOnly: true, userRole: 'client' });
          } else {
            // "Mis Eventos" es un tab DENTRO de "Home" (ClientTabs), y esta
            // pantalla vive en el stack raíz: `navigate('Reservations')` no
            // existía como ruta ni de stack ni de tab, así que el toque no
            // hacía nada. Mismo patrón ya aplicado arriba para 'Explorar'.
            navigation.navigate('Home' as any, { screen: 'Mis Eventos' });
          }
        }
        break;

      case 'extra_hour_payment_confirmed':
        // Al cliente: lleva a ClientExtraHours para ver detalle del cobro
        if (role === 'client') {
          navigation.navigate('ClientExtraHours' as any, {
            reservation_id: notif.data?.reservation_id,
            extra_hour_id:  notif.data?.extra_hour_id,
          });
        }
        break;

      case 'extra_hour_rejected':
        // Al cliente: grupo (o sistema) rechazó la solicitud → mostrar contexto en EventTimer
        if (role === 'client' && reservationId) {
          const { data: resRejected } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resRejected) {
            navigation.navigate('EventTimer' as any, { reservation: resRejected, readOnly: true, userRole: 'client' });
          } else {
            // "Mis Eventos" es un tab DENTRO de "Home" (ClientTabs), y esta
            // pantalla vive en el stack raíz: `navigate('Reservations')` no
            // existía como ruta ni de stack ni de tab, así que el toque no
            // hacía nada. Mismo patrón ya aplicado arriba para 'Explorar'.
            navigation.navigate('Home' as any, { screen: 'Mis Eventos' });
          }
        }
        break;

      case 'extra_hour_expired':
        // Al cliente: solicitud de hora extra venció (grupo no respondió O no pagó a tiempo)
        // Al grupo: solicitud que ignoró ya expiró
        if (reservationId) {
          const { data: resExp } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resExp) {
            if (role === 'client') {
              navigation.navigate('EventTimer' as any, { reservation: resExp, readOnly: true, userRole: 'client' });
            } else {
              navigation.navigate('EventTimer' as any, { reservation: resExp });
            }
          } else if (role === 'client') {
            // "Mis Eventos" es un tab DENTRO de "Home" (ClientTabs), y esta
            // pantalla vive en el stack raíz: `navigate('Reservations')` no
            // existía como ruta ni de stack ni de tab, así que el toque no
            // hacía nada. Mismo patrón ya aplicado arriba para 'Explorar'.
            navigation.navigate('Home' as any, { screen: 'Mis Eventos' });
          } else {
            navigation.navigate('GroupReservations' as any);
          }
        }
        break;

      case 'extra_hour_payment_expired':
        // Al grupo: cliente no completó el pago en 20 min → volver al EventTimer
        if (role === 'group' && reservationId) {
          const { data: resExpPay } = await supabase
            .from('reservations')
            .select('*, client:profiles!client_id(full_name, phone), group:groups!group_id(id, name, genre, city, profile_image, owner_id), quote:quotes!quote_id(duration_hours, overtime_1h_price, overtime_2h_price, overtime_3h_price)')
            .eq('id', reservationId)
            .maybeSingle();
          if (resExpPay) {
            navigation.navigate('EventTimer' as any, { reservation: resExpPay });
          } else {
            navigation.navigate('GroupReservations' as any);
          }
        }
        break;

      case 'system': {
        // Nombres de pantalla legacy usados en SQL → nombres reales del navegador.
        // 'Dashboard'  → pantalla principal del rol actual
        // 'Home'/'Explore' → explorador (clientes) o dashboard (grupos)
        const SCREEN_REMAP: Record<string, string> = {
          Dashboard:      role === 'group' ? 'GroupHome' : role === 'admin' ? 'AdminHome' : 'Explorar',
          Home:           role === 'group' ? 'GroupHome' : 'Explorar',
          Explore:        'Explorar',
          AdminDashboard: 'AdminHome',
        };
        const rawSysScreen = notif.data?.screen as string | undefined;
        const sysScreen = rawSysScreen
          ? (SCREEN_REMAP[rawSysScreen] ?? rawSysScreen)
          : undefined;
        if (sysScreen) {
          // gift_id viaja en varias notificaciones de tipo 'system' (regalos) —
          // GiftReveal lo necesita para saber cuál mostrar. group_id viaja en
          // el agradecimiento al que pagó, para mandarlo al perfil del grupo
          // que apoyó (GroupDetailScreen ya sabe cargar solo con el id).
          const giftId  = notif.data?.gift_id as string | undefined;
          const groupId = notif.data?.group_id as string | undefined;
          const params =
            sysScreen === 'GroupDetail' && groupId ? { groupId } :
            giftId ? { gift_id: giftId } :
            undefined;
          try { navigation.navigate(sysScreen as any, params); } catch { /* pantalla inválida */ }
        }
        break;
      }

      default: {
        // Fallback genérico: si la notificación tiene data.screen, navegar ahí.
        // Nombres legacy de la BD → rutas reales del stack según el rol.
        const LEGACY_SCREENS: Record<string, string> = {
          Disputes:      'AdminDisputes',
          Verifications: 'AdminVerifications',
          Withdrawals:   'AdminFinancial',
          Reservations:  role === 'group' ? 'GroupReservations' : 'ClientReservations',
          GroupEvents:   'GroupReservations',
        };
        const rawScreen = notif.data?.screen as string | undefined;
        const screen = rawScreen ? (LEGACY_SCREENS[rawScreen] ?? rawScreen) : undefined;
        if (screen) {
          // Reembolso manual → abrir el panel financiero YA en la pestaña 💸;
          // ticket para descargar → abrir el Expediente directo en esa reserva;
          // comprobante de anticipo / efectivo cobrado sin transferir → pestaña
          // 🧾 Anticipos. Sin esto, el admin tocaba la notificación de
          // "Comprobante de anticipo por revisar" o "Efectivo cobrado: falta
          // transferir" y llegaba a Finanzas en el tab Resumen, no en la cola
          // que la propia notificación anuncia — tenía que tocar otra vez.
          // Verificado que SOLO sql/773 y sql/775 mandan admin_alert con
          // screen='AdminFinancial'; ningún otro aviso se vería afectado.
          const params = notif.data?.manual_refund_id
            ? { initialTab: 'refunds' }
            : (screen === 'AdminFinancial' && notif.type === 'admin_alert'
                ? { initialTab: 'deposits' }
                : (screen === 'AdminTicketSearch' && notif.data?.reservation_id
                    ? { reservationId: notif.data.reservation_id }
                    : undefined));
          try { navigation.navigate(screen as any, params); } catch { /* pantalla inválida */ }
        }
        break;
      }
    }
  };

  const markAllAsRead = async () => {
    const { data: sessionData } = await supabase.auth.getSession();
    if (!sessionData.session) return;

    await supabase
      .from('notifications')
      .update({ is_read: true })
      .eq('user_id', sessionData.session.user.id)
      .eq('is_read', false);

    setNotifications(prev => prev.map(n => ({ ...n, is_read: true })));
  };

  const unreadCount = notifications.filter(n => !n.is_read).length;

  if (loading) {
    return (
      <View style={styles.container}>
        <Particles />
        <View style={styles.center}>
          <ActivityIndicator size="large" color={COLORS.green} />
        </View>
      </View>
    );
  }

  return (
    <View style={styles.container}>
      <Particles />
      <SafeAreaView style={{ flex: 1 }}>
        <View style={styles.header}>
          <Pressable style={styles.backBtn} onPress={() => navigation.goBack()}>
            <ArrowLeft size={20} color={COLORS.text} />
          </Pressable>
          <Text style={styles.headerTitle}>Notificaciones</Text>
          {unreadCount > 0 ? (
            <Pressable style={styles.markAllBtn} onPress={markAllAsRead}>
              <CheckCheck size={16} color={COLORS.green} />
            </Pressable>
          ) : (
            <View style={{ width: 40 }} />
          )}
        </View>

        {notifications.length === 0 ? (
          <View style={styles.empty}>
            <BellOff size={52} color={COLORS.muted} strokeWidth={1.5} />
            <Text style={styles.emptyTitle}>Sin notificaciones</Text>
            <Text style={styles.emptyText}>
              Aquí aparecerán tus reservas, pagos y novedades.
            </Text>
          </View>
        ) : (
          <ScrollView
            showsVerticalScrollIndicator={false}
            contentContainerStyle={styles.list}
            refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />}
          >
            {notifications.map((notif, index) => (
              <NotificationCard
                key={notif.id}
                notif={notif}
                index={index}
                onPress={() => markAsRead(notif)}
              />
            ))}
          </ScrollView>
        )}
      </SafeAreaView>
    </View>
  );
}

// ── Componente de tarjeta individual ──────────────────────────────────────────

const MARKETING_TYPES = new Set([
  'ad_space_available', 'high_demand', 'no_ads_in_city', 'first_ad_reminder',
  'bid_displaced', 'bid_expiring_soon',
]);
const CLIENT_TYPES = new Set(['new_city_groups', 'group_nearby']);

const MARKETING_CTA: Record<string, string> = {
  ad_space_available: 'Ver espacios →',
  high_demand:        'Promocionarme ahora →',
  no_ads_in_city:     'Ser el primero →',
  first_ad_reminder:  'Ver paquetes →',
  bid_displaced:      'Recuperar posición →',
  bid_expiring_soon:  'Renovar ahora →',
  new_city_groups:    'Ver grupos →',
  group_nearby:       'Explorar →',
};

function NotificationCard({
  notif,
  index,
  onPress,
}: {
  notif: Notification;
  index: number;
  onPress: () => void;
}) {
  const fadeAnim = useRef(new Animated.Value(0)).current;
  const slideAnim = useRef(new Animated.Value(20)).current;
  const scaleAnim = useRef(new Animated.Value(1)).current;

  useEffect(() => {
    Animated.parallel([
      Animated.timing(fadeAnim, {
        toValue: 1,
        duration: 400,
        delay: index * 60,
        useNativeDriver: true,
      }),
      Animated.timing(slideAnim, {
        toValue: 0,
        duration: 400,
        delay: index * 60,
        easing: Easing.out(Easing.ease),
        useNativeDriver: true,
      }),
    ]).start();
  }, []);

  const handlePressIn = () => {
    Animated.spring(scaleAnim, {
      toValue: 0.97,
      useNativeDriver: true,
    }).start();
  };

  const handlePressOut = () => {
    Animated.spring(scaleAnim, {
      toValue: 1,
      friction: 5,
      useNativeDriver: true,
    }).start();
  };

  const icon = TYPE_ICONS[notif.type] ?? '🔔';
  const timeAgo = getTimeAgo(notif.created_at);

  return (
    <Animated.View
      style={{
        opacity: fadeAnim,
        transform: [{ translateY: slideAnim }, { scale: scaleAnim }],
      }}
    >
      <Pressable
        style={[styles.card, !notif.is_read && styles.cardUnread]}
        onPress={onPress}
        onPressIn={handlePressIn}
        onPressOut={handlePressOut}
      >
        {!notif.is_read && <View style={styles.unreadDot} />}

        <View style={styles.iconWrapper}>
          <Text style={styles.icon}>{icon}</Text>
        </View>

        <View style={styles.content}>
          <Text style={styles.title}>{notif.title}</Text>
          <Text style={styles.body} numberOfLines={2}>
            {notif.body || notif.message}
          </Text>
          <View style={styles.cardFooter}>
            <Text style={styles.time}>{timeAgo}</Text>
            {(MARKETING_TYPES.has(notif.type) || CLIENT_TYPES.has(notif.type)) && (
              <Pressable style={styles.ctaBtn} onPress={onPress}>
                <Text style={styles.ctaBtnText}>
                  {MARKETING_CTA[notif.type] ?? 'Ver →'}
                </Text>
              </Pressable>
            )}
          </View>
        </View>
      </Pressable>
    </Animated.View>
  );
}

// ── Helper: tiempo relativo ───────────────────────────────────────────────────

function getTimeAgo(timestamp: string): string {
  const now = new Date();
  const past = new Date(timestamp);
  const diffMs = now.getTime() - past.getTime();
  const diffMins = Math.floor(diffMs / 60000);
  const diffHours = Math.floor(diffMs / 3600000);
  const diffDays = Math.floor(diffMs / 86400000);

  if (diffMins < 1) return 'Ahora';
  if (diffMins < 60) return `Hace ${diffMins} min`;
  if (diffHours < 24) return `Hace ${diffHours}h`;
  if (diffDays === 1) return 'Ayer';
  if (diffDays < 7) return `Hace ${diffDays} días`;

  // Más de 7 días: mostrar fecha
  const day = past.getDate();
  const month = past.toLocaleString('es-MX', { month: 'short' });
  return `${day} ${month}`;
}

// ── Estilos ───────────────────────────────────────────────────────────────────

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: COLORS.bg },
  center: { flex: 1, alignItems: 'center', justifyContent: 'center' },
  header: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl,
    paddingVertical: 14,
    borderBottomWidth: 1,
    borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 40,
    height: 40,
    borderRadius: 12,
    backgroundColor: COLORS.card,
    borderWidth: 1,
    borderColor: COLORS.border,
    alignItems: 'center',
    justifyContent: 'center',
  },
  headerTitle: {
    fontFamily: FONTS.bodySemiBold,
    fontSize: 16,
    color: COLORS.text,
  },
  markAllBtn: {
    width: 40,
    height: 40,
    borderRadius: 12,
    backgroundColor: COLORS.greenMuted,
    borderWidth: 1,
    borderColor: COLORS.green,
    alignItems: 'center',
    justifyContent: 'center',
  },
  list: { padding: SPACING.xl, gap: 10, paddingBottom: 32 },
  card: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: 14,
    backgroundColor: COLORS.card,
    borderRadius: RADIUS.lg,
    borderWidth: 1,
    borderColor: COLORS.border,
    padding: SPACING.lg,
    position: 'relative',
  },
  cardUnread: {
    borderColor: COLORS.greenGlow,
    backgroundColor: 'rgba(0,230,118,0.04)',
  },
  unreadDot: {
    position: 'absolute',
    top: 14,
    right: 14,
    width: 8,
    height: 8,
    borderRadius: 4,
    backgroundColor: COLORS.green,
  },
  iconWrapper: {
    width: 44,
    height: 44,
    borderRadius: 14,
    backgroundColor: COLORS.card2,
    alignItems: 'center',
    justifyContent: 'center',
  },
  icon: { fontSize: 22 },
  content: { flex: 1 },
  title: {
    fontFamily: FONTS.bodySemiBold,
    fontSize: 15,
    color: COLORS.text,
    marginBottom: 4,
  },
  body: {
    fontFamily: FONTS.body,
    fontSize: 13,
    color: COLORS.muted2,
    lineHeight: 19,
    marginBottom: 8,
  },
  time: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted },
  cardFooter: {
    flexDirection: 'row' as const,
    alignItems: 'center' as const,
    justifyContent: 'space-between' as const,
    marginTop: 2,
  },
  ctaBtn: {
    backgroundColor: COLORS.green,
    borderRadius: 8,
    paddingHorizontal: 10,
    paddingVertical: 4,
  },
  ctaBtnText: {
    fontFamily: FONTS.bodySemiBold,
    fontSize: 11,
    color: COLORS.bg,
  },
  // Empty state
  empty: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    paddingHorizontal: 40,
    paddingBottom: 80,
  },
  emptyTitle: {
    fontFamily: FONTS.title,
    fontSize: 20,
    color: COLORS.text,
    marginTop: 20,
    marginBottom: 8,
  },
  emptyText: {
    fontFamily: FONTS.body,
    fontSize: 14,
    color: COLORS.muted2,
    textAlign: 'center',
    lineHeight: 22,
  },
});
