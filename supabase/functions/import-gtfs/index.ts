// Importă GTFS-ul static (linii, stații, trasee) din gtfs.zip în Supabase.
// Rulează zilnic prin pg_cron; cel mult o dată la 10 minute (protecție în baza de date).
// Importă și orarul complet (curse, opriri cu distanța pe traseu, calendar) pentru ETA în cloud.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { unzipSync, strFromU8 } from "npm:fflate@0.8.2";
import { parse } from "jsr:@std/csv@1";
import { buildCalendar, buildSchedule, type Pt as SPt } from "./schedule.ts";

const GTFS_URL = "https://live.transportlocal.ro/gtfs.zip";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

type Row = Record<string, string>;

function readCsv(files: Record<string, Uint8Array>, name: string): Row[] {
  const key = Object.keys(files).find((k) => k.split("/").pop() === name);
  if (!key) return [];
  const text = strFromU8(files[key]).replace(/^\uFEFF/, "");
  return parse(text, { skipFirstRow: true, trimLeadingSpace: true }) as Row[];
}

// ---------- Geometrie: stație față de traseu ----------
type Pt = [number, number];
interface StopProj { along: number; offset: number }

/** Proiectează un punct pe traseu, înainte de `minAlong`; offset cu semn (+ dreapta). */
function projectSigned(coords: Pt[], cum: number[], kx: number, ky: number, p: Pt, minAlong: number): StopProj | null {
  let best: StopProj | null = null;
  let bestAbs = Infinity;
  for (let i = 0; i < coords.length - 1; i++) {
    if (cum[i + 1] < minAlong) continue;
    const ax = coords[i][0] * kx, ay = coords[i][1] * ky;
    const dx = coords[i + 1][0] * kx - ax, dy = coords[i + 1][1] * ky - ay;
    const len = Math.hypot(dx, dy);
    if (len === 0) continue;
    const px = p[0] * kx - ax, py = p[1] * ky - ay;
    const t = Math.max(0, Math.min(1, (px * dx + py * dy) / (len * len)));
    const qx = ax + t * dx, qy = ay + t * dy;
    const dist = Math.hypot(p[0] * kx - qx, p[1] * ky - qy);
    if (dist < bestAbs) {
      bestAbs = dist;
      const cross = dx * py - dy * px; // > 0 → punctul e în stânga direcției
      best = { along: cum[i] + t * len, offset: cross > 0 ? -dist : dist };
    }
  }
  return best;
}

async function insertBatches(table: string, rows: unknown[], size = 500) {
  for (let i = 0; i < rows.length; i += size) {
    const { error } = await supabase.from(table).insert(rows.slice(i, i + size));
    if (error) throw new Error(`${table}: ${error.message}`);
  }
}

// Doar joburile noastre (pg_cron) pornesc funcția: antetul `x-cron-secret` = secretul din app_settings, generat în baza
// de date și citit de aici cu cheia de serviciu (18 dec 2026; până atunci oricine știa adresa o putea porni).
// Până există secretul (înainte de migrația 20261218150000) funcția rămâne deschisă, ca înainte: ordinea în care se
// aplică migrația și se publică funcția nu poate opri colectarea. După aceea: fără secret → 401.
let cronSecret: string | null = null;
async function readCronSecret(): Promise<{ ok: boolean; value: string | null }> {
  const { data, error } = await supabase.from("app_settings").select("value").eq("key", "edge_cron_secret").maybeSingle();
  return { ok: !error, value: (data?.value as string | undefined) ?? null };
}
function sameSecret(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
async function authorized(req: Request): Promise<boolean> {
  const got = req.headers.get("x-cron-secret") ?? "";
  if (cronSecret && got && sameSecret(got, cronSecret)) return true;
  const s = await readCronSecret();                    // prima cerere, secret schimbat sau încă neconfigurat
  if (!s.ok) return false;                             // baza nu răspunde: refuzăm (oricum nu am putea lucra)
  cronSecret = s.value;
  if (cronSecret === null) return true;                // înainte de migrație: deschisă, ca până acum
  return !!got && sameSecret(got, cronSecret);
}

Deno.serve(async (req) => {
  if (!(await authorized(req))) return new Response("forbidden", { status: 401 });
  const { data: claimed, error: claimErr } = await supabase.rpc("claim_gtfs_import");
  if (claimErr) return Response.json({ ok: false, error: claimErr.message }, { status: 500 });
  if (!claimed) return Response.json({ ok: true, skipped: "importat deja în ultima oră" });

  try {
    const res = await fetch(GTFS_URL, { headers: { "user-agent": "TransitTGM-MVP/0.1 (uz intern, demo)" } });
    if (!res.ok) throw new Error(`gtfs.zip: HTTP ${res.status}`);
    const files = unzipSync(new Uint8Array(await res.arrayBuffer()));

    const routes = readCsv(files, "routes.txt");
    const stops = readCsv(files, "stops.txt");
    const trips = readCsv(files, "trips.txt");
    const stopTimes = readCsv(files, "stop_times.txt");
    const shapes = readCsv(files, "shapes.txt");
    const calendarRows = readCsv(files, "calendar.txt");
    const calendarDateRows = readCsv(files, "calendar_dates.txt");

    // Ce linii opresc în fiecare stație
    const tripRoute = new Map(trips.map((t) => [t.trip_id, t.route_id]));
    const stopRoutes = new Map<string, Set<string>>();
    for (const st of stopTimes) {
      const r = tripRoute.get(st.trip_id);
      if (!r) continue;
      if (!stopRoutes.has(st.stop_id)) stopRoutes.set(st.stop_id, new Set());
      stopRoutes.get(st.stop_id)!.add(r);
    }

    // Traseele: puncte ordonate + linia căreia îi aparțin
    const shapeRoute = new Map<string, string>();
    for (const t of trips) if (t.shape_id && !shapeRoute.has(t.shape_id)) shapeRoute.set(t.shape_id, t.route_id);
    const shapePts = new Map<string, { s: number; c: [number, number] }[]>();
    for (const p of shapes) {
      const list = shapePts.get(p.shape_id) ?? [];
      list.push({ s: Number(p.shape_pt_sequence), c: [Number(p.shape_pt_lon), Number(p.shape_pt_lat)] });
      shapePts.set(p.shape_id, list);
    }

    // Ordinea stațiilor pe fiecare traseu (o cursă reprezentativă / traseu)
    const stopById = new Map(stops.map((s) => [s.stop_id, s]));
    const tripsByShape = new Map<string, string>();
    for (const t of trips) if (t.shape_id && !tripsByShape.has(t.shape_id)) tripsByShape.set(t.shape_id, t.trip_id);
    const repTrips = new Set(tripsByShape.values());
    const stByTrip = new Map<string, Row[]>();
    for (const st of stopTimes) if (repTrips.has(st.trip_id)) (stByTrip.get(st.trip_id) ?? stByTrip.set(st.trip_id, []).get(st.trip_id)!).push(st);
    const shapeStops: { shape_id: string; stop_sequence: number; stop_id: string; along_m: number; offset_m: number }[] = [];
    for (const [shapeId, tripId] of tripsByShape) {
      const pts = shapePts.get(shapeId);
      if (!pts || pts.length < 2) continue;
      const coords = [...pts].sort((a, b) => a.s - b.s).map((p) => p.c);
      const lat0 = coords[Math.floor(coords.length / 2)][1];
      const ky = 111_320, kx = 111_320 * Math.cos((lat0 * Math.PI) / 180);
      const cum = [0];
      for (let i = 1; i < coords.length; i++) cum.push(cum[i - 1] + Math.hypot((coords[i][0] - coords[i - 1][0]) * kx, (coords[i][1] - coords[i - 1][1]) * ky));
      let minAlong = 0;
      for (const st of (stByTrip.get(tripId) ?? []).sort((a, b) => Number(a.stop_sequence) - Number(b.stop_sequence))) {
        const s = stopById.get(st.stop_id);
        if (!s) continue;
        const pr = projectSigned(coords, cum, kx, ky, [Number(s.stop_lon), Number(s.stop_lat)], minAlong);
        if (!pr) continue;
        minAlong = Math.max(0, pr.along - 50);
        shapeStops.push({ shape_id: shapeId, stop_sequence: Number(st.stop_sequence), stop_id: st.stop_id, along_m: Math.round(pr.along), offset_m: Math.round(pr.offset * 10) / 10 });
      }
    }
    // Partea corectă a drumului NU se mai decide aici: GTFS are un singur punct pe stație pentru ambele
    // sensuri. Platformele pe sens (OSM + regula „dreapta sensului de mers”) le calculează import-osm-stops,
    // care rulează după acest import (pg_cron) și scrie stop_platforms + gtfs_shape_stops.platform_id.

    const sortedRoutes = [...routes].sort((a, b) =>
      (a.route_short_name ?? "").localeCompare(b.route_short_name ?? "", "ro", { numeric: true })
    );

    for (const t of ["gtfs_shape_stops", "gtfs_shapes", "gtfs_stops", "gtfs_routes"]) {
      const { error } = await supabase.from(t).delete().neq(t === "gtfs_routes" ? "route_id" : t === "gtfs_stops" ? "stop_id" : "shape_id", "");
      if (error) throw new Error(`${t} delete: ${error.message}`);
    }

    await insertBatches("gtfs_routes", sortedRoutes.map((r, i) => ({
      route_id: r.route_id,
      short_name: r.route_short_name || r.route_id,
      long_name: r.route_long_name || null,
      color: r.route_color ? `#${r.route_color}` : null,
      text_color: r.route_text_color ? `#${r.route_text_color}` : null,
      sort_order: i,
    })));
    await insertBatches("gtfs_stops", stops
      .filter((s) => !s.location_type || s.location_type === "0")
      .map((s) => ({
        stop_id: s.stop_id,
        code: s.stop_code || null,
        name: s.stop_name,
        lat: Number(s.stop_lat),
        lon: Number(s.stop_lon),
        routes: [...(stopRoutes.get(s.stop_id) ?? [])],
        display_lat: Number(s.stop_lat),
        display_lon: Number(s.stop_lon),
        side_status: null,
      })));
    await insertBatches("gtfs_shapes", [...shapePts].map(([id, pts]) => ({
      shape_id: id,
      route_id: shapeRoute.get(id) ?? null,
      coords: pts.sort((a, b) => a.s - b.s).map((p) => p.c),
    })), 100);

    await insertBatches("gtfs_shape_stops", shapeStops);
    const { error: geomErr } = await supabase.rpc("refresh_shape_geoms");
    if (geomErr) throw new Error(`geometrii: ${geomErr.message}`);

    // Orarul complet
    const shapeCoords = new Map<string, SPt[]>([...shapePts].map(([id, pts]) => [id, pts.map((p) => p.c)]));
    const sched = buildSchedule(trips, stopTimes, stopById, shapeCoords);
    const cal = buildCalendar(calendarRows, calendarDateRows);
    const { error: clearErr } = await supabase.rpc("clear_schedule");
    if (clearErr) throw new Error(`orar (ștergere): ${clearErr.message}`);
    await insertBatches("gtfs_trips", sched.tripRows, 1000);
    for (let i = 0; i < sched.stRows.length; i += 5000) {
      const { error } = await supabase.rpc("ingest_stop_times", { rows: sched.stRows.slice(i, i + 5000) });
      if (error) throw new Error(`orar (opriri): ${error.message}`);
    }
    await insertBatches("gtfs_calendar", cal.calendar);
    if (cal.dates.length) await insertBatches("gtfs_calendar_dates", cal.dates, 1000);
    return Response.json({ ok: true, routes: routes.length, stops: stops.length, shapes: shapePts.size,
      trips: sched.tripRows.length, stopTimes: sched.stRows.length, patterns: sched.patterns, services: cal.calendar.length });
  } catch (e) {
    return Response.json({ ok: false, error: (e as Error).message }, { status: 502 });
  }
});
