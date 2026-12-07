import * as Location from 'expo-location';
import { useEffect, useState } from 'react';

export type LocationStatus = 'pending' | 'granted' | 'denied' | 'error';

/** Centrul Târgu Mureș – folosit când utilizatorul nu dă acces la locație. */
export const CITY_CENTER = { latitude: 46.5425, longitude: 24.5575 };

/**
 * Locația utilizatorului. Rămâne pe telefon; doar coordonatele pentru căutarea stațiilor ajung la backend.
 */
export function useUserLocation() {
  const [status, setStatus] = useState<LocationStatus>('pending');
  const [coords, setCoords] = useState<{ latitude: number; longitude: number } | null>(null);

  useEffect(() => {
    let sub: Location.LocationSubscription | undefined;
    let cancelled = false;
    (async () => {
      try {
        const { status: perm } = await Location.requestForegroundPermissionsAsync();
        if (cancelled) return;
        if (perm !== 'granted') return setStatus('denied');
        setStatus('granted');
        const last = await Location.getLastKnownPositionAsync();
        if (last && !cancelled) setCoords({ latitude: last.coords.latitude, longitude: last.coords.longitude });
        sub = await Location.watchPositionAsync(
          { accuracy: Location.Accuracy.High, distanceInterval: 10, timeInterval: 3_000 },
          (p) => setCoords({ latitude: p.coords.latitude, longitude: p.coords.longitude }),
        );
      } catch {
        if (!cancelled) setStatus('error');
      }
    })();
    return () => {
      cancelled = true;
      sub?.remove();
    };
  }, []);

  return { status, coords };
}
