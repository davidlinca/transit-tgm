/**
 * „Macheta” autobuzului pentru harta 3D: amprenta unui autobuz (cu bot spre direcția de mers),
 * extrudată pe trei niveluri – caroserie, geamuri, acoperiș. Dimensiunile sunt exagerate (MODEL_SCALE)
 * ca macheta să se vadă bine pe hartă.
 */
export const MODEL_SCALE = 2.2;

const LENGTH = 12 * MODEL_SCALE; // m
const WIDTH = 2.55 * MODEL_SCALE; // m

/** Nivelurile machetei: [bază, înălțime] în metri și ce culoare primesc. */
export const BUS_LEVELS = [
  { part: 'body', base: 0.4 * MODEL_SCALE, height: 1.3 * MODEL_SCALE },
  { part: 'windows', base: 1.3 * MODEL_SCALE, height: 2.55 * MODEL_SCALE },
  { part: 'roof', base: 2.55 * MODEL_SCALE, height: 3.0 * MODEL_SCALE },
] as const;

export const WINDOW_COLOR = '#1E293B';

const M_PER_DEG_LAT = 111_320;

/** Poligonul (lon, lat) al amprentei autobuzului, rotit după direcție (grade, 0 = nord). */
export function busFootprint(lon: number, lat: number, bearingDeg: number): [number, number][] {
  const mPerDegLon = M_PER_DEG_LAT * Math.cos((lat * Math.PI) / 180);
  const b = (bearingDeg * Math.PI) / 180;
  const fx = Math.sin(b); // înainte (est)
  const fy = Math.cos(b); // înainte (nord)
  const rx = Math.cos(b); // dreapta (est)
  const ry = -Math.sin(b); // dreapta (nord)
  const hl = LENGTH / 2;
  const hw = WIDTH / 2;
  const nose = hl * 0.86; // începutul botului
  // puncte în metri: (înainte, dreapta)
  const pts: [number, number][] = [
    [-hl, -hw],
    [-hl, hw],
    [nose, hw],
    [hl, hw * 0.55],
    [hl, -hw * 0.55],
    [nose, -hw],
    [-hl, -hw],
  ];
  return pts.map(([f, r]) => {
    const east = f * fx + r * rx;
    const north = f * fy + r * ry;
    return [lon + east / mPerDegLon, lat + north / M_PER_DEG_LAT];
  });
}
