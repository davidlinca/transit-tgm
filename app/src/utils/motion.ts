/**
 * Mișcarea autobuzelor pe hartă (v2, după analiza datelor reale):
 * 1. Poziția GPS e potrivită pe traseu (shape GTFS). Dacă vehiculul nu are traseu în date, îl căutăm
 *    printre traseele liniei lui, verificând că direcția GPS se potrivește cu sensul traseului.
 * 2. Viteza pe traseu se estimează din deplasări + viteza GPS → autobuzul merge continuu, cu o predicție
 *    limitată (nu „fuge” înainte).
 * 3. Autobuzul NU merge niciodată înapoi pe ecran: dacă GPS-ul rămâne în urma predicției (frânare, stație),
 *    autobuzul așteaptă. Doar o diferență mare (cursă nouă, eroare) mută autobuzul direct.
 * 4. Fără traseu: mișcare liniară, continuă, spre poziția nouă (nu „încetinește și se oprește”).
 * 5. Cu profilul traseului (motion_profiles): autobuzul e afișat ACUM, nu cu 18 s în urmă – merge după viteza
 *    obișnuită pe fiecare porțiune și stă în stații cât stă de obicei; fiecare poziție GPS nouă îl corectează.
 *    Test pe date istorice (8 dec): la 10 s după ultimul GPS e în medie la 24 m de poziția reală (față de 71 m
 *    cât e în urmă redarea cu întârziere), iar într-o pauză GPS de 60 s la 76 m (față de 183 m).
 *    Fără profil pentru traseu → redarea cu întârziere de mai jos.
 * Aceeași logică e inclusă (compilată) în web/index.html.
 */

type LonLat = [number, number];

interface Shape {
  coords: LonLat[];
  cum: number[];
  kx: number;
  ky: number;
  routeId: string | null;
}

interface Proj {
  along: number;
  offset: number;
  segBearing: number;
}

/** Profilul unui traseu, pe geometria afișată: opririle (m de la început), viteza pe porțiunea care se termină
 *  la fiecare oprire și cât stă autobuzul acolo. */
interface Profile {
  at: number[];
  speed: number[]; // m/s pe porțiunea (at[k-1], at[k]]; 0 = necunoscut
  dwell: number[]; // s
}

interface State {
  shapeId: string | null;
  routeId: string | null;
  along: number; // ultima poziție GPS pe traseu (m)
  gpsTime: number;
  speed: number; // m/s
  shownAlong: number;
  shownSpeed: number; // m/s pe ecran (modul cu profil: viteza se schimbă lin, ca la un autobuz real)
  shownPos: LonLat;
  shownBearing: number;
  history: { t: number; along: number }[]; // pozițiile GPS recente pe traseu
  movedAt: number; // ora GPS a ultimei deplasări > 5 m (pentru cât a stat deja în stație)
  // fără traseu: mișcare liniară
  target: LonLat;
  vel: [number, number]; // grade/s
  free: { t: number; pos: LonLat }[]; // fără traseu: pozițiile GPS recente, pentru redarea cu întârziere
}

/**
 * Redare cu întârziere fixă: afișăm unde era autobuzul acum PLAYBACK_DELAY_S secunde, interpolând pe traseu
 * între două poziții GPS reale. Așa mișcarea e continuă și reproduce exact opririle și pornirile reale.
 * Măsurat: GPS nou la 10–20 s, ajunge la noi după ~4–7 s → 18 s acoperă aproape toate cazurile.
 * Dacă datele întârzie (unele autobuze tac 80–240 s, 8 dec), autobuzul nu îngheață: continuă cu viteza
 * estimată, care scade treptat (constanta EXTRAPOLATE_TAU_S), până la MAX_EXTRAPOLATE_S. La 6 m/s înseamnă
 * cel mult ~90 m – nu trece mult de o stație unde poate a oprit. Când vine poziția nouă, recuperează lin
 * distanța rămasă, cu cel mult CATCHUP_MAX_MPS, nu dintr-o dată.
 */
export const PLAYBACK_DELAY_S = 18;
const MAX_EXTRAPOLATE_S = 60;
const EXTRAPOLATE_TAU_S = 15;
const FOLLOW_RATE = 6;    // 1/s – urmărirea normală a țintei
const CATCHUP_MAX_MPS = 35; // recuperarea nu e mai rapidă de atât (~125 km/h pe ecran, dar continuă)
const SNAP_AFTER_PAUSE_MS = 3000; // cadre oprite mai mult de atât = pagina n-a fost vizibilă
const TELEPORT_M = 1200;  // peste atât înainte: altă poziție, nu recuperare → mutăm direct
const MAX_SPEED = 20; // m/s
const MAX_OFF_ROUTE_M = 45;
const MAX_HEADING_DIFF = 75; // grade
const SNAP_BACK_M = 120; // peste atât în urmă → mutăm direct (cursă nouă / eroare)
const MAX_PREDICT_S = 120; // mai mult de atât fără GPS: nu mai ghicim, autobuzul așteaptă (și apare șters)
const DEFAULT_SPEED = 6; // m/s, pe porțiunile fără profil

/**
 * Cum urmărește autobuzul de pe ecran ținta prezisă (modul cu profil). Alese prin simulare pe poziții GPS reale
 * (scripts/sim-motion.ts, 3 curse reale, ~1,5 h): urmărirea „direct la țintă” dădea ~58 de blocări pe oră (autobuzul
 * stă pe ecran deși merge) și ~170 s/oră de „țâșniri” peste 54 km/h, pentru că fiecare GPS nou mută ținta cu zeci de
 * metri. Acum viteza de pe ecran se schimbă lin (accelerare/frânare limitate, ca la un autobuz) și diferența se
 * recuperează treptat: ~13 blocări pe oră, 0 s peste 54 km/h; eroare mediană 54 m (redarea cu 18 s întârziere: 87 m).
 */
export const TUNING = {
  gain: 0.15,        // 1/s: cât de repede se închide diferența când ținta e înainte (≈ 7 s)
  gainBehind: 0.05,  // 1/s: când autobuzul de pe ecran e înaintea țintei – încetinește, nu se oprește brusc
  accel: 1.2,        // m/s² accelerare maximă pe ecran (ca un autobuz)
  decel: 1.2,        // m/s² frânare maximă pe ecran
  maxSpeed: 14,      // m/s (~50 km/h): recuperarea nu mai „țâșnește”
  snapM: 250,        // diferență mai mare: mutăm direct (după o pauză lungă a GPS-ului)
  confidentS: 15,    // după atâtea secunde fără GPS, predicția poate înainta mai prudent…
  lateFactor: 1,     // … cu acest factor (1 = nu; simularea n-a arătat un câștig)
};

const angleDiff = (a: number, b: number) => Math.abs(((((a - b) % 360) + 540) % 360) - 180);

export function buildShape(coords: LonLat[], routeId: string | null = null): Shape {
  const lat0 = coords[Math.floor(coords.length / 2)]?.[1] ?? 46.54;
  const ky = 111_320;
  const kx = 111_320 * Math.cos((lat0 * Math.PI) / 180);
  const cum = [0];
  for (let i = 1; i < coords.length; i++) {
    cum.push(cum[i - 1] + Math.hypot((coords[i][0] - coords[i - 1][0]) * kx, (coords[i][1] - coords[i - 1][1]) * ky));
  }
  return { coords, cum, kx, ky, routeId };
}

function project(s: Shape, p: LonLat, minAlong = 0): Proj | null {
  let best: Proj | null = null;
  for (let i = 0; i < s.coords.length - 1; i++) {
    if (s.cum[i + 1] < minAlong) continue;
    const ax = s.coords[i][0] * s.kx, ay = s.coords[i][1] * s.ky;
    const dx = s.coords[i + 1][0] * s.kx - ax, dy = s.coords[i + 1][1] * s.ky - ay;
    const px = p[0] * s.kx, py = p[1] * s.ky;
    const len2 = dx * dx + dy * dy;
    if (len2 === 0) continue;
    const t = Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / len2));
    const offset = Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
    if (!best || offset < best.offset) {
      best = { along: s.cum[i] + t * Math.sqrt(len2), offset, segBearing: ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360 };
    }
  }
  return best;
}

function pointAt(s: Shape, along: number): { pos: LonLat; bearing: number } {
  const n = s.coords.length;
  const a = Math.max(0, Math.min(along, s.cum[n - 1]));
  let i = 0;
  while (i < n - 2 && s.cum[i + 1] < a) i++;
  const seg = s.cum[i + 1] - s.cum[i] || 1;
  const t = (a - s.cum[i]) / seg;
  const [x1, y1] = s.coords[i], [x2, y2] = s.coords[i + 1];
  const bearing = (Math.atan2((x2 - x1) * s.kx, (y2 - y1) * s.ky) * 180) / Math.PI;
  return { pos: [x1 + t * (x2 - x1), y1 + t * (y2 - y1)], bearing: (bearing + 360) % 360 };
}

/** Mers după profil: de la `a0`, `h` secunde înainte. Dacă e chiar în stație (≤ 15 m înainte, ≤ 5 m după),
 *  oprirea se scurtează cu cât a stat deja (`stillS`). */
export function walkProfile(p: Profile, a0: number, h: number, stillS: number, fallbackSpeed: number): number {
  let pos = a0, r = h, first = true;
  for (let k = 1; k < p.at.length; k++) {
    if (p.at[k] <= a0 - 15) continue;
    if (first && a0 > p.at[k] + 5) { first = false; continue; } // a plecat deja din stația asta
    const spd = p.speed[k] > 0 ? p.speed[k] : Math.max(fallbackSpeed, 3);
    if (pos < p.at[k]) {
      const tTo = (p.at[k] - pos) / spd;
      if (r <= tTo) return pos + spd * r;
      r -= tTo;
      pos = p.at[k];
    }
    let dw = p.dwell[k];
    if (first && a0 >= p.at[k] - 15) dw = Math.max(0, dw - stillS);
    first = false;
    if (r <= dw) return pos;
    r -= dw;
  }
  return pos;
}

const metersBetween = (a: LonLat, b: LonLat) =>
  Math.hypot((b[0] - a[0]) * 111_320 * Math.cos((a[1] * Math.PI) / 180), (b[1] - a[1]) * 111_320);

export interface MotionInput {
  id: string;
  lon: number;
  lat: number;
  gpsTime: number; // ms
  speedKmh: number | null;
  bearing: number | null;
  shapeId: string | null;
  routeId?: string | null;
}

export class MotionEngine {
  private states = new Map<string, State>();
  private shapes = new Map<string, Shape>();
  private byRoute = new Map<string, string[]>();
  private profiles = new Map<string, Profile>();
  private last = Date.now();
  private snapNext = false;

  /** Următorul cadru mută autobuzele direct la poziția corectă, fără animație de recuperare.
   *  Pentru revenirea în pagină / aplicație: utilizatorul n-a văzut drumul, nu are rost să-l „recupereze” sub ochii lui. */
  resync() {
    this.snapNext = true;
  }

  hasShape(id: string) {
    return this.shapes.has(id);
  }

  addShape(id: string, coords: LonLat[], routeId: string | null = null) {
    if (coords.length < 2) return;
    this.shapes.set(id, buildShape(coords, routeId));
    if (routeId) {
      const list = this.byRoute.get(routeId) ?? [];
      if (!list.includes(id)) list.push(id);
      this.byRoute.set(routeId, list);
    }
  }

  /** Profilul de mers al unui traseu (din motion_profiles): [fracțiune din lungime, plecare→plecare s, oprire s]
   *  pentru fiecare oprire, în ordine. Fracțiunea îl potrivește pe geometria afișată (aliniată pe străzi). */
  setProfile(shapeId: string, stops: [number, number, number][]) {
    const shape = this.shapes.get(shapeId);
    if (!shape || stops.length < 2) return;
    const end = shape.cum[shape.cum.length - 1];
    const at = stops.map(([f]) => f * end);
    const speed = stops.map(([, run, dwell], k) => {
      if (k === 0 || run <= 0) return 0;
      const len = at[k] - at[k - 1];
      return len > 0 ? Math.min(MAX_SPEED, len / Math.max(5, run - dwell)) : 0;
    });
    this.profiles.set(shapeId, { at, speed, dwell: stops.map(([, , d]) => d) });
  }

  /** Poziția afișată acum (pentru „du-mă la autobuz”). */
  position(id: string): LonLat | null {
    return this.states.get(id)?.shownPos ?? null;
  }

  /** Alege traseul și poziția pe traseu pentru o poziție GPS. */
  private match(v: MotionInput, prev: State | undefined): { shapeId: string; proj: Proj } | null {
    const p: LonLat = [v.lon, v.lat];
    const candidates = new Set<string>();
    if (v.shapeId && this.shapes.has(v.shapeId)) candidates.add(v.shapeId);
    else {
      if (prev?.shapeId && (!v.routeId || prev.routeId === v.routeId)) candidates.add(prev.shapeId);
      for (const id of (v.routeId && this.byRoute.get(v.routeId)) || []) candidates.add(id);
    }
    const moving = (v.speedKmh ?? 0) > 8;
    let best: { shapeId: string; proj: Proj; score: number } | null = null;
    for (const id of candidates) {
      const s = this.shapes.get(id)!;
      const same = prev?.shapeId === id;
      let proj = same ? project(s, p, Math.max(0, prev!.along - 60)) : null;
      if (!proj || proj.offset > MAX_OFF_ROUTE_M) proj = project(s, p);
      if (!proj || proj.offset > MAX_OFF_ROUTE_M) continue;
      // Direcția GPS trebuie să se potrivească cu sensul traseului (dus vs întors pe aceeași stradă)
      if (moving && v.bearing != null && angleDiff(v.bearing, proj.segBearing) > MAX_HEADING_DIFF) continue;
      const score = proj.offset - (same ? 15 : 0) - (id === v.shapeId ? 20 : 0);
      if (!best || score < best.score) best = { shapeId: id, proj, score };
    }
    return best;
  }

  update(v: MotionInput) {
    const prev = this.states.get(v.id);
    if (prev && v.gpsTime <= prev.gpsTime) return;
    const p: LonLat = [v.lon, v.lat];
    const m = this.match(v, prev);
    const gpsSpeed = v.speedKmh != null ? Math.min(MAX_SPEED, v.speedKmh / 3.6) : null;

    if (!prev) {
      const pt = m ? pointAt(this.shapes.get(m.shapeId)!, m.proj.along) : null;
      this.states.set(v.id, {
        shapeId: m?.shapeId ?? null,
        routeId: v.routeId ?? null,
        along: m?.proj.along ?? 0,
        gpsTime: v.gpsTime,
        speed: gpsSpeed ?? 0,
        shownAlong: m?.proj.along ?? 0,
        shownSpeed: 0,
        shownPos: pt?.pos ?? p,
        shownBearing: pt?.bearing ?? v.bearing ?? 0,
        target: p,
        vel: [0, 0],
        free: m ? [] : [{ t: v.gpsTime, pos: p }],
        history: m ? [{ t: v.gpsTime, along: m.proj.along }] : [],
        movedAt: v.gpsTime,
      });
      return;
    }

    const dt = Math.max(0.5, (v.gpsTime - prev.gpsTime) / 1000);
    if (m && m.shapeId === prev.shapeId && m.proj.along >= prev.along - SNAP_BACK_M) {
      // Pe același traseu: viteza din deplasare + GPS
      const measured = Math.max(0, (m.proj.along - prev.along) / dt);
      if (m.proj.along - prev.along > 5) prev.movedAt = v.gpsTime;
      const target = gpsSpeed != null ? 0.5 * measured + 0.5 * gpsSpeed : measured;
      prev.speed = Math.min(MAX_SPEED, 0.35 * prev.speed + 0.65 * target);
      prev.along = Math.max(prev.along - 30, m.proj.along); // ignorăm micile „tremurături” înapoi ale GPS-ului
      // Autobuzul afișat e prea în urmă (ex. a stat ascuns) → îl aducem direct
      prev.history.push({ t: v.gpsTime, along: prev.along });
      if (prev.history.length > 6) prev.history.shift();
    } else if (m) {
      // Traseu nou sau cursă nouă (capăt de linie) → mutăm direct, fără să „alunece” înapoi pe tot traseul
      const pt = pointAt(this.shapes.get(m.shapeId)!, m.proj.along);
      Object.assign(prev, { shapeId: m.shapeId, along: m.proj.along, shownAlong: m.proj.along, shownPos: pt.pos, speed: gpsSpeed ?? 0,
        history: [{ t: v.gpsTime, along: m.proj.along }], movedAt: v.gpsTime });
    } else {
      // Fără traseu (ocol, linie greșită în feed): redare cu întârziere între pozițiile GPS reale, ca autobuzul
      // să meargă continuu. Înainte mergea ~14 s spre poziția nouă și apoi stătea până la următoarea → „blocat,
      // apoi țâșnește” (MS123 pe linia 42, 8 dec, la ~100 m de traseul oficial).
      if (prev.shapeId) prev.free = [];
      prev.shapeId = null;
      prev.history = [];
      const lastFree = prev.free[prev.free.length - 1];
      // Oprit: ignorăm „tremuratul” GPS-ului (altfel autobuzul ar merge câțiva metri înapoi)
      const pos: LonLat = lastFree && (gpsSpeed ?? 0) < 1 && metersBetween(lastFree.pos, p) < 15 ? lastFree.pos : p;
      if (!lastFree || metersBetween(prev.shownPos, p) > 600) prev.shownPos = p;
      prev.free.push({ t: v.gpsTime, pos });
      if (prev.free.length > 8) prev.free.shift();
    }
    prev.routeId = v.routeId ?? prev.routeId;
    prev.gpsTime = v.gpsTime;
    prev.target = p;
  }

  remove(id: string) {
    this.states.delete(id);
  }
  ids() {
    return [...this.states.keys()];
  }

  /** Avansează animația și întoarce pozițiile de afișat. */
  frame(now = Date.now()): Map<string, { lon: number; lat: number; bearing: number }> {
    // Pauză lungă între cadre (tab în fundal, ecran blocat, laptop adormit): browserul oprește animația.
    // La revenire mutăm direct, altfel autobuzele ar alerga zeci de secunde să-și recupereze poziția.
    const snap = this.snapNext || now - this.last > SNAP_AFTER_PAUSE_MS;
    this.snapNext = false;
    const dt = Math.min(0.5, Math.max(0, (now - this.last) / 1000));
    this.last = now;
    const out = new Map<string, { lon: number; lat: number; bearing: number }>();
    for (const [id, s] of this.states) {
      let bearing = s.shownBearing;
      const shape = s.shapeId ? this.shapes.get(s.shapeId) : undefined;
      if (shape) {
        const end = shape.cum[shape.cum.length - 1];
        const tDisp = now - PLAYBACK_DELAY_S * 1000;
        const h = s.history;
        const prof = s.shapeId ? this.profiles.get(s.shapeId) : undefined;
        let target: number;
        if (prof && h.length) {
          // predicție: de la ultima poziție GPS, cât ar fi mers de atunci după profil
          const last = h[h.length - 1];
          const age = Math.min(MAX_PREDICT_S, Math.max(0, (now - last.t) / 1000));
          const still = Math.max(0, (last.t - s.movedAt) / 1000);
          const T = TUNING;
          // după confidentS fără GPS, timpul „prezis” curge mai încet: autobuzul poate fi la semafor sau în trafic
          const eff = (a: number) => (a <= T.confidentS ? a : T.confidentS + (a - T.confidentS) * T.lateFactor);
          const fb = s.speed || DEFAULT_SPEED;
          target = Math.min(end, walkProfile(prof, last.along, eff(age), still, fb));
          const vTarget = Math.max(0, Math.min(end, walkProfile(prof, last.along, eff(age + 1), still, fb)) - target);
          const gap = target - s.shownAlong;
          if (snap || Math.abs(gap) > T.snapM) {
            s.shownAlong = target;
            s.shownSpeed = vTarget;
          } else {
            const want = Math.max(0, Math.min(T.maxSpeed, vTarget + (gap >= 0 ? T.gain : T.gainBehind) * gap));
            const dv = want - s.shownSpeed;
            s.shownSpeed += Math.max(-T.decel * dt, Math.min(T.accel * dt, dv));
            s.shownAlong = Math.min(end, s.shownAlong + Math.max(0, s.shownSpeed) * dt);
          }
          const pt = pointAt(shape, s.shownAlong);
          s.shownPos = pt.pos;
          bearing = pt.bearing;
          const delta = ((((bearing - s.shownBearing) % 360) + 540) % 360) - 180;
          s.shownBearing = (s.shownBearing + delta * Math.min(1, dt * 4) + 360) % 360;
          out.set(id, { lon: s.shownPos[0], lat: s.shownPos[1], bearing: s.shownBearing });
          continue;
        } else if (!h.length || tDisp <= h[0].t) target = h[0]?.along ?? s.along;
        else if (tDisp >= h[h.length - 1].t) {
          const extra = Math.min(MAX_EXTRAPOLATE_S, (tDisp - h[h.length - 1].t) / 1000);
          // viteză care scade exponențial: distanța = v·τ·(1 − e^(−t/τ))
          const dist = s.speed > 1 ? s.speed * EXTRAPOLATE_TAU_S * (1 - Math.exp(-extra / EXTRAPOLATE_TAU_S)) : 0;
          target = Math.min(end, h[h.length - 1].along + dist);
        } else {
          let k = 0;
          while (k < h.length - 2 && h[k + 1].t <= tDisp) k++;
          const f = (tDisp - h[k].t) / (h[k + 1].t - h[k].t || 1);
          target = h[k].along + f * (h[k + 1].along - h[k].along);
        }
        const gap = target - s.shownAlong;
        if (snap || gap < -SNAP_BACK_M || gap > TELEPORT_M) s.shownAlong = target; // eroare mare / prea în urmă: mutăm direct
        else if (gap > 0) {
          // urmărește lin ținta, dar niciodată mai repede de CATCHUP_MAX_MPS: după o pauză lungă a GPS-ului
          // autobuzul recuperează vizibil, nu „sare”
          s.shownAlong += Math.min(gap, gap * Math.min(1, dt * FOLLOW_RATE), CATCHUP_MAX_MPS * dt);
        }
        // gap ≤ 0: nu mergem înapoi, așteptăm
        const pt = pointAt(shape, s.shownAlong);
        s.shownPos = pt.pos;
        bearing = pt.bearing;
      } else {
        // redare cu întârziere: poziția de acum PLAYBACK_DELAY_S, interpolată între două poziții GPS reale
        const f = s.free;
        const tDisp = now - PLAYBACK_DELAY_S * 1000;
        let want: LonLat = s.target;
        if (f.length) {
          if (tDisp <= f[0].t) want = f[0].pos;
          else if (tDisp >= f[f.length - 1].t) want = f[f.length - 1].pos;
          else {
            let k = 0;
            while (k < f.length - 2 && f[k + 1].t <= tDisp) k++;
            const u = (tDisp - f[k].t) / (f[k + 1].t - f[k].t || 1);
            want = [f[k].pos[0] + u * (f[k + 1].pos[0] - f[k].pos[0]), f[k].pos[1] + u * (f[k + 1].pos[1] - f[k].pos[1])];
          }
        }
        const prevPos = s.shownPos;
        if (snap) s.shownPos = want;
        else {
          // urmărire lină (ținta e deja continuă; asta netezește doar trecerea de pe traseu în afara lui)
          const d = metersBetween(prevPos, want);
          const step = Math.min(1, dt * FOLLOW_RATE, d > 0 ? (CATCHUP_MAX_MPS * dt) / d : 1);
          s.shownPos = [prevPos[0] + (want[0] - prevPos[0]) * step, prevPos[1] + (want[1] - prevPos[1]) * step];
        }
        const mx = (s.shownPos[0] - prevPos[0]) * Math.cos((s.shownPos[1] * Math.PI) / 180), my = s.shownPos[1] - prevPos[1];
        if (Math.hypot(mx, my) * 111_320 > 0.05) bearing = ((Math.atan2(mx, my) * 180) / Math.PI + 360) % 360;
      }
      // rotire lină, pe drumul cel mai scurt
      const delta = ((((bearing - s.shownBearing) % 360) + 540) % 360) - 180;
      s.shownBearing = (s.shownBearing + delta * Math.min(1, dt * 4) + 360) % 360;
      out.set(id, { lon: s.shownPos[0], lat: s.shownPos[1], bearing: s.shownBearing });
    }
    return out;
  }
}
