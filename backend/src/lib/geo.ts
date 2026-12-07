/**
 * Calcule geografice la scară de oraș.
 * Folosim o proiecție plană locală (equirectangulară) – eroare neglijabilă pe câțiva km
 * și mult mai rapidă decât calculele sferice pentru mii de proiecții pe traseu.
 */

export type LonLat = [number, number];

const R = 6_371_000;
const toRad = (d: number) => (d * Math.PI) / 180;

export function haversine(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
}

/** Un traseu (shape) pregătit pentru proiecții: coordonate plane + distanțe cumulate. */
export interface Polyline {
  coords: LonLat[];
  xy: [number, number][];
  cum: number[]; // distanța cumulată (m) la fiecare vârf
  length: number;
  refLat: number;
}

export function buildPolyline(coords: LonLat[]): Polyline {
  const refLat = coords.length ? coords[Math.floor(coords.length / 2)][1] : 46.54;
  const kx = R * Math.cos(toRad(refLat)) * (Math.PI / 180);
  const ky = R * (Math.PI / 180);
  const xy = coords.map(([lon, lat]) => [lon * kx, lat * ky] as [number, number]);
  const cum: number[] = [0];
  for (let i = 1; i < xy.length; i++) {
    cum.push(cum[i - 1] + Math.hypot(xy[i][0] - xy[i - 1][0], xy[i][1] - xy[i - 1][1]));
  }
  return { coords, xy, cum, length: cum[cum.length - 1] ?? 0, refLat };
}

export interface Projection {
  along: number; // distanța de la începutul traseului până la punctul proiectat (m)
  offset: number; // cât de departe e punctul de traseu (m)
}

/**
 * Proiectează un punct pe traseu (echivalentul Turf `nearestPointOnLine`),
 * cu opțiunea de a căuta doar după o anumită distanță – esențial pentru trasee
 * care trec de două ori pe aceeași stradă (dus-întors, bucle).
 */
export function project(pl: Polyline, lon: number, lat: number, minAlong = 0, maxAlong = Infinity): Projection | null {
  const kx = R * Math.cos(toRad(pl.refLat)) * (Math.PI / 180);
  const ky = R * (Math.PI / 180);
  const px = lon * kx;
  const py = lat * ky;
  let best: Projection | null = null;
  for (let i = 0; i < pl.xy.length - 1; i++) {
    if (pl.cum[i + 1] < minAlong || pl.cum[i] > maxAlong) continue;
    const [ax, ay] = pl.xy[i];
    const [bx, by] = pl.xy[i + 1];
    const dx = bx - ax;
    const dy = by - ay;
    const len2 = dx * dx + dy * dy;
    let t = len2 > 0 ? ((px - ax) * dx + (py - ay) * dy) / len2 : 0;
    t = Math.max(0, Math.min(1, t));
    let along = pl.cum[i] + t * Math.sqrt(len2);
    if (along < minAlong) along = minAlong;
    if (along > maxAlong) along = maxAlong;
    const segLen = Math.sqrt(len2);
    const tt = segLen > 0 ? (along - pl.cum[i]) / segLen : 0;
    const qx = ax + tt * dx;
    const qy = ay + tt * dy;
    const offset = Math.hypot(px - qx, py - qy);
    if (!best || offset < best.offset) best = { along, offset };
  }
  return best;
}

/**
 * Toate locurile plauzibile de pe traseu pentru un punct (ex. același colț de stradă pe dus și pe întors).
 * Întoarce cea mai bună proiecție din fiecare porțiune continuă de traseu aflată la < maxOffset metri.
 */
export function projectCandidates(pl: Polyline, lon: number, lat: number, maxOffset: number, minAlong = 0): Projection[] {
  const hits: Projection[] = [];
  for (let i = 0; i < pl.xy.length - 1; i++) {
    if (pl.cum[i + 1] < minAlong) continue;
    const p = project(pl, lon, lat, Math.max(minAlong, pl.cum[i]), pl.cum[i + 1]);
    if (p && p.offset <= maxOffset) hits.push(p);
  }
  hits.sort((a, b) => a.along - b.along);
  // O „trecere” prin zonă ocupă cel mult ~2×maxOffset pe traseu; un salt mai mare = altă trecere.
  const out: Projection[] = [];
  let prevAlong = -Infinity;
  for (const h of hits) {
    const last = out[out.length - 1];
    if (last && h.along - prevAlong <= maxOffset) {
      if (h.offset < last.offset) out[out.length - 1] = h;
    } else out.push(h);
    prevAlong = h.along;
  }
  return out;
}

/** Punctul (lon, lat) aflat la o anumită distanță de-a lungul traseului. */
export function pointAlong(pl: Polyline, along: number): { lon: number; lat: number; bearing: number } {
  const n = pl.coords.length;
  if (n === 0) return { lon: 0, lat: 0, bearing: 0 };
  if (along <= 0) return { lon: pl.coords[0][0], lat: pl.coords[0][1], bearing: segBearing(pl, 0) };
  for (let i = 0; i < n - 1; i++) {
    if (pl.cum[i + 1] >= along) {
      const seg = pl.cum[i + 1] - pl.cum[i];
      const t = seg > 0 ? (along - pl.cum[i]) / seg : 0;
      const [lon1, lat1] = pl.coords[i];
      const [lon2, lat2] = pl.coords[i + 1];
      return { lon: lon1 + t * (lon2 - lon1), lat: lat1 + t * (lat2 - lat1), bearing: segBearing(pl, i) };
    }
  }
  const last = pl.coords[n - 1];
  return { lon: last[0], lat: last[1], bearing: segBearing(pl, Math.max(0, n - 2)) };
}

function segBearing(pl: Polyline, i: number): number {
  if (pl.xy.length < 2) return 0;
  const [ax, ay] = pl.xy[i];
  const [bx, by] = pl.xy[Math.min(i + 1, pl.xy.length - 1)];
  const deg = (Math.atan2(bx - ax, by - ay) * 180) / Math.PI;
  return (deg + 360) % 360;
}
