/**
 * Contractul pentru orice sursă de date live.
 * Azi: harta publică Transport Local (journeys.json). Mâine: un feed GTFS-RT oficial.
 * Restul backend-ului lucrează doar cu aceste tipuri, nu cu formatul sursei.
 */
export interface VehiclePosition {
  vehicleId: string;
  routeId: string | null;
  routeShortName: string | null;
  tripId: string | null;
  shapeId: string | null;
  directionId: number | null;
  headsign: string | null;
  serviceId: string | null;
  tripStartTime: string | null; // HH:MM:SS
  lat: number;
  lon: number;
  speed: number | null; // km/h, cum vine din sursă
  bearing: number | null; // grade
  gpsTimestamp: string; // ISO 8601
}

export interface ServiceAlert {
  id: string;
  title: string;
  description: string;
  routes: string[];
  start: string | null;
  end: string | null;
}

export interface LiveSource {
  readonly name: string;
  fetchVehicles(): Promise<VehiclePosition[]>;
  fetchAlerts(): Promise<ServiceAlert[]>;
}
