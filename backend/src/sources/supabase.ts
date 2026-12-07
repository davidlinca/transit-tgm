import { config } from '../config.js';
import { TransportLocalSource } from './transportlocal.js';
import type { LiveSource, ServiceAlert, VehiclePosition } from './types.js';

/**
 * Sursă: colectorul din Supabase (rulează non-stop, la 15 s – vezi supabase/functions/collect).
 * Backend-ul local doar citește ultima stare din `vehicles_latest`; istoricul e salvat în Supabase.
 */
export class SupabaseSource implements LiveSource {
  readonly name = 'supabase';
  private alertsFallback = new TransportLocalSource();

  private async rest<T>(path: string, init?: RequestInit): Promise<T> {
    const res = await fetch(`${config.supabaseUrl}/rest/v1/${path}`, {
      ...init,
      headers: { apikey: config.supabaseKey, authorization: `Bearer ${config.supabaseKey}`, 'content-type': 'application/json', ...init?.headers },
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) throw new Error(`Supabase ${path}: HTTP ${res.status} ${await res.text()}`);
    return (await res.json()) as T;
  }

  async fetchVehicles(): Promise<VehiclePosition[]> {
    const since = new Date(Date.now() - config.gpsMaxAgeSec * 1000).toISOString();
    const rows = await this.rest<Row[]>(`vehicles_latest?select=*&gps_ts=gt.${encodeURIComponent(since)}`);
    return rows.map((r) => ({
      vehicleId: r.vehicle_id,
      routeId: r.route_id,
      routeShortName: r.route_short_name,
      tripId: r.trip_id,
      shapeId: r.shape_id,
      directionId: r.direction_id,
      headsign: r.headsign,
      serviceId: null,
      tripStartTime: r.trip_start_time,
      lat: r.lat,
      lon: r.lon,
      speed: r.speed,
      bearing: r.bearing,
      gpsTimestamp: new Date(r.gps_ts).toISOString(),
    }));
  }

  /** Alertele nu sunt (încă) colectate în Supabase – le citim direct, rar. */
  async fetchAlerts(): Promise<ServiceAlert[]> {
    return this.alertsFallback.fetchAlerts();
  }

  /** Starea colectorului din cloud (cifre agregate). */
  async upstreamStatus(): Promise<unknown> {
    return this.rest('rpc/collector_status', { method: 'POST', body: '{}' });
  }
}

interface Row {
  vehicle_id: string;
  route_id: string | null;
  route_short_name: string | null;
  trip_id: string | null;
  shape_id: string | null;
  direction_id: number | null;
  headsign: string | null;
  trip_start_time: string | null;
  lat: number;
  lon: number;
  speed: number | null;
  bearing: number | null;
  gps_ts: string;
}
