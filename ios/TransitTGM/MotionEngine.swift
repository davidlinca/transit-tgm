import Foundation
import CoreLocation

/// Motorul de mișcare nativ (v3, 8 dec seara) – principiile Uber/Gojek:
/// - fiecare poziție GPS e proiectată pe traseul liniei (toleranță 60 m) → distanța parcursă pe traseu;
/// - redăm momentul „acum − întârziere” (q80 interval + q80 latență + 1 s, între 8 și 22 s, pe vehicul), deci
///   între două poziții reale autobuzul merge pe stradă, nu taie colțuri și nu trece prin clădiri;
/// - dacă următoarea poziție întârzie, continuă cu viteza lui și frânează lin (max 150 m);
/// - nu merge niciodată înapoi; recuperează cu cel mult 18 m/s (după o înghețare a sursei); salt mare (> 600 m înainte,
///   > 300 m înapoi) sau alt traseu → mutare directă;
/// - fără traseu (ocol, garaj): linie dreaptă între poziții.
/// Calcul în două viteze: `tick` o dată pe secundă (keyframe: unde e acum și unde va fi peste 1 s),
/// `pose` la fiecare cadru (doar interpolare + citirea punctului de pe traseu – foarte ieftin).
final class MotionEngine {
    struct Pose { let coordinate: CLLocationCoordinate2D; let bearing: Double? }

    private struct Fix { let t: TimeInterval; let lat: Double; let lon: Double; let along: Double? }
    private final class Track {
        var fixes: [Fix] = []
        var intervals: [Double] = []
        var latencies: [Double] = []
        var lag: Double = 15
        var shapeID: String?
        // Filtru Kalman pe distanța de-a lungul traseului (stare: poziție s, viteză v; covarianța P)
        var kT: TimeInterval?
        var kS: Double = 0, kV: Double = 0
        var p11: Double = 0, p12: Double = 0, p22: Double = 0
    }
    /// Parametrii filtrului, aleși pe date reale (9 dec, 27.324 de predicții din ultimele 2 ore, toate liniile):
    /// zgomotul de accelerație q = 6, zgomotul GPS r = 16 m² (≈ 4 m), frânare cu τ = 30 s, maxim 150 m.
    /// Eroarea poziției prezise 5–60 s înainte: mediana 32,1 → 28,0 m, p90 119 → 97 m, media 47,5 → 40,4 m
    /// față de metoda veche (viteza din ultimele două poziții, frânare cu τ = 8 s).
    private static let kQ = 6.0, kR = 16.0, brakeTau = 30.0
    /// Segmentul de 1 s pe care îl parcurge autobuzul pe ecran.
    private struct Keyframe {
        let shapeID: String?
        let t0: TimeInterval
        let a0: Double, a1: Double                       // pe traseu (m)
        let c0: CLLocationCoordinate2D, c1: CLLocationCoordinate2D   // fără traseu
        /// Durează 1,05 s, nu 1 s: timerul de 1 Hz mai întârzie câteva zeci de ms, iar autobuzele stăteau pe loc în
        /// golul ăsta (o mică sacadare la fiecare secundă). Diferența de viteză (5%) se recuperează la fiecare tick.
        func u(_ now: TimeInterval) -> Double { min(1, max(0, (now - t0) / 1.05)) }
    }

    let shapes: ShapeStore
    private var tracks: [String: Track] = [:]
    private var frames: [String: Keyframe] = [:]
    private var snapNext = true
    /// Cât de în urmă redăm, maxim (s). În Economie pozițiile vin la 20 s, deci mai mult.
    var maxLag: Double = 22

    init(shapes: ShapeStore) { self.shapes = shapes }

    // MARK: - Date noi
    func update(id: String, lat: Double, lon: Double, shapeID: String?, gpsTime: Date, receivedAt: Date) {
        let tr = tracks[id] ?? { let x = Track(); tracks[id] = x; return x }()
        let sid = shapeID.flatMap { shapes.shapes[$0] != nil ? $0 : nil }
        if tr.shapeID != sid {                                         // altă cursă / alt traseu
            tr.shapeID = sid
            tr.kT = nil
            tr.fixes = tr.fixes.last.map { [Fix(t: $0.t, lat: $0.lat, lon: $0.lon, along: project(sid, $0.lat, $0.lon, near: nil))] } ?? []
        }
        let t = gpsTime.timeIntervalSince1970
        if let last = tr.fixes.last {
            guard t > last.t + 0.5 else { return }                     // aceeași poziție, primită din nou
            tr.intervals.append(t - last.t); if tr.intervals.count > 20 { tr.intervals.removeFirst() }
        }
        tr.latencies.append(max(0, receivedAt.timeIntervalSince1970 - t)); if tr.latencies.count > 20 { tr.latencies.removeFirst() }
        var along = project(sid, lat, lon, near: tr.fixes.last?.along)
        if let a = along { kalman(tr, t: t, z: a) }
        if let a = along, let p = tr.fixes.last?.along, a < p, p - a < 300 { along = p }   // zgomot GPS înapoi → pe loc
        tr.fixes.append(Fix(t: t, lat: lat, lon: lon, along: along))
        if tr.fixes.count > 12 { tr.fixes.removeFirst(tr.fixes.count - 12) }
        let target = min(maxLag, max(8, Self.q80(tr.intervals, fallback: 12) + Self.q80(tr.latencies, fallback: 3) + 1))
        tr.lag += (target - tr.lag) * 0.2
    }

    /// Schimbă doar traseul (din `vehicles_live`), fără poziție nouă.
    func setShape(id: String, shapeID: String?) {
        guard let tr = tracks[id], let last = tr.fixes.last else { return }
        update(id: id, lat: last.lat, lon: last.lon, shapeID: shapeID, gpsTime: Date(timeIntervalSince1970: last.t), receivedAt: Date())
    }

    func remove(id: String) { tracks[id] = nil; frames[id] = nil }
    func resync() { snapNext = true }

    private func project(_ sid: String?, _ lat: Double, _ lon: Double, near: Double?) -> Double? {
        guard let sid, let shape = shapes.shapes[sid] else { return nil }
        let p = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard let pr = shape.project(p, near: near) ?? shape.project(p), pr.dist <= 60 else { return nil }
        return pr.along
    }

    /// Kalman 1D cu viteză constantă (ca la Uber: „Kalman filtering” peste poziții rare și zgomotoase):
    /// netezește saltul GPS și dă o viteză mai bună pentru estimarea dintre poziții (dead reckoning).
    /// Poziție suspectă (inovație > 4σ) → o credem de 10 ori mai puțin, nu o aruncăm.
    private func kalman(_ tr: Track, t: TimeInterval, z: Double) {
        let q = Self.kQ, r0 = Self.kR
        guard let t0 = tr.kT, t - t0 <= 120, abs(z - tr.kS) <= 500 else {
            tr.kT = t; tr.kS = z; tr.kV = 0; tr.p11 = r0; tr.p12 = 0; tr.p22 = 25
            return
        }
        let dt = t - t0
        guard dt >= 0.5 else { return }
        tr.kS += tr.kV * dt
        tr.p11 += dt * 2 * tr.p12 + dt * dt * tr.p22 + q * dt * dt * dt / 3
        tr.p12 += dt * tr.p22 + q * dt * dt / 2
        tr.p22 += q * dt
        let y = z - tr.kS
        var sS = tr.p11 + r0
        if abs(y) > 4 * sqrt(sS) { sS = tr.p11 + r0 * 10 }
        let k1 = tr.p11 / sS, k2 = tr.p12 / sS
        tr.kS += k1 * y
        tr.kV = min(20, max(-2, tr.kV + k2 * y))
        tr.p22 -= k2 * tr.p12
        tr.p12 *= (1 - k1)
        tr.p11 *= (1 - k1)
        tr.kT = t
    }

    // MARK: - O dată pe secundă
    func tick(now date: Date = Date()) {
        let now = date.timeIntervalSince1970, snap = snapNext
        snapNext = false
        for (id, tr) in tracks {
            guard let last = tr.fixes.last else { continue }
            let t = snap ? last.t : now + 1 - tr.lag
            let prev = frames[id]
            if let sid = tr.shapeID, let shape = shapes.shapes[sid], let target = alongAt(tr, t) {
                var a0 = target, a1 = target
                if !snap, let p = prev, p.shapeID == sid {
                    a0 = p.a0 + (p.a1 - p.a0) * p.u(now)
                    let gap = target - a0
                    if gap >= -300 && gap <= 600 {
                        a1 = max(target, a0)                                    // niciodată înapoi
                        // Recuperare cu viteză de autobuz (9 dec seara, David: „nu încarcă, apoi boom se mișcă toate”).
                        // Sursa de poziții îngheață de ~2 ori pe oră (măsurat: 17 înghețări ≥ 30 s în 24 h, 1–1,5 min,
                        // pe la :20 și :50); la revenire toate autobuzele „știau” dintr-odată unde sunt și săreau până
                        // la 300 m într-o secundă, toate deodată. Acum: cel mult 18 m/s (sau 1,6 × viteza lui).
                        // Reluat pe pozițiile reale din cele două înghețări de azi (14:51, 15:21): autobuze care sar
                        // în aceeași secundă 43 → 0–1, viteza maximă afișată 298 → 18–20 m/s, salturi peste 300 m
                        // 31/16 → 14/2; în mers normal: identic în 99% din cadre.
                        a1 = min(a1, a0 + max(18, 1.6 * max(0, tr.kV)))
                    } else { a0 = target }
                }
                a1 = min(a1, shape.length)
                frames[id] = Keyframe(shapeID: sid, t0: now, a0: a0, a1: a1, c0: shape.point(at: a0).0, c1: shape.point(at: a1).0)
            } else {
                let c1 = straightAt(tr, t)
                var c0 = c1
                if !snap, let p = prev, p.shapeID == nil {
                    let u = p.u(now)
                    c0 = CLLocationCoordinate2D(latitude: p.c0.latitude + (p.c1.latitude - p.c0.latitude) * u,
                                                longitude: p.c0.longitude + (p.c1.longitude - p.c0.longitude) * u)
                }
                frames[id] = Keyframe(shapeID: nil, t0: now, a0: 0, a1: 0, c0: c0, c1: c1)
            }
        }
        for id in frames.keys where tracks[id] == nil { frames[id] = nil }
    }

    // MARK: - La fiecare cadru
    func pose(_ id: String, now: TimeInterval) -> Pose? {
        guard let k = frames[id] else { return nil }
        let u = k.u(now)
        if let sid = k.shapeID, let shape = shapes.shapes[sid] {
            let a = k.a0 + (k.a1 - k.a0) * u
            // direcția: coarda pe ±8 m de traseu (fără rotiri bruște la zigzaguri / colțuri ascuțite)
            return Pose(coordinate: shape.point(at: a).0, bearing: shape.heading(at: a))
        }
        let c = CLLocationCoordinate2D(latitude: k.c0.latitude + (k.c1.latitude - k.c0.latitude) * u,
                                       longitude: k.c0.longitude + (k.c1.longitude - k.c0.longitude) * u)
        let dy = (k.c1.latitude - k.c0.latitude) * 111_320, dx = (k.c1.longitude - k.c0.longitude) * 111_320 * cos(c.latitude * .pi / 180)
        // fără traseu: direcția doar dacă s-a mișcat clar (≥ 3 m într-o secundă) – altfel zgomotul GPS al unui autobuz
        // oprit îl rotea în toate părțile
        return Pose(coordinate: c, bearing: hypot(dx, dy) >= 3 ? (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) : nil)
    }

    /// Unde e autobuzul pe traseu acum (metri de la începutul traseului), dacă merge pe traseu.
    func along(_ id: String, now: TimeInterval) -> (shapeID: String, along: Double)? {
        guard let k = frames[id], let sid = k.shapeID else { return nil }
        return (sid, k.a0 + (k.a1 - k.a0) * k.u(now))
    }

    /// Viteza afișată în secunda asta (m/s) – harta își alege după ea de câte ori pe secundă redesenează.
    func speed(_ id: String) -> Double {
        guard let k = frames[id] else { return 0 }
        if k.shapeID != nil { return abs(k.a1 - k.a0) }                 // keyframe-ul acoperă exact 1 s
        let dy = (k.c1.latitude - k.c0.latitude) * 111_320
        let dx = (k.c1.longitude - k.c0.longitude) * 111_320 * cos(k.c0.latitude * .pi / 180)
        return hypot(dx, dy)
    }

    /// Se mișcă autobuzul în secunda asta? (harta redesenează doar dacă se mișcă unul din ecran)
    func isMoving(_ id: String, now: TimeInterval) -> Bool {
        guard let k = frames[id] else { return false }
        return k.u(now) < 1 && (k.a1 != k.a0 || k.c0.latitude != k.c1.latitude || k.c0.longitude != k.c1.longitude)
    }

    // MARK: - Interpolare pe poziții reale
    private func alongAt(_ tr: Track, _ t: TimeInterval) -> Double? {
        let fx = tr.fixes
        guard let last = fx.last, let la = last.along else { return nil }
        if t >= last.t {
            let dt = min(t - last.t, 60)
            // viteza și poziția din filtrul Kalman (măsurat mai bun pe date reale, vezi sus); pornim din poziția reală
            // și alunecăm în 3 s spre cea filtrată, ca să nu sară; frânare lină, cel mult 150 m fără poziție nouă
            if let kt = tr.kT, abs(kt - last.t) < 0.5 {
                let v = max(0, tr.kV)
                let base = la + (max(la, tr.kS) - la) * min(1, dt / 3)    // niciodată înapoi
                return base + min(150, v * Self.brakeTau * (1 - exp(-dt / Self.brakeTau)))
            }
            guard let prev = fx.dropLast().last(where: { $0.along != nil }), let pa = prev.along, last.t > prev.t else { return la }
            let v = max(0, min(15, (la - pa) / (last.t - prev.t)))   // rezervă: viteza din ultimele două poziții (m/s)
            return la + min(150, v * Self.brakeTau * (1 - exp(-min(dt, 30) / Self.brakeTau)))
        }
        guard let i = fx.lastIndex(where: { $0.t <= t }) else { return fx.first?.along }
        let a = fx[i], b = fx[i + 1]
        guard let aa = a.along, let ba = b.along else { return b.along ?? a.along }
        return aa + (ba - aa) * Self.ease((t - a.t) / (b.t - a.t))
    }

    private func straightAt(_ tr: Track, _ t: TimeInterval) -> CLLocationCoordinate2D {
        let fx = tr.fixes, last = fx.last!
        if let i = fx.lastIndex(where: { $0.t <= t }), i + 1 < fx.count {
            let a = fx[i], b = fx[i + 1], u = Self.ease((t - a.t) / (b.t - a.t))
            return .init(latitude: a.lat + (b.lat - a.lat) * u, longitude: a.lon + (b.lon - a.lon) * u)
        }
        if let first = fx.first, t < first.t { return .init(latitude: first.lat, longitude: first.lon) }
        return .init(latitude: last.lat, longitude: last.lon)
    }

    private static func q80(_ xs: [Double], fallback: Double) -> Double {
        guard !xs.isEmpty else { return fallback }
        let s = xs.sorted(); return s[min(s.count - 1, Int(Double(s.count) * 0.8))]
    }
    /// Ușoară accelerare la plecare și frânare la sosire.
    private static func ease(_ x: Double) -> Double { let u = min(1, max(0, x)); return u * u * (3 - 2 * u) * 0.35 + u * 0.65 }
}
