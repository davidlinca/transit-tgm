/** Tipurile datelor folosite de aplicație (Supabase sau backend-ul local – vezi api/client.ts). */

export interface Vehicle {
  id: string;
  routeId: string | null;
  routeShortName: string | null;
  routeColor: string | null;
  routeTextColor: string | null;
  tripId: string | null;
  shapeId: string | null;
  headsign: string | null;
  lat: number;
  lon: number;
  bearing: number | null;
  speed: number | null;
  delayMin: number | null;
  timestamp: string;
  /** Sensul cursei (0 = tur, 1 = retur), dacă e cunoscut. */
  directionId?: number | null;
  /** Următoarea stație (stop_id GTFS) spre care merge autobuzul. */
  nextStopId?: string | null;
  /** Stă la capăt de linie (cursa s-a încheiat sau așteaptă plecarea). */
  atTerminus?: boolean;
  /** La capăt: ora plecării următoare (ISO), spre ce destinație și dacă e estimată (alt trip decât cel curent). */
  departsAt?: string | null;
  departsHeadsign?: string | null;
  departsEstimated?: boolean;
}

export interface VehiclesResponse {
  updatedAt: string | null;
  count: number;
  vehicles: Vehicle[];
}

export interface RouteRef {
  id: string;
  shortName: string;
  color: string | null;
}

export interface NearbyStop {
  id: string;
  code: string | null;
  name: string;
  lat: number;
  lon: number;
  distanceM: number;
  routes: RouteRef[];
  /** Direcția de mers a platformei: „spre …” (stațiile sunt separate pe sensuri). */
  toward?: string | null;
  /** Direcția de mers, în grade (0 = nord). */
  bearing?: number | null;
  /** Cât de sigură e poziția pe partea corectă a drumului: ridicata | medie | estimata | scazuta. */
  confidence?: string;
}

/** gps = autobuz pe cursă · estimat = vine după întoarcerea la capăt · orar = cursa n-a plecat · neconfirmat = niciun autobuz o poate face acum */
export type ArrivalSource = 'gps' | 'orar' | 'estimat' | 'neconfirmat';

export interface Arrival {
  tripId: string;
  routeId: string;
  routeShortName: string;
  routeColor: string | null;
  routeTextColor: string | null;
  headsign: string;
  etaSec: number;
  minutes: number;
  arrivalTime: string;
  scheduledTime: string;
  delayMin: number | null;
  source: ArrivalSource;
  vehicleId: string | null;
  distanceM: number | null;
}

export interface ArrivalsResponse {
  stop: { id: string; name: string; lat: number; lon: number; toward?: string | null };
  generatedAt: string;
  arrivals: Arrival[];
}

export interface Alert {
  id: string;
  title: string;
  description: string;
  routes: string[];
  start: string | null;
  end: string | null;
}

export interface Health {
  status: string;
  gtfsLoaded: boolean;
  serverTime: string;
  collector: {
    source: string;
    ok: boolean;
    lastSuccessAt: string | null;
    secondsSinceSuccess: number | null;
    lastError: string | null;
    vehicles: number;
    positionsInDb: number;
    pollIntervalSec: number;
  };
}

export interface ShapeResponse {
  id: string;
  coordinates: { latitude: number; longitude: number }[];
}

/** O linie, pentru căutare și selecție. */
export interface RouteInfo {
  id: string;
  shortName: string;
  longName: string | null;
  color: string | null;
  textColor: string | null;
}

/** O stație dintr-un traseu (tur sau retur), în ordine. */
export interface PatternStop {
  seq: number;
  stopId: string;
  platformId: string | null;
  name: string;
}

/** Traseul unei linii pe un sens: tur (directionId 0) sau retur (1). */
export interface RoutePattern {
  directionId: number;
  shapeId: string;
  isMain: boolean;
  trips: number;
  headsign: string | null;
  fromName: string;
  toName: string;
  lengthM: number;
  shape: ShapeResponse;
  stops: PatternStop[];
}
