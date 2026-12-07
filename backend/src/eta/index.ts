import { config } from '../config.js';
import type { GtfsRepo, StopTimeRow, TripRow } from '../gtfs/repo.js';
import { projectCandidates } from '../lib/geo.js';
import { formatGtfsTime, localNow, parseGtfsTime, previousDay } from '../lib/time.js';
import type { VehiclePosition } from '../sources/types.js';

export type ArrivalSource = 'gps' | 'orar';

export interface Arrival {
  tripId: string;
  routeId: string;
  routeShortName: string;
  routeColor: string | null;
  routeTextColor: string | null;
  headsign: string;
  /** Secunde până la sosire (rotunjite în jos la minute în UI). */
  etaSec: number;
  minutes: number;
  arrivalTime: string; // ISO
  scheduledTime: string; // HH:MM din orar
  /** Întârziere estimată în minute (+ = întârziat). Doar pentru `gps`. */
  delayMin: number | null;
  source: ArrivalSource;
  vehicleId: string | null;
  /** Distanța pe traseu până la stație (m). Doar pentru `gps`. */
  distanceM: number | null;
}

export interface VehicleProgress {
  trip: TripRow;
  stopTimes: StopTimeRow[];
  along: number;
  offsetM: number;
  delaySec: number;
  /** „acum” exprimat în secunde ale zilei de serviciu a cursei (poate fi > 86400). */
  nowSec: number;
}

const MAX_OFF_ROUTE_M = 250;
const PASSED_TOLERANCE_M = 40;

/**
 * ETA v1 (vezi brief):
 * 1. proiectăm poziția vehiculului pe traseu
 * 2. calculăm unde „ar trebui” să fie după orar → întârzierea curentă
 * 3. ETA = ora programată în stație + întârzierea curentă
 * 4. curse fără GPS → ora din orar, marcată „orar”
 */
export class EtaEngine {
  /** Ultima poziție pe traseu a fiecărui vehicul – ajută la trasee care trec de 2 ori prin același loc. */
  private tracker = new Map<string, { tripId: string; along: number }>();
  private progressCache = new Map<string, VehicleProgress | null>();

  constructor(private repo: GtfsRepo) {}

  /** Apelat de colector după fiecare citire. */
  update(vehicles: VehiclePosition[]) {
    this.progressCache.clear();
    for (const v of vehicles) {
      const p = this.progress(v);
      if (p) this.tracker.set(v.vehicleId, { tripId: p.trip.trip_id, along: p.along });
      else this.tracker.delete(v.vehicleId);
    }
  }

  resolveTrip(v: VehiclePosition): TripRow | undefined {
    if (v.tripId) {
      const t = this.repo.trip(v.tripId);
      if (t) return t;
    }
    if (v.routeId && v.tripStartTime) {
      const services = new Set([...this.repo.activeServices(localNow()), ...(v.serviceId ? [v.serviceId] : [])]);
      return this.repo.findTrip(v.routeId, v.directionId, parseGtfsTime(v.tripStartTime), services);
    }
    return undefined;
  }

  progress(v: VehiclePosition): VehicleProgress | null {
    if (this.progressCache.has(v.vehicleId)) return this.progressCache.get(v.vehicleId)!;
    const result = this.computeProgress(v);
    this.progressCache.set(v.vehicleId, result);
    return result;
  }

  private computeProgress(v: VehiclePosition): VehicleProgress | null {
    const trip = this.resolveTrip(v);
    if (!trip) return null;
    const shapeId = trip.shape_id ?? v.shapeId;
    const pl = shapeId ? this.repo.polyline(shapeId) : undefined;
    const st = this.repo.stopTimes(trip.trip_id);
    if (!pl || st.length < 2) return null;

    const nowSec = serviceNowSec(st[0].departure_sec);
    const ageSec = Math.max(0, (Date.now() - Date.parse(v.gpsTimestamp)) / 1000);
    const gpsSec = nowSec - ageSec;

    // Trasee care trec de mai multe ori prin același loc (dus-întors, bucle):
    // 1) dacă știm unde era vehiculul la citirea anterioară, mergem doar înainte de acolo;
    // 2) altfel alegem trecerea care se potrivește cel mai bine cu ora curentă.
    const prev = this.tracker.get(v.vehicleId);
    const minAlong = prev && prev.tripId === trip.trip_id ? Math.max(0, prev.along - 150) : 0;
    let candidates = projectCandidates(pl, v.lon, v.lat, MAX_OFF_ROUTE_M, minAlong);
    if (!candidates.length && minAlong > 0) candidates = projectCandidates(pl, v.lon, v.lat, MAX_OFF_ROUTE_M);
    if (!candidates.length) return null;
    const proj =
      minAlong > 0
        ? candidates[0]
        : candidates.reduce((best, c) =>
            Math.abs(gpsSec - scheduledAtDistance(st, c.along)) < Math.abs(gpsSec - scheduledAtDistance(st, best.along)) ? c : best,
          );

    const scheduledHere = scheduledAtDistance(st, proj.along);
    let delaySec = gpsSec - scheduledHere;
    // Autobuz în capăt, înainte de plecare: nu e „în avans”, doar așteaptă.
    if (proj.along <= st[0].shape_dist + PASSED_TOLERANCE_M && gpsSec < st[0].departure_sec) delaySec = 0;
    delaySec = Math.max(-120, delaySec);

    return { trip, stopTimes: st, along: proj.along, offsetM: Math.round(proj.offset), delaySec, nowSec };
  }

  arrivals(stopId: string, vehicles: VehiclePosition[], limit = 20): Arrival[] {
    const result: Arrival[] = [];
    const handledTrips = new Set<string>();

    // 1) Sosiri estimate din GPS
    for (const v of vehicles) {
      const age = (Date.now() - Date.parse(v.gpsTimestamp)) / 1000;
      if (age > config.gpsMaxAgeSec) continue;
      const p = this.progress(v);
      if (!p) continue;
      const last = p.stopTimes[p.stopTimes.length - 1];
      const target = p.stopTimes.find((s) => s.stop_id === stopId && s.shape_dist >= p.along - PASSED_TOLERANCE_M);
      // Cursa trece prin stație dar a depășit-o deja → nu o mai arătăm nici din orar
      if (p.stopTimes.some((s) => s.stop_id === stopId)) handledTrips.add(p.trip.trip_id);
      if (!target || target === last) continue;

      const etaSec = Math.max(0, Math.round(target.arrival_sec + p.delaySec - p.nowSec));
      if (etaSec > config.arrivalsWindowMin * 60) continue;
      result.push(this.build(p.trip, target, etaSec, 'gps', {
        delayMin: Math.round(p.delaySec / 60),
        vehicleId: v.vehicleId,
        distanceM: Math.max(0, Math.round(target.shape_dist - p.along)),
      }));
    }

    // 2) Sosiri din orar pentru cursele fără GPS
    const today = localNow();
    const yesterday = previousDay();
    const windowSec = config.arrivalsWindowMin * 60;
    const days = [
      { services: this.repo.activeServices(today), now: today.secOfDay },
      { services: this.repo.activeServices(yesterday), now: today.secOfDay + 86400 },
    ];
    for (const d of days) {
      for (const row of this.repo.scheduledAtStop(stopId, d.now - 30, d.now + windowSec)) {
        if (!d.services.has(row.service_id) || handledTrips.has(row.trip_id)) continue;
        const st = this.repo.stopTimes(row.trip_id);
        if (st[st.length - 1]?.stop_sequence === row.stop_sequence) continue; // capăt de linie: nu pleacă de aici
        handledTrips.add(row.trip_id);
        const etaSec = Math.max(0, row.departure_sec - d.now);
        result.push(this.build(row, row, etaSec, 'orar', { delayMin: null, vehicleId: null, distanceM: null }));
      }
    }

    return result.sort((a, b) => a.etaSec - b.etaSec).slice(0, limit);
  }

  private build(
    trip: TripRow,
    st: StopTimeRow,
    etaSec: number,
    source: ArrivalSource,
    extra: Pick<Arrival, 'delayMin' | 'vehicleId' | 'distanceM'>,
  ): Arrival {
    const route = this.repo.route(trip.route_id);
    return {
      tripId: trip.trip_id,
      routeId: trip.route_id,
      routeShortName: route?.route_short_name ?? trip.route_id,
      routeColor: route?.route_color ? `#${route.route_color}` : null,
      routeTextColor: route?.route_text_color ? `#${route.route_text_color}` : null,
      headsign: trip.trip_headsign ?? route?.route_long_name ?? '',
      etaSec,
      minutes: Math.floor(etaSec / 60),
      arrivalTime: new Date(Date.now() + etaSec * 1000).toISOString(),
      scheduledTime: formatGtfsTime(source === 'gps' ? st.arrival_sec : st.departure_sec),
      source,
      ...extra,
    };
  }
}

/** Ora programată în dreptul unei distanțe de-a lungul traseului (interpolare între stații). */
export function scheduledAtDistance(st: StopTimeRow[], along: number): number {
  if (along <= st[0].shape_dist) return st[0].departure_sec;
  for (let i = 0; i < st.length - 1; i++) {
    const a = st[i];
    const b = st[i + 1];
    if (along <= b.shape_dist) {
      const span = b.shape_dist - a.shape_dist;
      const f = span > 0 ? (along - a.shape_dist) / span : 1;
      return a.departure_sec + f * (b.arrival_sec - a.departure_sec);
    }
  }
  return st[st.length - 1].arrival_sec;
}

/** „Acum” în secundele zilei de serviciu a unei curse (o cursă de ieri la 24:30 → acum + 86400). */
function serviceNowSec(tripStartSec: number): number {
  const s = localNow().secOfDay;
  return Math.abs(s + 86400 - tripStartSec) < Math.abs(s - tripStartSec) ? s + 86400 : s;
}
