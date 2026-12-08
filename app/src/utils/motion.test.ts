// Autobuz care tace 90 s: nu trebuie să înghețe și nici să sară la revenire.
// Rulare: npx esbuild src/utils/motion.test.ts --bundle --platform=node --alias:@=./src | node
import { MotionEngine, PLAYBACK_DELAY_S } from './motion';

const assert = { ok: (c: boolean, msg: string) => { if (!c) throw new Error(msg); } };
declare const process: { env: Record<string, string | undefined> };

const e = new MotionEngine();
const coords: [number, number][] = Array.from({ length: 200 }, (_, i) => [24.55 + i * 0.0002, 46.54]); // ~15 m/punct, spre est
e.addShape('s', coords, 'r');
const v = 6; // m/s
const lonAt = (m: number) => 24.55 + m / (111320 * Math.cos((46.54 * Math.PI) / 180));
const T0 = 1_000_000_000;
const fix = (t: number) => e.update({ id: 'b', lon: lonAt(v * t), lat: 46.54, gpsTime: T0 + t * 1000, speedKmh: v * 3.6, bearing: 90, shapeId: 's', routeId: 'r' });

// poziții la 12 s, apoi pauză de 90 s (de la t=36 la t=126)
for (const t of [0, 12, 24, 36]) fix(t);
const shown: number[] = [];
let maxStep = 0, prev = NaN;
for (let ms = 0; ms <= 170_000; ms += 100) {
  const now = T0 + ms;
  const tNow = ms / 1000;
  if (tNow === 126 + 5) fix(126);            // poziția nouă ajunge cu ~5 s întârziere
  if (tNow > 131 && Math.abs(((tNow - 126) % 12)) < 1e-9) fix(tNow - 5);
  const p = e.frame(now).get('b')!;
  const m = (p.lon - 24.55) * 111320 * Math.cos((46.54 * Math.PI) / 180);
  if (!Number.isNaN(prev) && m - prev > maxStep) { maxStep = m - prev; if (process.env.DBG) console.log(tNow, m.toFixed(1), prev.toFixed(1)); }
  prev = m; shown.push(m);
}
const at = (t: number) => shown[Math.round(t * 10)];
// în pauză (afișăm cu PLAYBACK_DELAY_S în urmă): la 30 s după ultima poziție afișată tot avansează
const lastShownFix = 36 + PLAYBACK_DELAY_S;
assert.ok(at(lastShownFix + 30) - at(lastShownFix + 8) > 20, `îngheață în pauză: ${at(lastShownFix + 8)} → ${at(lastShownFix + 30)}`);
// la revenire: niciun pas de cadru (100 ms) peste 4 m (40 m/s); înainte: ~370 m într-o clipă
assert.ok(maxStep < 4, `salt prea mare la revenire: ${maxStep.toFixed(1)} m într-un cadru`);
// la final ajunge din urmă poziția reală (afișare cu întârziere de 18 s)
assert.ok(Math.abs(at(165) - v * (165 - PLAYBACK_DELAY_S)) < 60, `nu a recuperat: ${at(165)} vs ${v * (165 - PLAYBACK_DELAY_S)}`);
// tab în fundal: niciun cadru 60 s → la revenire autobuzul e direct la locul lui, fără să „alerge”
{
  const e2 = new MotionEngine();
  e2.addShape('s', coords, 'r');
  const f2 = (t: number) => e2.update({ id: 'b', lon: lonAt(v * t), lat: 46.54, gpsTime: T0 + t * 1000, speedKmh: v * 3.6, bearing: 90, shapeId: 's', routeId: 'r' });
  for (const t of [0, 12, 24]) f2(t);
  for (let ms = 0; ms <= 30_000; ms += 100) e2.frame(T0 + ms);       // vizibil până la t=30
  for (const t of [36, 48, 60, 72, 84]) f2(t);                         // date sosite cât tabul era în fundal
  const back = e2.frame(T0 + 90_000).get('b')!;                        // primul cadru după 60 s
  const m2 = (back.lon - 24.55) * 111320 * Math.cos((46.54 * Math.PI) / 180);
  const want = v * (90 - (e2.lagSeconds('b') ?? PLAYBACK_DELAY_S));
  assert.ok(Math.abs(m2 - want) < 15, `după revenire: ${m2.toFixed(0)} m, așteptat ~${want} m`);
}
// redare din buffer: autobuz care merge 8 m/s între stații la 300 m și stă 20 s în fiecare; GPS la 12 s, ajunge
// cu 3 s întârziere. Pe ecran trebuie să reproducă mișcarea reală (cu întârzierea de redare), fără să meargă înapoi
// și fără să stea pe loc cât autobuzul real (în momentul redat) merge.
{
  const truth = (t: number) => {
    const cycle = 300 / 8 + 20, k = Math.floor(t / cycle), r = t - k * cycle;
    return k * 300 + Math.min(300, r * 8);
  };
  const L = 3000, n = 400;
  const line: [number, number][] = Array.from({ length: n + 1 }, (_, i) => [lonAt((L * i) / n), 46.54]);
  const stops: [number, number, number][] = Array.from({ length: 11 }, (_, k) => [(k * 300) / L, k === 0 ? 0 : 300 / 8 + 20, 20]);
  const e3 = new MotionEngine();
  e3.addShape('p', line, 'r');
  e3.setProfile('p', stops);
  const errs: number[] = []; let back = 0, prevM = -1, still = 0, truthMoved = 0, freezes = 0;
  for (let ms = 0; ms <= 300_000; ms += 100) {
    const t = ms / 1000;
    if (t >= 3 && Math.abs((t - 3) % 12) < 1e-9)
      e3.update({ id: 'b', lon: lonAt(truth(t - 3)), lat: 46.54, gpsTime: T0 + (t - 3) * 1000, speedKmh: null, bearing: null, shapeId: 'p', routeId: 'r', receivedAt: T0 + ms });
    const q = e3.frame(T0 + ms).get('b');
    if (!q || t < 40) continue;
    const lag = e3.lagSeconds('b')!;
    const m = (q.lon - 24.55) * 111320 * Math.cos((46.54 * Math.PI) / 180);
    errs.push(Math.abs(m - truth(t - lag)));
    if (prevM >= 0 && m < prevM - 0.5) back++;
    if (prevM >= 0 && m - prevM < 0.03) { still += 0.1; truthMoved += truth(t - lag) - truth(t - lag - 0.1); }
    else { if (still >= 4 && truthMoved / still > 2) freezes++; still = 0; truthMoved = 0; }
    prevM = m;
  }
  errs.sort((x, y) => x - y);
  const med = errs[Math.floor(errs.length / 2)];
  assert.ok(back === 0, `merge înapoi (${back} cadre)`);
  assert.ok(med < 10, `nu reproduce mișcarea reală: ${med.toFixed(1)} m față de momentul redat`);
  assert.ok(freezes === 0, `stă pe loc cât autobuzul real merge (${freezes} ori)`);
  console.log(`motion.test redare: ${med.toFixed(1)} m față de mișcarea reală, întârziere ${e3.lagSeconds('b')!.toFixed(0)} s`);
}
// fără traseu (ocol): GPS la 12 s, autobuzul trebuie să meargă continuu, fără opriri de câteva secunde și fără salturi
{
  const e4 = new MotionEngine();
  let still = 0, maxStill = 0, maxJump = 0, prev: { lon: number } | null = null;
  for (let ms = 0; ms <= 200_000; ms += 100) {
    const t = ms / 1000;
    if (Math.abs(t % 12) < 1e-9) e4.update({ id: 'x', lon: lonAt(6 * t), lat: 46.54, gpsTime: T0 + ms, speedKmh: null, bearing: null, shapeId: null, routeId: null });
    const q = e4.frame(T0 + ms).get('x')!;
    if (prev && t > 30) {
      const d = (q.lon - prev.lon) * 111320 * Math.cos((46.54 * Math.PI) / 180);
      maxJump = Math.max(maxJump, d);
      still = d < 0.03 ? still + 0.1 : 0;
      maxStill = Math.max(maxStill, still);
    }
    prev = q;
  }
  assert.ok(maxStill < 1, `fără traseu: stă pe loc ${maxStill.toFixed(1)} s`);
  assert.ok(maxJump < 2, `fără traseu: salt de ${maxJump.toFixed(1)} m într-un cadru`);
}
console.log(`motion.test: ok (pas maxim ${maxStep.toFixed(1)} m/cadru)`);
