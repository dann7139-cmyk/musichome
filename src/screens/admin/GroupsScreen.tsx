import { PackagePhoto, usePackageGallery } from '../../components/ServicePackages';
import { packageMinimum, packageDescription, readPackageTime, packageCurrency, offersPackages, packageError } from '../../utils/servicePackages';
/**
 * AdminGroupsScreen — Gestión de grupos para administradores.
 *
 * 3 vistas internas (sin cambio de ruta):
 *   'list'     — listado de grupos con acciones rápidas
 *   'profile'  — perfil completo del grupo + contacto del propietario
 *   'moderate' — verificar/suspender + historial de acciones
 *
 * Paquetes eliminados en su totalidad (los grupos ya no usan paquetes).
 * Email y teléfono solo visibles para el administrador.
 */
import {
  ArrowLeft,
  Camera,
  CheckCircle,
  ChevronDown,
  ChevronRight,
  ChevronUp,
  Mail,
  MapPin,
  Pencil,
  Phone,
  Plus,
  Search,
  Shield,
  ShieldCheck,
  Sparkles,
  Star,
  X,
} from 'lucide-react-native';
import React, { useEffect, useMemo, useState } from 'react';
import { useTranslation } from 'react-i18next';
import {
  ActivityIndicator,
  Alert,
  Image,
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
  useWindowDimensions,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../config/supabase';
import { COLORS, FONTS, RADIUS, SPACING } from '../../config/theme';
import Particles from '../../components/ui/Particles';
import VerifiedBadge from '../../components/ui/VerifiedBadge';
import { pickAndUploadGroupImage } from '../../utils/uploadGroupImage';
import { pickAndUploadGroupVideoMulti } from '../../utils/uploadGroupVideo';
import { stateToCountry } from '../../utils/locationUtils';
import { PROVIDER_CATEGORIES, categoryKeyForGenre, splitGenres } from '../../constants/providerCategories';
import { validatePublicText } from '../../utils/textValidation';
import { usePricingConfig } from '../../hooks/usePricingConfig';
import { calcClientPrice } from '../../utils/calculations';

type AdminView = 'list' | 'profile' | 'moderate';

// ─── Screen ───────────────────────────────────────────────────────────────────

export default function AdminGroupsScreen({ navigation }: any) {
  const { t } = useTranslation();
  const { width: screenW } = useWindowDimensions();
  const CARD_W = Math.floor((screenW - SPACING.xl * 2 - 6 * 3) / 4);

  const [view,        setView]        = useState<AdminView>('list');
  const [groups,      setGroups]      = useState<any[]>([]);
  const [selected,    setSelected]    = useState<any>(null);
  const pkgCurrency = packageCurrency(selected?.country) ?? 'MXN';
  const packagePricing = usePricingConfig(pkgCurrency);
  const [refreshing,  setRefreshing]  = useState(false);
  const [search,        setSearch]        = useState('');
  const [activeState,   setActiveState]   = useState<string | null>(null);
  const [activeCountry, setActiveCountry] = useState<string | null>(null);

  // Profile view
  const [ownerEmail,     setOwnerEmail]     = useState<string | null>(null);
  const [contactLoading, setContactLoading] = useState(false);
  const [completedCount, setCompletedCount] = useState(0);
  const [photoLoading,   setPhotoLoading]   = useState(false);
  const [videoLoading,   setVideoLoading]   = useState(false);
  const [groupVideos,    setGroupVideos]    = useState<{ id: string; url: string; status: string }[]>([]);

  // Moderate view
  const [moderateNote,        setModerateNote]        = useState('');
  const [actionLoading,       setActionLoading]       = useState(false);
  const [verificationHistory, setVerificationHistory] = useState<any[]>([]);

  // Editar género — petición real 2026-09-20: "quiero que pueda editar el
  // genero, por que le apreté a 3 y no puedo quitarlo yo como admin". Antes
  // el género solo se fijaba UNA vez al aprobar la solicitud (ver
  // AdminProviderApplicationsScreen.tsx) — un grupo ya creado no tenía
  // ninguna forma de corregirlo desde el admin.
  const [genreModalVisible, setGenreModalVisible] = useState(false);
  const [editGenres,        setEditGenres]        = useState<string[]>([]);
  const [savingGenre,       setSavingGenre]       = useState(false);

  const openGenreEdit = () => {
    try {
      if (!selected) return;
      setEditGenres(splitGenres(selected.genre));
      setGenreModalVisible(true);
    } catch (e: any) {
      // Si algo truena aquí no debe quedar en silencio — reporte real:
      // "no pasa nada en absoluto" al tocar el lápiz de género.
      Alert.alert('Error', e?.message ?? 'No se pudo abrir el editor de género.');
    }
  };

  const saveGenre = async () => {
    if (!selected || editGenres.length === 0) return;
    setSavingGenre(true);
    const joined = editGenres.join('/');
    const { error } = await supabase.from('groups')
      .update({ genre: joined })
      .eq('id', selected.id);
    setSavingGenre(false);
    if (error) {
      Alert.alert('Error', 'No se pudo guardar el género.');
      return;
    }
    setSelected((prev: any) => prev ? { ...prev, genre: joined } : prev);
    setGroups(prev => prev.map(g => g.id === selected.id ? { ...g, genre: joined } : g));
    setGenreModalVisible(false);
  };

  // Editar nombre — petición real 2026-09-21: "quiero editar el nombre de
  // cualquier grupo por que me equivoqué en uno" (typo al capturarlo).
  // Mismo patrón que el editor de género de arriba: lápiz en el InfoRow,
  // modal aparte, guardado directo en `groups`.
  const [nameModalVisible, setNameModalVisible] = useState(false);
  const [editName,         setEditName]         = useState('');
  const [savingName,       setSavingName]       = useState(false);

  const openNameEdit = () => {
    try {
      if (!selected) return;
      setEditName(selected.name ?? '');
      setNameModalVisible(true);
    } catch (e: any) {
      Alert.alert('Error', e?.message ?? 'No se pudo abrir el editor de nombre.');
    }
  };

  const saveName = async () => {
    if (!selected) return;
    const trimmed = editName.trim();
    if (!trimmed) {
      Alert.alert('Nombre requerido', 'El nombre no puede quedar vacío.');
      return;
    }
    setSavingName(true);
    const { error } = await supabase.from('groups')
      .update({ name: trimmed })
      .eq('id', selected.id);
    setSavingName(false);
    if (error) {
      Alert.alert('Error', 'No se pudo guardar el nombre.');
      return;
    }
    setSelected((prev: any) => prev ? { ...prev, name: trimmed } : prev);
    setGroups(prev => prev.map(g => g.id === selected.id ? { ...g, name: trimmed } : g));
    setNameModalVisible(false);
  };

  // Paquetes opcionales de servicio: "yo como admin
  // también que pueda agregar los paquetes" (a veces le pregunta al proveedor
  // por WhatsApp qué maneja y los captura él mismo). Mismo patrón que
  // género/nombre de arriba, más el toggle de Express (sql/674).
  type PackageSlot = 'package_1' | 'package_2' | 'package_3' | 'express';
  type PackageForm = { hours?: string; active?: boolean; gallery_photo_id?: string | null; name: string; includes_text: string; price: string; includes_alcohol: boolean };
  const emptyPackage = (): PackageForm => ({ name: '', includes_text: '', price: '', includes_alcohol: true });
  const [packagesModalVisible, setPackagesModalVisible] = useState(false);
  const [editPackages, setEditPackages] = useState<Record<PackageSlot, PackageForm>>({
    package_1: emptyPackage(), package_2: emptyPackage(), package_3: emptyPackage(), express: emptyPackage(),
  });
  const [savingPackages, setSavingPackages] = useState(false);
  const [packagesLoading, setPackagesLoading] = useState(false);
  const canChoosePackagePhoto = usePackageGallery(packagesModalVisible);
  const [expandedPackage, setExpandedPackage] = useState<PackageSlot | null>(null);
  const [packageErrors, setPackageErrors] = useState<Record<string, string>>({});

  const openPackagesEdit = async () => {
    if (!selected) return;
    setPackagesLoading(true);
    const { data: pkgs, error: packagesError } = await supabase
      .from('service_packages')
      .select('*')
      .eq('group_id', selected.id);
    if (packagesError) { setPackagesLoading(false); Alert.alert('No se pudieron cargar los paquetes'); return; }
    const next: Record<PackageSlot, PackageForm> = {
      package_1: emptyPackage(), package_2: emptyPackage(), package_3: emptyPackage(), express: emptyPackage(),
    };
    (pkgs ?? []).forEach(p => {
      const slot = p.slot as PackageSlot;
      if (next[slot]) {
        next[slot] = {
          name: p.name ?? '',
          ...readPackageTime(p.includes_text),
          price: p.price != null ? String(p.price) : '',
          includes_alcohol: p.includes_alcohol ?? true, active: p.is_active, gallery_photo_id: p.gallery_photo_id,
        };
      }
    });
    setEditPackages(next);
    setPackageErrors({});
    setPackagesLoading(false);
    setPackagesModalVisible(true);
  };

  const savePackages = async () => {
    if (!selected) return;
    const slots = (Object.keys(editPackages) as PackageSlot[]).filter(slot => slot !== 'express' || splitGenres(selected?.genre).includes('Barra de mixología'));
    const errors: Record<string, string> = {};
    for (const slot of slots) {
      const pkg = editPackages[slot];
      const problem = packageError(pkg);
      if (problem && slot !== 'express') errors[slot + '_name'] = problem;
      if (slot !== 'express' && pkg.name.trim() && !pkg.price && !splitGenres(selected?.genre).includes('Barra de mixología')) errors[slot + '_name'] = 'Agrega el precio neto.';
      if (pkg.name.trim() && slots.some(other => other !== slot && other !== 'express' && slot !== 'express' &&
        editPackages[other].name.trim().toLowerCase() === pkg.name.trim().toLowerCase())) errors[slot + '_name'] = 'Usa un nombre distinto para cada paquete.';
      const nameVal = validatePublicText(pkg.name);
      if (pkg.name.trim() && !nameVal.valid) errors[`${slot}_name`] = nameVal.error!;
      const inclVal = validatePublicText(pkg.includes_text);
      if (pkg.includes_text.trim() && !inclVal.valid) errors[`${slot}_includes`] = inclVal.error!;
    }
    setPackageErrors(errors);
    if (Object.keys(errors).length) setExpandedPackage(slots.find(key => errors[key + '_name'] || errors[key + '_includes']) ?? null);
    if (Object.keys(errors).length > 0) {
      Alert.alert('Revisa tus paquetes', Object.values(errors)[0]);
      return;
    }
    const rows = slots
      .filter(slot => editPackages[slot].name.trim() || editPackages[slot].price.trim())
      .map(slot => {
        const pkg = editPackages[slot];
        return {
          group_id: selected.id,
          slot,
          name: pkg.name.trim() || null,
          includes_text: packageDescription(pkg) || null,
          price: pkg.price.trim() ? parseFloat(pkg.price) : null,
          includes_alcohol: pkg.includes_alcohol,
          is_active: pkg.active !== false,
          ...(pkg.gallery_photo_id !== undefined ? { gallery_photo_id: pkg.gallery_photo_id } : {}),
        };
      });
    if (rows.length === 0) {
      Alert.alert('Nada que guardar', 'Escribe al menos el nombre o el precio de un paquete.');
      return;
    }
    setSavingPackages(true);
    const { error } = await supabase.from('service_packages').upsert(rows, { onConflict: 'group_id,slot' });
    setSavingPackages(false);
    if (error) {
      Alert.alert('Error', 'No se pudieron guardar los paquetes.');
      return;
    }
    setPackagesModalVisible(false);
  };

  useEffect(() => { fetchGroups(); }, []);

  // ── Data ──────────────────────────────────────────────────────────────────

  const fetchGroups = async () => {
    const { data } = await supabase
      .from('groups')
      .select(`
        id, name, city, state, country, genre, description,
        is_verified, admin_verified, is_active,
        is_plus_active, plus_expires_at, plus_subscription_id,
        admin_highlight,
        concierge_mode,
        express_enabled,
        rating, total_reviews, created_at,
        profile_image, owner_id,
        verification_status, strike_count,
        owner:profiles!owner_id(id, full_name, phone, country)
      `)
      .order('created_at', { ascending: false });
    if (data) setGroups(data);
  };

  // Bug real reportado 2026-09-19 (web): adivinar el país por el nombre del
  // estado dejaba grupos reales de EE.UU./Canadá cayendo a México cuando su
  // estado no estaba en la lista a mano. `groups.country` ya es una columna
  // real y confiable (uno de los 3 valores reales: México/Estados Unidos/
  // Canadá) — se usa directo, con el heurístico solo como respaldo si algún
  // registro viejo no la tuviera capturada.
  const groupCountry = (g: any) => g.country ?? stateToCountry(g.state);

  const countries = useMemo(() => {
    const c = new Set<string>();
    groups.forEach(g => c.add(groupCountry(g)));
    return Array.from(c).sort();
  }, [groups]);

  const countryCounts = useMemo(() => {
    const c: Record<string, number> = {};
    groups.forEach(g => {
      const k = groupCountry(g);
      c[k] = (c[k] ?? 0) + 1;
    });
    return c;
  }, [groups]);

  const states = useMemo(() => {
    const base = activeCountry
      ? groups.filter(g => groupCountry(g) === activeCountry)
      : groups;
    const s = new Set<string>();
    base.forEach(g => { if (g.state?.trim()) s.add(g.state.trim()); });
    return Array.from(s).sort();
  }, [groups, activeCountry]);

  const stateCounts = useMemo(() => {
    const base = activeCountry
      ? groups.filter(g => groupCountry(g) === activeCountry)
      : groups;
    const c: Record<string, number> = {};
    base.forEach(g => {
      const k = g.state?.trim();
      if (k) c[k] = (c[k] ?? 0) + 1;
    });
    return c;
  }, [groups, activeCountry]);

  const filteredGroups = useMemo(() => {
    let list = groups;
    if (search.trim()) {
      const q = search.toLowerCase();
      list = list.filter(g =>
        g.name?.toLowerCase().includes(q) ||
        g.state?.toLowerCase().includes(q)
      );
    }
    if (activeCountry) list = list.filter(g => groupCountry(g) === activeCountry);
    if (activeState)   list = list.filter(g => g.state?.trim().toLowerCase() === activeState.toLowerCase());
    return list;
  }, [groups, search, activeCountry, activeState]);

  const toggleCountry = (country: string) => {
    if (activeCountry === country) {
      setActiveCountry(null);
      setActiveState(null);
    } else {
      setActiveCountry(country);
      setActiveState(null);
    }
  };

  // Petición real (2026-09-19): "quiero ver cuántos tengo de cada categoría,
  // divididos por estado — voy a empezar por Jalisco, después Monterrey,
  // para no hacerme bolas de lo que ya tengo y lo que me falta agregar."
  // Se apoya en el mismo filtro de país/estado que ya existe arriba —
  // filteredGroups YA respeta activeState, así que este desglose se
  // recalcula solo en cuanto tocas un estado.
  const [showCategoryStats, setShowCategoryStats] = useState(false);
  const [expandedStatCats, setExpandedStatCats] = useState<Set<string>>(new Set());

  const toggleState = (st: string) => {
    setActiveState(prev => (prev === st ? null : st));
    setShowCategoryStats(true);
  };

  const toggleStatCat = (key: string) => {
    setExpandedStatCats(prev => {
      const next = new Set(prev);
      if (next.has(key)) next.delete(key); else next.add(key);
      return next;
    });
  };

  const categoryStats = useMemo(() => {
    return PROVIDER_CATEGORIES.map(cat => {
      const counts: Record<string, number> = {};
      cat.genres.forEach(g => { counts[g] = 0; });
      let total = 0;
      filteredGroups.forEach(g => {
        if (categoryKeyForGenre(g.genre) === cat.key) {
          total += 1;
          counts[g.genre as string] = (counts[g.genre as string] ?? 0) + 1;
        }
      });
      const present = Object.entries(counts)
        .filter(([, n]) => n > 0)
        .sort((a, b) => cat.genres.indexOf(a[0]) - cat.genres.indexOf(b[0]));
      const missing = cat.genres.filter(g => !counts[g]);
      return { ...cat, total, present, missing };
    });
  }, [filteredGroups]);

  const statsScopeLabel = activeState
    ? `en ${activeState}`
    : activeCountry
      ? `en ${activeCountry} (todos los estados)`
      : '(todos los países)';

  const onRefresh = async () => {
    setRefreshing(true);
    await fetchGroups();
    setRefreshing(false);
  };

  const openProfile = async (group: any) => {
    setSelected(group);
    setOwnerEmail(null);
    setCompletedCount(0);
    setGroupVideos([]);
    setView('profile');

    setContactLoading(true);
    const { data } = await supabase.rpc('admin_get_user_contact', {
      p_user_id: group.owner_id,
    });
    if (data?.ok) setOwnerEmail(data.email ?? null);
    setContactLoading(false);

    const { count } = await supabase
      .from('reservations')
      .select('id', { count: 'exact', head: true })
      .eq('group_id', group.id)
      .eq('status', 'completed');
    setCompletedCount(count ?? 0);

    loadGroupVideos(group.id);
  };

  const loadGroupVideos = async (groupId: string) => {
    const { data } = await supabase
      .from('group_videos')
      .select('id, url, status')
      .eq('group_id', groupId)
      .neq('status', 'rejected')
      .order('created_at', { ascending: true });
    setGroupVideos(data ?? []);
  };

  const handleDeleteVideo = (videoId: string, index: number) => {
    Alert.alert('Eliminar video', `¿Quitar el Video ${index + 1} del perfil?`, [
      { text: 'Cancelar', style: 'cancel' },
      {
        text: 'Eliminar', style: 'destructive',
        onPress: async () => {
          const { error } = await supabase.from('group_videos').delete().eq('id', videoId);
          if (error) {
            Alert.alert(t('adminGroupsScreen.alerts.genericErrorTitle'), error.message);
            return;
          }
          setGroupVideos(prev => prev.filter(v => v.id !== videoId));
        },
      },
    ]);
  };

  const openModerate = async (group: any) => {
    setSelected(group);
    setModerateNote('');
    setView('moderate');

    const { data: hist } = await supabase
      .from('verification_requests')
      .select('id, status, admin_notes, submitted_at, reviewed_at')
      .eq('group_id', group.id)
      .order('submitted_at', { ascending: false })
      .limit(10);
    setVerificationHistory(hist ?? []);
  };

  const handleVerify = async (verified: boolean) => {
    if (!selected) return;
    if (!verified && !moderateNote.trim()) {
      Alert.alert(
        t('adminGroupsScreen.alerts.noteRequiredTitle'),
        t('adminGroupsScreen.alerts.noteRequiredMessage')
      );
      return;
    }
    setActionLoading(true);
    const { data, error } = await supabase.rpc('admin_set_group_verified', {
      p_group_id: selected.id,
      p_verified: verified,
      p_note:     moderateNote.trim() || null,
    });
    setActionLoading(false);

    if (error || !data?.ok) {
      Alert.alert(
        t('adminGroupsScreen.alerts.genericErrorTitle'),
        error?.message ?? data?.error ?? t('adminGroupsScreen.alerts.updateFailed')
      );
      return;
    }

    const newStatus = verified ? 'approved' : 'rejected';
    const updated = {
      ...selected,
      is_verified:         verified,
      admin_verified:      verified,
      verification_status: newStatus,
    };
    setSelected(updated);
    setGroups(prev => prev.map(g =>
      g.id === selected.id
        ? { ...g, is_verified: verified, admin_verified: verified, verification_status: newStatus }
        : g
    ));
    setModerateNote('');

    const { data: hist } = await supabase
      .from('verification_requests')
      .select('id, status, admin_notes, submitted_at, reviewed_at')
      .eq('group_id', selected.id)
      .order('submitted_at', { ascending: false })
      .limit(10);
    setVerificationHistory(hist ?? []);

    Alert.alert(
      verified
        ? t('adminGroupsScreen.alerts.verifiedTitle')
        : t('adminGroupsScreen.alerts.doneTitle'),
      verified
        ? t('adminGroupsScreen.alerts.groupNowVerified', { name: selected.name })
        : t('adminGroupsScreen.alerts.verificationRemoved')
    );
  };

  const handleToggleActive = async () => {
    if (!selected || actionLoading) return;
    const newVal = !selected.is_active;
    Alert.alert(
      newVal
        ? t('adminGroupsScreen.alerts.activateGroupTitle')
        : t('adminGroupsScreen.alerts.suspendGroupTitle'),
      newVal
        ? t('adminGroupsScreen.alerts.confirmActivateMessage', { name: selected.name })
        : t('adminGroupsScreen.alerts.confirmSuspendMessage', { name: selected.name }),
      [
        { text: t('adminGroupsScreen.alerts.cancel'), style: 'cancel' },
        {
          text: newVal ? t('adminGroupsScreen.alerts.activate') : t('adminGroupsScreen.alerts.suspend'),
          style: newVal ? 'default' : 'destructive',
          onPress: async () => {
            setActionLoading(true);
            const { error } = await supabase.from('groups')
              .update({ is_active: newVal })
              .eq('id', selected.id);
            setActionLoading(false);
            if (error) {
              Alert.alert(
                t('adminGroupsScreen.alerts.genericErrorTitle'),
                t('adminGroupsScreen.alerts.updateStatusFailed')
              );
              return;
            }
            const updated = { ...selected, is_active: newVal };
            setSelected(updated);
            setGroups(prev => prev.map(g =>
              g.id === selected.id ? { ...g, is_active: newVal } : g
            ));
          },
        },
      ]
    );
  };

  // ── Plus: activar/revocar manualmente (cortesía, embajadores, alianzas) ────
  // RPCs de sql/327 — admin_grant_plus bloquea si hay suscripción Stripe real.

  const isStripePlus = (g: any) =>
    !!g?.is_plus_active &&
    !!g?.plus_subscription_id &&
    !String(g.plus_subscription_id).startsWith('admin_grant_');

  const grantPlusFor = async (months: number) => {
    if (!selected || actionLoading) return;
    setActionLoading(true);
    const expiresAt = new Date();
    expiresAt.setMonth(expiresAt.getMonth() + months);
    const { data, error } = await supabase.rpc('admin_grant_plus', {
      p_group_id:   selected.id,
      p_expires_at: expiresAt.toISOString(),
      p_notes:      moderateNote.trim() || null,
    });
    setActionLoading(false);
    if (error || !data?.ok) {
      Alert.alert(
        t('adminGroupsScreen.alerts.genericErrorTitle'),
        error?.message ?? data?.error ?? t('adminGroupsScreen.alerts.grantPlusFailed')
      );
      return;
    }
    const updated = {
      ...selected,
      is_plus_active: true,
      plus_expires_at: data.expires_at,
      plus_subscription_id: data.sub_id,
      // sql/664 — admin_grant_plus también verifica el grupo del lado del
      // servidor; se refleja aquí para no mostrar "Sin verificar" hasta
      // el próximo refresh.
      is_verified: true,
      admin_verified: true,
    };
    setSelected(updated);
    setGroups(prev => prev.map(g => (g.id === selected.id ? { ...g, ...updated } : g)));
    setModerateNote('');
    Alert.alert(
      t('adminGroupsScreen.alerts.plusActivatedTitle'),
      t('adminGroupsScreen.alerts.plusActivatedMessage', {
        name: selected.name,
        date: new Date(data.expires_at).toLocaleDateString('es-MX'),
      })
    );
  };

  const handleGrantPlus = () => {
    if (!selected || actionLoading) return;
    Alert.alert(
      t('adminGroupsScreen.alerts.grantPlusTitle'),
      t('adminGroupsScreen.alerts.grantPlusMessage', { name: selected.name }),
      [
        { text: t('adminGroupsScreen.alerts.cancel'), style: 'cancel' },
        { text: t('adminGroupsScreen.alerts.oneMonth'),  onPress: () => grantPlusFor(1) },
        { text: t('adminGroupsScreen.alerts.twoMonths'), onPress: () => grantPlusFor(2) },
        { text: t('adminGroupsScreen.alerts.oneYear'),   onPress: () => grantPlusFor(12) },
      ],
    );
  };

  const handleRevokePlus = () => {
    if (!selected || actionLoading) return;
    const stripeWarning = isStripePlus(selected)
      ? t('adminGroupsScreen.alerts.stripeWarning')
      : '';
    Alert.alert(
      t('adminGroupsScreen.alerts.revokePlusTitle'),
      t('adminGroupsScreen.alerts.revokePlusMessage', { name: selected.name, warning: stripeWarning }),
      [
        { text: t('adminGroupsScreen.alerts.cancel'), style: 'cancel' },
        {
          text: t('adminGroupsScreen.alerts.revokePlusTitle'),
          style: 'destructive',
          onPress: async () => {
            setActionLoading(true);
            const { data, error } = await supabase.rpc('admin_revoke_plus', {
              p_group_id: selected.id,
              p_notes:    moderateNote.trim() || null,
            });
            setActionLoading(false);
            if (error || !data?.ok) {
              Alert.alert(
                t('adminGroupsScreen.alerts.genericErrorTitle'),
                error?.message ?? data?.error ?? t('adminGroupsScreen.alerts.revokePlusFailed')
              );
              return;
            }
            const updated = {
              ...selected,
              is_plus_active: false,
              plus_expires_at: null,
              plus_subscription_id: null,
            };
            setSelected(updated);
            setGroups(prev => prev.map(g => (g.id === selected.id ? { ...g, ...updated } : g)));
            setModerateNote('');
            Alert.alert(
              t('adminGroupsScreen.alerts.doneTitle'),
              t('adminGroupsScreen.alerts.plusRevoked')
            );
          },
        },
      ],
    );
  };

  // ── Brillo de marco (sql/665) — interruptor cosmético manual, sin
  // relación con patrocinio/boost real. Petición real (2026-09-17):
  // "quiero otro botón que si lo activo salga un efecto en el marco del
  // grupo... en el explorador... el puro marco".
  const handleToggleHighlight = () => {
    if (!selected || actionLoading) return;
    const turningOn = !selected.admin_highlight;
    Alert.alert(
      turningOn ? 'Activar brillo de marco' : 'Quitar brillo de marco',
      turningOn
        ? `El marco de ${selected.name} va a brillar en el Explorador (solo el borde de su tarjeta) — es solo visual, no afecta patrocinio ni orden real.`
        : `${selected.name} vuelve a verse con el marco normal.`,
      [
        { text: 'Cancelar', style: 'cancel' },
        {
          text: turningOn ? 'Activar' : 'Quitar',
          onPress: async () => {
            setActionLoading(true);
            const { data, error } = await supabase.rpc('admin_set_group_highlight', {
              p_group_id: selected.id,
              p_on: turningOn,
            });
            setActionLoading(false);
            if (error || !data?.ok) {
              Alert.alert(
                t('adminGroupsScreen.alerts.genericErrorTitle'),
                error?.message ?? data?.error ?? 'No se pudo cambiar el brillo de marco.'
              );
              return;
            }
            const updated = { ...selected, admin_highlight: turningOn };
            setSelected(updated);
            setGroups(prev => prev.map(g => (g.id === selected.id ? { ...g, ...updated } : g)));
          },
        },
      ],
    );
  };

  // ── Modo conserjería (2026-09-13, sql/648) ──────────────────────────────
  // Mientras esté prendido, las cotizaciones de este grupo NO le llegan a
  // él — le llegan a Daniel (o al admin del país correspondiente), que
  // llama por teléfono y pone el precio desde "Cotizaciones que manejo".
  const handleToggleConcierge = () => {
    if (!selected || actionLoading) return;
    const turningOn = !selected.concierge_mode;
    Alert.alert(
      turningOn ? 'Activar modo conserjería' : 'Desactivar modo conserjería',
      turningOn
        ? `Desde ahora, las cotizaciones nuevas de ${selected.name} te van a llegar a ti (o al admin de su país) en vez de a ellos. Tú les llamas y pones el precio.`
        : `${selected.name} volverá a recibir y responder sus propias cotizaciones.`,
      [
        { text: 'Cancelar', style: 'cancel' },
        {
          text: turningOn ? 'Activar' : 'Desactivar',
          onPress: async () => {
            setActionLoading(true);
            const { error } = await supabase
              .from('groups')
              .update({ concierge_mode: turningOn })
              .eq('id', selected.id);
            setActionLoading(false);
            if (error) {
              Alert.alert(t('adminGroupsScreen.alerts.genericErrorTitle'), error.message);
              return;
            }
            const updated = { ...selected, concierge_mode: turningOn };
            setSelected(updated);
            setGroups(prev => prev.map(g => (g.id === selected.id ? { ...g, concierge_mode: turningOn } : g)));
          },
        },
      ],
    );
  };

  // ── Toggle de Express para categorías no-música (2026-09-22, sql/674) ──
  // Solo aplica a comida/Barra de mixología — música nunca dependió de este
  // flag (dispatch_express_request los ignora por completo). Mismo patrón
  // exacto que handleToggleConcierge de arriba.
  const handleToggleExpress = () => {
    if (!selected || actionLoading) return;
    const turningOn = !selected.express_enabled;
    Alert.alert(
      turningOn ? 'Activar Express' : 'Desactivar Express',
      turningOn
        ? `${selected.name} empezará a recibir solicitudes Express (de última hora), igual que los grupos de música.`
        : `${selected.name} dejará de recibir solicitudes Express.`,
      [
        { text: 'Cancelar', style: 'cancel' },
        {
          text: turningOn ? 'Activar' : 'Desactivar',
          onPress: async () => {
            setActionLoading(true);
            const { error } = await supabase
              .from('groups')
              .update({ express_enabled: turningOn })
              .eq('id', selected.id);
            setActionLoading(false);
            if (error) {
              Alert.alert(t('adminGroupsScreen.alerts.genericErrorTitle'), error.message);
              return;
            }
            setSelected({ ...selected, express_enabled: turningOn });
            setGroups(prev => prev.map(g => (g.id === selected.id ? { ...g, express_enabled: turningOn } : g)));
          },
        },
      ],
    );
  };

  const handlePhoto = async () => {
    if (!selected) return;
    try {
      setPhotoLoading(true);
      const url = await pickAndUploadGroupImage(selected.id);
      if (url) {
        const updated = { ...selected, profile_image: url };
        setSelected(updated);
        setGroups(prev => prev.map(g =>
          g.id === selected.id ? { ...g, profile_image: url } : g
        ));
      }
    } catch (e: any) {
      Alert.alert(
        t('adminGroupsScreen.alerts.genericErrorTitle'),
        e.message ?? t('adminGroupsScreen.alerts.photoUploadFailed')
      );
    } finally {
      setPhotoLoading(false);
    }
  };

  // Solo para grupos en modo conserjería — el grupo no entra a su cuenta a
  // subir esto él mismo, así que tú lo haces por él (foto/videos que te
  // mandó por WhatsApp). sql/654 le da permiso al admin/admin_ops.
  const handleVideo = async () => {
    if (!selected) return;
    try {
      setVideoLoading(true);
      const ok = await pickAndUploadGroupVideoMulti(selected.id);
      if (ok) {
        await loadGroupVideos(selected.id);
        Alert.alert('✅ Video subido', 'Se publicó directo — tú ya lo revisaste antes de aprobar al proveedor.');
      }
    } catch (e: any) {
      Alert.alert(t('adminGroupsScreen.alerts.genericErrorTitle'), e.message ?? 'No se pudo subir el video.');
    } finally {
      setVideoLoading(false);
    }
  };

  // ── VISTA: LISTA ───────────────────────────────────────────────────────────

  if (view === 'list') {
    return (
      <View style={s.container}>
        <Particles />
        <SafeAreaView style={{ flex: 1 }}>
          <View style={s.header}>
            <Pressable style={s.backBtn} onPress={() => navigation.goBack()}>
              <ArrowLeft size={20} color={COLORS.text} />
            </Pressable>
            <Text style={s.headerTitle}>{t('adminGroupsScreen.list.title')}</Text>
            <View style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
              <View style={s.countBadge}>
                <Text style={s.countBadgeText}>{groups.length}</Text>
              </View>
              <Pressable style={s.backBtn} onPress={() => navigation.navigate('AdminProviderApplications')}>
                <Plus size={20} color={COLORS.green} />
              </Pressable>
            </View>
          </View>

          {/* Buscador */}
          <View style={s.searchRow}>
            <Search size={14} color={COLORS.muted} />
            <TextInput
              style={s.searchInput}
              placeholder={t('adminGroupsScreen.list.searchPlaceholder')}
              placeholderTextColor={COLORS.muted}
              value={search}
              onChangeText={setSearch}
            />
            {search.length > 0 && (
              <Pressable onPress={() => setSearch('')}>
                <X size={14} color={COLORS.muted} />
              </Pressable>
            )}
          </View>

          {/* Filtro: país → estados */}
          {countries.length > 0 && (
            <View style={s.pillsWrap}>
              <ScrollView
                horizontal
                showsHorizontalScrollIndicator={false}
                contentContainerStyle={s.pillsRow}
                bounces={false}
                style={{ flex: 1 }}
              >
                {countries.map(country => (
                  <React.Fragment key={country}>
                    <Pressable
                      style={[s.pill, s.pillCountry, activeCountry === country && s.pillCountryActive]}
                      onPress={() => toggleCountry(country)}
                    >
                      <Text style={[s.pillText, s.pillTextCountry, activeCountry === country && s.pillTextActive]}>
                        {country}
                      </Text>
                      <Text style={[s.pillCount, s.pillCountCountry, activeCountry === country && s.pillCountActive]}>
                        {countryCounts[country] ?? 0}
                      </Text>
                      {activeCountry === country
                        ? <ChevronUp size={9} color={COLORS.bg} />
                        : <ChevronDown size={9} color={COLORS.green} />}
                    </Pressable>
                    {activeCountry === country && states.map(st => (
                      <Pressable
                        key={st}
                        style={[s.pill, s.pillState, activeState === st && s.pillActive]}
                        onPress={() => toggleState(st)}
                      >
                        <MapPin size={8} color={activeState === st ? COLORS.bg : COLORS.muted} />
                        <Text style={[s.pillText, activeState === st && s.pillTextActive]}>{st}</Text>
                        <Text style={[s.pillCount, activeState === st && s.pillCountActive]}>
                          {stateCounts[st] ?? 0}
                        </Text>
                      </Pressable>
                    ))}
                  </React.Fragment>
                ))}
              </ScrollView>
            </View>
          )}

          <Pressable style={s.statsHeader} onPress={() => setShowCategoryStats(v => !v)}>
            <Text style={s.statsHeaderTitle}>📊 Proveedores por categoría {statsScopeLabel}</Text>
            {showCategoryStats ? <ChevronUp size={14} color={COLORS.muted} /> : <ChevronDown size={14} color={COLORS.muted} />}
          </Pressable>
          {showCategoryStats && (
            <ScrollView style={s.statsPanel} contentContainerStyle={{ paddingBottom: 4 }}>
              {categoryStats.map(cat => (
                <View key={cat.key} style={s.statsCatBlock}>
                  <View style={s.statsCatHeader}>
                    <Text style={s.statsCatTitle}>{cat.emoji} {t(cat.labelKey)}</Text>
                    <Text style={s.statsCatTotal}>{cat.total}</Text>
                  </View>
                  {cat.present.length > 0 ? (
                    <View style={s.statsChipsRow}>
                      {cat.present.map(([genre, n]) => (
                        <View key={genre} style={s.statsChip}>
                          <Text style={s.statsChipText}>{genre}</Text>
                          <Text style={s.statsChipCount}>{n}</Text>
                        </View>
                      ))}
                    </View>
                  ) : (
                    <Text style={s.statsEmptyText}>Sin ninguno registrado todavía</Text>
                  )}
                  {cat.missing.length > 0 && (
                    <Pressable onPress={() => toggleStatCat(cat.key)} hitSlop={6}>
                      <Text style={s.statsMissingToggle}>
                        {expandedStatCats.has(cat.key) ? '▾' : '▸'} Te faltan {cat.missing.length}
                      </Text>
                    </Pressable>
                  )}
                  {expandedStatCats.has(cat.key) && cat.missing.length > 0 && (
                    <Text style={s.statsMissingList}>{cat.missing.join(', ')}</Text>
                  )}
                </View>
              ))}
            </ScrollView>
          )}

          {(search || activeState || activeCountry) && (
            <Text style={s.resultCount}>{filteredGroups.length} de {groups.length} grupos</Text>
          )}

          <ScrollView
            style={{ flex: 1 }}
            contentContainerStyle={s.list}
            showsVerticalScrollIndicator={false}
            refreshControl={
              <RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={COLORS.green} />
            }
          >
            {filteredGroups.length === 0 && (
              <View style={s.empty}>
                <Text style={s.emptyText}>{search || activeState ? 'Sin coincidencias' : 'Sin grupos registrados'}</Text>
              </View>
            )}
            {filteredGroups.map(group => (
              <View key={group.id} style={[s.gridCard, { width: CARD_W }]}>
                {/* Foto + indicadores */}
                <View style={s.gridPhotoWrap}>
                  {group.profile_image ? (
                    <Image source={{ uri: group.profile_image }} style={s.gridPhoto} />
                  ) : (
                    <View style={[s.gridPhoto, s.gridPhotoEmpty]}>
                      <Text style={s.gridPhotoInitial}>
                        {group.name?.charAt(0)?.toUpperCase() ?? '?'}
                      </Text>
                    </View>
                  )}
                  <View style={[s.gridActiveDot, {
                    backgroundColor: group.is_active ? COLORS.green : '#EF5350',
                  }]} />
                  {group.is_verified && (
                    <VerifiedBadge
                      size={16}
                      tier={group.is_plus_active ? 'plus' : 'free'}
                      style={{ position: 'absolute', bottom: 0, right: 0 }}
                    />
                  )}
                </View>

                <Text style={s.gridName} numberOfLines={1}>{group.name}</Text>
                <Text style={s.gridSub} numberOfLines={1}>{group.genre ?? '—'}</Text>

                <View style={s.gridMetas}>
                  {group.city ? (
                    <View style={s.gridMetaRow}>
                      <MapPin size={9} color={COLORS.muted} />
                      <Text style={s.gridMetaText} numberOfLines={1}>{group.city}</Text>
                    </View>
                  ) : null}
                  {group.rating != null && Number(group.rating) > 0 ? (
                    <View style={s.gridMetaRow}>
                      <Star size={9} color={COLORS.gold} fill={COLORS.gold} />
                      <Text style={s.gridMetaRating}>{Number(group.rating).toFixed(1)}</Text>
                    </View>
                  ) : null}
                </View>

                <View style={s.gridActions}>
                  <Pressable style={s.gridActionBtn} onPress={() => openProfile(group)} hitSlop={6}>
                    <ChevronRight size={13} color={COLORS.muted2} />
                  </Pressable>
                  <Pressable style={[s.gridActionBtn, s.gridModBtn]} onPress={() => openModerate(group)} hitSlop={6}>
                    <Shield size={12} color={COLORS.green} />
                  </Pressable>
                </View>
              </View>
            ))}
          </ScrollView>
        </SafeAreaView>
      </View>
    );
  }

  // ── Modales de edición (nombre / género / paquetes) ────────────────────────
  // BUG REAL (2026-09-23): estos 3 modales vivían SOLO dentro del return de la
  // vista "Moderar", pero los lápices que los abren están en la vista "Perfil".
  // Al tocar el lápiz el estado sí cambiaba (confirmado con una alerta de
  // diagnóstico), pero el <Modal> que lee ese estado no estaba montado en esa
  // pantalla — por eso "no pasaba nada". Ahora se definen una sola vez aquí y
  // se montan en AMBAS vistas ({editModals}); como solo una vista se renderiza
  // a la vez, nunca hay dos copias vivas.
  const editModals = !selected ? null : (
    <>
      {/* Editar género — multi-selección (petición real 2026-09-20) */}
      <Modal visible={genreModalVisible} transparent animationType="slide" onRequestClose={() => setGenreModalVisible(false)}>
        <View style={s.genreModalOverlay}>
          <View style={s.genreModalSheet}>
            <Text style={s.genreModalTitle}>Editar género</Text>
            <Text style={s.genreModalHint}>
              Puedes elegir más de uno si el grupo toca varios estilos (ej. Norteño + Sierreño).
            </Text>
            <ScrollView style={{ maxHeight: 320 }}>
              <View style={s.genreModalGrid}>
                {(
                  PROVIDER_CATEGORIES.find(c => c.key === categoryKeyForGenre(selected.genre))?.genres
                  ?? PROVIDER_CATEGORIES.find(c => c.key === 'grupo')!.genres
                ).map(g => {
                  const active = editGenres.includes(g);
                  return (
                    <Pressable
                      key={g}
                      style={[s.genreModalChip, active && s.genreModalChipActive]}
                      onPress={() => setEditGenres(prev =>
                        active ? prev.filter(x => x !== g) : [...prev, g]
                      )}
                    >
                      <Text style={[s.genreModalChipText, active && s.genreModalChipTextActive]}>{g}</Text>
                    </Pressable>
                  );
                })}
              </View>
            </ScrollView>
            {editGenres.length > 0 && (
              <Text style={s.genreModalHint}>Se guardará como: {editGenres.join('/')}</Text>
            )}
            <View style={{ flexDirection: 'row', gap: 10, marginTop: 14 }}>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnCancel]}
                onPress={() => setGenreModalVisible(false)}
              >
                <Text style={s.genreModalBtnCancelText}>Cancelar</Text>
              </Pressable>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnSave, (savingGenre || editGenres.length === 0) && { opacity: 0.6 }]}
                onPress={saveGenre}
                disabled={savingGenre || editGenres.length === 0}
              >
                {savingGenre
                  ? <ActivityIndicator size="small" color={COLORS.bg} />
                  : <Text style={s.genreModalBtnSaveText}>Guardar</Text>}
              </Pressable>
            </View>
          </View>
        </View>
      </Modal>

      {/* Editar nombre — petición real 2026-09-21 */}
      {/* KeyboardAvoidingView: la hoja va pegada abajo y el campo abre el
          teclado solo (autoFocus) — sin esto el teclado tapaba la hoja
          completa y no se veía ni el título ni el campo (reporte real
          2026-09-23: "sale el teclado pero no veo dónde dice editar nombre"). */}
      <Modal visible={nameModalVisible} transparent animationType="slide" onRequestClose={() => setNameModalVisible(false)}>
        <KeyboardAvoidingView
          style={s.genreModalOverlay}
          behavior={Platform.OS === 'ios' ? 'padding' : undefined}
        >
          <View style={s.genreModalSheet}>
            <Text style={s.genreModalTitle}>Editar nombre</Text>
            <Text style={s.genreModalHint}>
              Este es el nombre que ven clientes y admins en toda la app.
            </Text>
            <TextInput
              style={s.nameModalInput}
              value={editName}
              onChangeText={setEditName}
              placeholder="Nombre del grupo"
              placeholderTextColor={COLORS.muted}
              autoFocus
            />
            <View style={{ flexDirection: 'row', gap: 10, marginTop: 14 }}>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnCancel]}
                onPress={() => setNameModalVisible(false)}
              >
                <Text style={s.genreModalBtnCancelText}>Cancelar</Text>
              </Pressable>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnSave, (savingName || !editName.trim()) && { opacity: 0.6 }]}
                onPress={saveName}
                disabled={savingName || !editName.trim()}
              >
                {savingName
                  ? <ActivityIndicator size="small" color={COLORS.bg} />
                  : <Text style={s.genreModalBtnSaveText}>Guardar</Text>}
              </Pressable>
            </View>
          </View>
        </KeyboardAvoidingView>
      </Modal>

      {/* Editar paquetes de barra — petición real 2026-09-22 */}
      <Modal visible={packagesModalVisible} transparent animationType="slide" onRequestClose={() => setPackagesModalVisible(false)}>
        <KeyboardAvoidingView
          style={s.genreModalOverlay}
          behavior={Platform.OS === 'ios' ? 'padding' : undefined}
        >
          <View style={s.genreModalSheet}>
            <Text style={s.genreModalTitle}>Paquetes de servicio</Text>
            <Text style={s.genreModalHint}>
              No hace falta llenar los 3 paquetes — deja vacío el que no maneje.
            </Text>
            <ScrollView style={{ maxHeight: 420 }}>
              {([
                { slot: 'package_1' as PackageSlot, title: 'Paquete 1' },
                { slot: 'package_2' as PackageSlot, title: 'Paquete 2' },
                { slot: 'package_3' as PackageSlot, title: 'Paquete 3' },
                { slot: 'express'   as PackageSlot, title: '⚡ Paquete Express' },
              ]).filter(item => item.slot !== 'express' || splitGenres(selected?.genre).includes('Barra de mixología')).map(({ slot, title }) => {
                const pkg = editPackages[slot];
                return (
                  <View key={slot} style={s.packageCardBox}>
                    <Pressable accessibilityRole="button" accessibilityState={{expanded: expandedPackage === slot}}
                      style={{minHeight: 44, flexDirection: 'row', alignItems: 'center', gap: 10}}
                      onPress={() => setExpandedPackage(current => current === slot ? null : slot)}>
                      <Text numberOfLines={1} style={[s.packageCardTitle, {flex: 1, marginBottom: 0}]}>{pkg.name || title}</Text>
                      <Text style={{color: COLORS.green}}>{pkg.active === false ? 'Oculto' : pkg.price ? '$' + pkg.price : 'Agregar'}  {expandedPackage === slot ? '−' : '+'}</Text>
                    </Pressable>
                    {expandedPackage === slot && <>
                    {slot !== 'express' && <>
                      <Pressable style={{paddingVertical: 10}} onPress={() => setEditPackages(prev => ({...prev, [slot]: {...prev[slot], active: pkg.active === false}}))}>
                        <Text style={{color: pkg.active === false ? COLORS.muted : COLORS.green}}>
                          {pkg.active === false ? 'Oculto · Mostrar al guardar' : 'Visible · Ocultar al guardar'}
                        </Text>
                      </Pressable>
                      {selected?.id && canChoosePackagePhoto && <PackagePhoto group={selected.id} value={pkg.gallery_photo_id}
                        change={id => setEditPackages(prev => ({...prev, [slot]: {...prev[slot], gallery_photo_id: id}}))} />}
                    </>}
                    <TextInput
                      style={s.nameModalInput}
                      placeholder="Nombre del paquete"
                      placeholderTextColor={COLORS.muted}
                      value={pkg.name}
                      onChangeText={v => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], name: v } }))}
                      maxLength={60}
                    />
                    {!!packageErrors[`${slot}_name`] && (
                      <Text style={s.packageErrorText}>⚠️ {packageErrors[`${slot}_name`]}</Text>
                    )}
                    <TextInput
                      style={[s.notesInput, { marginTop: 8 }]}
                      placeholder={'Describe qué incluye, para cuántas personas y por cuánto tiempo'}
                      placeholderTextColor={COLORS.muted}
                      value={pkg.includes_text}
                      onChangeText={v => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], includes_text: v } }))}
                      multiline maxLength={300} textAlignVertical="top"
                    />
                    {!!packageErrors[`${slot}_includes`] && (
                      <Text style={s.packageErrorText}>⚠️ {packageErrors[`${slot}_includes`]}</Text>
                    )}
                    {slot !== 'express' && <>
                      <Text style={{color: COLORS.text, marginBottom: 6}}>Duración total · opcional</Text>
                      <TextInput style={s.nameModalInput} keyboardType="number-pad" maxLength={2}
                        placeholder={'Horas completas (' + packageMinimum + ' a 12)'} placeholderTextColor={COLORS.muted}
                        value={pkg.hours ?? ''}
                        onChangeText={v => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], hours: v } }))} />
                    </>}
                    <TextInput
                      style={[s.nameModalInput, { marginTop: 8 }]}
                      placeholder={'Precio neto (' + pkgCurrency + ')'}
                      placeholderTextColor={COLORS.muted}
                      keyboardType="numeric"
                      value={pkg.price}
                      onChangeText={v => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], price: v.replace(/[^0-9.]/g, '') } }))}
                    />
                    {!!pkg.price.trim() && !isNaN(parseFloat(pkg.price)) && (
                      <Text style={s.packagePreviewText}>
                        El cliente vería: ${calcClientPrice(parseFloat(pkg.price), packagePricing.markupRate).toLocaleString('es-MX')} {pkgCurrency}
                      </Text>
                    )}
                    {splitGenres(selected?.genre).includes('Barra de mixología') && (<View style={{ flexDirection: 'row', gap: 8, marginTop: 8 }}>
                      <Pressable
                        style={[s.genreModalChip, pkg.includes_alcohol && s.genreModalChipActive]}
                        onPress={() => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], includes_alcohol: true } }))}
                      >
                        <Text style={[s.genreModalChipText, pkg.includes_alcohol && s.genreModalChipTextActive]}>Todo incluido</Text>
                      </Pressable>
                      <Pressable
                        style={[s.genreModalChip, !pkg.includes_alcohol && s.genreModalChipActive]}
                        onPress={() => setEditPackages(p => ({ ...p, [slot]: { ...p[slot], includes_alcohol: false } }))}
                      >
                        <Text style={[s.genreModalChipText, !pkg.includes_alcohol && s.genreModalChipTextActive]}>Solo servicio</Text>
                      </Pressable>
                    </View>)}
                    </>}
                  </View>
                );
              })}
            </ScrollView>
            <View style={{ flexDirection: 'row', gap: 10, marginTop: 14 }}>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnCancel]}
                onPress={() => setPackagesModalVisible(false)}
              >
                <Text style={s.genreModalBtnCancelText}>Cancelar</Text>
              </Pressable>
              <Pressable
                style={[s.genreModalBtn, s.genreModalBtnSave, savingPackages && { opacity: 0.6 }]}
                onPress={savePackages}
                disabled={savingPackages}
              >
                {savingPackages
                  ? <ActivityIndicator size="small" color={COLORS.bg} />
                  : <Text style={s.genreModalBtnSaveText}>Guardar</Text>}
              </Pressable>
            </View>
          </View>
        </KeyboardAvoidingView>
      </Modal>
    </>
  );

  // ── VISTA: PERFIL ──────────────────────────────────────────────────────────

  if (view === 'profile' && selected) {
    const memberMonths = Math.floor(
      (Date.now() - new Date(selected.created_at).getTime()) / (1000 * 60 * 60 * 24 * 30)
    );
    const memberLabel = memberMonths === 0
      ? 'Menos de 1 mes'
      : `${memberMonths} mes${memberMonths !== 1 ? 'es' : ''}`;

    const plusOn = !!selected.is_plus_active && !!selected.plus_expires_at && new Date(selected.plus_expires_at) > new Date();
    const maxVideos = plusOn ? 3 : 1;

    return (
      <View style={s.container}>
        <Particles />
        <SafeAreaView style={{ flex: 1 }}>
          <View style={s.header}>
            <Pressable style={s.backBtn} onPress={() => setView('list')}>
              <ArrowLeft size={20} color={COLORS.text} />
            </Pressable>
            <Text style={s.headerTitle} numberOfLines={1}>{selected.name}</Text>
            <Pressable style={s.iconBtn} onPress={() => openModerate(selected)}>
              <Shield size={17} color={COLORS.green} />
            </Pressable>
          </View>

          <ScrollView
            contentContainerStyle={s.scroll}
            showsVerticalScrollIndicator={false}
          >
            {/* Foto editable */}
            <Pressable style={s.profilePhotoWrap} onPress={handlePhoto} disabled={photoLoading}>
              {selected.profile_image ? (
                <Image source={{ uri: selected.profile_image }} style={s.profilePhoto} />
              ) : (
                <View style={[s.profilePhoto, s.profilePhotoEmpty]}>
                  <Text style={s.profilePhotoInitial}>
                    {selected.name?.charAt(0)?.toUpperCase() ?? '?'}
                  </Text>
                </View>
              )}
              <View style={s.profileCameraBtn}>
                {photoLoading
                  ? <ActivityIndicator size="small" color="#fff" />
                  : <Camera size={14} color="#fff" />}
              </View>
            </Pressable>

            {/* Chips de estado */}
            <View style={s.statusRow}>
              <View style={[s.statusChip,
                selected.is_verified ? s.chipVerified : s.chipNone]}>
                {selected.is_verified
                  ? <ShieldCheck size={11} color={COLORS.blue} />
                  : <Shield size={11} color={COLORS.muted} />}
                <Text style={[s.statusChipText,
                  selected.is_verified && { color: COLORS.blue }]}>
                  {selected.is_verified ? 'Verificado' : 'Sin verificar'}
                </Text>
              </View>
              <View style={[s.statusChip,
                selected.is_active ? s.chipActive : s.chipInactive]}>
                <View style={[s.statusDot, {
                  backgroundColor: selected.is_active ? COLORS.green : '#EF5350',
                }]} />
                <Text style={[s.statusChipText, {
                  color: selected.is_active ? COLORS.green : '#EF5350',
                }]}>
                  {selected.is_active ? 'Activo' : 'Inactivo'}
                </Text>
              </View>
              {selected.admin_verified && (
                <View style={[s.statusChip, s.chipAdminVerified]}>
                  <CheckCircle size={11} color={COLORS.green} />
                  <Text style={[s.statusChipText, { color: COLORS.green }]}>Admin ✓</Text>
                </View>
              )}
            </View>

            {/* Info básica */}
            <View style={s.infoCard}>
              <Text style={s.infoCardTitle}>Información del grupo</Text>
              {/* Mismo patrón que Género abajo: 3 hijos directos del row
                  (label / value flex:1 / lápiz), no un View extra envolviendo
                  value+lápiz — ese envoltorio fue el bug real que mandaba el
                  lápiz casi fuera de pantalla con nombres largos. */}
              <Pressable style={s.infoRow} onPress={openNameEdit} hitSlop={10}>
                <Text style={s.infoLabel}>Nombre</Text>
                <Text style={s.infoValue} numberOfLines={2}>{selected.name}</Text>
                <Pencil size={13} color={COLORS.muted2} style={{ marginLeft: 6 }} />
              </Pressable>
              {/* Bug real: el lápiz salía casi fuera de la pantalla — envolver
                  el valor + lápiz en un View aparte rompía el flex:1 de
                  infoValue (dejaba de tener límite real de ancho contra qué
                  crecer, sobre todo con un género largo/compuesto como
                  "Motown/Norteño/Sierreño"). Con los 3 como hermanos
                  directos del row, infoValue's flex:1 vuelve a acotarse
                  correctamente entre la etiqueta y el lápiz. */}
              <Pressable style={s.infoRow} onPress={openGenreEdit} hitSlop={10}>
                <Text style={s.infoLabel}>Género</Text>
                <Text style={s.infoValue} numberOfLines={2}>{selected.genre ?? '—'}</Text>
                <Pencil size={13} color={COLORS.muted2} style={{ marginLeft: 6 }} />
              </Pressable>
              <InfoRow label="Ciudad"     value={selected.city  ?? '—'} />
              <InfoRow label="Alta"       value={new Date(selected.created_at).toLocaleDateString('es-MX')} />
              <InfoRow label="Antigüedad" value={memberLabel} />
              {selected.description ? (
                <View style={s.infoRowFull}>
                  <Text style={s.infoLabel}>Descripción</Text>
                  <Text style={s.infoValueMulti}>{selected.description}</Text>
                </View>
              ) : null}
            </View>

            {/* Actividad */}
            <View style={s.infoCard}>
              <Text style={s.infoCardTitle}>Actividad</Text>
              {selected.rating != null ? (
                <InfoRow
                  label="Rating"
                  value={`★ ${Number(selected.rating).toFixed(1)}  (${selected.total_reviews ?? 0} reseñas)`}
                />
              ) : (
                <InfoRow label="Rating" value="Sin reseñas" />
              )}
              <InfoRow label="Eventos completados" value={String(completedCount)} />
              {(selected.strike_count ?? 0) > 0 && (
                <InfoRow label="Strikes" value={String(selected.strike_count)} color="#EF5350" />
              )}
            </View>

            {/* Contacto — solo visible para el admin */}
            <View style={s.infoCard}>
              <Text style={s.infoCardTitle}>Contacto del propietario</Text>
              <View style={s.contactRow}>
                <View style={s.contactIcon}>
                  <Phone size={14} color={COLORS.green} />
                </View>
                <View style={{ flex: 1 }}>
                  <Text style={s.contactLabel}>Teléfono</Text>
                  <Text style={s.contactValue}>{selected.owner?.phone ?? '—'}</Text>
                </View>
              </View>
              <View style={[s.contactRow, { borderBottomWidth: 0 }]}>
                <View style={s.contactIcon}>
                  <Mail size={14} color={COLORS.green} />
                </View>
                <View style={{ flex: 1 }}>
                  <Text style={s.contactLabel}>Correo electrónico</Text>
                  {contactLoading
                    ? <ActivityIndicator size="small" color={COLORS.green}
                        style={{ alignSelf: 'flex-start', marginTop: 4 }} />
                    : <Text style={s.contactValue}>{ownerEmail ?? '—'}</Text>}
                </View>
              </View>
            </View>

            {/* Modo conserjería — visible aquí mismo, sin tener que ir a moderar */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>🎯 Modo conserjería</Text>
              {selected.concierge_mode ? (
                <>
                  <Text style={s.moderateCardHint}>
                    📞 Activo — las cotizaciones de este grupo te llegan a ti (o al admin de su país), no a ellos.
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnOutlineRed, actionLoading && { opacity: 0.6 }]}
                    onPress={handleToggleConcierge}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color="#EF5350" />
                      : <Text style={[s.modActionBtnText, { color: '#EF5350' }]}>Desactivar — que ya maneje sus cotizaciones</Text>}
                  </Pressable>

                  {/* La foto se edita tocando la foto de perfil arriba — esto
                      es solo para el video, que no tiene otra entrada aquí. */}
                  <Text style={[s.moderateCardHint, { marginTop: 12, fontFamily: FONTS.bodyMedium }]}>
                    🎬 Videos del perfil · {groupVideos.length}/{maxVideos}{plusOn ? ' (Plus: 2 extra desbloqueados)' : ''}
                  </Text>
                  {groupVideos.map((v, i) => (
                    <View key={v.id} style={s.adminVideoRow}>
                      <Text style={s.adminVideoName} numberOfLines={1}>Video {i + 1} · ✅ Publicado</Text>
                      <Pressable hitSlop={8} onPress={() => handleDeleteVideo(v.id, i)}>
                        <Text style={{ fontSize: 14 }}>🗑️</Text>
                      </Pressable>
                    </View>
                  ))}
                  {groupVideos.length < maxVideos ? (
                    <Pressable
                      style={[s.modActionBtn, s.modActionBtnGreen, { marginTop: 10 }, videoLoading && { opacity: 0.6 }]}
                      onPress={handleVideo}
                      disabled={videoLoading}
                    >
                      {videoLoading
                        ? <ActivityIndicator size="small" color={COLORS.bg} />
                        : <>
                            <Camera size={16} color={COLORS.bg} />
                            <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Subir video del grupo</Text>
                          </>}
                    </Pressable>
                  ) : (
                    <Text style={s.moderateCardHint}>
                      Ya tiene el máximo de {maxVideos} video{maxVideos !== 1 ? 's' : ''} con su plan actual{!plusOn ? ' — con Plus desbloquea 2 más' : ''}. Elimina uno para subir otro.
                    </Text>
                  )}
                </>
              ) : (
                <>
                  <Text style={s.moderateCardHint}>
                    Para grupos que aún no confían en manejar su cuenta. Tú (o el admin de su país) recibes y pones precio a sus cotizaciones en vez de ellos.
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnGreen, actionLoading && { opacity: 0.6 }]}
                    onPress={handleToggleConcierge}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color={COLORS.bg} />
                      : <>
                          <Phone size={16} color={COLORS.bg} />
                          <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Activar modo conserjería</Text>
                        </>}
                  </Pressable>
                </>
              )}
            </View>

            {/* Express + paquetes — solo comida/Barra de mixología (2026-09-22, sql/674) */}
            {categoryKeyForGenre(selected.genre) === 'comida' && (
              <>
                <View style={s.moderateCard}>
                  <Text style={s.moderateCardTitle}>⚡ Express</Text>
                  {selected.express_enabled ? (
                    <>
                      <Text style={s.moderateCardHint}>
                        Activo — recibe solicitudes Express igual que los grupos de música.
                      </Text>
                      <Pressable
                        style={[s.modActionBtn, s.modActionBtnOutlineRed, actionLoading && { opacity: 0.6 }]}
                        onPress={handleToggleExpress}
                        disabled={actionLoading}
                      >
                        <Text style={[s.modActionBtnText, { color: '#EF5350' }]}>Desactivar Express</Text>
                      </Pressable>
                    </>
                  ) : (
                    <>
                      <Text style={s.moderateCardHint}>
                        Aún no recibe solicitudes Express de última hora.
                      </Text>
                      <Pressable
                        style={[s.modActionBtn, s.modActionBtnGreen, actionLoading && { opacity: 0.6 }]}
                        onPress={handleToggleExpress}
                        disabled={actionLoading}
                      >
                        {actionLoading
                          ? <ActivityIndicator size="small" color={COLORS.bg} />
                          : <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Activar Express</Text>}
                      </Pressable>
                    </>
                  )}
                </View>
              </>
            )}
            {offersPackages(selected.genre, selected.country) && (
                  <View style={s.moderateCard}>
                    <Text style={s.moderateCardTitle}>Paquetes de servicio</Text>
                    <Text style={s.moderateCardHint}>
                      Opcionales. Confirma el precio neto con el proveedor antes de publicarlos.
                    </Text>
                    <Pressable
                      style={[s.modActionBtn, s.modActionBtnGreen, packagesLoading && { opacity: 0.6 }]}
                      onPress={openPackagesEdit}
                      disabled={packagesLoading}
                    >
                      {packagesLoading
                        ? <ActivityIndicator size="small" color={COLORS.bg} />
                        : <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Editar paquetes</Text>}
                    </Pressable>
                  </View>
                )}


            {/* Botón ir a moderar */}
            <Pressable style={s.moderateFullBtn} onPress={() => openModerate(selected)}>
              <Shield size={16} color={COLORS.bg} />
              <Text style={s.moderateFullBtnText}>Ir a moderar este grupo</Text>
            </Pressable>

            <View style={{ height: 32 }} />
          </ScrollView>
        </SafeAreaView>

        {/* Los lápices de Nombre/Género de arriba abren estos modales — antes
            solo estaban montados en la vista Moderar y por eso no abrían. */}
        {editModals}
      </View>
    );
  }

  // ── VISTA: MODERAR ─────────────────────────────────────────────────────────

  if (view === 'moderate' && selected) {
    return (
      <View style={s.container}>
        <Particles />
        <SafeAreaView style={{ flex: 1 }}>
          <View style={s.header}>
            <Pressable style={s.backBtn} onPress={() => setView('list')}>
              <ArrowLeft size={20} color={COLORS.text} />
            </Pressable>
            <Text style={s.headerTitle} numberOfLines={1}>
              Moderar · {selected.name}
            </Text>
            <Pressable style={s.iconBtn} onPress={() => openProfile(selected)}>
              <ChevronRight size={17} color={COLORS.muted2} />
            </Pressable>
          </View>

          <ScrollView
            contentContainerStyle={s.scroll}
            showsVerticalScrollIndicator={false}
            keyboardShouldPersistTaps="handled"
          >
            {/* Estado actual */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>Estado actual</Text>
              <View style={s.statusRow}>
                <View style={[s.statusChip,
                  selected.is_verified ? s.chipVerified : s.chipNone]}>
                  {selected.is_verified
                    ? <ShieldCheck size={11} color={COLORS.blue} />
                    : <Shield size={11} color={COLORS.muted} />}
                  <Text style={[s.statusChipText,
                    selected.is_verified && { color: COLORS.blue }]}>
                    {selected.is_verified ? 'Verificado' : 'Sin verificar'}
                  </Text>
                </View>
                <View style={[s.statusChip,
                  selected.is_active ? s.chipActive : s.chipInactive]}>
                  <View style={[s.statusDot, {
                    backgroundColor: selected.is_active ? COLORS.green : '#EF5350',
                  }]} />
                  <Text style={[s.statusChipText, {
                    color: selected.is_active ? COLORS.green : '#EF5350',
                  }]}>
                    {selected.is_active ? 'Activo' : 'Inactivo'}
                  </Text>
                </View>
                {selected.admin_verified && (
                  <View style={[s.statusChip, s.chipAdminVerified]}>
                    <CheckCircle size={11} color={COLORS.green} />
                    <Text style={[s.statusChipText, { color: COLORS.green }]}>Admin ✓</Text>
                  </View>
                )}
                {selected.is_plus_active && (
                  <View style={[s.statusChip, s.chipPlus]}>
                    <Sparkles size={11} color={COLORS.gold} />
                    <Text style={[s.statusChipText, { color: COLORS.gold }]}>
                      Plus{isStripePlus(selected) ? ' · Stripe' : ' · Cortesía'}
                    </Text>
                  </View>
                )}
              </View>
            </View>

            {/* Nota interna */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>Nota interna</Text>
              <Text style={s.moderateCardHint}>
                Requerida al quitar verificación. Opcional al verificar.
              </Text>
              <TextInput
                style={s.notesInput}
                value={moderateNote}
                onChangeText={setModerateNote}
                placeholder="Razón o comentario..."
                placeholderTextColor={COLORS.muted}
                multiline
                numberOfLines={3}
                textAlignVertical="top"
              />
            </View>

            {/* Acciones */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>Acciones</Text>
              <View style={{ gap: 10 }}>

                {selected.is_verified ? (
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnRed,
                      actionLoading && { opacity: 0.6 }]}
                    onPress={() => handleVerify(false)}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color="#fff" />
                      : <>
                          <X size={16} color="#fff" />
                          <Text style={[s.modActionBtnText, { color: '#fff' }]}>
                            Quitar verificación
                          </Text>
                        </>}
                  </Pressable>
                ) : (
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnGreen,
                      actionLoading && { opacity: 0.6 }]}
                    onPress={() => handleVerify(true)}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color={COLORS.bg} />
                      : <>
                          <ShieldCheck size={16} color={COLORS.bg} />
                          <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>
                            Verificar grupo
                          </Text>
                        </>}
                  </Pressable>
                )}

                <Pressable
                  style={[
                    s.modActionBtn,
                    selected.is_active ? s.modActionBtnOutlineRed : s.modActionBtnOutlineGreen,
                    actionLoading && { opacity: 0.6 },
                  ]}
                  onPress={handleToggleActive}
                  disabled={actionLoading}
                >
                  <Text style={[s.modActionBtnText, {
                    color: selected.is_active ? '#EF5350' : COLORS.green,
                  }]}>
                    {selected.is_active ? 'Suspender grupo' : 'Activar grupo'}
                  </Text>
                </Pressable>
              </View>
            </View>

            {/* Daricefy Plus — activar/revocar cortesía */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>Daricefy Plus</Text>
              {selected.is_plus_active ? (
                <>
                  <Text style={s.moderateCardHint}>
                    {isStripePlus(selected)
                      ? '💳 Suscripción Stripe de pago activa.'
                      : `✨ Cortesía activa${selected.plus_expires_at
                          ? ` — vence el ${new Date(selected.plus_expires_at).toLocaleDateString('es-MX')}`
                          : ''}.`}
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnOutlineRed, actionLoading && { opacity: 0.6 }]}
                    onPress={handleRevokePlus}
                    disabled={actionLoading}
                  >
                    <Text style={[s.modActionBtnText, { color: '#EF5350' }]}>Quitar Plus</Text>
                  </Pressable>
                </>
              ) : (
                <>
                  <Text style={s.moderateCardHint}>
                    Activa Plus gratis (1, 2 meses o 1 año) para patrocinios, embajadores o alianzas — sin pasar por Stripe.
                    La nota interna de arriba se guarda como motivo.
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnGold, actionLoading && { opacity: 0.6 }]}
                    onPress={handleGrantPlus}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color={COLORS.bg} />
                      : <>
                          <Sparkles size={16} color={COLORS.bg} />
                          <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>
                            Activar Plus (cortesía)
                          </Text>
                        </>}
                  </Pressable>
                </>
              )}
            </View>

            {/* ✨ Brillo de marco (sql/665) — puramente cosmético, manual */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>✨ Brillo de marco</Text>
              <Text style={s.moderateCardHint}>
                {selected.admin_highlight
                  ? 'Activo — su tarjeta brilla en el Explorador (solo el marco). Es visual, no afecta patrocinio ni orden real.'
                  : 'Resalta el marco de la tarjeta de este grupo en el Explorador — solo visual, sin tocar patrocinio ni orden real.'}
              </Text>
              <Pressable
                style={[
                  s.modActionBtn,
                  selected.admin_highlight ? s.modActionBtnOutlineRed : s.modActionBtnGreen,
                  actionLoading && { opacity: 0.6 },
                ]}
                onPress={handleToggleHighlight}
                disabled={actionLoading}
              >
                {actionLoading
                  ? <ActivityIndicator size="small" color={selected.admin_highlight ? '#EF5350' : COLORS.bg} />
                  : <Text style={[s.modActionBtnText, { color: selected.admin_highlight ? '#EF5350' : COLORS.bg }]}>
                      {selected.admin_highlight ? 'Quitar brillo de marco' : 'Activar brillo de marco'}
                    </Text>}
              </Pressable>
            </View>

            {/* Modo conserjería — tú manejas sus cotizaciones */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>🎯 Modo conserjería</Text>
              {selected.concierge_mode ? (
                <>
                  <Text style={s.moderateCardHint}>
                    📞 Activo — las cotizaciones de este grupo te llegan a ti (o al admin de su país), no a ellos.
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnOutlineRed, actionLoading && { opacity: 0.6 }]}
                    onPress={handleToggleConcierge}
                    disabled={actionLoading}
                  >
                    <Text style={[s.modActionBtnText, { color: '#EF5350' }]}>Desactivar — que ya maneje sus cotizaciones</Text>
                  </Pressable>
                </>
              ) : (
                <>
                  <Text style={s.moderateCardHint}>
                    Para grupos que aún no confían en manejar su cuenta. Tú (o el admin de su país) recibes y pones precio a sus cotizaciones en vez de ellos.
                  </Text>
                  <Pressable
                    style={[s.modActionBtn, s.modActionBtnGreen, actionLoading && { opacity: 0.6 }]}
                    onPress={handleToggleConcierge}
                    disabled={actionLoading}
                  >
                    {actionLoading
                      ? <ActivityIndicator size="small" color={COLORS.bg} />
                      : <>
                          <Phone size={16} color={COLORS.bg} />
                          <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Activar modo conserjería</Text>
                        </>}
                  </Pressable>
                </>
              )}
            </View>

            {/* Express + paquetes — solo comida/Barra de mixología (2026-09-22, sql/674) */}
            {categoryKeyForGenre(selected.genre) === 'comida' && (
              <>
                <View style={s.moderateCard}>
                  <Text style={s.moderateCardTitle}>⚡ Express</Text>
                  {selected.express_enabled ? (
                    <>
                      <Text style={s.moderateCardHint}>
                        Activo — recibe solicitudes Express igual que los grupos de música.
                      </Text>
                      <Pressable
                        style={[s.modActionBtn, s.modActionBtnOutlineRed, actionLoading && { opacity: 0.6 }]}
                        onPress={handleToggleExpress}
                        disabled={actionLoading}
                      >
                        <Text style={[s.modActionBtnText, { color: '#EF5350' }]}>Desactivar Express</Text>
                      </Pressable>
                    </>
                  ) : (
                    <>
                      <Text style={s.moderateCardHint}>
                        Aún no recibe solicitudes Express de última hora.
                      </Text>
                      <Pressable
                        style={[s.modActionBtn, s.modActionBtnGreen, actionLoading && { opacity: 0.6 }]}
                        onPress={handleToggleExpress}
                        disabled={actionLoading}
                      >
                        {actionLoading
                          ? <ActivityIndicator size="small" color={COLORS.bg} />
                          : <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Activar Express</Text>}
                      </Pressable>
                    </>
                  )}
                </View>
              </>
            )}
            {offersPackages(selected.genre, selected.country) && (
                  <View style={s.moderateCard}>
                    <Text style={s.moderateCardTitle}>Paquetes de servicio</Text>
                    <Text style={s.moderateCardHint}>
                      Opcionales. Confirma el precio neto con el proveedor antes de publicarlos.
                    </Text>
                    <Pressable
                      style={[s.modActionBtn, s.modActionBtnGreen, packagesLoading && { opacity: 0.6 }]}
                      onPress={openPackagesEdit}
                      disabled={packagesLoading}
                    >
                      {packagesLoading
                        ? <ActivityIndicator size="small" color={COLORS.bg} />
                        : <Text style={[s.modActionBtnText, { color: COLORS.bg }]}>Editar paquetes</Text>}
                    </Pressable>
                  </View>
                )}


            {/* Historial */}
            <View style={s.moderateCard}>
              <Text style={s.moderateCardTitle}>
                Historial{verificationHistory.length > 0 ? ` (${verificationHistory.length})` : ''}
              </Text>
              {verificationHistory.length === 0 ? (
                <Text style={s.emptyText}>Sin solicitudes anteriores</Text>
              ) : (
                verificationHistory.map((h, i) => (
                  <View
                    key={h.id ?? i}
                    style={[
                      s.historyRow,
                      i < verificationHistory.length - 1 && s.historyRowDivider,
                    ]}
                  >
                    <View style={[s.historyDot, {
                      backgroundColor:
                        h.status === 'approved' ? COLORS.green  :
                        h.status === 'rejected' ? '#EF5350' :
                        COLORS.orange,
                    }]} />
                    <View style={{ flex: 1, gap: 2 }}>
                      <Text style={s.historyStatus}>
                        {h.status === 'approved' ? '✓ Aprobado'  :
                         h.status === 'rejected' ? '✗ Rechazado' : '⏳ Pendiente'}
                      </Text>
                      {h.admin_notes ? (
                        <Text style={s.historyNotes}>{h.admin_notes}</Text>
                      ) : null}
                      <Text style={s.historyDate}>
                        {new Date(h.reviewed_at ?? h.submitted_at).toLocaleDateString('es-MX', {
                          day: 'numeric', month: 'short', year: 'numeric',
                        })}
                      </Text>
                    </View>
                  </View>
                ))
              )}
            </View>

            <View style={{ height: 32 }} />
          </ScrollView>
        </SafeAreaView>

        {/* Mismos modales compartidos que la vista Perfil (definidos una
            sola vez arriba como `editModals`). */}
        {editModals}
      </View>
    );
  }

  return null;
}

// ─── Sub-component ────────────────────────────────────────────────────────────

function InfoRow({ label, value, color }: { label: string; value: string; color?: string }) {
  return (
    <View style={s.infoRow}>
      <Text style={s.infoLabel}>{label}</Text>
      <Text style={[s.infoValue, color ? { color } : null]} numberOfLines={2}>
        {value}
      </Text>
    </View>
  );
}

// ─── Styles ───────────────────────────────────────────────────────────────────

const s = StyleSheet.create({
  container: { flex: 1, backgroundColor: COLORS.bg },

  header: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 14,
    borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  backBtn: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  iconBtn: {
    width: 40, height: 40, borderRadius: 12,
    backgroundColor: COLORS.card, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  headerTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 16, color: COLORS.text,
    flex: 1, textAlign: 'center', marginHorizontal: 8,
  },
  countBadge: {
    backgroundColor: COLORS.greenMuted, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: COLORS.green,
    paddingHorizontal: 10, paddingVertical: 3, minWidth: 40, alignItems: 'center',
  },
  countBadgeText: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.green },

  // ── Desglose de proveedores por categoría/estado (2026-09-19) ──────────
  statsHeader: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingHorizontal: SPACING.xl, paddingVertical: 10,
  },
  statsHeaderTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 13, color: COLORS.text, flex: 1, marginRight: 8 },
  statsPanel: { maxHeight: 300, paddingHorizontal: SPACING.xl },
  statsCatBlock: { marginBottom: 16 },
  statsCatHeader: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginBottom: 6 },
  statsCatTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.text },
  statsCatTotal: { fontFamily: FONTS.bodySemiBold, fontSize: 12, color: COLORS.green },
  statsChipsRow: { flexDirection: 'row', flexWrap: 'wrap', gap: 6 },
  statsChip: {
    flexDirection: 'row', alignItems: 'center', gap: 4,
    paddingHorizontal: 8, paddingVertical: 4, borderRadius: RADIUS.sm,
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
  },
  statsChipText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.text },
  statsChipCount: { fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.green },
  statsEmptyText: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted, fontStyle: 'italic' },
  statsMissingToggle: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted, marginTop: 6 },
  statsMissingList: { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted2, marginTop: 4, lineHeight: 16 },

  list: { flexDirection: 'row', flexWrap: 'wrap', gap: 6, padding: SPACING.xl, paddingBottom: 40 },
  scroll:    { padding: SPACING.xl, gap: 16, paddingBottom: 40 },
  empty:     { alignItems: 'center', paddingTop: 60 },
  emptyText: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.muted, textAlign: 'center' },

  // Search + filter
  searchRow: {
    flexDirection: 'row', alignItems: 'center', gap: 10,
    backgroundColor: COLORS.card, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 14, paddingVertical: 10,
    marginHorizontal: SPACING.xl, marginBottom: 6,
  },
  searchInput: {
    flex: 1, fontFamily: FONTS.body, fontSize: 13, color: COLORS.text,
  },
  pillsWrap: {
    height: 44,
  },
  pillsRow: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: SPACING.xl,
    gap: 6,
  },
  pill: {
    height: 28,
    borderRadius: 14,
    borderWidth: 1,
    borderColor: '#2a2a2a',
    flexDirection: 'row',
    alignItems: 'center',
    paddingHorizontal: 10,
    gap: 4,
  },
  pillActive:        { backgroundColor: COLORS.green, borderColor: COLORS.green },
  pillState:         { borderColor: '#303030' },
  pillCountry:       { borderColor: `${COLORS.green}60` },
  pillCountryActive: { backgroundColor: COLORS.green, borderColor: COLORS.green },
  pillText:          { fontFamily: FONTS.bodyMedium, fontSize: 10, color: COLORS.muted },
  pillTextCountry:   { color: COLORS.green },
  pillTextActive:    { color: COLORS.bg },
  pillCount:         { fontFamily: FONTS.bodyMedium, fontSize: 9, color: COLORS.muted },
  pillCountCountry:  { color: COLORS.green },
  pillCountActive:   { color: 'rgba(0,0,0,0.45)' },
  resultCount: {
    fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted,
    paddingHorizontal: SPACING.xl, marginBottom: 4,
  },

  // Grid card — 4 columnas
  gridCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 7, alignItems: 'center', overflow: 'hidden',
  },
  gridPhotoWrap: { position: 'relative', marginBottom: 5 },
  gridPhoto: { width: 38, height: 38, borderRadius: 10 },
  gridPhotoEmpty: {
    backgroundColor: COLORS.card2, borderWidth: 1, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  gridPhotoInitial: { fontFamily: FONTS.title, fontSize: 13, color: COLORS.green },
  gridActiveDot: {
    position: 'absolute', top: 1, right: 1,
    width: 7, height: 7, borderRadius: 4,
    borderWidth: 1.5, borderColor: COLORS.bg,
  },
  gridVerifiedBadge: {
    position: 'absolute', bottom: -2, right: -2,
    backgroundColor: COLORS.bg, borderRadius: 7, padding: 1,
  },
  gridName: {
    fontFamily: FONTS.bodySemiBold, fontSize: 10, color: COLORS.text,
    textAlign: 'center', width: '100%',
  },
  gridSub: {
    fontFamily: FONTS.body, fontSize: 9, color: COLORS.muted2,
    textAlign: 'center', width: '100%', marginTop: 1,
  },
  gridMetas: { width: '100%', gap: 2, marginTop: 3 },
  gridMetaRow: { flexDirection: 'row', alignItems: 'center', gap: 3 },
  gridMetaText: { fontFamily: FONTS.body, fontSize: 9, color: COLORS.muted, flex: 1 },
  gridMetaRating: { fontFamily: FONTS.bodyMedium, fontSize: 9, color: COLORS.gold },
  gridActions: {
    flexDirection: 'row', gap: 4, width: '100%',
    marginTop: 5, paddingTop: 5,
    borderTopWidth: 1, borderTopColor: COLORS.border,
  },
  gridActionBtn: {
    flex: 1, alignItems: 'center', justifyContent: 'center',
    paddingVertical: 4, borderRadius: RADIUS.sm,
    backgroundColor: COLORS.card2,
  },
  gridModBtn: { backgroundColor: COLORS.greenMuted },

  // Status chips
  statusRow: {
    flexDirection: 'row', gap: 8, flexWrap: 'wrap',
    marginBottom: 4,
  },
  statusChip: {
    flexDirection: 'row', alignItems: 'center', gap: 5,
    paddingHorizontal: 10, paddingVertical: 5,
    borderRadius: RADIUS.full, borderWidth: 1,
  },
  statusChipText: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2 },
  statusDot:      { width: 7, height: 7, borderRadius: 4 },
  chipVerified:      { backgroundColor: 'rgba(66,133,244,0.1)',  borderColor: 'rgba(66,133,244,0.35)' },
  chipNone:          { backgroundColor: COLORS.card2,            borderColor: COLORS.border },
  chipActive:        { backgroundColor: COLORS.greenMuted,       borderColor: `${COLORS.green}50` },
  chipInactive:      { backgroundColor: 'rgba(239,83,80,0.08)',  borderColor: 'rgba(239,83,80,0.35)' },
  chipAdminVerified: { backgroundColor: COLORS.greenMuted,       borderColor: COLORS.green },
  chipPlus:          { backgroundColor: 'rgba(255,215,0,0.10)',  borderColor: 'rgba(255,215,0,0.40)' },

  // Profile photo
  profilePhotoWrap: { alignSelf: 'center', position: 'relative', marginBottom: 8 },
  profilePhoto: { width: 90, height: 90, borderRadius: 22 },
  profilePhotoEmpty: {
    backgroundColor: COLORS.card2, borderWidth: 1.5, borderColor: COLORS.border,
    alignItems: 'center', justifyContent: 'center',
  },
  profilePhotoInitial: { fontFamily: FONTS.title, fontSize: 34, color: COLORS.green },
  profileCameraBtn: {
    position: 'absolute', bottom: 0, right: 0,
    width: 28, height: 28, borderRadius: 14,
    backgroundColor: 'rgba(0,0,0,0.65)',
    alignItems: 'center', justifyContent: 'center',
    borderWidth: 2, borderColor: COLORS.bg,
  },

  // Info cards
  infoCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: SPACING.lg,
  },
  infoCardTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2,
    textTransform: 'uppercase', letterSpacing: 0.8, marginBottom: 12,
  },
  infoRow: {
    flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center',
    paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  infoRowFull: {
    paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  infoLabel:      { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.muted2 },
  infoValue:      {
    fontFamily: FONTS.body, fontSize: 13, color: COLORS.text,
    textAlign: 'right', flex: 1, marginLeft: 12,
  },
  infoValueMulti: {
    fontFamily: FONTS.body, fontSize: 13, color: COLORS.text,
    marginTop: 4, lineHeight: 20,
  },

  // Contact
  contactRow: {
    flexDirection: 'row', alignItems: 'flex-start', gap: 12,
    paddingVertical: 10, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  contactIcon: {
    width: 32, height: 32, borderRadius: 8,
    backgroundColor: COLORS.greenMuted, borderWidth: 1, borderColor: `${COLORS.green}40`,
    alignItems: 'center', justifyContent: 'center',
  },
  contactLabel: { fontFamily: FONTS.bodyMedium, fontSize: 11, color: COLORS.muted2, marginBottom: 3 },
  contactValue: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.text },

  // Moderar full button
  moderateFullBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 10,
    backgroundColor: COLORS.green, borderRadius: RADIUS.lg, paddingVertical: 14,
  },
  moderateFullBtnText: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.bg },

  // Moderate cards
  moderateCard: {
    backgroundColor: COLORS.card, borderRadius: RADIUS.lg,
    borderWidth: 1, borderColor: COLORS.border,
    padding: SPACING.lg, gap: 0,
  },
  moderateCardTitle: {
    fontFamily: FONTS.bodySemiBold, fontSize: 11, color: COLORS.muted2,
    textTransform: 'uppercase', letterSpacing: 0.8, marginBottom: 12,
  },
  moderateCardHint: {
    fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted, marginBottom: 10,
  },
  adminVideoRow: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between',
    paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: COLORS.border,
  },
  adminVideoName: { fontFamily: FONTS.body, fontSize: 13, color: COLORS.text, flex: 1 },
  notesInput: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    padding: 12, fontFamily: FONTS.body, fontSize: 14, color: COLORS.text,
    minHeight: 80,
  },
  nameModalInput: {
    backgroundColor: COLORS.bg, borderRadius: RADIUS.md,
    borderWidth: 1, borderColor: COLORS.border,
    paddingHorizontal: 12, paddingVertical: 10,
    fontFamily: FONTS.body, fontSize: 15, color: COLORS.text,
  },
  packageCardBox: {
    backgroundColor: COLORS.card2, borderRadius: RADIUS.md, borderWidth: 1, borderColor: COLORS.border,
    padding: 12, marginBottom: 12,
  },
  packageCardTitle: { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.text, marginBottom: 8 },
  packagePreviewText: { fontFamily: FONTS.body, fontSize: 12, color: COLORS.green, marginTop: 6 },
  packageErrorText: { fontFamily: FONTS.body, fontSize: 12, color: '#EF5350', marginTop: 4 },

  // Action buttons
  modActionBtn: {
    flexDirection: 'row', alignItems: 'center', justifyContent: 'center',
    gap: 8, paddingVertical: 13, borderRadius: RADIUS.md,
  },
  modActionBtnText:         { fontFamily: FONTS.bodySemiBold, fontSize: 14 },
  modActionBtnGreen:        { backgroundColor: COLORS.green },
  modActionBtnGold:         { backgroundColor: COLORS.gold },
  modActionBtnRed:          { backgroundColor: '#EF5350' },
  modActionBtnOutlineGreen: { borderWidth: 1, borderColor: COLORS.green },
  modActionBtnOutlineRed:   { borderWidth: 1, borderColor: '#EF5350' },

  // History
  historyRow: {
    flexDirection: 'row', alignItems: 'flex-start',
    gap: 12, paddingVertical: 10,
  },
  historyRowDivider: { borderBottomWidth: 1, borderBottomColor: COLORS.border },
  historyDot:    { width: 10, height: 10, borderRadius: 5, marginTop: 4, flexShrink: 0 },
  historyStatus: { fontFamily: FONTS.bodyMedium, fontSize: 13, color: COLORS.text },
  historyNotes:  { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, lineHeight: 18 },
  historyDate:   { fontFamily: FONTS.body, fontSize: 11, color: COLORS.muted },

  // Editar género (modal)
  genreModalOverlay: {
    flex: 1, justifyContent: 'flex-end', backgroundColor: 'rgba(0,0,0,0.6)',
  },
  genreModalSheet: {
    backgroundColor: COLORS.card, borderTopLeftRadius: RADIUS.xl, borderTopRightRadius: RADIUS.xl,
    padding: SPACING.xl, borderWidth: 1, borderColor: COLORS.border, borderBottomWidth: 0,
  },
  genreModalTitle: { fontFamily: FONTS.title, fontSize: 18, color: COLORS.text, marginBottom: 4 },
  genreModalHint:  { fontFamily: FONTS.body, fontSize: 12, color: COLORS.muted2, marginBottom: 12, lineHeight: 17 },
  genreModalGrid:  { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  genreModalChip: {
    paddingHorizontal: 12, paddingVertical: 8, borderRadius: RADIUS.full,
    borderWidth: 1, borderColor: COLORS.border, backgroundColor: COLORS.card2,
  },
  genreModalChipActive:     { backgroundColor: COLORS.green, borderColor: COLORS.green },
  genreModalChipText:       { fontFamily: FONTS.bodyMedium, fontSize: 12, color: COLORS.muted2 },
  genreModalChipTextActive: { color: COLORS.bg },
  genreModalBtn: {
    flex: 1, alignItems: 'center', justifyContent: 'center',
    paddingVertical: 13, borderRadius: RADIUS.md,
  },
  genreModalBtnCancel:      { borderWidth: 1, borderColor: COLORS.border },
  genreModalBtnCancelText:  { fontFamily: FONTS.bodyMedium, fontSize: 14, color: COLORS.muted2 },
  genreModalBtnSave:        { backgroundColor: COLORS.green },
  genreModalBtnSaveText:    { fontFamily: FONTS.bodySemiBold, fontSize: 14, color: COLORS.bg },
});
