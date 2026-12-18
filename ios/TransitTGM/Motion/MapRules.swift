import Foundation

// Regulile hărții fără MapLibre (testate în TransitTGMTests): ocolirea autobuzelor și ritmul de desenare.

/// Autobuzele nu se suprapun și arată cum stau de fapt unul față de altul (v3, 9 dec noaptea; David: „încă sunt
/// conflicte”, „să nu fie unul în dreptul celuilalt când de fapt sunt unul în spatele celuilalt”).
///
/// Măsurat pe date reale (2 ore): 85% din perechile de autobuze apropiate în același sens sunt UNUL ÎN SPATELE
/// CELUILALT; ~3 depășiri pe minut în tot orașul, 93% pe lângă un autobuz oprit (în stații).
///
/// Regulile, după cum stau de fapt (poziția reală, nu cea desenată):
/// - **în coadă** (același sens, mai mult unul în spatele altuia decât alături): cel din față rămâne unde e, cei din
///   spate se trag ÎNAPOI pe traseul lor, „bară la bară”; dacă e ales un autobuz, el rămâne pe loc.
/// - **depășire** (cel din spate ajunge la nivelul celui din față sau trece de el): cel care depășește trece pe stânga,
///   lin, apoi revine. Până atunci stă „la coadă”.
/// - **alături** (benzi, străzi paralele): se depărtează lateral, în aceeași ordine.
/// - **sens opus**: fiecare se dă la dreapta lui.
/// - **intersecții**: cel mai departe de punctul în care se întâlnesc „cedează” (se trage înapoi pe traseul lui).
/// - **ce a rămas** (limitele de mai jos, trei autobuze înghesuite): cel din spate se mai trage înapoi.
///
/// v3 (față de v2): lucrează cu CONTURUL DESENAT al fiecărui autobuz (`hull`: forma reală a cadrului din care e
/// desenat, cu insigna de pe acoperiș, în metri pe hartă – în modul 3D și cu perspectiva), nu cu un dreptunghi
/// aproximativ; distanța din coadă și cea laterală se calculează pe fiecare pereche din contur. Deplasarea laterală
/// crește și scade LIN cu distanța pe lungime, începând puțin înainte să se atingă – nu mai sare când o pereche intră
/// sau iese din conflict. La final, orice pereche care tot se suprapune: cel din spate se trage înapoi exact cât trebuie.
/// Limite: cel mult 1,5 lungimi înapoi și 1,5 lățimi lateral. Deciziile se țin minte cât timp perechea e aproape.
///
/// Măsurat pe 13 momente reale (538 de autobuze), suprapuneri ale DESENULUI (conturul real al machetei; cu insigna):
/// harta plată, zoom 14/15/16/17: v2 88/48/22/6 (141/73/43/16) → v3 16/3/0/0 (20/3/0/0);
/// harta înclinată (3D), zoom 14/15/16/17: 189/114/62/32 → 26/9/0/0. Rămân doar grămezile de la capete de linie, de
/// departe (zoom 14: 6–8 autobuze în 80 m). Perechi în coadă arătate alături: ≤ 3% de la zoom 15 în sus.
/// Simulat în timp (30 cadre/s, cu netezirea din BusLayer), v2 → v3: coadă la stație 67 → 0 cadre suprapuse; depășire
/// 101 → 1; sens opus 0 → 0 (deplasare mai lentă: 24 → 21 pt/s); intersecție: 48 → 2 cadre în care autobuzul
/// desenat mergea înapoi („sacadat”).
final class Declutter {
    typealias V = (Double, Double)
    struct Bus {
        let id: String
        let x: Double, y: Double          // metri (est, nord), în jurul centrului hărții
        let heading: Double               // grade, 0 = nord
        var selected = false
        /// Conturul desenat: poligon convex în metri (est, nord) față de poziția lui, exact cum apare pe ecran.
        /// Fără contur: dreptunghiul `length` × `width` pe direcția de mers.
        var hull: [V]? = nil
    }
    struct Out: Equatable {
        var push = 0.0                     // m înapoi pe traseul lui (negativ = înainte)
        var lateral = 0.0                  // m la dreapta sensului de mers
    }
    enum Mode: Equatable { case queue, passing, beside, yield }
    private struct Pair { var mode: Mode; var front: String; var seen: Double }
    private var pairs: [String: Pair] = [:]

    /// Fără memorie (o singură imagine a situației) – pentru teste.
    static func solveOnce(_ buses: [Bus], length: Double, width: Double) -> [String: Out] {
        Declutter().solve(buses, length: length, width: width, now: 0)
    }

    func mode(_ a: String, _ b: String) -> Mode? { pairs[Self.key(a, b)]?.mode }
    private static func key(_ a: String, _ b: String) -> String { a < b ? a + "|" + b : b + "|" + a }
    private static func neg(_ v: V) -> V { (-v.0, -v.1) }

    func solve(_ buses: [Bus], length L: Double, width W: Double, now: Double) -> [String: Out] {
        let n = buses.count
        guard n > 1, L > 0, W > 0 else { return [:] }
        let fwd: [V] = buses.map { b in let h = b.heading * .pi / 180; return (sin(h), cos(h)) }
        let shape: [[V]] = (0..<n).map { k in
            if let h = buses[k].hull, h.count >= 3 { return h }
            let (fx, fy) = fwd[k], (rx, ry) = (fwd[k].1, -fwd[k].0)
            return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { ($0.0 * rx * W / 2 + $0.1 * fx * L / 2, $0.0 * ry * W / 2 + $0.1 * fy * L / 2) }
        }
        /// Cât se întinde conturul lui `k` în direcția `d` (funcția suport).
        func ext(_ k: Int, _ d: V) -> Double { shape[k].reduce(-Double.infinity) { max($0, $1.0 * d.0 + $1.1 * d.1) } }
        func size(_ k: Int, _ d: V) -> Double { ext(k, d) + ext(k, Self.neg(d)) }
        let radius = shape.map { $0.reduce(0.0) { max($0, hypot($1.0, $1.1)) } }
        let len = (0..<n).map { size($0, fwd[$0]) }            // lungimea desenată, pe direcția lui
        let wid = (0..<n).map { size($0, (fwd[$0].1, -fwd[$0].0)) }
        var parent = Array(0..<n)
        func find(_ a: Int) -> Int { var a = a; while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }; return a }
        struct Lat { let i: Int, j: Int; let lat: Double; let opposite: Bool; let kind: Mode; let overtaker: Int?
                     let needR: Double, needL: Double; let ramp: Double; let wide: Double }
        var lats: [Lat] = []
        var crosses: [(Int, Int)] = []
        var seenNow = Set<String>()
        /// Deplasarea laterală crește lin ÎNAINTE să se atingă (de la 1,25× distanța minimă la 1×): fără salturi la
        /// intrarea / ieșirea din conflict și fără colțuri suprapuse cât timp se apropie.
        func ramp(_ lon: Double, _ need: Double) -> Double { max(0, min(1, (1.25 * need - abs(lon)) / (0.25 * need))) }

        // 1. fiecare pereche apropiată: cum stau de fapt
        for i in 0..<n {
            for j in (i + 1)..<n {
                let dx = buses[j].x - buses[i].x, dy = buses[j].y - buses[i].y
                let reach = (radius[i] + radius[j]) * 1.3                       // ≥ 1,25× (rampa începe înainte să se atingă)
                guard abs(dx) < reach, abs(dy) < reach else { continue }
                let c = fwd[i].0 * fwd[j].0 + fwd[i].1 * fwd[j].1
                let k = Self.key(buses[i].id, buses[j].id)
                if c > 0.866 {                                                   // același sens
                    var ax = (fwd[i].0 + fwd[j].0, fwd[i].1 + fwd[j].1)
                    let m = hypot(ax.0, ax.1); ax = (ax.0 / m, ax.1 / m)
                    let rx = (ax.1, -ax.0)                                       // la dreapta
                    let lon = dx * ax.0 + dy * ax.1, lat = dx * rx.0 + dy * rx.1
                    // cât trebuie să fie între ei ca să nu se atingă (din contururi), pe lungime și pe lățime
                    let lonNeed = (lon >= 0 ? ext(i, ax) + ext(j, Self.neg(ax)) : ext(i, Self.neg(ax)) + ext(j, ax)) * 1.02
                    let Lp = (size(i, ax) + size(j, ax)) / 2, Wp = (size(i, rx) + size(j, rx)) / 2
                    let needR = ext(i, rx) + ext(j, Self.neg(rx)) + 0.1 * Wp, needL = ext(i, Self.neg(rx)) + ext(j, rx) + 0.1 * Wp
                    guard abs(lon) < lonNeed * 1.25, abs(lat) < (lat >= 0 ? needR : needL) else { continue }
                    seenNow.insert(k)
                    let prev = pairs[k]
                    // cât de „alături” sunt față de cât de „unul în spatele altuia” (raportat la mărimea desenată)
                    let r = (abs(lat) / Wp) / max(abs(lon) / Lp, 1e-6)
                    let frontTrue: Int = abs(lon) < 0.5 ? (prev.map { $0.front == buses[i].id ? i : j } ?? (buses[i].id > buses[j].id ? i : j))
                                                        : (lon > 0 ? j : i)
                    var mode: Mode
                    var front = buses[frontTrue].id
                    switch prev?.mode {
                    case .passing?:
                        mode = .passing; front = prev!.front                        // depășirea ține până se despart
                    case .queue?:
                        // cel din spate a ajuns la nivelul celui din față (sub o jumătate de autobuz real) sau a trecut de el
                        if prev!.front != front || r > 1.25 || abs(lon) < 6 { mode = .passing; front = prev!.front }
                        else { mode = .queue }
                    case .beside?:
                        mode = r < 0.8 ? .queue : .beside                           // ține minte (fără pâlpâiri)
                    default:
                        mode = r <= 1 ? .queue : .beside
                    }
                    pairs[k] = Pair(mode: mode, front: front, seen: now)
                    switch mode {
                    case .queue: let ri = find(i), rj = find(j); parent[ri] = rj
                    case .beside: lats.append(Lat(i: i, j: j, lat: lat, opposite: false, kind: .beside, overtaker: nil,
                                                  needR: needR, needL: needL, ramp: ramp(lon, lonNeed), wide: Wp))
                    default:
                        let ov = buses[i].id == front ? j : i                         // cel care depășește
                        lats.append(Lat(i: i, j: j, lat: lat, opposite: false, kind: .passing, overtaker: ov,
                                        needR: needR, needL: needL, ramp: ramp(lon, lonNeed), wide: Wp))
                    }
                } else if c < -0.866 {                                           // sens opus
                    let f = fwd[i], rx = (fwd[i].1, -fwd[i].0)
                    let lon = dx * f.0 + dy * f.1, lat = dx * rx.0 + dy * rx.1
                    let lonNeed = lon >= 0 ? ext(i, f) + ext(j, Self.neg(f)) : ext(i, Self.neg(f)) + ext(j, f)
                    let Wp = (size(i, rx) + size(j, rx)) / 2
                    let needR = ext(i, rx) + ext(j, Self.neg(rx)) + 0.1 * Wp, needL = ext(i, Self.neg(rx)) + ext(j, rx) + 0.1 * Wp
                    if abs(lon) < lonNeed * 1.25, abs(lat) < (lat >= 0 ? needR : needL) {
                        lats.append(Lat(i: i, j: j, lat: lat, opposite: true, kind: .beside, overtaker: nil,
                                        needR: needR, needL: needL, ramp: ramp(lon, lonNeed), wide: Wp))
                    }
                } else {
                    crosses.append((i, j))
                }
            }
        }

        // 2. cozile: de la cel din față (sau de la autobuzul ales) spre spate, bară la bară (din contururi)
        var out = [Out](repeating: Out(), count: n)
        var groups: [Int: [Int]] = [:]
        for k in 0..<n { let r = find(k); groups[r, default: []].append(k) }
        for g in groups.values where g.count > 1 {
            let ax = fwd[g[0]], back = Self.neg(fwd[g[0]])
            let s = Dictionary(uniqueKeysWithValues: g.map { ($0, buses[$0].x * ax.0 + buses[$0].y * ax.1) })
            let order = g.sorted { (s[$0]!, buses[$0].id) < (s[$1]!, buses[$1].id) }     // din spate spre față
            /// Distanța dintre centrele a doi vecini din coadă (cel din spate `r`, cel din față `f`).
            func gap(_ r: Int, _ f: Int) -> Double { (ext(f, back) + ext(r, ax)) * 1.02 }
            let ai = order.firstIndex(where: { buses[$0].selected }) ?? order.count - 1
            var disp = [Int: Double]()
            disp[order[ai]] = s[order[ai]]!
            if ai > 0 { for q in stride(from: ai - 1, through: 0, by: -1) { disp[order[q]] = min(s[order[q]]!, disp[order[q + 1]]! - gap(order[q], order[q + 1])) } }
            if ai + 1 < order.count { for q in (ai + 1)..<order.count { disp[order[q]] = max(s[order[q]]!, disp[order[q - 1]]! + gap(order[q - 1], order[q])) } }
            for k in order { out[k].push = max(-1.5 * len[k], min(1.5 * len[k], s[k]! - disp[k]!)) }
        }

        // 3. lateral: sens opus (la dreapta), alături (își păstrează ordinea), depășire (pe stânga)
        var off = [Double](repeating: 0, count: n)
        for _ in 0..<4 {
            for c in lats {
                let si = off[c.i], sj = c.lat + (c.opposite ? -off[c.j] : off[c.j])
                let gapNow = sj - si
                let side: Double
                if c.kind == .passing, let ov = c.overtaker { side = ov == c.i ? 1 : -1 }   // i pe stânga dacă depășește
                else if abs(c.lat) > 0.05 * c.wide { side = c.lat > 0 ? 1 : -1 }            // ordinea REALĂ (nu se inversează)
                else if c.opposite { side = -1 }
                else { side = buses[c.i].id < buses[c.j].id ? 1 : -1 }
                let p = (side > 0 ? c.needR : c.needL) * c.ramp - side * gapNow
                guard p > 0 else { continue }
                // autobuzul ales nu se mută (celălalt face tot drumul); la depășire se mută mai ales cel care depășește
                let w: (Double, Double)
                if buses[c.i].selected { w = (0, 1) }
                else if buses[c.j].selected { w = (1, 0) }
                else if c.kind == .passing, let ov = c.overtaker { w = ov == c.i ? (0.8, 0.2) : (0.2, 0.8) }
                else { w = (0.5, 0.5) }
                off[c.i] = si - side * p * w.0
                let nj = sj + side * p * w.1
                off[c.j] = c.opposite ? -(nj - c.lat) : (nj - c.lat)
            }
        }
        for k in 0..<n { out[k].lateral = max(-1.5 * wid[k], min(1.5 * wid[k], off[k])) }

        // conturul desenat după ocolire (micșorat cu `shrink` pentru verificarea finală: atingerile nu contează)
        func center(_ k: Int) -> V {
            let (fx, fy) = fwd[k]
            return (buses[k].x - fx * out[k].push + fy * out[k].lateral, buses[k].y - fy * out[k].push - fx * out[k].lateral)
        }
        func poly(_ k: Int, shrink: Double = 1) -> [V] {
            let c = center(k)
            return shape[k].map { (c.0 + $0.0 * shrink, c.1 + $0.1 * shrink) }
        }

        // 4. intersecții: cel mai departe de punctul în care se întâlnesc cedează (înapoi pe traseul lui)
        for (i, j) in crosses {
            guard Self.overlap(poly(i), poly(j)) else { continue }
            let k = Self.key(buses[i].id, buses[j].id)
            seenNow.insert(k)
            var yielder: Int
            if let prev = pairs[k], prev.mode == .yield { yielder = prev.front == buses[i].id ? j : i }   // decizia ține
            else {
                // cât mai are fiecare până la punctul în care se întâlnesc direcțiile lor
                let (ax, ay) = fwd[i], (bx, by) = fwd[j]
                let det = ax * (-by) - ay * (-bx)
                guard abs(det) > 1e-6 else { continue }
                let dx = buses[j].x - buses[i].x, dy = buses[j].y - buses[i].y
                let ti = (dx * (-by) - dy * (-bx)) / det
                let px = buses[i].x + ax * ti, py = buses[i].y + ay * ti
                let tj = (px - buses[j].x) * bx + (py - buses[j].y) * by
                yielder = ti > tj ? i : j
            }
            if buses[yielder].selected { yielder = yielder == i ? j : i }
            let other = yielder == i ? j : i
            pairs[k] = Pair(mode: .yield, front: buses[other].id, seen: now)
            // exact cât trebuie (nu în pași): cât timp așteaptă, autobuzul desenat stă pe loc, nu sare înainte-înapoi
            if let iv = Self.overlapInterval(poly(yielder), moving: Self.neg(fwd[yielder]), against: poly(other)), iv.1 > 0 {
                out[yielder].push = min(1.5 * len[yielder], out[yielder].push + iv.1 + 0.02 * len[yielder])
            }
        }

        // 5. ce se mai suprapune (limite atinse, mai mulți înghesuiți): cel din spate se mai trage înapoi. Sensul opus
        //    rămâne doar lateral (se întâlnesc și trec unul pe lângă altul – rampa de mai sus).
        for _ in 0..<3 {
            var moved = false
            for i in 0..<n {
                for j in (i + 1)..<n where fwd[i].0 * fwd[j].0 + fwd[i].1 * fwd[j].1 >= -0.866 {
                    let ci = center(i), cj = center(j), reach = (radius[i] + radius[j]) * 1.05
                    guard abs(cj.0 - ci.0) < reach, abs(cj.1 - ci.1) < reach,
                          Self.overlap(poly(i, shrink: 0.95), poly(j, shrink: 0.95)) else { continue }
                    // cel din spate: celălalt e mai mult în fața lui decât e el în fața celuilalt
                    let aheadOfI = (cj.0 - ci.0) * fwd[i].0 + (cj.1 - ci.1) * fwd[i].1
                    let aheadOfJ = (ci.0 - cj.0) * fwd[j].0 + (ci.1 - cj.1) * fwd[j].1
                    var b = aheadOfI > aheadOfJ || (aheadOfI == aheadOfJ && buses[i].id < buses[j].id) ? i : j
                    var dir = 1.0                                                   // înapoi
                    if buses[b].selected { b = b == i ? j : i; dir = -1 }           // autobuzul ales stă: celălalt merge înainte
                    if buses[b].selected { continue }
                    let o = b == i ? j : i
                    let m = dir > 0 ? Self.neg(fwd[b]) : fwd[b]
                    guard let iv = Self.overlapInterval(poly(b), moving: m, against: poly(o)), iv.1 > 0 else { continue }
                    let next = max(-1.5 * len[b], min(1.5 * len[b], out[b].push + dir * (iv.1 + 0.02 * len[b])))
                    if next != out[b].push { out[b].push = next; moved = true }
                }
            }
            if !moved { break }
        }

        // perechile care nu mai sunt în conflict se uită după 3 s
        for k in seenNow { pairs[k]?.seen = now }
        pairs = pairs.filter { now - $0.value.seen <= 3 }

        var result: [String: Out] = [:]
        for k in 0..<n where out[k] != Out() || buses[k].selected { result[buses[k].id] = out[k] }
        return result
    }

    /// Două poligoane convexe (colțurile în ordine) se suprapun? (teorema axei de separare)
    static func overlap(_ a: [V], _ b: [V]) -> Bool {
        for poly in [a, b] {
            for k in 0..<poly.count {
                let (x1, y1) = poly[k], (x2, y2) = poly[(k + 1) % poly.count]
                let nx = y2 - y1, ny = x1 - x2
                var amin = Double.infinity, amax = -Double.infinity, bmin = Double.infinity, bmax = -Double.infinity
                for p in a { let v = nx * p.0 + ny * p.1; amin = min(amin, v); amax = max(amax, v) }
                for p in b { let v = nx * p.0 + ny * p.1; bmin = min(bmin, v); bmax = max(bmax, v) }
                if amax < bmin || bmax < amin { return false }
            }
        }
        return true
    }

    /// Mutând poligonul `a` cu `s` × `m` (m vector unitar), pentru ce valori ale lui `s` atinge poligonul `b`? Intervalul
    /// (din teorema axei de separare, pe fiecare latură); nil = nu se ating oricât l-am muta. Ca să-l scoți: `s` = capătul.
    static func overlapInterval(_ a: [V], moving m: V, against b: [V]) -> (Double, Double)? {
        var lo = -Double.infinity, hi = Double.infinity
        for poly in [a, b] {
            for k in 0..<poly.count {
                let (x1, y1) = poly[k], (x2, y2) = poly[(k + 1) % poly.count]
                let nx = y2 - y1, ny = x1 - x2
                var amin = Double.infinity, amax = -Double.infinity, bmin = Double.infinity, bmax = -Double.infinity
                for p in a { let v = nx * p.0 + ny * p.1; amin = min(amin, v); amax = max(amax, v) }
                for p in b { let v = nx * p.0 + ny * p.1; bmin = min(bmin, v); bmax = max(bmax, v) }
                let kk = m.0 * nx + m.1 * ny
                if abs(kk) < 1e-12 {
                    if amax < bmin || bmax < amin { return nil }
                    continue
                }
                let s1 = (bmin - amax) / kk, s2 = (bmax - amin) / kk
                lo = max(lo, min(s1, s2)); hi = min(hi, max(s1, s2))
                if lo > hi { return nil }
            }
        }
        return (lo, hi)
    }

    /// Înfășurătoarea convexă a unor puncte (lanțul monoton): conturul machetei + insigna de pe acoperiș.
    static func convexHull(_ pts: [V]) -> [V] {
        let p = pts.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        guard p.count > 2 else { return p }
        func cross(_ o: V, _ a: V, _ b: V) -> Double { (a.0 - o.0) * (b.1 - o.1) - (a.1 - o.1) * (b.0 - o.0) }
        var lower: [V] = [], upper: [V] = []
        for q in p {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

/// De câte ori pe secundă mutăm autobuzele pe ecran (9 dec seara): după viteza REALĂ a celui mai rapid autobuz din
/// ecran, nu după zoom. Ținta: pași de cel mult 1 pt (Economie 2 pt, Fluid 0,5 pt) – sub ce vede ochiul.
///
/// Măsurat (2 ore): 36,5% din autobuze stau; în mers mediana 5 m/s, p90 10 m/s; cel mai rapid din tot orașul ~12 m/s.
/// La ~12 m/s: zoom 12 → 1/s, 13 → 2/s, 14 → 4/s, 15 → 8/s, 16 → 15/s (înainte: 5, 5, 10, 10, 10 în Normal).
/// Toate autobuzele din ecran oprite → 1/s. Când harta e acoperită (panou mare, foi) → cel mult 2/s.
/// Modul 3D desenează aceleași imagini ca harta plată (fără machete ridicate) → aceleași limite.
enum FrameRate {
    /// 18 dec (David: „super super smooth”): pașii erau de 1 pt (3 pixeli pe un iPhone) – la zoom 14–15 un autobuz
    /// sărea vizibil de 3–4 ori pe secundă. Acum pasul e de un pixel (Normal) / o jumătate de pixel (Fluid), cu limite
    /// de 24 / 60 de cadre pe secundă (24/s: pași de ≤ 1,5 px chiar și de aproape, la jumătate din procesorul a 60/s);
    /// Economie rămâne la pași de 2 pt, cel mult 4/s.
    static func buses(maxSpeed: Double, metersPerPoint mpp: Double, mode: EnergyMode,
                      animating: Bool, cameraMoving: Bool, covered: Bool, scale: Double = 3) -> Float {
        let step: Double, cap: Double, smooth: Double
        let px = 1 / max(1, scale)                                    // un pixel, în puncte
        switch mode {
        case .economy: step = 2; cap = 4; smooth = 4
        case .normal: step = px; cap = 24; smooth = 20
        case .fluid: step = px / 2; cap = 60; smooth = 30
        }
        var fps = mpp > 0 && maxSpeed.isFinite ? (maxSpeed / mpp / step).rounded(.up) : 1
        if animating || cameraMoving { fps = max(fps, smooth) }      // rotiri, ocoliri, autobuze care intră în ecran
        fps = min(cap, max(1, fps))
        if covered { fps = min(fps, 2) }
        return Float(fps)
    }
}

/// Direcția desenată a unui autobuz (9 dec noaptea; David: „se mai învârt și sar fără motiv”). Măsurat, cauzele:
/// vârfuri de câțiva metri în trasee (14 din 69), direcția luată din segmentul curent (nu din coardă), direcția
/// împrumutată de la alt punct al traseului când autobuzul e tras înapoi (nenetezită), direcții vechi când un autobuz
/// reintră în ecran și cadrul care pâlpâie la granița dintre două imagini. Aici: netezire cu viteză limitată, regula
/// „oprit nu se întoarce pe loc” și histerezis la alegerea cadrului.
enum BusHeading {
    /// Diferența cea mai scurtă de la `a` la `b`, în (−180, 180].
    static func delta(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d <= -180 { d += 360 }
        return d
    }
    static func norm(_ a: Double) -> Double { let r = a.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }

    /// Un pas spre țintă: exponențial (τ) dar cel mult `maxRate` grade pe secundă – un colț se ia ca un viraj, nu ca un salt.
    static func approach(_ cur: Double, to target: Double, dt: Double, tau: Double, maxRate: Double) -> Double {
        let d = delta(cur, target)
        let cap = maxRate * dt
        return norm(cur + max(-cap, min(cap, d * (1 - exp(-dt / tau)))))
    }

    /// Ținta de urmat: un autobuz OPRIT nu se întoarce pe loc (> 100°) – cursa nouă de la capăt de linie sau zgomotul
    /// GPS îl roteau; se întoarce când pornește.
    static func target(current: Double?, wanted: Double?, moving: Bool) -> Double? {
        guard let wanted else { return current }
        if let current, !moving, abs(delta(current, wanted)) > 100 { return current }
        return wanted
    }

    /// Cadrul (din 36) și rotirea fină rămasă; păstrăm cadrul curent cât timp direcția e la ≤ 6,5° de el (pragul dintre
    /// cadre e la 5° → fără pâlpâiri când direcția tremură în jurul pragului).
    static func frame(_ bearing: Double, current: Int?, count: Int = 36) -> (index: Int, residual: Double) {
        let step = 360 / Double(count)
        if let current, abs(delta(Double(current) * step, bearing)) <= step * 0.65 {
            return (current, delta(Double(current) * step, bearing))
        }
        let b = norm(bearing)
        let i = Int((b / step).rounded()) % count
        return (i, delta(Double(i) * step, b))
    }
}
