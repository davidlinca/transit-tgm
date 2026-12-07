import type { GtfsRepo } from '../gtfs/repo.js';
import { pointAlong } from '../lib/geo.js';
import { formatGtfsTime, localNow } from '../lib/time.js';
import type { LiveSource, ServiceAlert, VehiclePosition } from './types.js';

/**
 * Sursă simulată: pune câte un autobuz pe fiecare cursă care rulează acum conform orarului GTFS,
 * cu o întârziere aleatoare (dar stabilă) de 0–4 minute. Utilă pentru design și lucru offline.
 * Pornire: `npm run dev:mock`.
 */
export class MockSource implements LiveSource {
  readonly name = 'mock';

  constructor(private repo: GtfsRepo) {}

  async fetchVehicles(): Promise<VehiclePosition[]> {
    const now = localNow();
    const services = this.repo.activeServices(now);
    const out: VehiclePosition[] = [];
    let n = 0;
    for (const run of this.repo.tripsRunningAt(now.secOfDay, services)) {
      const trip = this.repo.trip(run.trip_id);
      if (!trip?.shape_id) continue;
      const pl = this.repo.polyline(trip.shape_id);
      const st = this.repo.stopTimes(trip.trip_id);
      if (!pl || st.length < 2) continue;
      const delay = hash(trip.trip_id) % 240; // 0–4 min
      const t = now.secOfDay - delay;
      if (t < st[0].departure_sec) continue;
      let along = st[st.length - 1].shape_dist;
      for (let i = 0; i < st.length - 1; i++) {
        const a = st[i];
        const b = st[i + 1];
        if (t >= a.departure_sec && t <= b.arrival_sec) {
          const span = b.arrival_sec - a.departure_sec || 1;
          along = a.shape_dist + ((t - a.departure_sec) / span) * (b.shape_dist - a.shape_dist);
          break;
        }
        if (t > a.arrival_sec && t < a.departure_sec) {
          along = a.shape_dist;
          break;
        }
      }
      const p = pointAlong(pl, along);
      const route = this.repo.route(trip.route_id);
      n++;
      out.push({
        vehicleId: `SIM${String(n).padStart(3, '0')}`,
        routeId: trip.route_id,
        routeShortName: route?.route_short_name ?? trip.route_id,
        tripId: trip.trip_id,
        shapeId: trip.shape_id,
        directionId: trip.direction_id,
        headsign: trip.trip_headsign,
        serviceId: trip.service_id,
        tripStartTime: formatGtfsTime(st[0].departure_sec) + ':00',
        lat: p.lat,
        lon: p.lon,
        speed: 22,
        bearing: Math.round(p.bearing),
        gpsTimestamp: new Date().toISOString(),
      });
    }
    return out;
  }

  async fetchAlerts(): Promise<ServiceAlert[]> {
    return [
      {
        id: 'mock-1',
        title: 'Alertă de test',
        description: 'Aceasta este o alertă simulată, afișată doar în modul mock.',
        routes: [],
        start: null,
        end: null,
      },
    ];
  }
}

function hash(s: string): number {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0;
  return h;
}
