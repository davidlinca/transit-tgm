// Rulare: npx esbuild src/utils/search.test.ts --bundle --platform=node --alias:@=./src | node
import type { NearbyStop, RouteInfo } from '@/api/types';
import { matchScore, normalize, search } from './search';

const eq = (a: unknown, b: unknown, msg: string) => {
  if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${msg}: ${JSON.stringify(a)} ≠ ${JSON.stringify(b)}`);
};
const route = (shortName: string, longName: string | null = null): RouteInfo => ({ id: shortName, shortName, longName, color: null, textColor: null });
const stop = (id: string, name: string, toward: string | null = null): NearbyStop => ({ id, code: null, name, lat: 0, lon: 0, distanceM: 0, routes: [], toward });

eq(normalize('Piața Trandafirilor'), 'piata trandafirilor', 'diacritice');
eq(matchScore('Piața Trandafirilor', 'piata'), 3, 'început');
eq(matchScore('Piața Trandafirilor', 'trand'), 2, 'început de cuvânt');
eq(matchScore('Piața Trandafirilor', 'tran pia'), 2, 'mai multe cuvinte');
eq(matchScore('Piața Trandafirilor', 'afir'), 1, 'conține');
eq(matchScore('Piața Trandafirilor', 'xyz'), 0, 'nimic');

const routes = [route('1'), route('19'), route('19L'), route('19P'), route('2B'), route('44', 'Dâmbul Pietros - Combinat')];
eq(search('19', routes, []).routes.map((r) => r.shortName), ['19', '19L', '19P'], 'linie exactă prima');
eq(search('2b', routes, []).routes.map((r) => r.shortName), ['2B'], 'fără majuscule');
eq(search('dambul', routes, []).routes.map((r) => r.shortName), ['44'], 'după numele liniei');

const stops = [stop('a', 'Piața Trandafirilor', 'Unirii'), stop('b', 'Piața Trandafirilor', 'Spitalul Județean'), stop('c', 'Trandafirilor'), stop('d', 'Grand')];
eq(search('trandaf', [], stops).stops.map((s) => s.id), ['c', 'b', 'a'], 'stații: începutul numelui înainte, apoi alfabetic după sens');
eq(search('', routes, stops), { routes: [], stops: [] }, 'gol');
console.log('search OK');
