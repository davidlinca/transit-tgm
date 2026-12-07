import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import cors from '@fastify/cors';
import Fastify from 'fastify';
import type { Collector } from '../collector/index.js';
import type { EtaEngine } from '../eta/index.js';
import type { GtfsRepo } from '../gtfs/repo.js';
import { haversine } from '../lib/geo.js';
import { SupabaseSource } from '../sources/supabase.js';

const DASHBOARD = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'public', 'index.html');
/** Harta publică (aceeași pagină care e pe Vercel), servită și local pentru test: http://localhost:3000/live */
const LIVE_MAP = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'web', 'index.html');

interface Deps {
  repo: GtfsRepo;
  collector: Collector;
  eta: EtaEngine;
}

/**
 * API v1. Toate răspunsurile vin din cache/SQLite – nicio cerere nu ajunge la sursa externă.
 * Coordonatele utilizatorului (/stops/nearby) sunt folosite doar pentru căutare: nu sunt salvate și nu apar în loguri.
 */
export function buildServer({ repo, collector, eta }: Deps) {
  const app = Fastify({
    logger: {
      level: process.env.LOG_LEVEL ?? 'info',
      // Nu logăm query string-ul (conține lat/lon) – doar calea.
      serializers: {
        req: (req) => ({ method: req.method, url: req.url.split('?')[0] }),
      },
    },
  });
  void app.register(cors, { origin: true });

  const color = (c: string | null | undefined) => (c ? `#${c}` : null);

  app.get('/health', async () => {
    let upstream: unknown = null;
    if (collector.sourceImpl instanceof SupabaseSource) {
      upstream = await collector.sourceImpl.upstreamStatus().catch((e: Error) => ({ error: e.message }));
    }
    return {
      status: 'ok',
      gtfsLoaded: repo.hasData(),
      collector: collector.status(),
      /** Colectorul din cloud (Supabase), când e sursa activă. */
      upstream,
      serverTime: new Date().toISOString(),
    };
  });

  app.get('/routes', async () =>
    repo.routes().map((r) => ({
      id: r.route_id,
      shortName: r.route_short_name ?? r.route_id,
      longName: r.route_long_name,
      type: r.route_type,
      color: color(r.route_color),
      textColor: color(r.route_text_color),
    })),
  );

  app.get('/vehicles', async () => {
    const vehicles = collector.vehicles.map((v) => {
      const p = eta.progress(v);
      const route = v.routeId ? repo.route(v.routeId) : undefined;
      return {
        id: v.vehicleId,
        routeId: v.routeId,
        routeShortName: v.routeShortName ?? route?.route_short_name ?? null,
        routeColor: color(route?.route_color),
        routeTextColor: color(route?.route_text_color),
        tripId: p?.trip.trip_id ?? v.tripId,
        shapeId: p?.trip.shape_id ?? v.shapeId,
        headsign: v.headsign ?? p?.trip.trip_headsign ?? null,
        lat: v.lat,
        lon: v.lon,
        bearing: v.bearing,
        speed: v.speed,
        delayMin: p ? Math.round(p.delaySec / 60) : null,
        timestamp: v.gpsTimestamp,
      };
    });
    return { updatedAt: collector.lastSuccessAt, count: vehicles.length, vehicles };
  });

  app.get<{ Querystring: { lat?: string; lon?: string; radius?: string; limit?: string } }>('/stops/nearby', async (req, reply) => {
    const lat = Number(req.query.lat);
    const lon = Number(req.query.lon);
    if (!Number.isFinite(lat) || !Number.isFinite(lon)) {
      return reply.code(400).send({ error: 'Parametrii lat și lon sunt obligatorii.' });
    }
    const radius = Math.min(3000, Math.max(50, Number(req.query.radius) || 600));
    const limit = Math.min(50, Math.max(1, Number(req.query.limit) || 20));
    const dLat = radius / 111_320;
    const dLon = radius / (111_320 * Math.cos((lat * Math.PI) / 180));
    const stops = repo
      .stopsInBox(lat - dLat, lat + dLat, lon - dLon, lon + dLon)
      .map((s) => ({ s, d: haversine(lat, lon, s.stop_lat, s.stop_lon) }))
      .filter((x) => x.d <= radius)
      .sort((a, b) => a.d - b.d)
      .slice(0, limit);
    return stops.map(({ s, d }) => ({
      id: s.stop_id,
      code: s.stop_code,
      name: s.stop_name,
      lat: s.stop_lat,
      lon: s.stop_lon,
      distanceM: Math.round(d),
      routes: repo
        .routesAtStop(s.stop_id)
        .map((id) => repo.route(id))
        .filter((r) => !!r)
        .map((r) => ({ id: r!.route_id, shortName: r!.route_short_name ?? r!.route_id, color: color(r!.route_color) }))
        .sort((a, b) => a.shortName.localeCompare(b.shortName, 'ro', { numeric: true })),
    }));
  });

  app.get<{ Params: { id: string } }>('/stops/:id', async (req, reply) => {
    const s = repo.stop(req.params.id);
    if (!s) return reply.code(404).send({ error: 'Stația nu există.' });
    return { id: s.stop_id, code: s.stop_code, name: s.stop_name, lat: s.stop_lat, lon: s.stop_lon };
  });

  app.get<{ Params: { id: string }; Querystring: { limit?: string } }>('/stops/:id/arrivals', async (req, reply) => {
    const s = repo.stop(req.params.id);
    if (!s) return reply.code(404).send({ error: 'Stația nu există.' });
    const limit = Math.min(50, Math.max(1, Number(req.query.limit) || 20));
    return {
      stop: { id: s.stop_id, name: s.stop_name, lat: s.stop_lat, lon: s.stop_lon },
      generatedAt: new Date().toISOString(),
      arrivals: eta.arrivals(s.stop_id, collector.vehicles, limit),
    };
  });

  app.get<{ Params: { id: string } }>('/shapes/:id', async (req, reply) => {
    const coords = repo.shapeCoords(req.params.id);
    if (!coords) return reply.code(404).send({ error: 'Traseul nu există.' });
    return { id: req.params.id, coordinates: coords.map(([lon, lat]) => ({ latitude: lat, longitude: lon })) };
  });

  app.get('/alerts', async () => collector.alerts);

  /** Toate stațiile (pentru harta web). */
  app.get('/stops', async () =>
    repo.stopsInBox(-90, 90, -180, 180).map((s) => ({ id: s.stop_id, name: s.stop_name, lat: s.stop_lat, lon: s.stop_lon })),
  );

  /** O privire în baza de date: ce a strâns colectorul. */
  app.get('/stats', async () => {
    const db = repo.database;
    const since = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
    return {
      total: (db.prepare('SELECT COUNT(*) AS n FROM positions').get() as { n: number }).n,
      first: (db.prepare('SELECT MIN(collected_at) AS t FROM positions').get() as { t: string | null }).t,
      last24h: db
        .prepare(
          `SELECT route_short_name AS route, COUNT(*) AS positions, COUNT(DISTINCT vehicle_id) AS vehicles
           FROM positions WHERE collected_at >= ? GROUP BY route_short_name ORDER BY positions DESC`,
        )
        .all(since),
      latest: db
        .prepare('SELECT vehicle_id, route_short_name, trip_id, lat, lon, speed, gps_ts, collected_at FROM positions ORDER BY id DESC LIMIT 25')
        .all(),
    };
  });

  /** Harta web de control: http://localhost:3000 */
  app.get('/', async (_req, reply) => reply.type('text/html; charset=utf-8').send(fs.readFileSync(DASHBOARD, 'utf8')));
  app.get('/live', async (_req, reply) => reply.type('text/html; charset=utf-8').send(fs.readFileSync(LIVE_MAP, 'utf8')));

  return app;
}
