/**
 * Hook-urile de date ale aplicației. Ecranele le folosesc, componentele vizuale primesc doar props.
 * Datele vin din Supabase (sau din backend-ul local, dacă e setat EXPO_PUBLIC_API_URL).
 */
import { useEffect, useState } from 'react';
import { api } from '@/api/client';
import type { NearbyStop, RouteInfo, RoutePattern, ShapeResponse } from '@/api/types';
import { usePolling } from './usePolling';

// Des, ca mișcarea pe hartă să fie fluidă (colectorul din Supabase citește la 10 s)
export const useVehicles = () => usePolling('vehicles', (s) => api.vehicles(s), 5_000);

export const useArrivals = (stopId: string | undefined) =>
  usePolling(stopId ?? null, (s, id) => api.arrivals(id, s), 15_000);

export const useAlerts = () => usePolling('alerts', (s) => api.alerts(s), 120_000);

export const useHealth = () => usePolling('health', (s) => api.health(s), 15_000);

/** Stațiile din jurul unui punct. Rotunjim coordonatele (~100 m) ca să nu reîncărcăm la fiecare metru. */
export function useNearbyStops(coords: { latitude: number; longitude: number } | null, radius = 600) {
  const key = coords ? `${coords.latitude.toFixed(3)},${coords.longitude.toFixed(3)},${radius}` : null;
  // Coordonatele se citesc din cheie, nu din `coords` – așa nu putem folosi niciodată o valoare null rămasă dintr-o randare veche.
  return usePolling(key, (s, k) => {
    const [lat, lon, r] = k.split(',').map(Number);
    return api.nearbyStops(lat, lon, r, s);
  }, 60_000);
}

/** Traseul unei curse (o singură încărcare, cu cache în memorie). */
const shapeCache = new Map<string, ShapeResponse>();
export function useShape(shapeId: string | null | undefined) {
  const [shape, setShape] = useState<ShapeResponse | undefined>(shapeId ? shapeCache.get(shapeId) : undefined);
  useEffect(() => {
    if (!shapeId) return setShape(undefined);
    const cached = shapeCache.get(shapeId);
    if (cached) return setShape(cached);
    const c = new AbortController();
    api
      .shape(shapeId, c.signal)
      .then((s) => {
        shapeCache.set(shapeId, s);
        setShape(s);
      })
      .catch(() => setShape(undefined));
    return () => c.abort();
  }, [shapeId]);
  return shape;
}

/** Date care se schimbă cel mult o dată pe zi: încărcate o dată pe sesiune, cu reîncercare la eroare. */
function useOnce<T>(load: (signal: AbortSignal) => Promise<T>, cache: { value?: T }) {
  const [data, setData] = useState<T | undefined>(cache.value);
  const [error, setError] = useState<Error>();
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (cache.value) return;
    const c = new AbortController();
    load(c.signal)
      .then((v) => {
        cache.value = v;
        setData(v);
        setError(undefined);
      })
      .catch((e: Error) => {
        if (e.name !== 'AbortError') setError(e);
      });
    return () => c.abort();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [attempt]);
  return { data, error, retry: () => setAttempt((a) => a + 1) };
}

const allStopsCache: { value?: NearbyStop[] } = {};
const routesCache: { value?: RouteInfo[] } = {};
/** Toate stațiile (pe sens de mers), pentru căutare. */
export const useAllStops = () => useOnce((s) => api.allStops(s), allStopsCache);
/** Toate liniile, pentru căutare. */
export const useRoutes = () => useOnce((s) => api.routes(s), routesCache);

/** Linia selectată pe sensuri (tur / retur). */
const patternCache = new Map<string, RoutePattern[]>();
export function useRoutePatterns(routeId: string | null | undefined) {
  const [data, setData] = useState<RoutePattern[] | undefined>(routeId ? patternCache.get(routeId) : undefined);
  useEffect(() => {
    if (!routeId) return setData(undefined);
    const cached = patternCache.get(routeId);
    if (cached) return setData(cached);
    setData(undefined);
    const c = new AbortController();
    api
      .routePatterns(routeId, c.signal)
      .then((p) => {
        patternCache.set(routeId, p);
        setData(p);
      })
      .catch(() => setData([]));
    return () => c.abort();
  }, [routeId]);
  return data;
}
