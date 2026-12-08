// Simulare a mișcării pe hartă cu poziții GPS reale (8 dec): cum arată autobuzul pentru cineva care se uită.
// Rulare: npx esbuild scripts/sim-motion.ts --bundle --platform=node --alias:@=./src | node -  [--grid]
// Măsoară: eroarea față de poziția reală, „blocări” (autobuzul stă pe ecran ≥ 4 s deși în realitate merge)
// și „țâșniri” (pe ecran merge cu > 15 m/s ≈ 54 km/h sau accelerează mai tare de 2,5 m/s²).
import { MotionEngine, TUNING } from '../src/utils/motion';
import data from './sim-data.json';
declare const process: { argv: string[] };

type Trip = { trip_id: string; len: number; stops: [number, number, number][]; fixes: [number, number, number][] };
const LAT = 46.54, K = 111320 * Math.cos((LAT * Math.PI) / 180);
const lonAt = (m: number) => 24.5 + m / K;
const T0 = 1_000_000_000;

export function simulate(trips: Trip[], withProfile: boolean, latencyS = 1) {
  const errs: number[] = [], errsDisp: number[] = [], lags: number[] = [];
  let freezes = 0, surgeS = 0, hardAccel = 0, totalS = 0;
  for (const tr of trips) {
    const e = new MotionEngine();
    const n = Math.ceil(tr.len / 20);
    e.addShape('s', Array.from({ length: n + 1 }, (_, i) => [lonAt((tr.len * i) / n), LAT] as [number, number]), 'r');
    if (withProfile) e.setProfile('s', tr.stops);
    const fx = tr.fixes;
    const truth = (t: number) => {
      if (t <= fx[0][0]) return fx[0][2];
      for (let i = 1; i < fx.length; i++) if (fx[i][0] >= t) {
        const [t0, , a0] = fx[i - 1], [t1, , a1] = fx[i];
        return a0 + ((a1 - a0) * (t - t0)) / (t1 - t0 || 1);
      }
      return fx[fx.length - 1][2];
    };
    let inSurge = false;
    let next = 0, prevM = NaN, prevV = 0, stillFor = 0, truthMoved = 0, inFreeze = false;
    const start = fx[0][1] + latencyS, end = fx[fx.length - 1][0];
    for (let t = start; t <= end; t += 0.1) {
      while (next < fx.length && fx[next][1] + latencyS <= t + 1e-9) {
        const [tg, , a] = fx[next++];
        e.update({ id: 'b', lon: lonAt(a), lat: LAT, gpsTime: T0 + tg * 1000, speedKmh: null, bearing: null, shapeId: 's', routeId: 'r',
                   receivedAt: T0 + (fx[next - 1][1] + latencyS) * 1000 });
      }
      const q = e.frame(T0 + t * 1000).get('b');
      if (!q) continue;
      const m = (q.lon - 24.5) * K;
      if (t > start + 20) {
        const lag = e.lagSeconds('b') ?? 0;
        errs.push(Math.abs(m - truth(t)));
        errsDisp.push(Math.abs(m - truth(t - lag)));
        lags.push(lag);
        totalS += 0.1;
        if (!Number.isNaN(prevM)) {
          const v = (m - prevM) / 0.1;
          if (v > 15) surgeS += 0.1;
          const acc = (v - prevV) / 0.1;
          if (acc > 2.5 && !inSurge) { hardAccel++; inSurge = true; } else if (acc <= 2.5) inSurge = false;
          // blocare: pe ecran stă (< 0,3 m/s), în realitate merge (> 2 m/s în medie)
          // blocare = pe ecran stă, iar autobuzul real, în momentul redat (t − întârziere), merge
          const lagNow = e.lagSeconds('b') ?? 0;
          if (v < 0.3) { stillFor += 0.1; truthMoved += Math.max(0, truth(t - lagNow) - truth(t - lagNow - 0.1)); }
          else { if (inFreeze) inFreeze = false; stillFor = 0; truthMoved = 0; }
          if (!inFreeze && stillFor >= 4 && truthMoved / stillFor > 2) { freezes++; inFreeze = true; }
          prevV = v;
        }
      }
      prevM = m;
    }
  }
  errs.sort((a, b) => a - b);
  errsDisp.sort((a, b) => a - b);
  lags.sort((a, b) => a - b);
  const h = totalS / 3600;
  return {
    intarziere_mediana_s: +lags[Math.floor(lags.length / 2)].toFixed(1),
    fata_de_realitate_in_momentul_redat_m: Math.round(errsDisp[Math.floor(errsDisp.length / 2)]),
    eroare_mediana_m: Math.round(errs[Math.floor(errs.length / 2)]),
    eroare_p90_m: Math.round(errs[Math.floor(errs.length * 0.9)]),
    blocari_pe_ora: +(freezes / h).toFixed(1),
    secunde_peste_54kmh_pe_ora: Math.round(surgeS / h),
    accelerari_bruste_pe_ora: Math.round(hardAccel / h),
  };
}

const trips = data as Trip[];
console.log('redare din buffer, fără profil:', simulate(trips, false));
console.log('redare din buffer + profil când lipsește GPS-ul:', simulate(trips, true));
if (process.argv.includes('--lag')) {
  for (const lagQ of [0.5, 0.65, 0.8]) for (const lagMax of [14, 18, 22, 30]) {
    Object.assign(TUNING, { lagQ, lagMax });
    console.log(JSON.stringify({ lagQ, lagMax }), JSON.stringify(simulate(trips, true)));
  }
}
if (process.argv.includes('--grid')) {
  for (const gain of [0.5, 0.8, 1.5]) for (const accel of [1.2, 1.5, 2.5]) for (const decel of [2.5, 4]) {
    Object.assign(TUNING, { gain, accel, decel });
    console.log(JSON.stringify({ gain, accel, decel }), JSON.stringify(simulate(trips, true)));
  }
}
