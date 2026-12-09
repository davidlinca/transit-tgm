import Foundation

// Regulile hărții fără MapLibre (testate în TransitTGMTests): ocolirea autobuzelor și ritmul de desenare.

/// Autobuzele nu se suprapun și arată cum stau de fapt unul față de altul (v2, 9 dec seara; David: „să nu fie unul în
/// dreptul celuilalt când de fapt sunt unul în spatele celuilalt”).
///
/// Măsurat pe date reale (2 ore): 85% din perechile de autobuze apropiate în același sens sunt UNUL ÎN SPATELE
/// CELUILALT (abatere laterală medie 3,3 m, pe lungime 19 m) – v1 le muta lateral, deci le arăta alături. Și ~3 depășiri
/// pe minut în tot orașul, 93% pe lângă un autobuz oprit (în stații).
///
/// Regulile, după cum stau de fapt (poziția reală, nu cea desenată):
/// - **în coadă** (același sens, mai mult unul în spatele altuia decât alături): cel din față rămâne unde e, cei din
///   spate se trag ÎNAPOI pe traseul lor, cât să nu se suprapună („bară la bară”); dacă e ales un autobuz, el rămâne
///   pe loc și ceilalți se așază în jurul lui. Cel din față e desenat deasupra.
/// - **depășire** (cel din spate ajunge la nivelul celui din față sau trece de el): cel care depășește trece pe stânga,
///   lin, apoi revine – nu sare peste celălalt. Până atunci stă „la coadă” (dacă oprește în spatele lui, rămâne coadă).
/// - **alături** (același sens, mai mult alături decât în coadă – benzi, străzi paralele): se depărtează lateral.
/// - **sens opus**: fiecare se dă la dreapta lui (se întâlnesc pe benzi, cum e și în realitate).
/// - **intersecții** (direcții perpendiculare care se suprapun): cel mai departe de intersecție „cedează” – se trage
///   înapoi pe traseul lui până nu se mai suprapun.
/// Limite: cel mult 1,5 lungimi înapoi și o bandă și jumătate lateral; peste ele, se suprapun (cel din față deasupra).
/// Deciziile se țin minte cât timp perechea e în conflict (fără pâlpâiri când stau aproape de limită).
///
/// Testat pe 13 momente reale (538 de autobuze), v1 → v2: suprapuneri rămase la zoom 14/15/16: 92/41/26 → 58/30/11
/// (din 206/110/60 fără nimic); perechi în coadă arătate alături: 68/65/46% → 10/6/8%; ordinea schimbată: 0; mutare
/// medie 6 → 12 pt. Simulat în timp (depășire, coadă la stație, sens opus, intersecție): fără salturi după netezire.
final class Declutter {
    struct Bus {
        let id: String
        let x: Double, y: Double          // metri (est, nord), în jurul centrului hărții
        let heading: Double               // grade, 0 = nord
        var selected = false
    }
    struct Out: Equatable {
        var push = 0.0                     // m înapoi pe traseul lui (negativ = înainte)
        var lateral = 0.0                  // m la dreapta sensului de mers
        var z = 0                          // ordinea de desenare (mai mare = deasupra)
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

    func solve(_ buses: [Bus], length L: Double, width W: Double, now: Double) -> [String: Out] {
        let n = buses.count
        guard n > 1, L > 0, W > 0 else { return [:] }
        let fwd = buses.map { b -> (Double, Double) in let h = b.heading * .pi / 180; return (sin(h), cos(h)) }
        var parent = Array(0..<n)
        func find(_ a: Int) -> Int { var a = a; while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }; return a }
        struct Lat { let i: Int, j: Int; let lat: Double; let opposite: Bool; let kind: Mode; let overtaker: Int? }
        var lats: [Lat] = []
        var crosses: [(Int, Int)] = []
        var seenNow = Set<String>()

        // 1. fiecare pereche apropiată: cum stau de fapt
        for i in 0..<n {
            for j in (i + 1)..<n {
                let dx = buses[j].x - buses[i].x, dy = buses[j].y - buses[i].y
                guard abs(dx) < L * 1.3, abs(dy) < L * 1.3 else { continue }
                let c = fwd[i].0 * fwd[j].0 + fwd[i].1 * fwd[j].1
                let k = Self.key(buses[i].id, buses[j].id)
                if c > 0.866 {                                                   // același sens
                    var ax = (fwd[i].0 + fwd[j].0, fwd[i].1 + fwd[j].1)
                    let m = hypot(ax.0, ax.1); ax = (ax.0 / m, ax.1 / m)
                    let lon = dx * ax.0 + dy * ax.1, lat = dx * ax.1 - dy * ax.0
                    guard abs(lon) < L * 1.02, abs(lat) < W * 1.1 else { continue }
                    seenNow.insert(k)
                    let prev = pairs[k]
                    // cât de „alături” sunt față de cât de „unul în spatele altuia” (raportat la mărimea machetei)
                    let r = (abs(lat) / W) / max(abs(lon) / L, 1e-6)
                    let frontTrue: Int = abs(lon) < 0.5 ? (prev.map { $0.front == buses[i].id ? i : j } ?? (buses[i].id > buses[j].id ? i : j))
                                                        : (lon > 0 ? j : i)
                    var mode: Mode
                    var front = buses[frontTrue].id
                    switch prev?.mode {
                    case .passing?:
                        mode = .passing; front = prev!.front                        // depășirea ține până se despart
                    case .queue?:
                        // cel din spate a ajuns la nivelul celui din față (sub o jumătate de autobuz) sau a trecut de el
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
                    case .beside: lats.append(Lat(i: i, j: j, lat: lat, opposite: false, kind: .beside, overtaker: nil))
                    default:
                        let ov = buses[i].id == front ? j : i                         // cel care depășește
                        lats.append(Lat(i: i, j: j, lat: lat, opposite: false, kind: .passing, overtaker: ov))
                    }
                } else if c < -0.866 {                                           // sens opus
                    let (fx, fy) = fwd[i]
                    let lon = dx * fx + dy * fy, lat = dx * fy - dy * fx
                    if abs(lon) < L, abs(lat) < W * 1.1 { lats.append(Lat(i: i, j: j, lat: lat, opposite: true, kind: .beside, overtaker: nil)) }
                } else {
                    crosses.append((i, j))
                }
            }
        }

        // 2. cozile: de la cel din față (sau de la autobuzul ales) spre spate, bară la bară
        var out = [Out](repeating: Out(), count: n)
        var groups: [Int: [Int]] = [:]
        for k in 0..<n { let r = find(k); groups[r, default: []].append(k) }
        let gap = L * 0.92
        for g in groups.values where g.count > 1 {
            let ax = fwd[g[0]]
            let s = Dictionary(uniqueKeysWithValues: g.map { ($0, buses[$0].x * ax.0 + buses[$0].y * ax.1) })
            let order = g.sorted { (s[$0]!, buses[$0].id) < (s[$1]!, buses[$1].id) }     // din spate spre față
            let ai = order.firstIndex(where: { buses[$0].selected }) ?? order.count - 1
            var disp = [Int: Double]()
            disp[order[ai]] = s[order[ai]]!
            if ai > 0 { for q in stride(from: ai - 1, through: 0, by: -1) { disp[order[q]] = min(s[order[q]]!, disp[order[q + 1]]! - gap) } }
            if ai + 1 < order.count { for q in (ai + 1)..<order.count { disp[order[q]] = max(s[order[q]]!, disp[order[q - 1]]! + gap) } }
            for (rank, k) in order.enumerated() {
                out[k].push = max(-1.5 * L, min(1.5 * L, s[k]! - disp[k]!))
                out[k].z = rank + 1
            }
        }

        // 3. lateral: sens opus (la dreapta), alături (își păstrează ordinea), depășire (pe stânga)
        var off = [Double](repeating: 0, count: n)
        let need = W * 1.1
        for _ in 0..<4 {
            for c in lats {
                let si = off[c.i], sj = c.lat + (c.opposite ? -off[c.j] : off[c.j])
                let gapNow = sj - si
                guard abs(gapNow) < need else { continue }
                let side: Double
                if c.kind == .passing, let ov = c.overtaker { side = ov == c.i ? 1 : -1 }   // i pe stânga dacă depășește
                else if abs(gapNow) > 0.05 * W { side = gapNow > 0 ? 1 : -1 }
                else if c.opposite { side = -1 }
                else { side = buses[c.i].id < buses[c.j].id ? 1 : -1 }
                let p = need - abs(gapNow)
                // autobuzul ales nu se mută (celălalt face tot drumul); la depășire se mută mai ales cel care depășește
                let w: (Double, Double)
                if buses[c.i].selected { w = (0, 1) }
                else if buses[c.j].selected { w = (1, 0) }
                else if c.kind == .passing, let ov = c.overtaker { w = ov == c.i ? (0.8, 0.2) : (0.2, 0.8) }
                else { w = (0.5, 0.5) }
                let (wi, wj) = w
                let ni = si - side * p * wi, nj = sj + side * p * wj
                off[c.i] = ni
                off[c.j] = c.opposite ? -(nj - c.lat) : (nj - c.lat)
            }
        }
        for k in 0..<n { out[k].lateral = max(-1.5 * W, min(1.5 * W, off[k])) }

        // 4. intersecții: cel mai departe de punctul în care se întâlnesc cedează (înapoi pe traseul lui)
        func rect(_ k: Int) -> [(Double, Double)] {
            let (fx, fy) = fwd[k], (rx, ry) = (fwd[k].1, -fwd[k].0)
            let cx = buses[k].x - fx * out[k].push + rx * out[k].lateral, cy = buses[k].y - fy * out[k].push + ry * out[k].lateral
            let hl = L * 0.5, hw = W * 0.5                                    // macheta întreagă: separare clară
            return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { (cx + $0.0 * rx * hw + $0.1 * fx * hl, cy + $0.0 * ry * hw + $0.1 * fy * hl) }
        }
        for (i, j) in crosses {
            guard Self.overlap(rect(i), rect(j)) else { continue }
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
            let start = out[yielder].push
            var solved = false
            for step in 1...15 {
                out[yielder].push = min(1.5 * L, start + Double(step) * 0.1 * L)
                if !Self.overlap(rect(yielder), rect(other)) { solved = true; break }
            }
            if !solved { out[yielder].push = start }
            out[other].z = max(out[other].z, out[yielder].z + 1)
        }

        // perechile care nu mai sunt în conflict se uită după 3 s
        for k in seenNow { pairs[k]?.seen = now }
        pairs = pairs.filter { now - $0.value.seen <= 3 }

        var result: [String: Out] = [:]
        for k in 0..<n where out[k] != Out() || buses[k].selected { result[buses[k].id] = out[k] }
        return result
    }

    /// Două dreptunghiuri (colțurile în ordine) se suprapun? (teorema axei de separare)
    static func overlap(_ a: [(Double, Double)], _ b: [(Double, Double)]) -> Bool {
        for poly in [a, b] {
            for k in 0..<poly.count {
                let (x1, y1) = poly[k], (x2, y2) = poly[(k + 1) % poly.count]
                let nx = y2 - y1, ny = x1 - x2
                let pa = a.map { nx * $0.0 + ny * $0.1 }, pb = b.map { nx * $0.0 + ny * $0.1 }
                if pa.max()! < pb.min()! || pb.max()! < pa.min()! { return false }
            }
        }
        return true
    }
}

/// De câte ori pe secundă mutăm autobuzele pe ecran (9 dec seara): după viteza REALĂ a celui mai rapid autobuz din
/// ecran, nu după zoom. Ținta: pași de cel mult 1 pt (Economie 2 pt, Fluid 0,5 pt) – sub ce vede ochiul.
///
/// Măsurat (2 ore): 36,5% din autobuze stau; în mers mediana 5 m/s, p90 10 m/s; cel mai rapid din tot orașul ~12 m/s.
/// La ~12 m/s: zoom 12 → 1/s, 13 → 2/s, 14 → 4/s, 15 → 8/s, 16 → 15/s (înainte: 5, 5, 10, 10, 10 în Normal).
/// Toate autobuzele din ecran oprite → 1/s. Când harta e acoperită (panou mare, foi) → cel mult 2/s.
enum FrameRate {
    static func buses(maxSpeed: Double, metersPerPoint mpp: Double, mode: EnergyMode,
                      animating: Bool, cameraMoving: Bool, covered: Bool, threeDClose: Bool) -> Float {
        let step: Double, cap: Double, smooth: Double
        switch mode {
        case .economy: step = 2; cap = 4; smooth = 4
        case .normal: step = 1; cap = threeDClose ? 10 : 20; smooth = 10
        case .fluid: step = 0.5; cap = threeDClose ? 20 : 60; smooth = 30
        }
        var fps = mpp > 0 && maxSpeed.isFinite ? (maxSpeed / mpp / step).rounded(.up) : 1
        if animating || cameraMoving { fps = max(fps, smooth) }      // rotiri, ocoliri, autobuze care intră în ecran
        fps = min(cap, max(1, fps))
        if covered { fps = min(fps, 2) }
        return Float(fps)
    }
}
