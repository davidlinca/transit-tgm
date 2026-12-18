// Arhivarea trecerilor prin stații (13 dec 2026).
// Baza de date gratuită are 500 MB, iar trecerile cresc cu ~5 MB pe zi lucrătoare.
// Zilele mai vechi de KEEP_DAYS se mută în Supabase Storage: bucket privat „archive”, NDJSON comprimat gzip, <1 MB/zi.
// Din bază se șterg abia după două verificări: fișierul descărcat înapoi e identic, iar baza are exact
// câte rânduri are fișierul (verificat în archive_passages_delete).
// Pornit în fiecare noapte de pg_cron (tgm-archive, 04:40). Răspunde 202 imediat și lucrează în fundal,
// altfel ar ține coada pg_net, pe care merge și colectarea.
// ?test=YYYY-MM-DD → aceeași zi în test/ + verificările, fără ștergere (rezultatul în archive_log, kind = 'test').
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const KEEP_DAYS = 30;        // refresh_route_profiles citește ultimele 28 de zile, ETA-ul (refresh_delay_drift) 21
const MAX_DAYS_PER_RUN = 3;  // recuperează câteva zile dacă o noapte a eșuat
const BUCKET = "archive";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

async function gzip(text: string): Promise<Uint8Array> {
  const s = new Blob([text]).stream().pipeThrough(new CompressionStream("gzip"));
  return new Uint8Array(await new Response(s).arrayBuffer());
}

async function gunzip(data: Blob): Promise<string> {
  return await new Response(data.stream().pipeThrough(new DecompressionStream("gzip"))).text();
}

async function archiveDay(day: string, test: boolean) {
  const { data, error } = await supabase.rpc("archive_passages_ndjson", { p_day: day });
  if (error) throw new Error(`citire ${day}: ${error.message}`);
  const text = (data as string | null) ?? "";
  const rows = text ? text.split("\n").length : 0;
  if (!rows) return { day, rows: 0, skipped: "nicio trecere" };

  const path = `${test ? "test/" : ""}stop_passages/${day}.ndjson.gz`;
  const gz = await gzip(text);
  const up = await supabase.storage.from(BUCKET).upload(path, gz, { contentType: "application/gzip", upsert: true });
  if (up.error) throw new Error(`încărcare ${path}: ${up.error.message}`);

  const dl = await supabase.storage.from(BUCKET).download(path);
  if (dl.error || !dl.data) throw new Error(`descărcare ${path}: ${dl.error?.message ?? "gol"}`);
  if ((await gunzip(dl.data)) !== text) throw new Error(`verificare ${path}: fișierul diferă de bază`);

  const del = await supabase.rpc("archive_passages_delete", {
    p_day: day, p_expected: rows, p_path: path, p_bytes: gz.length, p_dry: test,
  });
  if (del.error) throw new Error(`ștergere ${day}: ${del.error.message}`);
  return { day, rows, bytes: gz.length, path, deleted: del.data, test };
}

async function run(test: string | null) {
  const done: unknown[] = [];
  if (test) {
    done.push(await archiveDay(test, true));
  } else {
    for (let i = 0; i < MAX_DAYS_PER_RUN; i++) {
      const { data: day, error } = await supabase.rpc("archive_next_day", { p_keep_days: KEEP_DAYS });
      if (error) throw new Error(`ziua următoare: ${error.message}`);
      if (!day) break;
      done.push(await archiveDay(day as string, false));
    }
  }
  console.log(JSON.stringify({ archived: done }));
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
  const test = new URL(req.url).searchParams.get("test");
  if (test && !/^\d{4}-\d{2}-\d{2}$/.test(test)) return new Response("test=YYYY-MM-DD", { status: 400 });
  EdgeRuntime.waitUntil(run(test).catch((e) => console.error(String(e))));
  return new Response(JSON.stringify({ started: true, test }), {
    status: 202,
    headers: { "content-type": "application/json" },
  });
});
