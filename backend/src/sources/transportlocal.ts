import { config } from '../config.js';
import type { LiveSource, ServiceAlert, VehiclePosition } from './types.js';

/** Adapter pentru harta live publică Transport Local SA (https://live.transportlocal.ro). */
export class TransportLocalSource implements LiveSource {
  readonly name = 'transportlocal';

  constructor(private baseUrl = config.baseUrl) {}

  /** Variantele de antete încercate; o păstrăm pe cea care a mers ultima dată. */
  private modeIndex = 0;

  private async getJson(path: string): Promise<unknown> {
    const errors: string[] = [];
    for (let n = 0; n < HEADER_MODES.length; n++) {
      const i = (this.modeIndex + n) % HEADER_MODES.length;
      const mode = HEADER_MODES[i];
      try {
        const data = await fetchJson(`${this.baseUrl}${path}`, mode.headers(this.baseUrl));
        if (i !== this.modeIndex) console.log(`[sursă] ${path}: funcționează cu antetele „${mode.name}”`);
        this.modeIndex = i;
        return data;
      } catch (e) {
        errors.push(`${mode.name}: ${(e as Error).message}`);
      }
    }
    throw new Error(`${path} – ${errors.join(' | ')}`);
  }

  async fetchVehicles(): Promise<VehiclePosition[]> {
    const data = (await this.getJson('/journeys.json')) as { journeys?: RawJourney[] };
    return (data.journeys ?? []).map(mapJourney).filter((v): v is VehiclePosition => v !== null);
  }

  async fetchAlerts(): Promise<ServiceAlert[]> {
    const data = await this.getJson('/alerts.json');
    return normalizeAlerts(data);
  }
}

const BROWSER_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36';

/**
 * Unele servere răspund gol dacă cererea nu seamănă cu cea a hărții lor (Referer, Accept).
 * Încercăm întâi o cerere simplă, apoi una ca a browserului care deschide harta.
 */
export const HEADER_MODES: { name: string; headers: (base: string) => Record<string, string> }[] = [
  { name: 'simplu', headers: () => ({ 'user-agent': config.userAgent, accept: 'application/json' }) },
  {
    name: 'ca harta live',
    headers: (base) => ({
      'user-agent': BROWSER_UA,
      accept: 'application/json, text/plain, */*',
      'accept-language': 'ro-RO,ro;q=0.9',
      referer: `${base}/`,
      origin: base,
      'x-requested-with': 'XMLHttpRequest',
    }),
  },
];

export async function fetchJson(url: string, headers: Record<string, string>): Promise<unknown> {
  const res = await fetch(url, { headers, signal: AbortSignal.timeout(10_000) });
  const text = await res.text();
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  if (!text.trim()) {
    throw new Error(`răspuns gol (HTTP ${res.status}, content-type: ${res.headers.get('content-type') ?? '–'})`);
  }
  try {
    return JSON.parse(text);
  } catch {
    throw new Error(`nu e JSON (HTTP ${res.status}, începe cu: ${JSON.stringify(text.slice(0, 80))})`);
  }
}

interface RawJourney {
  vehicle_id?: string;
  route?: string;
  route_id?: string;
  lat?: number;
  lon?: number;
  speed?: number;
  direction?: number;
  timestamp?: string;
  trip_id?: string;
  headsign?: string;
  direction_id?: string | number;
  service_id?: string;
  shape_id?: string;
  trip_start_time?: string;
}

export function mapJourney(j: RawJourney): VehiclePosition | null {
  if (!j.vehicle_id || typeof j.lat !== 'number' || typeof j.lon !== 'number') return null;
  if (j.lat === 0 && j.lon === 0) return null;
  return {
    vehicleId: String(j.vehicle_id),
    routeId: j.route_id ?? null,
    routeShortName: j.route ?? null,
    tripId: j.trip_id ?? null,
    shapeId: j.shape_id ?? null,
    directionId: j.direction_id === undefined || j.direction_id === null || j.direction_id === '' ? null : Number(j.direction_id),
    headsign: j.headsign ?? null,
    serviceId: j.service_id ?? null,
    tripStartTime: j.trip_start_time ?? null,
    lat: j.lat,
    lon: j.lon,
    speed: typeof j.speed === 'number' ? j.speed : null,
    bearing: typeof j.direction === 'number' ? j.direction : null,
    gpsTimestamp: normalizeTs(j.timestamp),
  };
}

/** „2026-12-07T16:04:40.0000000Z” are 7 zecimale – le reducem la 3 ca să fie ISO standard. */
function normalizeTs(ts?: string): string {
  if (!ts) return new Date().toISOString();
  const fixed = ts.replace(/(\.\d{3})\d+/, '$1');
  const d = new Date(fixed);
  return Number.isNaN(d.getTime()) ? new Date().toISOString() : d.toISOString();
}

/** Formatul exact al alerts.json nu e documentat – normalizăm defensiv câmpurile uzuale. */
export function normalizeAlerts(data: unknown): ServiceAlert[] {
  const list: unknown[] = Array.isArray(data)
    ? data
    : data && typeof data === 'object'
      ? ((Object.values(data).find(Array.isArray) as unknown[] | undefined) ?? [])
      : [];
  return list
    .filter((a): a is Record<string, unknown> => !!a && typeof a === 'object')
    .map((a, i) => {
      const s = (...keys: string[]) => {
        for (const k of keys) if (typeof a[k] === 'string' && a[k]) return a[k] as string;
        return '';
      };
      const routesRaw = a.routes ?? a.route_ids ?? a.lines ?? a.route;
      const routes = Array.isArray(routesRaw) ? routesRaw.map(String) : routesRaw ? [String(routesRaw)] : [];
      return {
        id: s('id', 'alert_id') || String(i),
        title: s('title', 'header', 'header_text', 'name', 'subject'),
        description: s('description', 'description_text', 'text', 'message', 'body'),
        routes,
        start: s('start', 'start_date', 'active_from', 'from') || null,
        end: s('end', 'end_date', 'active_to', 'to') || null,
      };
    });
}
