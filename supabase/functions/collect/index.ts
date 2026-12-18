// Colectorul Transit TGM, rulat în Supabase (non-stop, fără laptop).
// Pornit la 15 s de pg_cron (vezi supabase/migrations). Citește harta live Transport Local,
// salvează pozițiile în `positions` și ultima stare în `vehicles_latest`.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const SOURCE = "https://live.transportlocal.ro/journeys.json";
const BROWSER_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36";

// Unele servere răspund gol dacă cererea nu seamănă cu cea a hărții lor.
const HEADER_MODES: { name: string; headers: Record<string, string> }[] = [
  { name: "simplu", headers: { "user-agent": "TransitTGM-MVP/0.1 (uz intern, demo)", accept: "application/json" } },
  {
    name: "ca harta live",
    headers: {
      "user-agent": BROWSER_UA,
      accept: "application/json, text/plain, */*",
      "accept-language": "ro-RO,ro;q=0.9",
      referer: "https://live.transportlocal.ro/",
      origin: "https://live.transportlocal.ro",
      "x-requested-with": "XMLHttpRequest",
    },
  },
];

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

// deno-lint-ignore no-explicit-any
type Raw = Record<string, any>;

async function fetchJourneys(): Promise<{ data: Raw; mode: string }> {
  const errors: string[] = [];
  for (const m of HEADER_MODES) {
    try {
      const res = await fetch(`${SOURCE}?_=${Date.now()}`, { headers: m.headers, signal: AbortSignal.timeout(8000) });
      const text = await res.text();
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      if (!text.trim()) throw new Error(`răspuns gol (HTTP ${res.status}, ${res.headers.get("content-type") ?? "–"})`);
      return { data: JSON.parse(text), mode: m.name };
    } catch (e) {
      errors.push(`${m.name}: ${(e as Error).message}`);
    }
  }
  throw new Error(errors.join(" | "));
}

function normalizeTs(ts?: string): string {
  if (!ts) return new Date().toISOString();
  const d = new Date(ts.replace(/(\.\d{3})\d+/, "$1"));
  return Number.isNaN(d.getTime()) ? new Date().toISOString() : d.toISOString();
}

function mapJourney(j: Raw) {
  if (!j.vehicle_id || typeof j.lat !== "number" || typeof j.lon !== "number") return null;
  if (j.lat === 0 && j.lon === 0) return null;
  return {
    vehicleId: String(j.vehicle_id),
    routeId: j.route_id ?? null,
    routeShortName: j.route ?? null,
    tripId: j.trip_id ?? null,
    shapeId: j.shape_id ?? null,
    directionId: j.direction_id === undefined || j.direction_id === null || j.direction_id === "" ? null : Number(j.direction_id),
    headsign: j.headsign ?? null,
    tripStartTime: j.trip_start_time ?? null,
    lat: j.lat,
    lon: j.lon,
    speed: typeof j.speed === "number" ? j.speed : null,
    bearing: typeof j.direction === "number" ? j.direction : null,
    gpsTimestamp: normalizeTs(j.timestamp),
  };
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
  const t0 = Date.now();
  // Cel mult o citire la 10 s, oricine ar apela funcția.
  const { data: claimed, error: claimErr } = await supabase.rpc("claim_collector_slot", { min_interval_seconds: 10 });
  if (claimErr) return Response.json({ ok: false, error: claimErr.message }, { status: 500 });
  if (!claimed) return Response.json({ ok: true, skipped: "prea devreme (< 10 s de la ultima citire)" });

  try {
    const { data, mode } = await fetchJourneys();
    const rows = (Array.isArray(data?.journeys) ? data.journeys : []).map(mapJourney).filter(Boolean);
    const { data: inserted, error } = await supabase.rpc("ingest_positions", { rows });
    if (error) throw new Error(`salvare: ${error.message}`);
    const result = { ok: true, vehicles: rows.length, inserted, header_mode: mode, duration_ms: Date.now() - t0 };
    await supabase.from("collector_runs").insert(result);
    return Response.json(result);
  } catch (e) {
    const result = { ok: false, error: (e as Error).message.slice(0, 500), duration_ms: Date.now() - t0 };
    await supabase.from("collector_runs").insert(result);
    return Response.json(result, { status: 502 });
  }
});
