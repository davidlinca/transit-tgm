// Potrivirea traseelor pe străzile din OpenStreetMap (map matching cu OSRM) – logică pură, testabilă.
//
// De ce: traseele operatorului sunt desenate aproximativ (puncte la ~22 m, uneori decalate cu 10–20 m față de
// axa străzii), iar harta (OpenFreeMap) e desenată din OSM. Potrivite pe rețeaua de străzi OSM, traseele cad
// exact pe stradă, iar autobuzele (care se mișcă pe traseu) la fel.
export type Pt = [number, number]; // [lon, lat]

const R = 6371000;
const toRad = (d: number) => (d * Math.PI) / 180;
export function dist(a: Pt, b: Pt): number {
  const x = toRad(b[0] - a[0]) * Math.cos(toRad((a[1] + b[1]) / 2)), y = toRad(b[1] - a[1]);
  return Math.hypot(x, y) * R;
}
export function length(line: Pt[]): number {
  let s = 0;
  for (let i = 1; i < line.length; i++) s += dist(line[i - 1], line[i]);
  return s;
}
/** Distanța de la un punct la o polilinie (metri), în proiecție locală. */
export function distToLine(p: Pt, line: Pt[]): number {
  const kx = 111320 * Math.cos(toRad(p[1])), ky = 111320;
  let best = Infinity;
  for (let i = 0; i < line.length - 1; i++) {
    const ax = (line[i][0] - p[0]) * kx, ay = (line[i][1] - p[1]) * ky;
    const bx = (line[i + 1][0] - p[0]) * kx, by = (line[i + 1][1] - p[1]) * ky;
    const dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
    const t = l2 ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / l2)) : 0;
    best = Math.min(best, Math.hypot(ax + t * dx, ay + t * dy));
  }
  return line.length === 1 ? dist(p, line[0]) : best;
}
/** Eșantionare la ~`step` m (păstrează capetele) – OSRM potrivește mai bine puncte rare și regulate. */
export function resample(line: Pt[], step = 40): Pt[] {
  if (line.length < 2) return line;
  const out: Pt[] = [line[0]];
  let carry = 0;
  for (let i = 1; i < line.length; i++) {
    const a = line[i - 1], b = line[i], d = dist(a, b);
    let pos = step - carry;
    while (pos < d) {
      const t = pos / d;
      out.push([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]);
      pos += step;
    }
    carry = d - (pos - step);
  }
  const last = line[line.length - 1];
  if (dist(out[out.length - 1], last) > 5) out.push(last); else out[out.length - 1] = last;
  return out;
}
/** Bucăți de max `size` puncte; bucățile consecutive au un punct comun (ca să se lege fără suprapunere). */
export function chunks(pts: Pt[], size = 80): Pt[][] {
  const out: Pt[][] = [];
  for (let i = 0; i < pts.length - 1; i += size - 1) out.push(pts.slice(i, Math.min(pts.length, i + size)));
  return out;
}

export const MAX_POINT_DEV_M = 30;   // un punct al traseului original nu poate fi mai departe de atât de traseul potrivit
export const MAX_MATCH_DEV_M = 35;   // nici invers (traseul potrivit nu are voie să ia alte străzi)
export const MIN_LEN_RATIO = 0.85, MAX_LEN_RATIO = 1.2;

export interface ChunkCheck { ok: boolean; pointDev: number; matchDev: number; lenRatio: number }
/** Acceptăm bucata potrivită doar dacă urmează îndeaproape traseul original, în ambele sensuri. */
export function checkChunk(input: Pt[], matched: Pt[]): ChunkCheck {
  if (matched.length < 2) return { ok: false, pointDev: Infinity, matchDev: Infinity, lenRatio: 0 };
  const pointDev = Math.max(...input.map((p) => distToLine(p, matched)));
  const sample = resample(matched, 15);
  const matchDev = Math.max(...sample.map((p) => distToLine(p, input)));
  const lenRatio = length(matched) / Math.max(1, length(input));
  return { ok: pointDev <= MAX_POINT_DEV_M && matchDev <= MAX_MATCH_DEV_M && lenRatio >= MIN_LEN_RATIO && lenRatio <= MAX_LEN_RATIO,
           pointDev: Math.round(pointDev), matchDev: Math.round(matchDev), lenRatio: Math.round(lenRatio * 100) / 100 };
}
/** Lipește bucățile (fără punctul dublu de la îmbinare) și scoate punctele la < 0,5 m unul de altul. */
export function join(parts: Pt[][]): Pt[] {
  const out: Pt[] = [];
  for (const part of parts) for (const p of part) if (!out.length || dist(out[out.length - 1], p) >= 0.5) out.push(p);
  return out;
}
