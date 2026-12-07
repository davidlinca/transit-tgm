import type { DB } from '../db.js';
import { buildPolyline, type LonLat, type Polyline } from '../lib/geo.js';
import type { LocalNow } from '../lib/time.js';

/** Acces la datele GTFS din SQLite, cu cache în memorie pentru ce se folosește des. */
export interface StopRow {
  stop_id: string;
  stop_code: string | null;
  stop_name: string;
  stop_lat: number;
  stop_lon: number;
}
export interface RouteRow {
  route_id: string;
  route_short_name: string | null;
  route_long_name: string | null;
  route_type: number;
  route_color: string | null;
  route_text_color: string | null;
}
export interface TripRow {
  trip_id: string;
  route_id: string;
  service_id: string;
  trip_headsign: string | null;
  direction_id: number | null;
  shape_id: string | null;
}
export interface StopTimeRow {
  trip_id: string;
  stop_sequence: number;
  stop_id: string;
  arrival_sec: number;
  departure_sec: number;
  shape_dist: number;
}

export class GtfsRepo {
  private polylines = new Map<string, Polyline>();
  private stopTimesCache = new Map<string, StopTimeRow[]>();
  private routesCache: RouteRow[] | null = null;
  private tripsCache = new Map<string, TripRow | null>();

  constructor(private db: DB) {}

  get database(): DB {
    return this.db;
  }

  /** Golește cache-urile (după un import GTFS nou). */
  reset() {
    this.polylines.clear();
    this.stopTimesCache.clear();
    this.tripsCache.clear();
    this.routesCache = null;
  }

  hasData(): boolean {
    return !!this.db.prepare('SELECT 1 FROM stops LIMIT 1').get();
  }

  routes(): RouteRow[] {
    if (!this.routesCache) {
      this.routesCache = this.db.prepare('SELECT * FROM routes').all() as RouteRow[];
      this.routesCache.sort((a, b) => (a.route_short_name ?? '').localeCompare(b.route_short_name ?? '', 'ro', { numeric: true }));
    }
    return this.routesCache;
  }

  route(routeId: string): RouteRow | undefined {
    return this.routes().find((r) => r.route_id === routeId);
  }

  stop(stopId: string): StopRow | undefined {
    return this.db.prepare('SELECT stop_id, stop_code, stop_name, stop_lat, stop_lon FROM stops WHERE stop_id = ?').get(stopId) as StopRow | undefined;
  }

  stopsInBox(minLat: number, maxLat: number, minLon: number, maxLon: number): StopRow[] {
    return this.db
      .prepare(
        `SELECT stop_id, stop_code, stop_name, stop_lat, stop_lon FROM stops
         WHERE stop_lat BETWEEN ? AND ? AND stop_lon BETWEEN ? AND ? AND COALESCE(location_type, 0) = 0`,
      )
      .all(minLat, maxLat, minLon, maxLon) as StopRow[];
  }

  /** Liniile care opresc într-o stație (pentru afișare în listă). */
  routesAtStop(stopId: string): string[] {
    const rows = this.db
      .prepare(
        `SELECT DISTINCT t.route_id FROM stop_times st JOIN trips t ON t.trip_id = st.trip_id WHERE st.stop_id = ?`,
      )
      .all(stopId) as { route_id: string }[];
    return rows.map((r) => r.route_id);
  }

  trip(tripId: string): TripRow | undefined {
    if (!this.tripsCache.has(tripId)) {
      const t = this.db.prepare('SELECT * FROM trips WHERE trip_id = ?').get(tripId) as TripRow | undefined;
      this.tripsCache.set(tripId, t ?? null);
    }
    return this.tripsCache.get(tripId) ?? undefined;
  }

  /** Găsește cursa după linie, direcție și ora de start – când trip_id-ul din feed nu se potrivește exact. */
  findTrip(routeId: string, directionId: number | null, startSec: number, serviceIds: Set<string>): TripRow | undefined {
    const rows = this.db
      .prepare(
        `SELECT t.* FROM trips t JOIN stop_times st ON st.trip_id = t.trip_id AND st.stop_sequence = (
           SELECT MIN(stop_sequence) FROM stop_times WHERE trip_id = t.trip_id)
         WHERE t.route_id = ? AND st.departure_sec = ?`,
      )
      .all(routeId, startSec) as TripRow[];
    return rows.find((t) => serviceIds.has(t.service_id) && (directionId == null || t.direction_id === directionId)) ?? rows[0];
  }

  stopTimes(tripId: string): StopTimeRow[] {
    let st = this.stopTimesCache.get(tripId);
    if (!st) {
      st = this.db.prepare('SELECT * FROM stop_times WHERE trip_id = ? ORDER BY stop_sequence').all(tripId) as StopTimeRow[];
      this.stopTimesCache.set(tripId, st);
    }
    return st;
  }

  polyline(shapeId: string): Polyline | undefined {
    let pl = this.polylines.get(shapeId);
    if (!pl) {
      const row = this.db.prepare('SELECT coords FROM shapes WHERE shape_id = ?').get(shapeId) as { coords: string } | undefined;
      if (!row) return undefined;
      pl = buildPolyline(JSON.parse(row.coords) as LonLat[]);
      this.polylines.set(shapeId, pl);
    }
    return pl;
  }

  shapeCoords(shapeId: string): LonLat[] | undefined {
    return this.polyline(shapeId)?.coords;
  }

  /** Serviciile (service_id) active într-o zi, după calendar + calendar_dates. */
  activeServices(day: LocalNow): Set<string> {
    const cols = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
    const col = cols[day.weekday];
    const base = this.db
      .prepare(`SELECT service_id FROM calendar WHERE ${col} = 1 AND start_date <= ? AND end_date >= ?`)
      .all(day.date, day.date) as { service_id: string }[];
    const set = new Set(base.map((r) => r.service_id));
    const ex = this.db.prepare('SELECT service_id, exception_type FROM calendar_dates WHERE date = ?').all(day.date) as {
      service_id: string;
      exception_type: number;
    }[];
    for (const e of ex) {
      if (e.exception_type === 1) set.add(e.service_id);
      if (e.exception_type === 2) set.delete(e.service_id);
    }
    return set;
  }

  /** Opririle programate într-o stație într-un interval (secunde de la începutul zilei de serviciu). */
  scheduledAtStop(stopId: string, fromSec: number, toSec: number) {
    return this.db
      .prepare(
        `SELECT st.trip_id, st.stop_sequence, st.arrival_sec, st.departure_sec, st.shape_dist,
                t.route_id, t.service_id, t.trip_headsign, t.direction_id, t.shape_id
         FROM stop_times st JOIN trips t ON t.trip_id = st.trip_id
         WHERE st.stop_id = ? AND st.departure_sec BETWEEN ? AND ?
         ORDER BY st.departure_sec`,
      )
      .all(stopId, fromSec, toSec) as (StopTimeRow & TripRow)[];
  }

  /** Curse active acum (pentru sursa mock). */
  tripsRunningAt(sec: number, serviceIds: Set<string>) {
    const rows = this.db
      .prepare(
        `SELECT trip_id, MIN(departure_sec) AS start, MAX(arrival_sec) AS end FROM stop_times
         GROUP BY trip_id HAVING start <= ? AND end >= ?`,
      )
      .all(sec, sec) as { trip_id: string; start: number; end: number }[];
    return rows.filter((r) => {
      const t = this.trip(r.trip_id);
      return t && serviceIds.has(t.service_id);
    });
  }
}
