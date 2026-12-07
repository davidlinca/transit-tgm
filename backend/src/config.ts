import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

function num(name: string, fallback: number): number {
  const v = process.env[name];
  const n = v ? Number(v) : NaN;
  return Number.isFinite(n) ? n : fallback;
}

export const config = {
  /**
   * De unde vin pozițiile live:
   * - `supabase` (implicit): colectorul din cloud, care rulează non-stop; laptopul doar citește
   * - `transportlocal`: citire directă a hărții live (colector local)
   * - `mock`: autobuze simulate din orarul GTFS (pentru design/offline)
   */
  source: (process.env.SOURCE ?? 'supabase') as 'supabase' | 'transportlocal' | 'mock',
  /** Proiectul Supabase „transit-tgm”. Cheia publishable e publică prin definiție (protejată de RLS). */
  supabaseUrl: process.env.SUPABASE_URL ?? 'https://bsnolotunngmugfkmjzr.supabase.co',
  supabaseKey: process.env.SUPABASE_KEY ?? 'sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt',
  port: num('PORT', 3000),
  host: process.env.HOST ?? '0.0.0.0',
  dbPath: process.env.DB_PATH ?? path.join(root, 'data', 'transit.db'),

  baseUrl: process.env.TL_BASE_URL ?? 'https://live.transportlocal.ro',
  gtfsUrl: process.env.GTFS_URL ?? 'https://live.transportlocal.ro/gtfs.zip',

  /**
   * Regula „polling politicos”: sursa Transport Local e citită cel mult o dată la 10 s.
   * Din Supabase (baza noastră) citim mai des, ca mișcarea din aplicație să fie fluidă.
   */
  pollVehiclesMs:
    (process.env.SOURCE ?? 'supabase') === 'supabase'
      ? Math.max(3_000, num('POLL_VEHICLES_MS', 5_000))
      : Math.max(10_000, num('POLL_VEHICLES_MS', 15_000)),
  pollAlertsMs: Math.max(30_000, num('POLL_ALERTS_MS', 120_000)),

  timezone: 'Europe/Bucharest',
  /** Cât de în viitor arătăm sosiri (minute). */
  arrivalsWindowMin: num('ARRIVALS_WINDOW_MIN', 90),
  /** Peste această vârstă, o poziție GPS nu mai e folosită pentru ETA (secunde). */
  gpsMaxAgeSec: num('GPS_MAX_AGE_SEC', 180),
  userAgent: 'TransitTGM-MVP/0.1 (uz intern, demo)',
};
