import { config } from '../config.js';
import type { DB } from '../db.js';
import type { LiveSource, ServiceAlert, VehiclePosition } from '../sources/types.js';

/**
 * Colectorul: citește sursa live la un interval fix (≥ 10 s), ține ultima stare în memorie
 * pentru API și salvează fiecare poziție nouă în `positions`.
 * Aplicația NU declanșează niciodată cereri către sursă – citește doar acest cache.
 */
export class Collector {
  vehicles: VehiclePosition[] = [];
  alerts: ServiceAlert[] = [];
  lastFetchAt: string | null = null;
  lastSuccessAt: string | null = null;
  lastError: string | null = null;
  savedTotal = 0;
  private timers: NodeJS.Timeout[] = [];
  private listeners: ((v: VehiclePosition[]) => void)[] = [];

  /**
   * @param persist salvează pozițiile în SQLite-ul local. Fals când sursa e Supabase
   *                (istoricul e deja salvat în cloud).
   */
  constructor(
    private db: DB,
    private source: LiveSource,
    private persist = true,
  ) {}

  get sourceImpl(): LiveSource {
    return this.source;
  }

  onUpdate(fn: (v: VehiclePosition[]) => void) {
    this.listeners.push(fn);
  }

  start() {
    void this.pollVehicles();
    void this.pollAlerts();
    this.timers.push(setInterval(() => void this.pollVehicles(), config.pollVehiclesMs));
    this.timers.push(setInterval(() => void this.pollAlerts(), config.pollAlertsMs));
  }

  stop() {
    this.timers.forEach(clearInterval);
    this.timers = [];
  }

  async pollVehicles() {
    this.lastFetchAt = new Date().toISOString();
    try {
      const vehicles = await this.source.fetchVehicles();
      this.vehicles = vehicles;
      this.lastSuccessAt = new Date().toISOString();
      this.lastError = null;
      if (this.persist) this.savedTotal += this.save(vehicles);
      for (const l of this.listeners) l(vehicles);
    } catch (err) {
      this.lastError = (err as Error).message;
      console.warn(`[colector] eroare la citirea vehiculelor: ${this.lastError}`);
    }
  }

  async pollAlerts() {
    try {
      this.alerts = await this.source.fetchAlerts();
    } catch (err) {
      console.warn(`[colector] eroare la citirea alertelor: ${(err as Error).message}`);
    }
  }

  private save(vehicles: VehiclePosition[]): number {
    const collectedAt = new Date().toISOString();
    const ins = this.db.prepare(
      `INSERT OR IGNORE INTO positions
         (vehicle_id, route_id, route_short_name, trip_id, lat, lon, speed, bearing, gps_ts, collected_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    const tx = this.db.transaction((list: VehiclePosition[]) => {
      let n = 0;
      for (const v of list) {
        n += ins.run(v.vehicleId, v.routeId, v.routeShortName, v.tripId, v.lat, v.lon, v.speed, v.bearing, v.gpsTimestamp, collectedAt).changes;
      }
      return n;
    });
    return tx(vehicles);
  }

  status() {
    const total = this.db.prepare('SELECT COUNT(*) AS n FROM positions').get() as { n: number };
    const ageSec = this.lastSuccessAt ? Math.round((Date.now() - Date.parse(this.lastSuccessAt)) / 1000) : null;
    return {
      source: this.source.name,
      savesLocally: this.persist,
      ok: ageSec !== null && ageSec < (config.pollVehiclesMs / 1000) * 3,
      lastFetchAt: this.lastFetchAt,
      lastSuccessAt: this.lastSuccessAt,
      secondsSinceSuccess: ageSec,
      lastError: this.lastError,
      vehicles: this.vehicles.length,
      positionsSavedThisRun: this.savedTotal,
      positionsInDb: total.n,
      pollIntervalSec: config.pollVehiclesMs / 1000,
    };
  }
}
