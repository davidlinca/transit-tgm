import Foundation

// Regulile hărții fără MapLibre (testate în TransitTGMTests): ocolirea autobuzelor și ritmul de desenare.

/// Autobuzele nu trec unul prin altul (9 dec seara, cererea lui David).
///
/// Măsurat pe date reale (2 ore, 718 momente, ~57 de autobuze odată): în medie 9,3 perechi de autobuze la < 30 m
/// (unde machetele se suprapun pe ecran): 75% cu un autobuz oprit (stații, capete), 15% în același sens pe linii
/// diferite (aceeași stradă), 8% în sens opus, 2% în intersecții; aceeași linie, același sens: 2 perechi din 6.665
/// → nu avem nevoie de „coadă” pe linie, doar de ocolire.
///
/// Regula (ca în trafic, pe dreapta): doar lateral – niciodată înainte/înapoi, ca poziția pe traseu și minutele să
/// rămână adevărate.
/// - sens opus pe aceeași stradă: fiecare se dă la dreapta lui → se întâlnesc „pe benzi”, nu se suprapun;
/// - același sens: cel din spate trece pe stânga (depășire), cel din față se dă puțin la dreapta; după ce s-au
///   despărțit, revin pe mijloc;
/// - perpendiculare (intersecții): trec unul peste altul o secundă – nu le mutăm.
/// Se suprapun parțial, „în coadă” (ca în stație), dacă sunt unul în spatele altuia la ≥ 60% din lungime.
enum Declutter {
    struct Bus {
        let id: String
        let x: Double, y: Double          // metri (est, nord), în jurul centrului hărții
        let heading: Double               // grade, 0 = nord
    }

    /// Deplasarea laterală țintă (m, + = la dreapta sensului de mers); lipsă = 0.
    /// `length` / `width`: mărimea machetei pe ecran, în metri, la zoomul de acum.
    static func lateral(_ buses: [Bus], length L: Double, width W: Double) -> [String: Double] {
        let n = buses.count
        guard n > 1, L > 0, W > 0 else { return [:] }
        let fwd = buses.map { b -> (Double, Double) in let h = b.heading * .pi / 180; return (sin(h), cos(h)) }
        struct Conflict { let i: Int, j: Int; let opposite: Bool; let lat: Double; let ahead: Double }
        var conflicts: [Conflict] = []
        let need = W * 1.1
        for i in 0..<n {
            for j in (i + 1)..<n {
                let dx = buses[j].x - buses[i].x, dy = buses[j].y - buses[i].y
                guard abs(dx) < L * 1.2, abs(dy) < L * 1.2 else { continue }
                let cosD = fwd[i].0 * fwd[j].0 + fwd[i].1 * fwd[j].1
                let opposite = cosD < -0.866, parallel = cosD > 0.866          // ±30°
                guard opposite || parallel else { continue }                  // intersecții: le lăsăm
                let (fx, fy) = fwd[i]
                let lon = dx * fx + dy * fy                                   // cât de în fața lui i e j
                let lat = dx * fy - dy * fx                                   // cât de la dreapta lui i e j
                guard abs(lon) < (opposite ? L : 0.6 * L), abs(lat) < need else { continue }
                conflicts.append(Conflict(i: i, j: j, opposite: opposite, lat: lat, ahead: lon))
            }
        }
        guard !conflicts.isEmpty else { return [:] }
        var off = [Double](repeating: 0, count: n)
        for _ in 0..<4 {                                                      // câteva treceri (grupuri de 3+)
            for c in conflicts {
                // poziția laterală a fiecăruia în sistemul lui i (dreapta lui i = +)
                let si = off[c.i]
                let sj = c.lat + (c.opposite ? -off[c.j] : off[c.j])
                let gap = sj - si
                guard abs(gap) < need else { continue }
                let side: Double
                if abs(gap) > 0.05 * W { side = gap > 0 ? 1 : -1 }            // păstrăm ordinea pe care o au deja
                else if c.opposite { side = -1 }                              // fiecare la dreapta lui
                else if abs(c.ahead) > 0.01 { side = c.ahead > 0 ? 1 : -1 }   // cel din spate trece pe stânga
                else { side = buses[c.i].id < buses[c.j].id ? 1 : -1 }        // la egalitate: mereu la fel
                let push = (need - abs(gap)) / 2
                let ni = si - side * push, nj = sj + side * push
                off[c.i] = ni
                off[c.j] = c.opposite ? -(nj - c.lat) : (nj - c.lat)
            }
        }
        var out: [String: Double] = [:]
        for (k, o) in off.enumerated() where abs(o) > 1e-6 { out[buses[k].id] = max(-1.5 * W, min(1.5 * W, o)) }
        return out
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
