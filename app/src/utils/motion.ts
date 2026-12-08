/**
 * Mișcarea autobuzelor pe hartă (v2, după analiza datelor reale):
 * 1. Poziția GPS e potrivită pe traseu (shape GTFS). Dacă vehiculul nu are traseu în date, îl căutăm
 *    printre traseele liniei lui, verificând că direcția GPS se potrivește cu sensul traseului.
 * 2. Viteza pe traseu se estimează din deplasări + viteza GPS → autobuzul merge continuu, cu o predicție
 *    limitată (nu „fuge” înainte).
 * 3. Autobuzul NU merge niciodată înapoi pe ecran: dacă GPS-ul rămâne în urma predicției (frânare, stație),
 *    autobuzul așteaptă. Doar o diferență mare (cursă nouă, eroare) mută autobuzul direct.
 * 4. Fără traseu: mișcare liniară, continuă, spre poziția nouă (nu „încetinește și se oprește”).
 * 5. (v3, 8 dec) Redare din buffer, ca la aplicațiile de transport și ride-sharing: autobuzul e afișat cu o mică
 *    întârziere, adaptivă pe vehicul (cât să avem aproape mereu următoarea poziție GPS reală: ~16–22 s la feed-ul
 *    din Târgu Mureș, unde pozițiile vin la 9–21 s). Între poziții reale merge pe o curbă monotonă (frânează
 *    înainte de opriri, accelerează după), deci tot ce se vede s-a întâmplat de fapt – fără corecții și fără salturi.
 *    Doar când GPS-ul întârzie peste buffer, continuă după profilul traseului (viteză pe porțiuni + opriri în
 *    stații) până vine poziția, apoi recuperează lin. Simulare pe curse reale (scripts/sim-motion.ts): ~3 blocări
 *    pe oră (față de 13–58 la variantele cu predicție), la ~3 m de traiectoria reală din momentul redat.
 *    ETA-urile rămân în timp real (calculate pe server), harta arată mișcarea reală cu ~20 s întârziere.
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
  lag: number; // s – cât de în urmă redăm (adaptiv, vezi LAG_*)
  lagTarget: number;
  intervals: number[]; // s între ultimele poziții GPS
  latencies: number[]; // s de la poziția GPS până a ajuns la noi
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
/** Întârzierea de redare, adaptivă pe autobuz: intervalul obișnuit dintre pozițiile lui GPS (cuantila 80%) +
 *  cât le ia să ajungă la noi + 1 s. Feed-ul din Târgu Mureș: ~12 s între poziții, ~3 s până ajung (8 dec). */
const LAG_DEFAULT_S = 16;
const LAG_MIN_S = 8;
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
  gain: 0.8,         // 1/s: cât de strâns urmărește autobuzul de pe ecran traiectoria redată (ținta e deja lină)
  gainBehind: 0.3,   // 1/s: dacă e înaintea țintei (după o predicție), încetinește treptat
  accel: 1.5,        // m/s² accelerare maximă pe ecran (ca un autobuz)
  decel: 2.5,        // m/s² frânare maximă pe ecran
  maxSpeed: 17,      // m/s (~60 km/h)
  snapM: 600,        // diferență mai mare înainte: mutăm direct
  catchupSpeed: 25,  // m/s: după o pauză lungă a GPS-ului (> 100 m de recuperat) – alunecă repede, nu sare
  lagQ: 0.8,         // cuantila intervalului dintre poziții folosită pentru întârziere
  lagMax: 22,        // s – simulare: 22 s → ~3 blocări/oră; 18 s → ~15/oră; 30 s → ~1,5/oră, dar 125 m în urmă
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

const quantile = (xs: number[], q: number) => {
  if (!xs.length) return 0;
  const a = [...xs].sort((x, y) => x - y);
  return a[Math.min(a.length - 1, Math.floor(q * a.length))];
};

/**
 * Curbă monotonă (Fritsch–Carlson) prin pozițiile reale: poziție și viteză la momentul t. Trece exact prin fiecare
 * poziție GPS, nu merge niciodată înapoi, iar viteza se schimbă continuu – autobuzul frânează înainte de o oprire
 * și accelerează după, în loc să meargă cu viteză constantă și să se oprească brusc (cum dă interpolarea liniară).
 * Aceeași metodă e folosită în cercetare pentru reconstituirea traiectoriilor de autobuz din GPS rar.
 */
export function monotoneAt(h: { t: number; along: number }[], t: number): [number, number] {
  const n = h.length;
  if (n === 1 || t <= h[0].t) return [h[0].along, 0];
  if (t >= h[n - 1].t) return [h[n - 1].along, 0];
  let k = 0;
  while (k < n - 2 && h[k + 1].t <= t) k++;
  const sec = (i: number) => (h[i + 1].along - h[i].along) / Math.max(0.001, (h[i + 1].t - h[i].t) / 1000);
  const slope = (i: number) => {
    if (i === 0) return sec(0);
    if (i === n - 1) return sec(n - 2);
    const a = sec(i - 1), b = sec(i);
    return a <= 0 || b <= 0 ? 0 : (2 * a * b) / (a + b); // medie armonică: fără depășiri, deci monoton
  };
  const hS = (h[k + 1].t - h[k].t) / 1000 || 0.001;
  const u = (t - h[k].t) / 1000 / hS;
  const y0 = h[k].along, y1 = h[k + 1].along, m0 = slope(k), m1 = slope(k + 1);
  const u2 = u * u, u3 = u2 * u;
  const val = (2 * u3 - 3 * u2 + 1) * y0 + (u3 - 2 * u2 + u) * hS * m0 + (-2 * u3 + 3 * u2) * y1 + (u3 - u2) * hS * m1;
  const der = ((6 * u2 - 6 * u) * y0 + (3 * u2 - 4 * u + 1) * hS * m0 + (-6 * u2 + 6 * u) * y1 + (3 * u2 - 2 * u) * hS * m1) / hS;
  return [val, Math.max(0, der)];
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
  receivedAt?: number; // ms – când a ajuns poziția la noi (implicit: acum); pentru întârzierea de redare adaptivă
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

  /** Cât de în urmă e redat autobuzul (s) – pentru simulare și depanare. */
  lagSeconds(id: string): number | null {
    return this.states.get(id)?.lag ?? null;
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
        lag: LAG_DEFAULT_S,
        lagTarget: LAG_DEFAULT_S,
        intervals: [],
        latencies: [Math.max(0, ((v.receivedAt ?? Date.now()) - v.gpsTime) / 1000)],
      });
      return;
    }

    const dt = Math.max(0.5, (v.gpsTime - prev.gpsTime) / 1000);
    // întârzierea de redare: cât să stăm în urmă ca să avem aproape mereu următoarea poziție reală
    prev.intervals.push(dt);
    prev.latencies.push(Math.max(0, ((v.receivedAt ?? Date.now()) - v.gpsTime) / 1000));
    if (prev.intervals.length > 10) prev.intervals.shift();
    if (prev.latencies.length > 10) prev.latencies.shift();
    prev.lagTarget = Math.max(LAG_MIN_S, Math.min(TUNING.lagMax, quantile(prev.intervals, TUNING.lagQ) + quantile(prev.latencies, 0.8) + 1));
    if (m && m.shapeId === prev.shapeId && m.proj.along >= prev.along - SNAP_BACK_M) {
      // Pe același traseu: viteza din deplasare + GPS
      const measured = Math.max(0, (m.proj.along - prev.along) / dt);
      if (m.proj.along - prev.along > 5) prev.movedAt = v.gpsTime;
      const target = gpsSpeed != null ? 0.5 * measured + 0.5 * gpsSpeed : measured;
      prev.speed = Math.min(MAX_SPEED, 0.35 * prev.speed + 0.65 * target);
      prev.along = Math.max(prev.along - 30, m.proj.along); // ignorăm micile „tremurături” înapoi ale GPS-ului
      // Autobuzul afișat e prea în urmă (ex. a stat ascuns) → îl aducem direct
      // istoricul e monoton: pe traseu autobuzul nu merge înapoi (tremuratul GPS-ului la oprire e ignorat)
      const lastH = prev.history[prev.history.length - 1];
      prev.history.push({ t: v.gpsTime, along: Math.max(lastH?.along ?? 0, m.proj.along) });
      if (prev.history.length > 10) prev.history.shift();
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
        // întârzierea se apropie lin de ținta ei (altfel timpul redat ar sări)
        s.lag += Math.max(-0.3 * dt, Math.min(0.3 * dt, s.lagTarget - s.lag));
        const tDisp = now - s.lag * 1000;
        const h = s.history;
        const prof = s.shapeId ? this.profiles.get(s.shapeId) : undefined;
        const T = TUNING;
        let target: number, vTarget: number;
        const last = h[h.length - 1];
        if (!last) { target = s.along; vTarget = 0; }
        else if (tDisp <= last.t) {
          // normal: redăm traiectoria reală dintre două poziții GPS, pe curba monotonă
          [target, vTarget] = monotoneAt(h, tDisp);
        } else {
          // bufferul s-a golit (GPS întârziat): continuăm după profil, cu oprirea în stații, până vine poziția
          const age = Math.min(MAX_PREDICT_S, (tDisp - last.t) / 1000);
          const still = Math.max(0, (last.t - s.movedAt) / 1000);
          const fb = s.speed || DEFAULT_SPEED;
          if (prof) {
            target = walkProfile(prof, last.along, age, still, fb);
            vTarget = Math.max(0, walkProfile(prof, last.along, Math.min(MAX_PREDICT_S, age + 1), still, fb) - target);
          } else {
            const tau = EXTRAPOLATE_TAU_S, sp = s.speed > 1 ? s.speed : 0, ag = Math.min(MAX_EXTRAPOLATE_S, age);
            target = last.along + sp * tau * (1 - Math.exp(-ag / tau));
            vTarget = ag < MAX_EXTRAPOLATE_S ? sp * Math.exp(-ag / tau) : 0;
          }
        }
        target = Math.min(end, target);
        const gap = target - s.shownAlong;
        if (snap || gap > T.snapM || gap < -SNAP_BACK_M) {
          s.shownAlong = target;
          s.shownSpeed = vTarget;
        } else {
          // urmărire cu viteză care se schimbă lin (accelerare / frânare limitate, ca la un autobuz)
          const cap = gap > 100 ? T.catchupSpeed : T.maxSpeed;
          const want = Math.max(0, Math.min(cap, vTarget + (gap >= 0 ? T.gain : T.gainBehind) * gap));
          s.shownSpeed += Math.max(-T.decel * dt, Math.min(T.accel * dt, want - s.shownSpeed));
          s.shownAlong = Math.min(end, s.shownAlong + Math.max(0, s.shownSpeed) * dt);
        }
        const pt = pointAt(shape, s.shownAlong);
        s.shownPos = pt.pos;
        bearing = pt.bearing;
      } else {
        // redare cu întârziere: poziția de acum `lag` secunde, interpolată între două poziții GPS reale
        const f = s.free;
        s.lag += Math.max(-0.3 * dt, Math.min(0.3 * dt, s.lagTarget - s.lag));
        const tDisp = now - s.lag * 1000;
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
