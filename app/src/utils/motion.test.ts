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
  const want = v * (90 - PLAYBACK_DELAY_S);
  assert.ok(Math.abs(m2 - want) < 15, `după revenire: ${m2.toFixed(0)} m, așteptat ~${want} m`);
}
console.log(`motion.test: ok (pas maxim ${maxStep.toFixed(1)} m/cadru)`);
