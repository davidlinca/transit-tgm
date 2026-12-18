// Potrivește traseele pe străzile din OpenStreetMap (OSRM map matching) → gtfs_shapes.display_coords.
// Rulează noaptea după importuri, câte câteva trasee pe apel (serverul public OSRM: max ~1 cerere/s).
// Bucățile care nu se potrivesc sigur (altă stradă, ocol, bucată lipsă din rețea) rămân cu traseul netezit.
// Apelul din pg_cron primește răspuns imediat (202) și lucrul continuă în fundal: o cerere lungă ținută deschisă
// blochează coada pg_net și întârzie colectarea pozițiilor (goluri de ~1,5 min observate pe 8 dec).
// ?wait=1 sau ?shape=… rulează sincron și întoarce raportul (pentru teste).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { checkChunk, chunks, join, length, resample, type Pt } from "./osrm.ts";

const OSRM = "https://router.project-osrm.org/match/v1/driving/";
const USER_AGENT = "TransitTGM-MVP/0.1 (proiect demo, Targu Mures)";
const PER_CALL = 3;
const CHUNK = 10;   // serverul public OSRM refuză cererile cu prea multe puncte (TooBig) – testat: 20 refuzat

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
let lastError: string | null = null;

async function osrmMatch(pts: Pt[]): Promise<Pt[] | null> {
  const coords = pts.map(([x, y]) => `${x.toFixed(6)},${y.toFixed(6)}`).join(";");
  const radiuses = pts.map(() => "25").join(";");
  const url = `${OSRM}${coords}?geometries=geojson&overview=full&gaps=ignore&tidy=true&radiuses=${radiuses}`;
  for (let attempt = 0; attempt < 2; attempt++) {
    let res: Response;
    try {
      res = await fetch(url, { headers: { "user-agent": USER_AGENT }, signal: AbortSignal.timeout(20_000) });
    } catch (e) { lastError = (e as Error).message; return null; }
    if (res.status === 429) { await sleep(2000); continue; }
    if (!res.ok) { lastError = `HTTP ${res.status}: ${(await res.text()).slice(0, 120)}`; return null; }
    const j = await res.json();
    if (j.code !== "Ok" || !j.matchings?.length) { lastError = `${j.code}: ${j.message ?? ""}`.slice(0, 160); return null; }
    return join(j.matchings.map((m: { geometry: { coordinates: Pt[] } }) => m.geometry.coordinates));
  }
  return null;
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
  const url = new URL(req.url);
  const only = url.searchParams.get("shape");
  const size = Number(url.searchParams.get("size")) || CHUNK;
  if (only || url.searchParams.get("wait") === "1") return run(only, size);
  EdgeRuntime.waitUntil(run(null, size).then(async (r) => console.log(await r.text())).catch((e) => console.error(e)));
  return Response.json({ ok: true, started: true }, { status: 202 });
});

async function run(only: string | null, size: number): Promise<Response> {
  lastError = null;
  let q = supabase.from("gtfs_shapes").select("shape_id,display_coords,smooth_coords").order("shape_id").limit(PER_CALL);
  q = only ? q.eq("shape_id", only) : q.is("matched_at", null);
  const { data: shapes, error } = await q;
  if (error) return Response.json({ ok: false, error: error.message }, { status: 500 });

  const report = [];
  for (const s of shapes ?? []) {
    const base: Pt[] = s.smooth_coords ?? s.display_coords;   // traseul netezit (fără zig-zag-urile spre stații)
    const parts: Pt[][] = [];
    let okChunks = 0, total = 0;
    const checks = [];
    for (const chunk of chunks(resample(base, 40), size)) {
      total++;
      const matched = await osrmMatch(chunk);
      await sleep(1100);
      const c = matched ? checkChunk(chunk, matched) : { ok: false, pointDev: -1, matchDev: -1, lenRatio: 0 };
      checks.push(c);
      if (matched && c.ok) { parts.push(matched); okChunks++; }
      else parts.push(chunk);                                   // rămâne traseul netezit pe bucata asta
    }
    const coords = join(parts).map(([x, y]) => [Math.round(x * 1e6) / 1e6, Math.round(y * 1e6) / 1e6]);
    const source = okChunks === total ? "osrm" : okChunks > 0 ? "osrm_partial" : "netezit";
    const { error: upErr } = await supabase.from("gtfs_shapes").update({
      smooth_coords: base,
      display_coords: coords,
      display_source: source,
      match_quality: { chunks: total, matched: okChunks, checks, length_m: Math.round(length(coords as Pt[])) },
      matched_at: new Date().toISOString(),
    }).eq("shape_id", s.shape_id);
    if (upErr) return Response.json({ ok: false, error: upErr.message, report }, { status: 500 });
    report.push({ shape: s.shape_id, source, chunks: total, matched: okChunks });
  }
  const { count } = await supabase.from("gtfs_shapes").select("shape_id", { count: "exact", head: true }).is("matched_at", null);
  return Response.json({ ok: true, size, done: report, remaining: count, lastError });
}
