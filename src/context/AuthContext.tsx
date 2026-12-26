/**
 * AuthContext — Fuente única de verdad para la autenticación.
 *
 * Flujo:
 *  1. onAuthStateChange dispara INITIAL_SESSION al suscribirse
 *  2. Si hay sesión → supabase.auth.getUser() verifica el JWT contra el servidor
 *  3. Se consulta profiles con el user.id (nunca con email)
 *  4. role se extrae de profiles.role → AppNavigator redirige según rol
 *  5. Si el perfil falla → error, NO se cae en "client" silenciosamente
 */

import type { Session, User } from '@supabase/supabase-js';
import * as Location from 'expo-location';
import React, {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
} from 'react';
import { Alert, Linking } from 'react-native';
import { supabase } from '../config/supabase';
import type { Profile, UserRole } from '../types/models';
import { isoToCountryName } from '../utils/locationUtils';

const FALLBACK_CITY = 'Guadalajara';

// ─── Types ────────────────────────────────────────────────────────────────────

export interface AuthState {
  /** Sesión Supabase (contiene access_token, refresh_token, etc.) */
  session: Session | null;
  /** Usuario autenticado validado por el servidor */
  user: User | null;
  /** Fila completa de profiles */
  profile: Profile | null;
  /** Rol extraído de profiles.role */
  role: UserRole | null;
  /** true mientras se valida la sesión y se carga el perfil */
  loading: boolean;
  /** Mensaje de error si el perfil no pudo cargarse */
  error: string | null;
  /**
   * Ciudad detectada por GPS en segundo plano (dato secundario).
   * Solo se llena cuando profile.city es null y el permiso ya fue otorgado.
   */
  detectedCity: string | null;
  /**
   * Estado/región detectado por GPS en segundo plano.
   * Se llena siempre que el GPS funcione.
   */
  detectedState: string | null;
  /**
   * País detectado por GPS (via isoCountryCode → nombre legible).
   * Se llena siempre que el GPS funcione.
   */
  detectedCountry: string | null;
  /**
   * true cuando la sesión activa viene de un link de "recuperar
   * contraseña" (2026-09-05) — mientras sea true, AppNavigator muestra
   * SOLO la pantalla de nueva contraseña, nunca deja pasar al usuario a
   * su cuenta con solo tocar el link del correo (sería un hueco de
   * seguridad: cualquiera con acceso al correo entraría sin contraseña).
   */
  passwordRecovery: boolean;
  /**
   * true cuando hay sesión válida pero NO existe fila en `profiles` todavía
   * (2026-09-19: alta con Google — Supabase crea el usuario en auth.users
   * automáticamente, pero nadie llenó el rol ni el resto del perfil como sí
   * pasa en el registro normal por correo). AppNavigator manda a
   * CompleteProfileScreen en vez de mostrar el error genérico de "contacta
   * soporte" que antes se disparaba aquí también.
   */
  needsOnboarding: boolean;
}

export interface AuthContextValue extends AuthState {
  /** Cierra la sesión y limpia todo el estado */
  signOut: () => Promise<void>;
  /** Recarga el perfil desde Supabase (útil tras editar datos) */
  refetchProfile: () => Promise<void>;
  /**
   * Cierra la sesión especial de recuperación y regresa al login normal —
   * la llama NewPasswordScreen después de guardar la contraseña nueva.
   */
  clearPasswordRecovery: () => Promise<void>;
  /**
   * Ciudad segura siempre definida:
   *   profile.city  →  detectedCity  →  'Guadalajara'
   * Se mantiene para las pantallas de publicidad (city-based). No usar como
   * filtro principal de grupos — usar safeState.
   */
  safeCity: string;
  /**
   * Estado del usuario.
   *   profile.state  →  detectedState  →  null
   * Null si no se conoce. Es el filtro principal para descubrir grupos.
   */
  safeState: string | null;
  /**
   * País del usuario.
   *   profile.country  →  detectedCountry  →  null
   * Null si no se conoce. Usar para filtro de país como segundo nivel.
   */
  safeCountry: string | null;
}

// ─── Context ──────────────────────────────────────────────────────────────────

const AuthContext = createContext<AuthContextValue | null>(null);

// ─── Provider ─────────────────────────────────────────────────────────────────

export function AuthProvider({ children }: { children: React.ReactNode }) {
  const [state, setState] = useState<AuthState>({
    session: null,
    user: null,
    profile: null,
    role: null,
    loading: true,   // Arranca en true — la app espera antes de mostrar cualquier pantalla
    error: null,
    detectedCity: null,
    detectedState: null,
    detectedCountry: null,
    passwordRecovery: false,
    needsOnboarding: false,
  });

  // Evitar setState después de unmount
  const mountedRef = useRef(true);
  const authVersion = useRef(0);
  const latestSession = useRef<Session | null>(null);
  useEffect(() => {
    mountedRef.current = true;
    return () => { mountedRef.current = false; };
  }, []);

  const patch = useCallback((update: Partial<AuthState>) => {
    if (mountedRef.current) {
      setState(prev => ({ ...prev, ...update }));
    }
  }, []);

  // ── Carga el perfil desde la tabla profiles usando el user.id ──────────────
  const fetchProfile = useCallback(async (userId: string, version = authVersion.current): Promise<void> => {
    console.log('[AuthContext] fetchProfile → userId:', userId);

    // Timeout de 12 s para evitar que la app quede bloqueada si Supabase no responde
    const timeout = new Promise<{ data: null; error: { message: string; code: string; details: null; hint: null } }>(
      resolve => setTimeout(() => resolve({ data: null, error: { message: 'Tiempo de espera agotado. Verifica tu conexión.', code: 'timeout', details: null, hint: null } }), 12_000)
    );

    const { data, error } = await Promise.race([
      supabase.rpc('get_my_profile').maybeSingle(),
      timeout,
    ]);

    if (version !== authVersion.current || latestSession.current?.user.id !== userId) return;
    // Log del resultado crudo para depuración
    console.log('[AuthContext] profiles query result →', { data, error });

    if (error) {
      // Error real: red caída, RLS bloqueó, timeout, etc.
      console.error('[AuthContext] Error al consultar profiles:', {
        message: error.message,
        code:    error.code,
        details: error.details,
        hint:    error.hint,
      });
      patch({
        profile: null,
        role: null,
        loading: false,
        error: `Error al cargar perfil: ${error.message}`,
        needsOnboarding: false,
      });
      return;
    }

    if (!data) {
      // .maybeSingle() devolvió null → no existe fila en profiles para este
      // user.id. Antes esto SIEMPRE se trataba como error fatal ("contacta
      // soporte") — pero con el alta por Google (2026-09-19) este es un
      // caso legítimo y esperado la primera vez: Supabase ya creó la cuenta
      // en auth.users, solo falta que la persona elija su rol y complete el
      // perfil. needsOnboarding manda a esa pantalla en vez del error.
      console.log('[AuthContext] Sin fila en profiles para userId:', userId,
        '— probablemente alta nueva por Google, se manda a completar perfil.');
      patch({
        profile: null,
        role: null,
        loading: false,
        error: null,
        needsOnboarding: true,
      });
      return;
    }

    const profile = data as Profile;

    // Validar que el rol sea uno de los valores esperados
    const validRoles: UserRole[] = ['admin', 'group', 'client', 'talent', 'admin_ops'];
    if (!validRoles.includes(profile.role)) {
      console.error('[AuthContext] Rol inválido en profiles:', profile.role,
        '— Valores aceptados: admin | group | client | talent | admin_ops');
      patch({
        profile: null,
        role: null,
        loading: false,
        error: `Rol inválido: "${profile.role}". Contacta soporte.`,
      });
      return;
    }

    console.log('[AuthContext] Perfil cargado →', { id: profile.id, role: profile.role });
    patch({
      profile,
      role: profile.role,
      loading: false,
      error: null,
      needsOnboarding: false,
    });
  }, [patch]);

  const clearLocalState = useCallback(() => {
    authVersion.current++;
    latestSession.current = null;
    patch({
      session: null, user: null, profile: null, role: null, loading: false, error: null,
      passwordRecovery: false, needsOnboarding: false,
      detectedCity: null, detectedState: null, detectedCountry: null,
    });
  }, [patch]);

  // ── Maneja cualquier cambio de sesión (login, logout, refresh token) ────────
  const handleSession = useCallback(async (session: Session, event: string, version: number) => {
    console.log('[AuthContext] handleSession → session:', session ? 'presente' : 'null', '| event:', event);

    // 🔑 Recuperar contraseña (2026-09-05): el link del correo establece
    // una sesión especial. NUNCA debe seguir el flujo normal (fetchProfile
    // + rol) — eso dejaría entrar a la cuenta a cualquiera con el correo,
    // sin pedir la contraseña. AppNavigator muestra solo NewPasswordScreen
    // mientras esta bandera esté prendida.
    if (event === 'PASSWORD_RECOVERY') {
      console.log('[AuthContext] PASSWORD_RECOVERY — sesión especial, no se carga el perfil');
      patch({ session, user: session?.user ?? null, passwordRecovery: true, loading: false, error: null });
      return;
    }

    // Para INITIAL_SESSION y SIGNED_IN: mostrar SplashLoader mientras validamos
    patch({ loading: true, error: null });

    // Paso 1: confirmar que la sesión es válida en el servidor (no solo caché local)
    // Timeout de 10 s — si getUser() cuelga, confiamos en la sesión local
    console.log('[AuthContext] Validando JWT con getUser()...');
    const getUserTimeout = new Promise<{ data: { user: null }; error: { message: string; status: number } }>(
      resolve => setTimeout(() => resolve({ data: { user: null }, error: { message: 'timeout', status: 0 } }), 10_000)
    );
    const { data: { user }, error: userError } = await Promise.race([
      supabase.auth.getUser(),
      getUserTimeout,
    ]);

    if (version !== authVersion.current) return;
    const current = latestSession.current;
    if (!current || current.user.id !== session.user.id) return;
    if (userError) {
      if ((userError as any).status === 0) {
        // Timeout — confiamos en la sesión local y continuamos
        console.warn('[AuthContext] getUser() timeout — usando sesión local');
        patch({ session: current, user: current.user });
        await fetchProfile(current.user.id, version);
        return;
      }
    }

    if (userError || !user || user.id !== current.user.id) {
      // Auth elimina el refresh rechazado. No revocar otras sesiones por un fallo de validación.
      clearLocalState();
      return;
    }

    // Paso 2: sesión confirmada → ahora sí buscar el perfil
    console.log('[AuthContext] JWT válido → user.id:', user.id, '| email:', user.email);
    patch({ session: current, user });

    await fetchProfile(user.id, version);
  }, [patch, fetchProfile, clearLocalState]);

  // ── Suscripción única a cambios de auth ────────────────────────────────────
  useEffect(() => {
    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      (event, session) => {
        console.log('[AuthContext] onAuthStateChange →', event,
          '| session:', session ? session.user?.id : 'null');
        if (!mountedRef.current) return;
        if (!session) {
          clearLocalState();
          return;
        }
        const sameAccount = latestSession.current?.user.id === session.user.id;
        latestSession.current = session;
        if (sameAccount && (event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED')) {
          patch({ session, user: session.user });
          return;
        }
        const version = ++authVersion.current;
        if (event === 'PASSWORD_RECOVERY') {
          void handleSession(session, event, version);
          return;
        }
        // Dejar terminar la notificación del SDK antes de consultar auth o profiles.
        setTimeout(() => {
          if (version !== authVersion.current) return;
          void handleSession(session, event, version).catch(() => {
            if (version !== authVersion.current) return;
            clearLocalState();
          });
        }, 0);
      }
    );

    return () => {
      authVersion.current++;
      subscription.unsubscribe();
    };
  }, [handleSession, patch, clearLocalState]);

  // ── Link de "recuperar contraseña" (daricefy://reset-password) ────────────
  // React Native (Hermes) NO trae URLSearchParams/URL por default y este
  // proyecto no tiene ningún polyfill instalado (revisado) — se saca cada
  // parámetro a mano con regex en vez de arriesgar un crash en producción.
  const extractParam = (url: string, key: string): string | null => {
    const match = url.match(new RegExp(`[?#&]${key}=([^&]+)`));
    return match ? decodeURIComponent(match[1]) : null;
  };

  const handleRecoveryUrl = useCallback(async (url: string | null) => {
    if (!url || !url.includes('reset-password')) return;
    console.log('[AuthContext] Link de recuperación detectado');

    // Bandera propia ANTES de intercambiar el código — así, incluso si el
    // evento PASSWORD_RECOVERY de Supabase no llegara a disparar por
    // algún motivo, esto ya evita caer en el flujo normal de login.
    patch({ passwordRecovery: true, loading: false, error: null });

    try {
      const code = extractParam(url, 'code');
      if (code) {
        // Flujo PKCE — el que usa este proyecto por default (sin
        // flowType explícito en src/config/supabase.ts).
        const { error } = await supabase.auth.exchangeCodeForSession(url);
        if (error) throw error;
        return;
      }
      // Respaldo: flujo implícito (access_token/refresh_token en la URL),
      // por si algún día cambia la configuración de Supabase.
      const access_token  = extractParam(url, 'access_token');
      const refresh_token = extractParam(url, 'refresh_token');
      if (access_token && refresh_token) {
        const { error } = await supabase.auth.setSession({ access_token, refresh_token });
        if (error) throw error;
        return;
      }
      throw new Error('El link no trae ni "code" ni tokens — revisar redirectTo/Supabase.');
    } catch (err: any) {
      console.error('[AuthContext] Link de recuperación inválido:', err?.message ?? err);
      patch({ passwordRecovery: false });
      Alert.alert(
        'Link no válido',
        'El link de recuperación ya se usó, ya expiró, o algunos correos lo abren solos por seguridad antes de que lo toques. Pide uno nuevo desde "¿Olvidaste tu contraseña?".',
      );
    }
  }, [patch]);

  useEffect(() => {
    // getInitialURL ahora puede resolver a undefined (RN 0.88), y
    // handleRecoveryUrl declara string | null. Los dos entran por su primera
    // comprobación (`if (!url …) return`), así que normalizar a null no cambia
    // nada: solo deja de mentirle al tipo.
    Linking.getInitialURL().then((url) => handleRecoveryUrl(url ?? null));
    const sub = Linking.addEventListener('url', ({ url }) => { handleRecoveryUrl(url); });
    return () => sub.remove();
  }, [handleRecoveryUrl]);

  // ── GPS — detección silenciosa de estado y país (solo lectura) ─────────────
  // Detecta la ubicación del dispositivo y la guarda SOLO EN MEMORIA como
  // detectedState/detectedCountry. NUNCA escribe a la DB automáticamente.
  // La escritura la confirma el usuario vía LocationRequestScreen.
  // Se activa cuando falta state o country en el perfil (cualquier rol excepto admin).
  useEffect(() => {
    const { profile, role } = state;
    if (!profile || role === 'admin') return;
    // Salir si ya tenemos estado Y país persistidos en el perfil
    if (profile.state && profile.country) return;
    // O si ya los detectamos en esta sesión
    if (state.detectedState && state.detectedCountry) return;

    let cancelled = false;

    (async () => {
      try {
        // Solo detectar si el permiso YA fue otorgado — el prompt del sistema
        // lo dispara LocationRequestScreen cuando el usuario toca "Activar"
        // (mejor práctica de tiendas: pedir permiso en contexto, no al abrir).
        const { status } = await Location.getForegroundPermissionsAsync();
        if (status !== 'granted') return;

        const loc = await Promise.race([
          Location.getCurrentPositionAsync({ accuracy: Location.Accuracy.Balanced }),
          new Promise<never>((_, reject) =>
            setTimeout(() => reject(new Error('gps timeout')), 6000)
          ),
        ]);

        const geocodeResult = await Promise.race([
          Location.reverseGeocodeAsync({
            latitude:  loc.coords.latitude,
            longitude: loc.coords.longitude,
          }),
          new Promise<never>((_, reject) =>
            setTimeout(() => reject(new Error('geocode timeout')), 3000)
          ),
        ]);

        const place       = (geocodeResult as Location.LocationGeocodedAddress[])[0];
        const stateName   = place?.region ?? null;                      // "Jalisco"
        const countryIso  = place?.isoCountryCode ?? null;              // "MX"
        const countryName = countryIso ? isoToCountryName(countryIso) : null; // "México"
        if ((!stateName && !countryName) || cancelled) return;

        console.log('[AuthContext] GPS detectó — estado:', stateName, '| país:', countryName);

        // Solo persiste en memoria. La escritura a DB la confirma el usuario vía LocationRequestScreen.
        if (mountedRef.current) {
          patch({ detectedState: stateName, detectedCountry: countryName });
        }
      } catch (err) {
        console.log('[AuthContext] GPS silencioso falló (normal):', err);
      }
    })();

    return () => { cancelled = true; };
  }, [state.profile?.id, state.role]);

  // ── API pública del contexto ───────────────────────────────────────────────

  const signOut = useCallback(async () => {
    // Limpiar estado inmediatamente sin esperar onAuthStateChange
    clearLocalState();
    await supabase.auth.signOut();
  }, [clearLocalState]);

  // Cierra la sesión especial de recuperación y regresa al login normal.
  const clearPasswordRecovery = useCallback(async () => {
    clearLocalState();
    await supabase.auth.signOut();
  }, [clearLocalState]);

  const refetchProfile = useCallback(async () => {
    if (state.user?.id) {
      // No ponemos loading:true para evitar flash del SplashLoader.
      // El perfil se actualiza silenciosamente y AppNavigator re-renderiza
      // cuando cambian los datos (ej: profile.city recién asignada).
      patch({ error: null });
      await fetchProfile(state.user.id);
    }
  }, [state.user?.id, fetchProfile, patch]);

  const safeCity    = state.profile?.city    ?? state.detectedCity    ?? FALLBACK_CITY;
  const safeState   = state.profile?.state   ?? state.detectedState   ?? null;
  const safeCountry = state.profile?.country ?? state.detectedCountry ?? null;

  return (
    <AuthContext.Provider value={{ ...state, signOut, refetchProfile, clearPasswordRecovery, safeCity, safeState, safeCountry }}>
      {children}
    </AuthContext.Provider>
  );
}

// ─── Hook ─────────────────────────────────────────────────────────────────────

/**
 * Retorna el contexto de autenticación.
 * Lanza error si se usa fuera de <AuthProvider>.
 */
export function useAuth(): AuthContextValue {
  const ctx = useContext(AuthContext);
  if (!ctx) {
    throw new Error('useAuth debe usarse dentro de <AuthProvider>');
  }
  return ctx;
}
