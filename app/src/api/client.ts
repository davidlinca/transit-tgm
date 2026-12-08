import type { Alert, Arrival, ArrivalSource, ArrivalsResponse, Health, NearbyStop, RouteInfo, RoutePattern, RouteRef, ShapeResponse, Vehicle, VehiclesResponse } from './types';

/**
 * De unde vin datele.
 * - Implicit: direct din Supabase (cloud) – merge fără laptop. Autobuzele, stațiile pe sens de mers și
 *   timpii de sosire sunt calculați acolo (vezi supabase/migrations/*_eta_cloud.sql).
 * - EXPO_PUBLIC_API_URL în app/.env → backend-ul local (backend/), util doar pentru dezvoltare.
 * Cheia Supabase de aici e cea PUBLICĂ (publishable): permite doar citirea datelor publice (RLS).
 */
const SUPABASE_URL = process.env.EXPO_PUBLIC_SUPABASE_URL ?? 'https://bsnolotunngmugfkmjzr.supabase.co';
const SUPABASE_KEY = process.env.EXPO_PUBLIC_SUPABASE_KEY ?? 'sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt';
const BACKEND_URL = process.env.EXPO_PUBLIC_API_URL?.replace(/\/$/, '') || null;

export const DATA_SOURCE: 'supabase' | 'backend' = BACKEND_URL ? 'backend' : 'supabase';
export const API_URL = BACKEND_URL ?? SUPABASE_URL;

export class ApiError extends Error {
  constructor(
    message: string,
    public status?: number,
  ) {
    super(message);
  }
}

async function request<T>(url: string, init: RequestInit & { signal?: AbortSignal } = {}): Promise<T> {
  let res: Response;
  try {
    res = await fetch(url, { ...init, headers: { accept: 'application/json', ...(init.headers ?? {}) } });
  } catch (e) {
    if ((e as Error).name === 'AbortError') throw e;
    throw new ApiError('network');
  }
  if (!res.ok) throw new ApiError(`http_${res.status}`, res.status);
  return (await res.json()) as T;
}

// ---------- Supabase (PostgREST) ----------
const sbHeaders = { apikey: SUPABASE_KEY, authorization: `Bearer ${SUPABASE_KEY}` };
const sbGet = <T>(path: string, signal?: AbortSignal) => request<T>(`${SUPABASE_URL}/rest/v1/${path}`, { headers: sbHeaders, signal });
const sbRpc = <T>(fn: string, args: Record<string, unknown>, signal?: AbortSignal) =>
  request<T>(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { ...sbHeaders, 'content-type': 'application/json' },
    body: JSON.stringify(args),
    signal,
  });

/** Liniile (culori + id) – se schimbă cel mult o dată pe zi, le ținem în memorie. */
let routesPromise: Promise<Map<string, RouteRef>> | null = null;
function routesByShortName(): Promise<Map<string, RouteRef>> {
  routesPromise ??= sbGet<{ route_id: string; short_name: string; display_color: string }[]>(
    'routes_styled?select=route_id,short_name,display_color&order=sort_order',
  )
    .then((rows) => new Map(rows.map((r) => [r.short_name, { id: r.route_id, shortName: r.short_name, color: r.display_color }])))
    .catch((e) => {
      routesPromise = null;
      throw e;
    });
  return routesPromise;
}

interface SbVehicle {
  vehicle_id: string; route_id: string | null; route_short_name: string | null; route_color: string | null; route_text_color: string | null;
  trip_id: string | null; shape_id: string | null; match_trip_id: string | null; match_shape_id: string | null; delay_s: number | null;
  headsign: string | null; lat: number; lon: number; bearing: number | null; speed: number | null; gps_ts: string; updated_at: string;
  direction_id: number | null; next_stop_id: string | null;
  at_terminus: boolean | null; departs_at: string | null; departs_headsign: string | null; departs_trip_id: string | null;
}
interface SbPlatform {
  platform_id: string; stop_id: string; name: string; lat: number; lon: number; travel_bearing: number | null;
  confidence: string; routes: string[] | null; toward: string | null; distance_m?: number;
}
interface SbArrival {
  route_id: string; route_short_name: string | null; route_color: string | null; route_text_color: string | null; headsign: string | null;
  trip_id: string; vehicle_id: string | null; arrival_at: string; minutes: number; source: ArrivalSource;
  delay_s: number | null; distance_m: number | null; scheduled_at: string;
}

/** Ora locală HH:MM (orarul e în ora României, indiferent de fusul telefonului). */
const clock = (iso: string) =>
  new Date(iso).toLocaleTimeString('ro-RO', { hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'Europe/Bucharest' });

interface SbPattern {
  direction_id: number; shape_id: string; is_main: boolean; trips: number; headsign: string | null;
  from_name: string; to_name: string; length_m: number; coords: [number, number][];
  stops: { seq: number; stop_id: string; platform_id: string | null; name: string }[] | null;
}

async function toStop(p: SbPlatform): Promise<NearbyStop> {
  const routes = await routesByShortName().catch(() => new Map<string, RouteRef>());
  return {
    id: p.platform_id,
    code: null,
    name: p.name,
    lat: p.lat,
    lon: p.lon,
    distanceM: p.distance_m ?? 0,
    routes: (p.routes ?? []).map((n) => routes.get(n) ?? { id: n, shortName: n, color: null }),
    toward: p.toward,
    bearing: p.travel_bearing,
    confidence: p.confidence,
  };
}

const supabaseApi = {
  async vehicles(signal?: AbortSignal): Promise<VehiclesResponse> {
    const rows = await sbGet<SbVehicle[]>('vehicles_live?select=*', signal);
    const vehicles: Vehicle[] = rows.map((v) => ({
      id: v.vehicle_id,
      routeId: v.route_id,
      // fără route_id = autobuz în afara serviciului (feed-ul trimite „0” sau „NO_”) – fără etichetă de linie
      routeShortName: v.route_id ? v.route_short_name || null : null,
      routeColor: v.route_color,
      routeTextColor: v.route_text_color,
      // cursa, traseul și sensul le decide serverul (vehicles_live): cursa potrivită pe poziția și direcția reală
      // de mers; cele din feed doar dacă acea cursă e în desfășurare (feed-ul păstrează des cursa veche)
      tripId: v.trip_id,
      shapeId: v.shape_id,
      headsign: v.headsign,
      lat: v.lat,
      lon: v.lon,
      bearing: v.bearing,
      speed: v.speed,
      delayMin: v.delay_s == null ? null : Math.round(v.delay_s / 60),
      timestamp: v.gps_ts,
      directionId: v.direction_id,
      nextStopId: v.next_stop_id,
      // la capăt de linie: plecarea următoare (serverul leagă autobuzul de cursa următoare a liniei)
      atTerminus: !!v.at_terminus,
      departsAt: v.route_id ? v.departs_at : null,
      departsHeadsign: v.departs_headsign,
      departsEstimated: v.departs_trip_id != null && v.departs_trip_id !== v.trip_id,
    }));
    const updatedAt = rows.reduce<string | null>((m, v) => (!m || v.updated_at > m ? v.updated_at : m), null);
    return { updatedAt, count: vehicles.length, vehicles };
  },

  // Coordonatele sunt trimise doar pentru căutare; nu se salvează nicăieri.
  async nearbyStops(lat: number, lon: number, radius = 600, signal?: AbortSignal): Promise<NearbyStop[]> {
    const rows = await sbRpc<SbPlatform[]>('nearby_platforms', { p_lat: lat, p_lon: lon, p_radius_m: radius, p_limit: 40 }, signal);
    return Promise.all(rows.map(toStop));
  },

  /** `id` = platforma (stația pe un sens de mers). Un id vechi de stație GTFS (fără „:”) arată ambele sensuri. */
  async arrivals(id: string, signal?: AbortSignal): Promise<ArrivalsResponse> {
    const isPlatform = id.includes(':');
    const [rows, info] = await Promise.all([
      sbRpc<SbArrival[]>('stop_arrivals', isPlatform ? { p_platform_id: id, p_horizon_min: 90, p_limit: 15 } : { p_stop_id: id, p_horizon_min: 90, p_limit: 15 }, signal),
      isPlatform
        ? sbRpc<SbPlatform[]>('list_platforms', { p_platform_ids: [id] }, signal).then((r) => r[0])
        : sbGet<{ name: string; lat: number; lon: number }[]>(`gtfs_stops?select=name,lat,lon&stop_id=eq.${encodeURIComponent(id)}`, signal).then((r) => r[0]),
    ]);
    const now = Date.now();
    const arrivals: Arrival[] = rows.map((a) => ({
      tripId: a.trip_id,
      routeId: a.route_id,
      routeShortName: a.route_short_name ?? '?',
      routeColor: a.route_color,
      routeTextColor: a.route_text_color,
      headsign: a.headsign ?? '',
      etaSec: Math.max(0, Math.round((Date.parse(a.arrival_at) - now) / 1000)),
      minutes: a.minutes,
      arrivalTime: a.arrival_at,
      scheduledTime: clock(a.scheduled_at),
      delayMin: a.delay_s == null ? null : Math.round(a.delay_s / 60),
      source: a.source,
      vehicleId: a.vehicle_id,
      distanceM: a.distance_m,
    }));
    return {
      stop: { id, name: info?.name ?? '', lat: info?.lat ?? 0, lon: info?.lon ?? 0, toward: (info as SbPlatform | undefined)?.toward ?? null },
      generatedAt: new Date(now).toISOString(),
      arrivals,
    };
  },

  async shape(shapeId: string, signal?: AbortSignal): Promise<ShapeResponse> {
    // display_coords = traseul netezit pentru afișare (fără zig-zag-urile spre punctele stațiilor)
    const rows = await sbGet<{ shape_id: string; coords: [number, number][]; display_coords: [number, number][] | null }[]>(
      `gtfs_shapes?select=shape_id,coords,display_coords&shape_id=eq.${encodeURIComponent(shapeId)}`,
      signal,
    );
    if (!rows[0]) throw new ApiError('http_404', 404);
    const coords = rows[0].display_coords ?? rows[0].coords;
    return { id: shapeId, coordinates: coords.map(([lon, lat]) => ({ latitude: lat, longitude: lon })) };
  },

  async health(signal?: AbortSignal): Promise<Health> {
    const s = await sbRpc<{
      last_success_at: string | null; last_error: string | null; vehicles_live: number; positions_total: number;
    }>('collector_status', {}, signal);
    const since = s.last_success_at ? Math.round((Date.now() - Date.parse(s.last_success_at)) / 1000) : null;
    return {
      status: 'ok',
      gtfsLoaded: true,
      serverTime: new Date().toISOString(),
      collector: {
        source: 'supabase',
        ok: since !== null && since < 60,
        lastSuccessAt: s.last_success_at,
        secondsSinceSuccess: since,
        lastError: s.last_error,
        vehicles: s.vehicles_live,
        positionsInDb: s.positions_total,
        pollIntervalSec: 10,
      },
    };
  },

  /** Toate stațiile (pe sens de mers) – pentru căutare. Se schimbă cel mult o dată pe zi. */
  async allStops(signal?: AbortSignal): Promise<NearbyStop[]> {
    const rows = await sbRpc<SbPlatform[]>('list_platforms', {}, signal);
    return Promise.all(rows.map(toStop));
  },

  async routes(signal?: AbortSignal): Promise<RouteInfo[]> {
    const rows = await sbGet<{ route_id: string; short_name: string; long_name: string | null; display_color: string; display_text_color: string }[]>(
      'routes_styled?select=route_id,short_name,long_name,display_color,display_text_color&order=sort_order',
      signal,
    );
    return rows.map((r) => ({ id: r.route_id, shortName: r.short_name, longName: r.long_name, color: r.display_color, textColor: r.display_text_color }));
  },

  /** Linia pe sensuri (tur / retur): traseul (netezit, pe stradă) și stațiile în ordine. */
  async routePatterns(routeId: string, signal?: AbortSignal): Promise<RoutePattern[]> {
    const rows = await sbRpc<SbPattern[]>('route_patterns', { p_route_id: routeId }, signal);
    return rows.map((p) => ({
      directionId: p.direction_id,
      shapeId: p.shape_id,
      isMain: p.is_main,
      trips: p.trips,
      headsign: p.headsign,
      fromName: p.from_name,
      toName: p.to_name,
      lengthM: p.length_m,
      shape: { id: p.shape_id, coordinates: p.coords.map(([lon, lat]) => ({ latitude: lat, longitude: lon })) },
      stops: (p.stops ?? []).map((s) => ({ seq: s.seq, stopId: s.stop_id, platformId: s.platform_id, name: s.name })),
    }));
  },

  // Alertele de serviciu nu sunt (încă) în Supabase.
  alerts: async (_signal?: AbortSignal): Promise<Alert[]> => [],

  /** Profilul de mers al traseelor pentru intervalul orar de acum: [fracțiune, plecare→plecare s, oprire s] pe oprire. */
  async motionProfiles(signal?: AbortSignal): Promise<{ shapeId: string; stops: [number, number, number][] }[]> {
    const rows = await sbRpc<{ shape_id: string; stops: [number, number, number][] }[]>('motion_profiles', {}, signal);
    return rows.map((r) => ({ shapeId: r.shape_id, stops: r.stops }));
  },
};

// ---------- Backend local (opțional, pentru dezvoltare) ----------
const bGet = <T>(path: string, signal?: AbortSignal) => request<T>(`${BACKEND_URL}${path}`, { signal });
const backendApi: typeof supabaseApi = {
  health: (s) => bGet<Health>('/health', s),
  vehicles: (s) => bGet<VehiclesResponse>('/vehicles', s),
  nearbyStops: (lat, lon, radius = 600, s) =>
    bGet<NearbyStop[]>(`/stops/nearby?lat=${lat.toFixed(5)}&lon=${lon.toFixed(5)}&radius=${radius}`, s),
  arrivals: (stopId, s) => bGet<ArrivalsResponse>(`/stops/${encodeURIComponent(stopId)}/arrivals`, s),
  shape: (shapeId, s) => bGet<ShapeResponse>(`/shapes/${encodeURIComponent(shapeId)}`, s),
  alerts: (s) => bGet<Alert[]>('/alerts', s),
  // Căutarea și liniile pe sensuri există doar în Supabase; backend-ul local nu le are.
  allStops: () => Promise.reject(new ApiError('unsupported')),
  routes: () => Promise.reject(new ApiError('unsupported')),
  routePatterns: () => Promise.reject(new ApiError('unsupported')),
  motionProfiles: () => Promise.reject(new ApiError('unsupported')),
};

export const api = DATA_SOURCE === 'backend' ? backendApi : supabaseApi;
