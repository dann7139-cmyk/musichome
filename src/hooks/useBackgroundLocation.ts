import { useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';
import {
  startBackgroundLocation,
  stopBackgroundLocation,
  updateLocationOnce,
} from '../utils/backgroundLocation';

/**
 * Activa GPS en background mientras el componente esté montado.
 * Al desmontarse (logout/cierre) marca offline.
 *
 * Uso: llama este hook en el Dashboard de grupo, talento o cliente.
 *   const { gpsActive } = useBackgroundLocation();
 */
export function useBackgroundLocation() {
  const [gpsActive, setGpsActive]   = useState(false);
  const [requested, setRequested]   = useState(false);
  // AppState.currentState arranca en null si el modulo nativo no esta
  // disponible (RN 0.88). 'active' es el valor correcto por defecto: el hook
  // acaba de montarse, asi que la app esta en primer plano, y con el el
  // primer evento no dispara el refresco de "regreso" que no corresponde.
  //
  // Se deja que el tipo se deduzca en vez de anotarlo: RN ahora declara
  // currentState como `string`, no como `AppStateStatus`, asi que mantener la
  // anotacion exigiria una asercion de tipo que aqui no aporta nada —este ref
  // solo se lee con .match() y se escribe con el estado del evento.
  const appStateRef = useRef(AppState.currentState ?? 'active');

  useEffect(() => {
    let mounted = true;

    const init = async () => {
      const ok = await startBackgroundLocation();
      if (mounted) {
        setGpsActive(ok);
        setRequested(true);
      }
    };

    init();

    // Cuando la app vuelve al foreground: refrescar ubicación
    const sub = AppState.addEventListener('change', async (next) => {
      if (appStateRef.current.match(/inactive|background/) && next === 'active') {
        await updateLocationOnce();
      }
      appStateRef.current = next;
    });

    return () => {
      mounted = false;
      sub.remove();
      stopBackgroundLocation();
    };
  }, []);

  return { gpsActive, requested };
}
