import type { TFunction } from 'i18next';

export function formatDistance(meters: number, t: TFunction): string {
  if (meters < 1000) return t('stops.distance', { meters: Math.round(meters / 10) * 10 });
  return t('stops.distanceKm', { km: (meters / 1000).toFixed(1) });
}

/** Minute de mers pe jos (~80 m/min, cu un mic adaos pentru trasee ne-drepte). */
export function walkMinutes(meters: number): number {
  return Math.max(1, Math.round((meters * 1.2) / 80));
}

export function formatClock(iso: string | Date, locale: string): string {
  const d = typeof iso === 'string' ? new Date(iso) : iso;
  return d.toLocaleTimeString(locale, { hour: '2-digit', minute: '2-digit' });
}

// Când scriem „acum” (cercetare 8 dec): MBTA arată „Now” la ≤ 30 s, TfL „Due” sub 30 s, MTA Bus Time „approaching”
// la ≤ 500 ft (~150 m) și „at stop” la ≤ 100 ft (~30 m). În Târgu Mureș autobuzele merg între stații cu ~20 km/h
// (mediana din profilul traseelor, zile lucrătoare 07–18) → 150 m ≈ 27 s; poziția GPS are în medie ~9 s vechime.
// Deci: „în stație” ≤ 30 m, „acum” doar dacă autobuzul e la ≤ 150 m ȘI sosește în ≤ 60 s (blocat la semafor la
// 140 m → arătăm minutele). Fără GPS (orar, estimat) nu spunem niciodată „acum”; minim „1 min”.
export const NOW_M = 150, AT_STOP_M = 30, NOW_MAX_S = 60;
export function arrivalPhase(a: { etaSec: number; source: string; distanceM?: number | null }): 'atStop' | 'now' | 'minutes' {
  const d = a.distanceM;
  if (a.source === 'gps' && d != null && d <= AT_STOP_M) return 'atStop';
  if (a.source === 'gps' && d != null && d <= NOW_M && a.etaSec <= NOW_MAX_S) return 'now';
  return 'minutes';
}

export function formatEta(etaSec: number, t: TFunction, source = 'orar', distanceM?: number | null): string {
  const phase = arrivalPhase({ etaSec, source, distanceM });
  if (phase === 'atStop') return t('stop.atStop');
  if (phase === 'now') return t('stop.now');
  return t('stop.minutes', { count: Math.max(1, Math.round(etaSec / 60)) });
}

/** Starea unui autobuz: la capăt (cu ora plecării, dacă o știm) sau întârzierea. */
export function formatVehicleStatus(
  v: { delayMin: number | null; atTerminus?: boolean; departsAt?: string | null; departsEstimated?: boolean },
  t: TFunction,
  locale: string,
): string {
  if (v.departsAt) {
    const s = t('map.departsAt', { time: formatClock(v.departsAt, locale) });
    return v.departsEstimated ? `${s} (${t('map.estimated')})` : s;
  }
  if (v.atTerminus) return t('map.atTerminus');
  return formatDelay(v.delayMin, t);
}

export function formatDelay(delayMin: number | null, t: TFunction): string {
  if (delayMin === null) return t('map.noDelay');
  if (delayMin >= 1) return t('map.late', { count: delayMin });
  if (delayMin <= -1) return t('map.early', { count: Math.abs(delayMin) });
  return t('map.onTime');
}
