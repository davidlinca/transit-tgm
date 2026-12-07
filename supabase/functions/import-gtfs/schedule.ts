// Orarul complet (curse + opriri), cu distanța pe traseu pentru fiecare oprire.
// Logică pură, testabilă separat (schedule.test.ts).

export type Row = Record<string, string>;
export type Pt = [number, number];

export function parseTime(t: string | undefined): number | null {
  if (!t) return null;
  const [h, m, s] = t.trim().split(":").map(Number);
  return Number.isFinite(h) ? h * 3600 + (m || 0) * 60 + (s || 0) : null;
}

interface Shape { coords: Pt[]; cum: number[]; kx: number; ky: number }
export function buildShape(coords: Pt[]): Shape {
  const lat0 = coords[Math.floor(coords.length / 2)]?.[1] ?? 46.54;
  const ky = 111_320, kx = 111_320 * Math.cos((lat0 * Math.PI) / 180);
  const cum = [0];
  for (let i = 1; i < coords.length; i++) cum.push(cum[i - 1] + Math.hypot((coords[i][0] - coords[i - 1][0]) * kx, (coords[i][1] - coords[i - 1][1]) * ky));
  return { coords, cum, kx, ky };
}

/** Distanța pe traseu a unui punct, căutând doar după `minAlong` (opririle sunt în ordine). */
function alongOf(s: Shape, p: Pt, minAlong: number): number {
  let best = minAlong, bestD = Infinity;
  for (let i = 0; i < s.coords.length - 1; i++) {
    if (s.cum[i + 1] < minAlong) continue;
    const ax = s.coords[i][0] * s.kx, ay = s.coords[i][1] * s.ky;
    const dx = s.coords[i + 1][0] * s.kx - ax, dy = s.coords[i + 1][1] * s.ky - ay;
    const len2 = dx * dx + dy * dy;
    if (!len2) continue;
    const px = p[0] * s.kx - ax, py = p[1] * s.ky - ay;
    const t = Math.max(0, Math.min(1, (px * dx + py * dy) / len2));
    const d = Math.hypot(px - t * dx, py - t * dy);
    if (d < bestD) { bestD = d; best = Math.max(minAlong, s.cum[i] + t * Math.sqrt(len2)); }
  }
  return best;
}

export interface TripRow { trip_id: string; route_id: string; service_id: string; shape_id: string | null; direction_id: number | null; headsign: string | null; start_sec: number; end_sec: number }
/** [trip_id, seq, stop_id, arrival_sec, departure_sec, along_m, is_last] */
export type StopTimeRow = [string, number, string, number, number, number, boolean];

/**
 * Construiește cursele și opririle. Distanțele pe traseu se calculează o singură dată pentru fiecare
 * „tipar” (traseu + succesiune de stații) – sute de curse împart același tipar.
 * Orele lipsă (opriri fără oră în GTFS) se interpolează după distanță.
 */
export function buildSchedule(trips: Row[], stopTimes: Row[], stops: Map<string, Row>, shapes: Map<string, Pt[]>) {
  const byTrip = new Map<string, Row[]>();
  for (const st of stopTimes) (byTrip.get(st.trip_id) ?? byTrip.set(st.trip_id, []).get(st.trip_id)!).push(st);
  const shapeCache = new Map<string, Shape>();
  const patternCache = new Map<string, number[]>();
  const tripRows: TripRow[] = [];
  const stRows: StopTimeRow[] = [];

  for (const t of trips) {
    const sts = (byTrip.get(t.trip_id) ?? []).sort((a, b) => Number(a.stop_sequence) - Number(b.stop_sequence));
    if (sts.length < 2) continue;
    const shapeId = t.shape_id || null;
    const key = `${shapeId}|${sts.map((s) => s.stop_id).join(",")}`;
    let along = patternCache.get(key);
    if (!along) {
      const coords = shapeId ? shapes.get(shapeId) : undefined;
      along = [];
      if (coords && coords.length > 1) {
        let sh = shapeCache.get(shapeId!);
        if (!sh) shapeCache.set(shapeId!, (sh = buildShape(coords)));
        let prev = 0;
        for (const st of sts) {
          const s = stops.get(st.stop_id);
          const a = s ? alongOf(sh, [Number(s.stop_lon), Number(s.stop_lat)], Math.max(0, prev - 20)) : prev;
          along.push(Math.max(prev, a));
          prev = Math.max(prev, a);
        }
      } else {
        // fără traseu: distanța în linie dreaptă între stații
        let acc = 0;
        sts.forEach((st, i) => {
          if (i > 0) {
            const a = stops.get(sts[i - 1].stop_id), b = stops.get(st.stop_id);
            if (a && b) acc += Math.hypot((Number(b.stop_lon) - Number(a.stop_lon)) * 76_600, (Number(b.stop_lat) - Number(a.stop_lat)) * 111_320);
          }
          along!.push(acc);
        });
      }
      patternCache.set(key, along);
    }

    // ore: completăm golurile prin interpolare pe distanță
    const arr = sts.map((s) => parseTime(s.arrival_time) ?? parseTime(s.departure_time));
    const dep = sts.map((s, i) => parseTime(s.departure_time) ?? arr[i]);
    for (let i = 0; i < sts.length; i++) {
      if (arr[i] != null) continue;
      let a = i - 1; while (a >= 0 && dep[a] == null) a--;
      let b = i + 1; while (b < sts.length && arr[b] == null) b++;
      if (a >= 0 && b < sts.length) {
        const span = along[b] - along[a] || 1;
        arr[i] = dep[i] = Math.round(dep[a]! + ((along[i] - along[a]) / span) * (arr[b]! - dep[a]!));
      } else arr[i] = dep[i] = a >= 0 ? dep[a] : 0;
    }

    tripRows.push({
      trip_id: t.trip_id, route_id: t.route_id, service_id: t.service_id, shape_id: shapeId,
      direction_id: t.direction_id === "" || t.direction_id == null ? null : Number(t.direction_id),
      headsign: t.trip_headsign || null, start_sec: dep[0]!, end_sec: arr[sts.length - 1]!,
    });
    sts.forEach((st, i) => stRows.push([t.trip_id, Number(st.stop_sequence), st.stop_id, arr[i]!, dep[i]!, Math.round(along![i]), i === sts.length - 1]));
  }
  return { tripRows, stRows, patterns: patternCache.size };
}

const isoDate = (d: string) => `${d.slice(0, 4)}-${d.slice(4, 6)}-${d.slice(6, 8)}`;
export function buildCalendar(calendar: Row[], calendarDates: Row[]) {
  return {
    calendar: calendar.map((c) => ({
      service_id: c.service_id,
      days: ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].map((d) => c[d] === "1"),
      start_date: isoDate(c.start_date), end_date: isoDate(c.end_date),
    })),
    dates: calendarDates.map((c) => ({ service_id: c.service_id, date: isoDate(c.date), exception_type: Number(c.exception_type) })),
  };
}
