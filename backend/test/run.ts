/**
 * Teste de bază pe un GTFS sintetic: import, proiecție pe traseu, ETA (gps + orar), API.
 * Rulare: npm test
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'tgm-test-'));
process.env.DB_PATH = path.join(tmp, 'test.db');
process.env.LOG_LEVEL = 'warn';

const { getDb } = await import('../src/db.js');
const { importGtfs } = await import('../src/gtfs/import.js');
const { GtfsRepo } = await import('../src/gtfs/repo.js');
const { EtaEngine } = await import('../src/eta/index.js');
const { MockSource } = await import('../src/sources/mock.js');
const { Collector } = await import('../src/collector/index.js');
const { buildServer } = await import('../src/api/server.js');
const { mapJourney } = await import('../src/sources/transportlocal.js');
const { localNow, formatGtfsTime } = await import('../src/lib/time.js');
const { buildFixtureZip } = await import('./fixture.js');

let passed = 0;
const test = async (name: string, fn: () => unknown) => {
  try {
    await fn();
    passed++;
    console.log(`  ✓ ${name}`);
  } catch (e) {
    console.error(`  ✗ ${name}\n    ${(e as Error).message}`);
    process.exitCode = 1;
  }
};

const zipPath = path.join(tmp, 'gtfs.zip');
fs.writeFileSync(zipPath, buildFixtureZip());
const db = getDb();
const summary = await importGtfs(db, zipPath);
const repo = new GtfsRepo(db);

console.log('Import GTFS');
await test('importă liniile, stațiile și cursele', () => {
  assert.equal(summary.routes, 2);
  assert.equal(summary.stops, 13);
  assert.ok(summary.trips > 100);
});
await test('distanțele pe traseu cresc și la trecerea a doua prin aceeași stație', () => {
  const st = repo.stopTimes('T1_08:00:00');
  const a3 = st.filter((s) => s.stop_id === 'A3');
  assert.equal(a3.length, 2);
  assert.ok(a3[1].shape_dist > a3[0].shape_dist + 3000, `${a3[0].shape_dist} vs ${a3[1].shape_dist}`);
  for (let i = 1; i < st.length; i++) assert.ok(st[i].shape_dist >= st[i - 1].shape_dist);
});
await test('interpolează orele lipsă (stații fără oră)', () => {
  const st = repo.stopTimes('T2_0_08:05:00');
  assert.ok(st[2].arrival_sec > st[1].departure_sec && st[2].arrival_sec < st[3].arrival_sec);
});

console.log('ETA');
const now = localNow();
const startSec = Math.floor((now.secOfDay - 10 * 60) / 600) * 600; // o cursă T1 plecată acum 10–20 min
const tripId = `T1_${formatGtfsTime(startSec)}:00`;
const eta = new EtaEngine(repo);
const vehicleAt = (lon: number, ageSec = 5) => ({
  vehicleId: 'TEST1', routeId: 'T1', routeShortName: 'T1', tripId, shapeId: 'S_T1', directionId: 0,
  headsign: 'Stația A0', serviceId: 'ZILNIC', tripStartTime: null, lat: 46.5425, lon, speed: 20, bearing: 90,
  gpsTimestamp: new Date(Date.now() - ageSec * 1000).toISOString(),
});

await test(`vehicul pe cursa ${tripId}: întoarcerea e detectată prin istoric`, () => {
  eta.update([vehicleAt(24.5575 + 7 * 0.0065)]); // la capăt (A7)
  const v = vehicleAt(24.5575 + 5 * 0.0065); // A5, pe întoarcere
  eta.update([v]);
  const p = eta.progress(v)!;
  assert.ok(p, 'progres calculat');
  const a7 = repo.stopTimes(tripId).find((s) => s.stop_id === 'A7')!;
  assert.ok(p.along > a7.shape_dist, `along ${p.along} trebuie să fie după capăt ${a7.shape_dist}`);
});
await test('fără istoric, trecerea corectă e aleasă după oră', () => {
  const fresh = new EtaEngine(repo);
  const st = repo.stopTimes(tripId);
  const now2 = localNow().secOfDay;
  // stația prin care cursa trece „acum” după orar, pe oricare dintre treceri
  const current = st.reduce((b, s) => (Math.abs(s.arrival_sec - now2) < Math.abs(b.arrival_sec - now2) ? s : b));
  const stop = repo.stop(current.stop_id)!;
  const p = fresh.progress({ ...vehicleAt(stop.stop_lon), vehicleId: 'FRESH' })!;
  assert.ok(Math.abs(p.along - current.shape_dist) < 60, `along ${p.along} vs așteptat ${current.shape_dist}`);
});
await test('sosirea în A3 vine din GPS, pe trecerea a doua, cu distanță ~1 km', () => {
  const v = vehicleAt(24.5575 + 5 * 0.0065);
  const arr = eta.arrivals('A3', [v]);
  const gps = arr.find((a) => a.source === 'gps');
  assert.ok(gps, 'există sosire gps');
  assert.equal(gps!.tripId, tripId);
  assert.ok(gps!.distanceM! > 900 && gps!.distanceM! < 1100, `distanța ${gps!.distanceM}`);
  assert.ok(!arr.some((a) => a.source === 'orar' && a.tripId === tripId), 'cursa nu e dublată din orar');
});
await test('cursele fără GPS apar din orar, sortate după timp', () => {
  const arr = eta.arrivals('A3', []);
  assert.ok(arr.length > 0 && arr.every((a) => a.source === 'orar'));
  for (let i = 1; i < arr.length; i++) assert.ok(arr[i].etaSec >= arr[i - 1].etaSec);
});
await test('poziția GPS veche nu e folosită', () => {
  const arr = eta.arrivals('A3', [vehicleAt(24.5575 + 5 * 0.0065, 600)]);
  assert.ok(!arr.some((a) => a.source === 'gps'));
});
await test('capătul de linie nu apare ca plecare', () => {
  const arr = eta.arrivals('B4', []);
  assert.ok(arr.every((a) => a.headsign !== 'Stația B4'));
});

console.log('Adapter Transport Local');
await test('mapează obiectul din journeys.json (exemplul din brief)', () => {
  const v = mapJourney({
    vehicle_id: 'MS104', route: '2B', route_id: '202', lat: 46.54673, lon: 24.56357, speed: 0, direction: 202,
    timestamp: '2026-12-07T16:04:40.0000000Z', trip_id: '202_17:16:00_3_0_3', headsign: 'Mureșeni Sat',
    direction_id: '1', service_id: '3', shape_id: '202.1.7829_2B', trip_start_time: '17:16:00',
  })!;
  assert.equal(v.gpsTimestamp, '2026-12-07T16:04:40.000Z');
  assert.equal(v.directionId, 1);
  assert.equal(v.bearing, 202);
});

console.log('API (cu sursa mock)');
const collector = new Collector(db, new MockSource(repo));
collector.onUpdate((v) => eta.update(v));
await collector.pollVehicles();
await collector.pollAlerts();
const app = buildServer({ repo, collector, eta });

await test('GET /health', async () => {
  const r = (await app.inject('/health')).json();
  assert.equal(r.gtfsLoaded, true);
  assert.equal(r.collector.ok, true);
  assert.ok(r.collector.positionsInDb > 0, 'pozițiile se salvează');
});
await test('GET /vehicles', async () => {
  const r = (await app.inject('/vehicles')).json();
  assert.ok(r.count > 0);
  assert.ok(r.vehicles[0].routeColor?.startsWith('#'));
  // Sursa mock adaugă 0–4 min întârziere; ETA trebuie s-o regăsească
  for (const v of r.vehicles) assert.ok(v.delayMin >= 0 && v.delayMin <= 4, `${v.id}: întârziere ${v.delayMin}`);
});
await test('GET /stops/nearby sortează după distanță', async () => {
  const r = (await app.inject('/stops/nearby?lat=46.5425&lon=24.5640&radius=800')).json();
  assert.equal(r[0].id, 'A1');
  for (let i = 1; i < r.length; i++) assert.ok(r[i].distanceM >= r[i - 1].distanceM);
  assert.ok(r[0].routes.some((x: { shortName: string }) => x.shortName === 'T1'));
});
await test('GET /stops/nearby fără coordonate → 400', async () => {
  assert.equal((await app.inject('/stops/nearby')).statusCode, 400);
});
await test('GET /stops/A3/arrivals are surse gps și orar', async () => {
  const r = (await app.inject('/stops/A3/arrivals')).json();
  assert.ok(r.arrivals.length > 0);
  assert.ok(r.arrivals.some((a: { source: string }) => a.source === 'gps'), 'cel puțin o sosire gps (mock)');
});
await test('GET /routes, /alerts, /shapes/:id', async () => {
  assert.equal((await app.inject('/routes')).json().length, 2);
  assert.equal((await app.inject('/alerts')).json().length, 1);
  assert.ok((await app.inject('/shapes/S_T1')).json().coordinates.length > 5);
  assert.equal((await app.inject('/stops/NU_EXISTA/arrivals')).statusCode, 404);
});

await app.close();
db.close();
fs.rmSync(tmp, { recursive: true, force: true });
console.log(process.exitCode ? '\nUnele teste au eșuat.' : `\nToate cele ${passed} teste au trecut.`);
