// Logica pură de potrivire (fără rețea / bază de date) – testată separat în test.ts.
export type Pt = [number, number];

// Praguri (metri). Alese pentru stații urbane: platformele sunt la 3–20 m de axa drumului.
export const SEARCH_RADIUS_M = 130;   // cât de departe de stația GTFS căutăm
export const MAX_ALONG_DIFF_M = 110;  // cât de departe pe traseu poate fi platforma față de stația GTFS
export const MIN_SIDE_M = 1.5;        // sub atât, punctul e pe axa drumului → nu putem spune partea
export const MAX_SIDE_M = 35;         // peste atât, nu mai e lângă drumul autobuzului
export const MIN_NAME_SCORE = 0.35;   // sub atât, numele nu se potrivesc
export const HIGH_NAME_SCORE = 0.6;   // de la atât (și aproape pe traseu) → încredere ridicată
export const HIGH_ALONG_DIFF_M = 60;

// ---------- Nume: normalizare și asemănare ----------
export const GENERIC = new Set(["statia", "statie", "str", "strada", "bd", "bdul", "bulevardul", "b", "dul", "nr", "colt", "cu"]);
export function normName(s: string | null | undefined): string[] {
  return (s ?? "")
    .toLowerCase()
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[^a-z0-9]+/g, " ")
    .split(" ")
    .filter((w) => w && !GENERIC.has(w));
}
function bigrams(s: string) {
  const out = new Map<string, number>();
  for (let i = 0; i < s.length - 1; i++) out.set(s.slice(i, i + 2), (out.get(s.slice(i, i + 2)) ?? 0) + 1);
  return out;
}
/** 0–1: Dice pe bigrame + bonus când toate cuvintele unui nume apar în celălalt. */
export function nameScore(a: string | null, b: string | null): number {
  const ta = normName(a), tb = normName(b);
  if (!ta.length || !tb.length) return 0;
  const sa = ta.join(""), sb = tb.join("");
  if (sa === sb) return 1;
  const ba = bigrams(sa), bb = bigrams(sb);
  let inter = 0;
  for (const [k, v] of ba) inter += Math.min(v, bb.get(k) ?? 0);
  const dice = (2 * inter) / Math.max(1, sa.length - 1 + sb.length - 1);
  const setA = new Set(ta), setB = new Set(tb);
  const contained = [...setA].every((w) => setB.has(w)) || [...setB].every((w) => setA.has(w));
  return Math.min(1, contained ? Math.max(dice, 0.85) : dice);
}

// ---------- Geometrie pe traseu ----------
export interface Shape { id: string; coords: Pt[]; cum: number[]; kx: number; ky: number; routeId: string | null }
export function buildShape(id: string, coords: Pt[], routeId: string | null): Shape {
  const lat0 = coords[Math.floor(coords.length / 2)][1];
  const ky = 111_320, kx = 111_320 * Math.cos((lat0 * Math.PI) / 180);
  const cum = [0];
  for (let i = 1; i < coords.length; i++) cum.push(cum[i - 1] + Math.hypot((coords[i][0] - coords[i - 1][0]) * kx, (coords[i][1] - coords[i - 1][1]) * ky));
  return { id, coords, cum, kx, ky, routeId };
}
/** Proiecție în fereastra [from, to] de-a lungul traseului; offset cu semn (+ dreapta sensului de mers). */
export function projectSigned(s: Shape, p: Pt, from: number, to: number) {
  let best: { along: number; offset: number; bearing: number } | null = null;
  for (let i = 0; i < s.coords.length - 1; i++) {
    if (s.cum[i + 1] < from || s.cum[i] > to) continue;
    const ax = s.coords[i][0] * s.kx, ay = s.coords[i][1] * s.ky;
    const dx = s.coords[i + 1][0] * s.kx - ax, dy = s.coords[i + 1][1] * s.ky - ay;
    const len = Math.hypot(dx, dy);
    if (!len) continue;
    const px = p[0] * s.kx - ax, py = p[1] * s.ky - ay;
    const t = Math.max(0, Math.min(1, (px * dx + py * dy) / (len * len)));
    const dist = Math.hypot(px - t * dx, py - t * dy);
    if (!best || dist < Math.abs(best.offset)) {
      const cross = dx * py - dy * px; // > 0 → stânga
      best = { along: s.cum[i] + t * len, offset: cross > 0 ? -dist : dist, bearing: ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360 };
    }
  }
  return best;
}
/** Distanța tipică dintre axa traseului și bordura stației (mediana potrivirilor OSM sigure: ~9 m). */
export const CURB_OFFSET_M = 9;
/** Față de axa drumului din OSM (traseul potrivit): platformele OSM sigure sunt la 8 m (mediana, 8 dec 2026). */
export const ROAD_CURB_OFFSET_M = 8;

/** Punctul aflat la `along` metri pe traseu, deplasat `right` metri spre dreapta sensului de mers. */
export function pointRightOf(s: Shape, along: number, right: number): { pt: Pt; bearing: number } | null {
  if (s.coords.length < 2) return null;
  const a = Math.max(0, Math.min(along, s.cum[s.cum.length - 1]));
  let i = 0;
  // segmentul care conține `a`; sărim peste segmentele de lungime 0 (puncte duplicate, ex. la capăt de linie)
  while (i < s.cum.length - 2 && (s.cum[i + 1] < a || s.cum[i + 1] === s.cum[i])) i++;
  const dx = (s.coords[i + 1][0] - s.coords[i][0]) * s.kx, dy = (s.coords[i + 1][1] - s.coords[i][1]) * s.ky;
  const len = Math.hypot(dx, dy);
  if (!len) return null;
  const t = (a - s.cum[i]) / len;
  const x = s.coords[i][0] * s.kx + t * dx, y = s.coords[i][1] * s.ky + t * dy;
  // normala spre dreapta (sistem est/nord): (dy, -dx)
  const rx = x + (dy / len) * right, ry = y + (-dx / len) * right;
  return { pt: [rx / s.kx, ry / s.ky], bearing: ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360 };
}

/** Offsetul cu semn (+ dreapta) al unui punct față de axa reală a drumului (traseul potrivit pe OSM), în zona
 *  opririi aflate la `along` m pe traseul operatorului. null dacă nu avem axa drumului sau punctul nu e lângă ea.
 *  De ce: traseul operatorului e decalat pe alocuri cu 10–20 m. Pe un bulevard, o platformă de pe trotuarul opus
 *  poate ieși „în dreapta" traseului operatorului, deși e în stânga drumului real (Record 2, Pomilor, 8 dec). */
export function roadOffset(shape: Shape, road: Shape | undefined, along: number, p: Pt): number | null {
  if (!road) return null;
  const total = shape.cum[shape.cum.length - 1], roadTotal = road.cum[road.cum.length - 1];
  const guess = (along / Math.max(1, total)) * roadTotal;
  const pr = projectSigned(road, p, guess - 250, guess + 250);
  return pr && Math.abs(pr.offset) < 40 ? pr.offset : null;
}

export const angleDiff = (a: number, b: number) => Math.abs(((a - b + 540) % 360) - 180);

/** Direcția din care VINE autobuzul în stație (ultimii ~30 m înainte de ea).
 *  Mai stabilă decât direcția chiar în stație: multe stații sunt la intersecții, unde liniile se despart. */
export function approachBearing(s: Shape, along: number): number {
  const total = s.cum[s.cum.length - 1];
  let a0 = Math.max(0, along - 35), a1 = Math.max(0, along - 5);
  if (a1 - a0 < 10) { a0 = Math.min(along, total); a1 = Math.min(along + 30, total); } // la începutul traseului: direcția de plecare
  const p0 = pointRightOf(s, a0, 0)?.pt, p1 = pointRightOf(s, a1, 0)?.pt;
  if (!p0 || !p1) return pointRightOf(s, along, 0)?.bearing ?? 0;
  const dx = (p1[0] - p0[0]) * s.kx, dy = (p1[1] - p0[1]) * s.ky;
  if (Math.hypot(dx, dy) < 1) return pointRightOf(s, along, 0)?.bearing ?? 0;
  return ((Math.atan2(dx, dy) * 180) / Math.PI + 360) % 360;
}

// ---------- O singură platformă pe aceeași bordură ----------
/** Două platforme ale aceleiași stații sunt aceeași bordură (se unesc) dacă sunt aproape și autobuzele vin din
 *  aceeași direcție. Platformele de pe partea opusă sunt la ~18 m, dar cu direcții opuse (~180°) → rămân separate. */
// 80 m: aceeași stație poate avea două platforme OSM pe aceeași bordură (ex. Record 2: 50 m, linia 7 la una,
// celelalte linii la cealaltă). Pentru călător e o singură stație → un singur marcaj.
export const MERGE_MAX_M = 80;
export const MERGE_MAX_ANGLE = 60;
export const MERGE_NEAR_M = 12;          // foarte aproape: unim și la unghiuri mari (intersecții), dar nu sensuri opuse
export const MERGE_NEAR_MAX_ANGLE = 135;
export interface PlatLite { id: string; stopId: string; lat: number; lon: number; bearing: number; rank: number; weight: number }
export function sameCurb(a: PlatLite, b: PlatLite): boolean {
  if (a.stopId !== b.stopId) return false;
  const d = meters([a.lon, a.lat], [b.lon, b.lat]), ang = angleDiff(a.bearing, b.bearing);
  return (d <= MERGE_MAX_M && ang < MERGE_MAX_ANGLE) || (d <= MERGE_NEAR_M && ang < MERGE_NEAR_MAX_ANGLE);
}
/** id platformă → id-ul platformei care rămâne. Rămâne cea mai sigură (OSM > estimat), apoi cea cu mai multe trasee. */
export function mergePlatforms(list: PlatLite[]): Map<string, string> {
  const sorted = [...list].sort((a, b) => b.rank - a.rank || b.weight - a.weight || a.id.localeCompare(b.id));
  const kept: PlatLite[] = [];
  const target = new Map<string, string>();
  for (const p of sorted) {
    const q = kept.find((k) => sameCurb(k, p));
    if (q) target.set(p.id, q.id);
    else { kept.push(p); target.set(p.id, p.id); }
  }
  return target;
}

export const meters = (a: Pt, b: Pt) => Math.hypot((b[0] - a[0]) * 111_320 * Math.cos((a[1] * Math.PI) / 180), (b[1] - a[1]) * 111_320);
export const meanBearing = (list: number[]) => {
  const x = list.reduce((s, b) => s + Math.sin((b * Math.PI) / 180), 0), y = list.reduce((s, b) => s + Math.cos((b * Math.PI) / 180), 0);
  return ((Math.atan2(x, y) * 180) / Math.PI + 360) % 360;
};

export interface Candidate { key: string; stopId: string; ref: string; hasName: boolean; nameS: number; alongDiff: number; offset: number; score: number }

export function candidateScore(nameS: number, alongDiff: number, offset: number): number {
  return 2 * nameS + (1 - alongDiff / MAX_ALONG_DIFF_M) + (offset >= 3 && offset <= 20 ? 0.3 : 0);
}

/**
 * Alocarea finală. Reguli de business:
 *  - o platformă OSM aparține unei singure stații GTFS (cea cu scorul cel mai bun);
 *  - o stație poate folosi aceeași platformă pentru toate traseele care merg în același sens;
 *  - accept un candidat dacă numele se potrivesc (≥ MIN_NAME_SCORE) sau dacă e o platformă OSM FĂRĂ nume,
 *    singurul candidat pentru oprirea respectivă, la ≤ 50 m pe traseu.
 */
export function assign(cands: Candidate[]): Map<string, Candidate> {
  const perKey = new Map<string, number>();
  for (const c of cands) perKey.set(c.key, (perKey.get(c.key) ?? 0) + 1);
  const sorted = [...cands].sort((x, y) => y.score - x.score);
  const owner = new Map<string, string>();
  const chosen = new Map<string, Candidate>();
  for (const c of sorted) {
    if (chosen.has(c.key)) continue;
    const o = owner.get(c.ref);
    if (o && o !== c.stopId) continue;
    const named = c.nameS >= MIN_NAME_SCORE;
    const lonelyUnnamed = !c.hasName && perKey.get(c.key) === 1 && c.alongDiff <= 50;
    if (!named && !lonelyUnnamed) continue;
    chosen.set(c.key, c);
    owner.set(c.ref, c.stopId);
  }
  return chosen;
}

export function confidenceOf(c: Candidate): "ridicata" | "medie" {
  return c.nameS >= HIGH_NAME_SCORE && c.alongDiff <= HIGH_ALONG_DIFF_M ? "ridicata" : "medie";
}
