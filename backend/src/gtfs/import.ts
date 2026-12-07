import fs from 'node:fs';
import AdmZip from 'adm-zip';
import { parse } from 'csv-parse/sync';
import { config } from '../config.js';
import { type DB, setMeta } from '../db.js';
import { buildPolyline, project, type LonLat } from '../lib/geo.js';
import { parseGtfsTime } from '../lib/time.js';

type Row = Record<string, string>;

/** Descarcă (sau citește local) gtfs.zip și îl importă în SQLite. Înlocuiește complet datele GTFS vechi. */
export async function importGtfs(db: DB, source: string = config.gtfsUrl) {
  const t0 = Date.now();
  const buf = await loadZip(source);
  const zip = new AdmZip(buf);
  const read = (name: string): Row[] => {
    const entry = zip.getEntries().find((e) => e.entryName.split('/').pop() === name);
    if (!entry) return [];
    return parse(entry.getData(), { columns: true, bom: true, skip_empty_lines: true, trim: true, relax_column_count: true }) as Row[];
  };

  const agency = read('agency.txt');
  const routes = read('routes.txt');
  const stops = read('stops.txt');
  const trips = read('trips.txt');
  const stopTimes = read('stop_times.txt');
  const shapeRows = read('shapes.txt');
  const calendar = read('calendar.txt');
  const calendarDates = read('calendar_dates.txt');

  if (!stops.length || !trips.length || !stopTimes.length) {
    throw new Error('GTFS incomplet: lipsesc stops.txt, trips.txt sau stop_times.txt');
  }

  // --- Trasee (shapes) ---
  const shapePts = new Map<string, { seq: number; lon: number; lat: number }[]>();
  for (const r of shapeRows) {
    const list = shapePts.get(r.shape_id) ?? [];
    list.push({ seq: Number(r.shape_pt_sequence), lon: Number(r.shape_pt_lon), lat: Number(r.shape_pt_lat) });
    shapePts.set(r.shape_id, list);
  }
  const shapes = new Map<string, LonLat[]>();
  for (const [id, pts] of shapePts) {
    pts.sort((a, b) => a.seq - b.seq);
    shapes.set(id, pts.map((p) => [p.lon, p.lat] as LonLat));
  }

  const stopById = new Map(stops.map((s) => [s.stop_id, s]));

  // Grupăm stop_times pe cursă
  const byTrip = new Map<string, Row[]>();
  for (const st of stopTimes) {
    const list = byTrip.get(st.trip_id) ?? [];
    list.push(st);
    byTrip.set(st.trip_id, list);
  }

  // Curse fără shape → construim un traseu din coordonatele stațiilor
  for (const t of trips) {
    if (t.shape_id && shapes.has(t.shape_id)) continue;
    const sts = (byTrip.get(t.trip_id) ?? []).sort((a, b) => Number(a.stop_sequence) - Number(b.stop_sequence));
    const id = t.shape_id || `auto_${t.trip_id}`;
    if (!shapes.has(id)) {
      const coords = sts
        .map((s) => stopById.get(s.stop_id))
        .filter((s): s is Row => !!s)
        .map((s) => [Number(s.stop_lon), Number(s.stop_lat)] as LonLat);
      shapes.set(id, coords);
    }
    t.shape_id = id;
  }

  const polylines = new Map([...shapes].map(([id, c]) => [id, buildPolyline(c)]));

  // --- Distanța fiecărei stații de-a lungul traseului (cache pe shape + secvență de stații) ---
  const distCache = new Map<string, number[]>();
  const tripShape = new Map(trips.map((t) => [t.trip_id, t.shape_id]));

  const insertAll = db.transaction(() => {
    for (const t of ['agency', 'routes', 'stops', 'trips', 'stop_times', 'shapes', 'calendar', 'calendar_dates']) {
      db.exec(`DELETE FROM ${t}`);
    }

    const insAgency = db.prepare('INSERT INTO agency VALUES (?, ?, ?)');
    for (const a of agency) insAgency.run(a.agency_id ?? null, a.agency_name ?? null, a.agency_timezone ?? null);

    const insRoute = db.prepare('INSERT OR REPLACE INTO routes VALUES (?, ?, ?, ?, ?, ?)');
    for (const r of routes) {
      insRoute.run(r.route_id, r.route_short_name || null, r.route_long_name || null, Number(r.route_type || 3), r.route_color || null, r.route_text_color || null);
    }

    const insStop = db.prepare('INSERT OR REPLACE INTO stops VALUES (?, ?, ?, ?, ?, ?, ?)');
    for (const s of stops) {
      insStop.run(s.stop_id, s.stop_code || null, s.stop_name, Number(s.stop_lat), Number(s.stop_lon), Number(s.location_type || 0), s.parent_station || null);
    }

    const insTrip = db.prepare('INSERT OR REPLACE INTO trips VALUES (?, ?, ?, ?, ?, ?)');
    for (const t of trips) {
      insTrip.run(t.trip_id, t.route_id, t.service_id, t.trip_headsign || null, t.direction_id === '' || t.direction_id == null ? null : Number(t.direction_id), t.shape_id || null);
    }

    const insShape = db.prepare('INSERT OR REPLACE INTO shapes VALUES (?, ?, ?)');
    for (const [id, pl] of polylines) insShape.run(id, JSON.stringify(pl.coords), pl.length);

    const insSt = db.prepare('INSERT OR REPLACE INTO stop_times VALUES (?, ?, ?, ?, ?, ?)');
    for (const [tripId, sts] of byTrip) {
      sts.sort((a, b) => Number(a.stop_sequence) - Number(b.stop_sequence));
      const shapeId = tripShape.get(tripId);
      const pl = shapeId ? polylines.get(shapeId) : undefined;
      const key = `${shapeId}|${sts.map((s) => s.stop_id).join(',')}`;
      let dists = distCache.get(key);
      if (!dists) {
        dists = [];
        let prev = 0;
        for (const s of sts) {
          const stop = stopById.get(s.stop_id);
          let d = prev;
          if (pl && stop) {
            const p = project(pl, Number(stop.stop_lon), Number(stop.stop_lat), prev);
            if (p) d = p.along;
          }
          dists.push(d);
          prev = d;
        }
        distCache.set(key, dists);
      }

      const times = fillTimes(sts, dists);
      sts.forEach((s, i) => {
        insSt.run(tripId, Number(s.stop_sequence), s.stop_id, times[i].arr, times[i].dep, dists![i]);
      });
    }

    const insCal = db.prepare('INSERT OR REPLACE INTO calendar VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
    for (const c of calendar) {
      insCal.run(c.service_id, +c.monday, +c.tuesday, +c.wednesday, +c.thursday, +c.friday, +c.saturday, +c.sunday, c.start_date, c.end_date);
    }
    const insCd = db.prepare('INSERT OR REPLACE INTO calendar_dates VALUES (?, ?, ?)');
    for (const c of calendarDates) insCd.run(c.service_id, c.date, Number(c.exception_type));

    setMeta(db, 'gtfs_imported_at', new Date().toISOString());
    setMeta(db, 'gtfs_source', source);
  });
  insertAll();

  const summary = {
    routes: routes.length,
    stops: stops.length,
    trips: trips.length,
    stopTimes: stopTimes.length,
    shapes: polylines.size,
    ms: Date.now() - t0,
  };
  return summary;
}

/** Completează orele lipsă (stații care nu sunt „timepoint”) prin interpolare pe distanță. */
function fillTimes(sts: Row[], dists: number[]) {
  const arr: (number | null)[] = sts.map((s) => (s.arrival_time ? parseGtfsTime(s.arrival_time) : s.departure_time ? parseGtfsTime(s.departure_time) : null));
  const dep: (number | null)[] = sts.map((s, i) => (s.departure_time ? parseGtfsTime(s.departure_time) : arr[i]));
  for (let i = 0; i < sts.length; i++) {
    if (arr[i] != null) continue;
    let a = i - 1;
    while (a >= 0 && dep[a] == null) a--;
    let b = i + 1;
    while (b < sts.length && arr[b] == null) b++;
    if (a >= 0 && b < sts.length) {
      const span = dists[b] - dists[a] || 1;
      const v = Math.round(dep[a]! + ((dists[i] - dists[a]) / span) * (arr[b]! - dep[a]!));
      arr[i] = v;
      dep[i] = v;
    } else {
      arr[i] = dep[i] = a >= 0 ? dep[a] : 0;
    }
  }
  return sts.map((_, i) => ({ arr: arr[i]!, dep: dep[i] ?? arr[i]! }));
}

async function loadZip(source: string): Promise<Buffer> {
  if (!/^https?:\/\//.test(source)) return fs.readFileSync(source);
  const res = await fetch(source, { headers: { 'user-agent': config.userAgent } });
  if (!res.ok) throw new Error(`Nu am putut descărca GTFS (${res.status}) de la ${source}`);
  return Buffer.from(await res.arrayBuffer());
}
