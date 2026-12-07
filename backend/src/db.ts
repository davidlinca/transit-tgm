import fs from 'node:fs';
import path from 'node:path';
import Database from 'better-sqlite3';
import { config } from './config.js';

export type DB = Database.Database;

let instance: DB | null = null;

export function getDb(dbPath = config.dbPath): DB {
  if (instance) return instance;
  fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new Database(dbPath);
  db.pragma('journal_mode = WAL');
  db.pragma('synchronous = NORMAL');
  migrate(db);
  instance = db;
  return db;
}

/** Schema. Scrisă în SQL simplu, ca să fie ușor de mutat pe Postgres/Supabase. */
function migrate(db: DB) {
  db.exec(`
    -- Istoricul pozițiilor (baza pentru rapoartele de punctualitate)
    CREATE TABLE IF NOT EXISTS positions (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      vehicle_id TEXT NOT NULL,
      route_id TEXT,
      route_short_name TEXT,
      trip_id TEXT,
      lat REAL NOT NULL,
      lon REAL NOT NULL,
      speed REAL,
      bearing REAL,
      gps_ts TEXT NOT NULL,
      collected_at TEXT NOT NULL,
      UNIQUE (vehicle_id, gps_ts)
    );
    CREATE INDEX IF NOT EXISTS idx_positions_trip_ts ON positions (trip_id, gps_ts);
    CREATE INDEX IF NOT EXISTS idx_positions_collected ON positions (collected_at);

    -- Tabele GTFS
    CREATE TABLE IF NOT EXISTS agency (agency_id TEXT, agency_name TEXT, agency_timezone TEXT);
    CREATE TABLE IF NOT EXISTS routes (
      route_id TEXT PRIMARY KEY, route_short_name TEXT, route_long_name TEXT,
      route_type INTEGER, route_color TEXT, route_text_color TEXT
    );
    CREATE TABLE IF NOT EXISTS stops (
      stop_id TEXT PRIMARY KEY, stop_code TEXT, stop_name TEXT NOT NULL,
      stop_lat REAL NOT NULL, stop_lon REAL NOT NULL, location_type INTEGER, parent_station TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_stops_latlon ON stops (stop_lat, stop_lon);
    CREATE TABLE IF NOT EXISTS trips (
      trip_id TEXT PRIMARY KEY, route_id TEXT NOT NULL, service_id TEXT NOT NULL,
      trip_headsign TEXT, direction_id INTEGER, shape_id TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_trips_route ON trips (route_id);
    CREATE TABLE IF NOT EXISTS stop_times (
      trip_id TEXT NOT NULL, stop_sequence INTEGER NOT NULL, stop_id TEXT NOT NULL,
      arrival_sec INTEGER NOT NULL, departure_sec INTEGER NOT NULL,
      shape_dist REAL,          -- distanța de-a lungul traseului (m), calculată la import
      PRIMARY KEY (trip_id, stop_sequence)
    );
    CREATE INDEX IF NOT EXISTS idx_stop_times_stop ON stop_times (stop_id, departure_sec);
    CREATE TABLE IF NOT EXISTS shapes (
      shape_id TEXT PRIMARY KEY,
      coords TEXT NOT NULL,     -- JSON [[lon,lat],...]
      length_m REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS calendar (
      service_id TEXT PRIMARY KEY,
      monday INTEGER, tuesday INTEGER, wednesday INTEGER, thursday INTEGER,
      friday INTEGER, saturday INTEGER, sunday INTEGER,
      start_date TEXT, end_date TEXT
    );
    CREATE TABLE IF NOT EXISTS calendar_dates (
      service_id TEXT NOT NULL, date TEXT NOT NULL, exception_type INTEGER NOT NULL,
      PRIMARY KEY (service_id, date)
    );
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
  `);
}

export function getMeta(db: DB, key: string): string | null {
  const row = db.prepare('SELECT value FROM meta WHERE key = ?').get(key) as { value: string } | undefined;
  return row?.value ?? null;
}

export function setMeta(db: DB, key: string, value: string) {
  db.prepare('INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value').run(key, value);
}
