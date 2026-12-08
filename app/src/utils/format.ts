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

export function formatEta(etaSec: number, t: TFunction): string {
  const min = Math.floor(etaSec / 60);
  return min < 1 ? t('stop.now') : t('stop.minutes', { count: min });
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
