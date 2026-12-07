import Constants from 'expo-constants';
import type { Alert, ArrivalsResponse, Health, NearbyStop, ShapeResponse, VehiclesResponse } from './types';

/**
 * Adresa backend-ului.
 * 1. EXPO_PUBLIC_API_URL din app/.env (ex. un server pe Railway)
 * 2. altfel: același IP ca serverul Expo (laptopul tău), portul 3000 – merge automat în Expo Go pe aceeași rețea Wi-Fi.
 */
function resolveApiUrl(): string {
  const fromEnv = process.env.EXPO_PUBLIC_API_URL;
  if (fromEnv) return fromEnv.replace(/\/$/, '');
  const host = Constants.expoConfig?.hostUri?.split(':')[0];
  return `http://${host ?? 'localhost'}:3000`;
}

export const API_URL = resolveApiUrl();

export class ApiError extends Error {
  constructor(
    message: string,
    public status?: number,
  ) {
    super(message);
  }
}

async function get<T>(path: string, signal?: AbortSignal): Promise<T> {
  let res: Response;
  try {
    res = await fetch(`${API_URL}${path}`, { signal, headers: { accept: 'application/json' } });
  } catch (e) {
    if ((e as Error).name === 'AbortError') throw e;
    throw new ApiError('network');
  }
  if (!res.ok) throw new ApiError(`http_${res.status}`, res.status);
  return (await res.json()) as T;
}

export const api = {
  health: (s?: AbortSignal) => get<Health>('/health', s),
  vehicles: (s?: AbortSignal) => get<VehiclesResponse>('/vehicles', s),
  // Coordonatele sunt trimise doar pentru căutare; backend-ul nu le salvează.
  nearbyStops: (lat: number, lon: number, radius = 600, s?: AbortSignal) =>
    get<NearbyStop[]>(`/stops/nearby?lat=${lat.toFixed(5)}&lon=${lon.toFixed(5)}&radius=${radius}`, s),
  arrivals: (stopId: string, s?: AbortSignal) => get<ArrivalsResponse>(`/stops/${encodeURIComponent(stopId)}/arrivals`, s),
  shape: (shapeId: string, s?: AbortSignal) => get<ShapeResponse>(`/shapes/${encodeURIComponent(shapeId)}`, s),
  alerts: (s?: AbortSignal) => get<Alert[]>('/alerts', s),
};
