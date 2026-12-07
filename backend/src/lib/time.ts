import { config } from '../config.js';

/**
 * Ora locală (Europe/Bucharest) indiferent de fusul orar al serverului.
 * GTFS lucrează cu „secunde de la începutul zilei de serviciu”, care pot depăși 24:00.
 */
export interface LocalNow {
  date: string; // YYYYMMDD
  weekday: number; // 0 = duminică
  secOfDay: number;
}

const fmt = new Intl.DateTimeFormat('en-GB', {
  timeZone: config.timezone,
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit',
  hourCycle: 'h23',
  weekday: 'short',
});

const WD: Record<string, number> = { Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6 };

export function localNow(at: Date = new Date()): LocalNow {
  const p = Object.fromEntries(fmt.formatToParts(at).map((x) => [x.type, x.value]));
  return {
    date: `${p.year}${p.month}${p.day}`,
    weekday: WD[p.weekday],
    secOfDay: Number(p.hour) * 3600 + Number(p.minute) * 60 + Number(p.second),
  };
}

/** Ziua precedentă (pentru cursele de după miezul nopții, ex. 24:30:00). */
export function previousDay(at: Date = new Date()): LocalNow {
  return localNow(new Date(at.getTime() - 24 * 3600 * 1000));
}

export function parseGtfsTime(t: string): number {
  const [h, m, s] = t.trim().split(':').map(Number);
  return h * 3600 + m * 60 + (s || 0);
}

export function formatGtfsTime(sec: number): string {
  const s = ((sec % 86400) + 86400) % 86400;
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}
