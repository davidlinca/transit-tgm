/**
 * Căutarea după stație sau linie – logică pură (fără React), testată în search.test.ts.
 * Fără diacritice și fără majuscule: „piata trandafirilor” găsește „Piața Trandafirilor”.
 */
import type { NearbyStop, RouteInfo } from '@/api/types';

export function normalize(s: string | null | undefined): string {
  return (s ?? '')
    .toLowerCase()
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

/** Scor de potrivire: 3 = începe cu textul, 2 = un cuvânt începe cu el, 1 = îl conține, 0 = nu se potrivește. */
export function matchScore(text: string, query: string): number {
  const t = normalize(text), q = normalize(query);
  if (!q) return 0;
  if (t.startsWith(q)) return 3;
  // toate cuvintele căutate trebuie să apară ca început de cuvânt („tran pia” → „Piața Trandafirilor”)
  const words = t.split(' ');
  const parts = q.split(' ');
  if (parts.every((p) => words.some((w) => w.startsWith(p)))) return 2;
  return t.includes(q) ? 1 : 0;
}

export interface SearchResults {
  routes: RouteInfo[];
  stops: NearbyStop[];
}

/**
 * Liniile se caută după număr („19” găsește 19, 19L, 19P; potrivirea exactă e prima) și după nume.
 * Stațiile: după nume; o stație cu două sensuri apare de două ori, cu „spre …” diferit.
 */
export function search(query: string, routes: RouteInfo[], stops: NearbyStop[], limits = { routes: 6, stops: 12 }): SearchResults {
  const q = normalize(query);
  if (!q) return { routes: [], stops: [] };

  const routeHits = routes
    .map((r) => {
      const short = normalize(r.shortName);
      const score = short === q ? 10 : short.startsWith(q) ? 5 : Math.max(matchScore(r.longName ?? '', q) - 1, 0);
      return { r, score };
    })
    .filter((x) => x.score > 0)
    .sort((a, b) => b.score - a.score || a.r.shortName.localeCompare(b.r.shortName, 'ro', { numeric: true }))
    .slice(0, limits.routes)
    .map((x) => x.r);

  const stopHits = stops
    .map((s) => ({ s, score: matchScore(s.name, q) }))
    .filter((x) => x.score > 0)
    .sort((a, b) => b.score - a.score || a.s.name.localeCompare(b.s.name, 'ro') || (a.s.toward ?? '').localeCompare(b.s.toward ?? '', 'ro'))
    .slice(0, limits.stops)
    .map((x) => x.s);

  return { routes: routeHits, stops: stopHits };
}
