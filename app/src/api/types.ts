/** Tipurile răspunsurilor din backend (sincronizate manual cu backend/src/api/server.ts). */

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
}

export type ArrivalSource = 'gps' | 'orar';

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
  stop: { id: string; name: string; lat: number; lon: number };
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
