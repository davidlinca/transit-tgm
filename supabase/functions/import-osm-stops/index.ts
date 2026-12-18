// Stațiile pe partea corectă a drumului, din OpenStreetMap.
//
// Problema: GTFS-ul operatorului are UN singur punct pe stație pentru ambele sensuri, iar traseele
// trec exact prin acel punct – deci pentru unul dintre sensuri stația apare pe partea greșită.
// Soluția: în OpenStreetMap stațiile sunt de regulă cartografiate separat, câte una pe fiecare parte
// a drumului. Pentru fiecare oprire (stație × traseu/sens) căutăm platforma OSM care:
//   1. e în DREAPTA sensului de mers (trafic pe dreapta),
//   2. e aproape de stația GTFS, de-a lungul traseului,
//   3. are un nume asemănător.
// Unde OSM nu are platformă pe partea respectivă (multe stații sunt cartografiate ca un singur nod
// pe axa drumului), estimăm poziția: 9 m în dreapta sensului de mers (mediana potrivirilor OSM sigure)
// și o marcăm „estimata” + de verificat. Fără geometrie de traseu → punctul GTFS original („scazuta”).
// Coordonatele GTFS nu se modifică niciodată; rezultatul e în `stop_platforms`.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

import {
  angleDiff, approachBearing, assign, mergePlatforms, buildShape, CURB_OFFSET_M, ROAD_CURB_OFFSET_M, pointRightOf, candidateScore, confidenceOf, MAX_ALONG_DIFF_M, MAX_SIDE_M, meanBearing, meters, MIN_SIDE_M, nameScore,
  projectSigned, roadOffset, SEARCH_RADIUS_M, type Candidate, type Pt, type Shape,
} from "./match.ts";

// Oglinzi publice Overpass, încercate pe rând. Testat din Supabase (7 dec 2026): overpass-api.de răspunde
// 406 la cererile din cloud, private.coffee și kumi.systems întorc o pagină HTML; maps.mail.ru întoarce JSON.
const OVERPASS_URLS = [
  "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
  "https://overpass-api.de/api/interpreter",
  "https://overpass.kumi.systems/api/interpreter",
];
const USER_AGENT = "TransitTGM-MVP/0.1 (proiect demo, Targu Mures)";
// Târgu Mureș are ~160 de stații în OSM; sub atât, răspunsul Overpass e incomplet (vezi mai jos).
const MIN_OSM_STOPS = 50;

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

// ---------- OpenStreetMap ----------
interface OsmStop { ref: string; name: string | null; lat: number; lon: number; kind: string; tags: Record<string, string> }
async function fetchOsmStops(bbox: [number, number, number, number]): Promise<OsmStop[]> {
  const b = bbox.join(",");
  const query = `[out:json][timeout:60];
(
  node["highway"="bus_stop"](${b});
  node["public_transport"="platform"]["bus"!="no"](${b});
  way["public_transport"="platform"]["bus"!="no"](${b});
);
out center tags;`;
  let data: { elements?: any[] } | null = null;
  const errors: string[] = [];
  for (const url of OVERPASS_URLS) {
    try {
      const res = await fetch(`${url}?data=${encodeURIComponent(query)}`, {
        headers: { "user-agent": USER_AGENT, accept: "application/json, */*" },
        signal: AbortSignal.timeout(70_000),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      if (!(res.headers.get("content-type") ?? "").includes("json")) throw new Error(`răspuns ${res.headers.get("content-type")} (nu JSON)`);
      data = await res.json();
      break;
    } catch (e) {
      errors.push(`${new URL(url).host}: ${(e as Error).message}`);
    }
  }
  if (!data) throw new Error(`Overpass indisponibil – ${errors.join(" | ")}`);
  const byRef = new Map<string, OsmStop>();
  for (const el of data.elements ?? []) {
    const lat = el.lat ?? el.center?.lat, lon = el.lon ?? el.center?.lon;
    if (typeof lat !== "number" || typeof lon !== "number") continue;
    const tags = el.tags ?? {};
    if (tags.railway || (tags.tram === "yes" && tags.bus !== "yes")) continue;
    const ref = `${el.type}/${el.id}`;
    byRef.set(ref, { ref, name: tags.name ?? tags["name:ro"] ?? null, lat, lon, kind: tags.highway === "bus_stop" ? "bus_stop" : "platform", tags });
  }
  // Un nod bus_stop și o platformă (way) pentru aceeași stație, la < 8 m → păstrăm unul singur
  const list = [...byRef.values()];
  return list.filter((s, i) => !list.some((o, j) => j < i && meters([s.lon, s.lat], [o.lon, o.lat]) < 8));
}

async function insertBatches(table: string, rows: unknown[], size = 500) {
  for (let i = 0; i < rows.length; i += size) {
    const { error } = await supabase.from(table).insert(rows.slice(i, i + size));
    if (error) throw new Error(`${table}: ${error.message}`);
  }
}

/** Platforma estimată: pe axa drumului (traseul potrivit pe OSM, dacă există), la bordura din dreapta. */
function estimatePlatform(shape: Shape, road: Shape | undefined, stop: { lat: number; lon: number }, along: number) {
  if (road) {
    const total = shape.cum[shape.cum.length - 1], roadTotal = road.cum[road.cum.length - 1];
    const guess = (along / Math.max(1, total)) * roadTotal;               // aceeași fracțiune din traseu
    const pr = projectSigned(road, [stop.lon, stop.lat], guess - 250, guess + 250);
    if (pr && Math.abs(pr.offset) < 40) return pointRightOf(road, pr.along, ROAD_CURB_OFFSET_M);
  }
  return pointRightOf(shape, along, CURB_OFFSET_M);
}

// deno-lint-ignore no-explicit-any
async function selectAll(table: string, cols: string, ...orderBy: string[]): Promise<{ data: any[] }> {
  const out: unknown[] = [];
  for (let from = 0; ; from += 1000) {
    let q = supabase.from(table).select(cols);
    for (const o of orderBy) q = q.order(o);
    const { data, error } = await q.range(from, from + 999);
    if (error) throw new Error(`${table}: ${error.message}`);
    out.push(...data);
    if (data.length < 1000) return { data: out };
  }
}

// pg_cron (prin pg_net) primește răspuns imediat (202) și importul continuă în fundal: o cerere ținută deschisă
// ~1–2 min blochează coada pg_net și, odată cu ea, colectarea pozițiilor. ?wait=1 = sincron, cu raportul (teste).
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
  if (new URL(req.url).searchParams.get("wait") === "1") return run();
  EdgeRuntime.waitUntil(run().then(async (r) => console.log(await r.text())).catch((e) => console.error(e)));
  return Response.json({ ok: true, started: true }, { status: 202 });
});

async function run(): Promise<Response> {
  const { data: claimed, error: claimErr } = await supabase.rpc("claim_osm_import");
  if (claimErr) return Response.json({ ok: false, error: claimErr.message }, { status: 500 });
  if (!claimed) return Response.json({ ok: true, skipped: "import OSM făcut recent (max 1 / 30 min)" });

  try {
    // PostgREST întoarce max 1000 de rânduri pe cerere → citim pe pagini
    const [stopsRes, shapesRes, ssRes] = await Promise.all([
      selectAll("gtfs_stops", "stop_id,name,lat,lon", "stop_id"),
      selectAll("gtfs_shapes", "shape_id,route_id,coords,display_coords,display_source", "shape_id"),
      selectAll("gtfs_shape_stops", "shape_id,stop_sequence,stop_id,along_m", "shape_id", "stop_sequence"),
    ]);
    const stops = new Map(stopsRes.data!.map((s) => [s.stop_id as string, s]));
    const shapes = new Map(shapesRes.data!.map((s) => [s.shape_id as string, buildShape(s.shape_id, s.coords as Pt[], s.route_id)]));
    // Traseele potrivite pe străzile OSM (match-shapes): axa reală a drumului, pe care se desenează și harta.
    // Pozițiile estimate se calculează față de ea – mai precis decât față de traseul operatorului (decalat pe alocuri).
    const roadShapes = new Map(shapesRes.data!
      .filter((s) => s.display_source === "osrm" || s.display_source === "osrm_partial")
      .map((s) => [s.shape_id as string, buildShape(s.shape_id, s.display_coords as Pt[], s.route_id)]));

    // Zona de căutare: toate stațiile + 1 km
    const lats = stopsRes.data!.map((s) => s.lat as number), lons = stopsRes.data!.map((s) => s.lon as number);
    const bbox: [number, number, number, number] = [Math.min(...lats) - 0.01, Math.min(...lons) - 0.014, Math.max(...lats) + 0.01, Math.max(...lons) + 0.014];
    // Oglinzile Overpass sunt instabile (504 / 406 din cloud) → la eșec folosim ultima copie salvată.
    // 13 dec 2026: o oglindă a răspuns cu JSON GOL → importul a șters copia și a refăcut stațiile fără OSM.
    // De aceea un răspuns cu mult mai puține stații decât copia salvată e tratat tot ca eșec.
    const cached: OsmStop[] = (await selectAll("osm_stops", "osm_ref,name,lat,lon,kind,tags", "osm_ref")).data
      .map((o) => ({ ref: o.osm_ref, name: o.name, lat: o.lat, lon: o.lon, kind: o.kind, tags: o.tags ?? {} }));
    let osm: OsmStop[], osmSource = "overpass", osmError: string | null = null;
    try {
      osm = await fetchOsmStops(bbox);
      const min = Math.max(MIN_OSM_STOPS, Math.floor(cached.length * 0.7));
      if (osm.length < min) throw new Error(`Overpass: doar ${osm.length} stații (copia salvată are ${cached.length})`);
    } catch (e) {
      osmError = (e as Error).message;
      osm = cached;
      if (!osm.length) throw e;
      osmSource = "cache";
    }

    // 1) Candidații pentru fiecare oprire (stație × traseu): doar platforme din DREAPTA sensului de mers
    type Cand = Candidate & { shapeId: string; seq: number; osm: OsmStop };
    const cands: Cand[] = [];
    let rejectedWrongSide = 0;
    const occurrences: { key: string; shapeId: string; seq: number; stopId: string; along: number; bearing: number }[] = [];
    for (const row of ssRes.data!) {
      const shape = shapes.get(row.shape_id), stop = stops.get(row.stop_id);
      if (!shape || !stop) continue;
      const gp: Pt = [stop.lon, stop.lat];
      const a = row.along_m as number;
      const key = `${row.shape_id}#${row.stop_sequence}`;
      occurrences.push({ key, shapeId: row.shape_id, seq: row.stop_sequence, stopId: row.stop_id, along: a, bearing: approachBearing(shape, a) });
      for (const o of osm) {
        if (meters(gp, [o.lon, o.lat]) > SEARCH_RADIUS_M) continue;
        const pr = projectSigned(shape, [o.lon, o.lat], a - MAX_ALONG_DIFF_M - 30, a + MAX_ALONG_DIFF_M + 30);
        if (!pr) continue;
        const alongDiff = Math.abs(pr.along - a);
        if (alongDiff > MAX_ALONG_DIFF_M || pr.offset < MIN_SIDE_M || pr.offset > MAX_SIDE_M) continue;
        // Partea se verifică și față de axa reală a drumului: platforma de pe trotuarul opus e respinsă.
        const ro = roadOffset(shape, roadShapes.get(row.shape_id), a, [o.lon, o.lat]);
        if (ro !== null && ro < MIN_SIDE_M) { rejectedWrongSide++; continue; }
        const nameS = nameScore(stop.name, o.name);
        cands.push({ key, stopId: row.stop_id, ref: o.ref, hasName: !!o.name, nameS, alongDiff, offset: pr.offset,
          score: candidateScore(nameS, alongDiff, pr.offset), shapeId: row.shape_id, seq: row.stop_sequence, osm: o });
      }
    }

    // 2) Alocare (reguli în match.ts)
    const chosen = assign(cands) as Map<string, Cand>;

    // 3) Platformele: grupăm opririle care folosesc aceeași platformă
    type Plat = { platform_id: string; stop_id: string; lat: number; lon: number; source: string; osm_ref: string | null; osm_name: string | null;
      name_score: number | null; side_offset_m: number | null; confidence: string; needs_review: boolean; note: string | null;
      bearings: number[]; shape_ids: Set<string>; route_ids: Set<string>; pts?: Pt[] };
    const plats = new Map<string, Plat>();
    const estClusters = new Map<string, number[]>();
    const assignments: { shape_id: string; stop_sequence: number; platform_id: string }[] = [];
    for (const occ of occurrences) {
      const c = chosen.get(occ.key);
      const stop = stops.get(occ.stopId)!;
      const shape = shapes.get(occ.shapeId)!;
      let pid: string, p: Plat | undefined;
      if (c) {
        pid = `${occ.stopId}:${c.osm.ref}`;
        const conf = confidenceOf(c);
        p = plats.get(pid) ?? { platform_id: pid, stop_id: occ.stopId, lat: c.osm.lat, lon: c.osm.lon, source: "osm", osm_ref: c.osm.ref, osm_name: c.osm.name,
          name_score: Math.round(c.nameS * 100) / 100, side_offset_m: Math.round(c.offset * 10) / 10, confidence: conf, needs_review: conf !== "ridicata",
          note: conf === "ridicata" ? null : "potrivire OSM cu încredere medie – de verificat", bearings: [], shape_ids: new Set(), route_ids: new Set() };
        if (conf === "ridicata" && p.confidence !== "ridicata") Object.assign(p, { confidence: conf, needs_review: false, note: null });
      } else {
        // Regula de rezervă: autobuzul oprește la bordura din DREAPTA sensului de mers (trafic pe dreapta).
        // Opririle aceleiași stații cu sens asemănător (< 60°) împart o platformă estimată.
        const est = estimatePlatform(shape, roadShapes.get(occ.shapeId), stop, occ.along);
        const clusters = estClusters.get(occ.stopId) ?? [];
        let ci = clusters.findIndex((b) => angleDiff(b, occ.bearing) < 60);
        if (ci < 0) { ci = clusters.length; clusters.push(occ.bearing); estClusters.set(occ.stopId, clusters); }
        if (est) {
          pid = `${occ.stopId}:est${ci}`;
          p = plats.get(pid) ?? { platform_id: pid, stop_id: occ.stopId, lat: 0, lon: 0, source: "regula", osm_ref: null, osm_name: null,
            name_score: null, side_offset_m: CURB_OFFSET_M, confidence: "estimata", needs_review: true,
            note: "fără platformă OSM pe partea asta – poziție estimată la bordura din dreapta sensului de mers (~8 m de axa străzii)",
            bearings: [], shape_ids: new Set(), route_ids: new Set(), pts: [] };
          p.pts!.push(est.pt);
        } else {
          pid = `${occ.stopId}:gtfs`;
          p = plats.get(pid) ?? { platform_id: pid, stop_id: occ.stopId, lat: stop.lat, lon: stop.lon, source: "gtfs", osm_ref: null, osm_name: null,
            name_score: null, side_offset_m: null, confidence: "scazuta", needs_review: true,
            note: "traseu fără geometrie – punctul original GTFS", bearings: [], shape_ids: new Set(), route_ids: new Set() };
        }
      }
      p.bearings.push(occ.bearing);
      p.shape_ids.add(occ.shapeId);
      if (shape.routeId) p.route_ids.add(shape.routeId);
      plats.set(pid, p);
      assignments.push({ shape_id: occ.shapeId, stop_sequence: occ.seq, platform_id: pid });
    }

    // Platformele estimate: media punctelor calculate pe fiecare traseu care oprește acolo
    for (const p of plats.values()) {
      if (!p.pts?.length) continue;
      p.lon = p.pts.reduce((t, q) => t + q[0], 0) / p.pts.length;
      p.lat = p.pts.reduce((t, q) => t + q[1], 0) / p.pts.length;
    }

    // Aceeași bordură = o singură platformă: din aceeași stație pleacă mai multe linii, unele cu destinații
    // diferite (la intersecții traseele se despart chiar după stație) → nu vrem două marcaje la câțiva metri.
    const RANK: Record<string, number> = { ridicata: 3, medie: 2, estimata: 1, scazuta: 0 };
    const target = mergePlatforms([...plats.values()].map((p) => ({ id: p.platform_id, stopId: p.stop_id, lat: p.lat, lon: p.lon,
      bearing: meanBearing(p.bearings), rank: RANK[p.confidence] ?? 0, weight: p.shape_ids.size })));
    let merged = 0;
    for (const [from, to] of target) {
      if (from === to) continue;
      const a = plats.get(from)!, b = plats.get(to)!;
      b.bearings.push(...a.bearings);
      a.shape_ids.forEach((x) => b.shape_ids.add(x));
      a.route_ids.forEach((x) => b.route_ids.add(x));
      plats.delete(from);
      merged++;
    }
    for (const as of assignments) as.platform_id = target.get(as.platform_id) ?? as.platform_id;

    // 4) Scriere (înlocuire completă)
    for (const t of osmSource === "overpass" ? ["stop_platforms", "osm_stops"] : ["stop_platforms"]) {
      const { error } = await supabase.from(t).delete().neq(t === "osm_stops" ? "osm_ref" : "platform_id", "");
      if (error) throw new Error(`${t} delete: ${error.message}`);
    }
    if (osmSource === "overpass") await insertBatches("osm_stops", osm.map((o) => ({ osm_ref: o.ref, name: o.name, lat: o.lat, lon: o.lon, kind: o.kind, tags: o.tags })));
    await insertBatches("stop_platforms", [...plats.values()].map(({ bearings, shape_ids, route_ids, pts: _pts, ...p }) => ({
      ...p, travel_bearing: Math.round(meanBearing(bearings)), shape_ids: [...shape_ids], route_ids: [...route_ids],
    })));
    for (let i = 0; i < assignments.length; i += 500) {
      const { error } = await supabase.rpc("set_shape_stop_platforms", { rows: assignments.slice(i, i + 500) });
      if (error) throw new Error(`platform_id: ${error.message}`);
    }
    // Corecturile aprobate (13 dec 2026: poziții din GPS-ul autobuzelor, dubluri unite) – tabelul stop_platform_fixes.
    // Reconstruirea de mai sus le-a șters, așa că le reaplicăm de fiecare dată.
    const { data: fixes, error: fixErr } = await supabase.rpc("apply_platform_fixes");
    if (fixErr) throw new Error(`apply_platform_fixes: ${fixErr.message}`);

    const all = [...plats.values()];
    return Response.json({
      ok: true,
      osmSource, osmError,
      osmStops: osm.length,
      occurrences: occurrences.length,
      matchedOccurrences: chosen.size,
      platforms: all.length,
      merged,
      roadShapes: roadShapes.size,
      rejectedWrongSide,
      fixes,
      byConfidence: { ridicata: all.filter((p) => p.confidence === "ridicata").length, medie: all.filter((p) => p.confidence === "medie").length, estimata: all.filter((p) => p.confidence === "estimata").length, scazuta: all.filter((p) => p.confidence === "scazuta").length },
    });
  } catch (e) {
    return Response.json({ ok: false, error: (e as Error).message }, { status: 502 });
  }
}
