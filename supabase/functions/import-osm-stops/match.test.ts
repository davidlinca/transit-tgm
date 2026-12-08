import { angleDiff, approachBearing, mergePlatforms, assign, buildShape, candidateScore, meters, nameScore, pointRightOf, projectSigned, roadOffset } from './match.ts';
import assert from 'node:assert/strict';
assert.ok(nameScore('Piața Trandafirilor', 'Piata Trandafirilor') === 1);
assert.ok(nameScore('Str. Gheorghe Doja', 'Gheorghe Doja') >= 0.85);
assert.ok(nameScore('Spitalul Județean', 'Spital Judetean') >= 0.6, String(nameScore('Spitalul Județean', 'Spital Judetean')));
assert.ok(nameScore('Mureșeni Sat', 'Piața Victoriei') < 0.35);
// traseu spre est; platformă la sud = dreapta
const s = buildShape('x', [[24.55,46.54],[24.57,46.54]], 'r');
const right = projectSigned(s, [24.56, 46.53991], 0, 99999)!; const left = projectSigned(s, [24.56, 46.54009], 0, 99999)!;
assert.ok(right.offset > 8 && left.offset < -8 && Math.round(right.bearing) === 90);
// alocare: platforma cu nume corect câștigă; o platformă nu e dată la două stații
const c = (key: string, stopId: string, ref: string, nameS: number, d: number) => ({ key, stopId, ref, hasName: true, nameS, alongDiff: d, offset: 8, score: candidateScore(nameS, d, 8) });
const ch = assign([c('k1','A','n1',0.9,20), c('k1','A','n2',0.4,10), c('k2','B','n1',0.5,5), c('k2','B','n3',0.1,5)]);
assert.equal(ch.get('k1')!.ref, 'n1'); assert.equal(ch.has('k2'), false);
// fără nume, singur candidat, aproape → acceptat
assert.ok(assign([{ key:'k3', stopId:'C', ref:'n9', hasName:false, nameS:0, alongDiff:20, offset:6, score:1 }]).has('k3'));
console.log('toate testele de potrivire au trecut');

// pointRightOf: traseu spre nord → dreapta = est; spre est → dreapta = sud
{
  const north = buildShape("n", [[24.55, 46.54], [24.55, 46.541]], null);
  const r = pointRightOf(north, 50, 9)!;
  if (!(r.pt[0] > 24.55 && Math.abs(meters([24.55, r.pt[1]], r.pt) - 9) < 0.2)) throw new Error("pointRightOf nord greșit");
  const east = buildShape("e", [[24.55, 46.54], [24.552, 46.54]], null);
  const e = pointRightOf(east, 50, 9)!;
  if (!(e.pt[1] < 46.54)) throw new Error("pointRightOf est greșit");
  if (angleDiff(350, 10) !== 20 || angleDiff(10, 190) !== 180) throw new Error("angleDiff greșit");
  console.log("pointRightOf / angleDiff OK");
}

// capăt de linie cu punct duplicat la început → tot găsește direcția
{
  const dup = buildShape("d", [[24.55, 46.54], [24.55, 46.54], [24.55, 46.541]], null);
  const r = pointRightOf(dup, 0, 9)!;
  if (!r || !(r.pt[0] > 24.55)) throw new Error("pointRightOf cu punct duplicat greșit");
  console.log("pointRightOf la capăt OK");
}

// aceeași bordură → o platformă; partea opusă → separat
{
  const base = { stopId: "550", rank: 1, weight: 1 };
  const m = mergePlatforms([
    { ...base, id: "osm", lat: 46.538505, lon: 24.58425, bearing: 175, rank: 3, weight: 4 },   // OSM, vine dinspre nord
    { ...base, id: "est0", lat: 46.538417, lon: 24.584146, bearing: 170 },                    // 13 m, aceeași direcție
    { ...base, id: "est1", lat: 46.53845, lon: 24.58448, bearing: 355 },                      // partea opusă (~20 m, sens opus)
    { ...base, id: "est2", lat: 46.5385, lon: 24.5843, bearing: 265 },                        // 4 m, intersecție (90°) → unit
  ]);
  if (m.get("est0") !== "osm" || m.get("est2") !== "osm" || m.get("est1") !== "est1") throw new Error("mergePlatforms greșit: " + JSON.stringify([...m]));
  const sh = buildShape("t", [[24.55, 46.54], [24.55, 46.541], [24.552, 46.541]], null); // nord, apoi est
  const ab = approachBearing(sh, 111); // chiar la colț: direcția de venire = nord
  if (!(ab < 5 || ab > 355)) throw new Error("approachBearing greșit: " + ab);
  console.log("mergePlatforms / approachBearing OK");
}
// partea față de axa REALĂ a drumului: traseul operatorului decalat 15 m spre nord față de stradă (axa reală la 46.54)
{
  const op = buildShape('op', [[24.55, 46.540135], [24.57, 46.540135]], 'r');   // operator: ~15 m la nord de stradă
  const road = buildShape('road', [[24.55, 46.54], [24.57, 46.54]], 'r');      // axa reală, spre est
  const across: [number, number] = [24.56, 46.54009];                           // trotuarul de NORD (stânga sensului spre est)
  assert.ok(projectSigned(op, across, 0, 99999)!.offset > 1.5);                // față de operator pare „în dreapta”
  const ro = roadOffset(op, road, 769, across)!;
  assert.ok(ro < -8, String(ro));                                               // față de drumul real e în stânga → respinsă
  assert.ok(roadOffset(op, road, 769, [24.56, 46.53991])! > 8);                // trotuarul de sud: dreapta, acceptată
  assert.equal(roadOffset(op, undefined, 769, across), null);
}
// aceeași stație, același sens, două platforme la 50 m → un singur marcaj; sens opus → rămân separate
{
  const p = (id: string, lon: number, bearing: number, rank = 3, weight = 1) => ({ id, stopId: 'S', lat: 46.5218, lon, bearing, rank, weight });
  const t = mergePlatforms([p('a', 24.5310, 235, 3, 1), p('b', 24.53165, 234, 3, 10), p('c', 24.53160, 54, 1, 11)]);
  assert.equal(t.get('a'), 'b'); assert.equal(t.get('b'), 'b'); assert.equal(t.get('c'), 'c');
}
console.log('match.test: ok (road side + merge)');
