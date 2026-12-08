import { checkChunk, chunks, join, resample, type Pt } from "./osrm.ts";
const line: Pt[] = [[24.55, 46.54], [24.55, 46.545], [24.56, 46.545]];
const r = resample(line, 40);
if (r[0] !== line[0] || r[r.length - 1] !== line[2]) throw new Error("resample capete");
const c = chunks(r, 10);
if (c[0][9] !== c[1][0]) throw new Error("chunks fără punct comun");
if (join(c).length !== r.length) throw new Error("join dublează punctele");
const shifted = r.map(([x, y]) => [x + 0.0001, y] as Pt);           // ~7,7 m spre est → acceptat
if (!checkChunk(r, shifted).ok) throw new Error("check respinge un decalaj mic");
const far = r.map(([x, y]) => [x + 0.001, y] as Pt);                // ~77 m → respins
if (checkChunk(r, far).ok) throw new Error("check acceptă altă stradă");
console.log("osrm OK", r.length, c.length);
