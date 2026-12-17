import Foundation
import CoreLocation

/// Motorul de mișcare nativ – v4 (12 dec): autobuzul e desenat unde e ACUM, nu unde era acum 20 de secunde.
///
/// De ce: v3 reda intenționat momentul „acum − 8…22 s” (ca să interpoleze lin între pozițiile GPS, care vin la 12–21 s).
/// David, în oraș (11 dec): autobuzul era în fața lui, dar pe hartă el apărea cu ~200 m înaintea autobuzului. Reluat
/// pe toate cursele din 11 dec (199.451 de poziții) și verificat pe 10 dec (o zi pe care nu am reglat nimic):
/// în mers, autobuzul era desenat tipic cu 127 m în URMĂ (1 din 10 momente: peste 217 m), la apropierea de stație 140 m.
///
/// Acum (now-casting, ca la Uber): din ultima poziție GPS proiectată pe traseu, filtrul Kalman dă poziția și viteza;
/// estimăm unde e autobuzul în momentul desenării și îl ducem lin acolo:
/// - viteza estimată × 0,9 (prudență: un autobuz frânează mai des decât accelerează);
/// - POARTA: nu e desenat trecut de următoarea stație până nu o confirmă o poziție GPS; spre ea frânează lin
///   (1,5 m/s²) și oprește exact la stație – „a trecut de stația mea pe hartă, dar autobuzul nu a ajuns” nu mai apare;
/// - orizont de 30 s (Economie 45 s): după, rămâne pe loc (poziție veche – se vede în pastilă și în bula lui);
/// - afișarea urmează estimarea printr-un „arc” amortizat critic (ω = 1,2/s; accelerație ≤ 3, frânare ≤ 5 m/s²),
///   niciodată înapoi; recuperarea după o înghețare a sursei rămâne plafonată (≤ 18 m/s sau 1,6 × viteza lui);
///   salt mare (> 600 m înainte, > 300 m înapoi) sau alt traseu → mutare directă;
/// - fără traseu (ocol, garaj): alunecare spre ultima poziție reală, fără estimare.
/// Rezultat pe aceleași date (10 și 11 dec): eroarea tipică în mers 127 → 35 m, 1 din 10 momente 217 → 110 m,
/// la apropierea de stație 140 → 30 m, „trecut de stație” 0,01% din momente, smucituri p99 7,4 → 4,9 m/s².
/// Încercate și lăsate deoparte (măsurat, nu ajută): plecare estimată din stație (mai multe salturi), corecție înapoi
/// (~1,5 km de mers înapoi pe oră pe autobuz), alt reglaj al filtrului Kalman (la 12–21 s între poziții nu contează).
///
/// Calcul în două viteze: `tick` o dată pe secundă (keyframe: unde e acum și unde va fi peste 1 s – arcul integrat în
/// 21 de pași), `pose` la fiecare cadru (doar interpolare + citirea punctului de pe traseu – foarte ieftin).
final class MotionEngine {
    struct Pose { let coordinate: CLLocationCoordinate2D; let bearing: Double? }

    private final class Track {
        var count = 0
        var shapeID: String?
        var lastT: TimeInterval = 0                 // ora GPS a ultimei poziții
        var lastLat = 0.0, lastLon = 0.0            // ultima poziție brută
        var lastAlong: Double?                      // pe traseu (m), fără zgomotul GPS „înapoi”; nil = în afara traseului
        var gate: Double?                           // următoarea stație neconfirmată (m pe traseu)
        // Filtru Kalman pe distanța de-a lungul traseului (stare: poziție s, viteză v; covarianța P)
        var kT: TimeInterval?
        var kS = 0.0, kV = 0.0
        var p11 = 0.0, p12 = 0.0, p22 = 0.0
    }
    /// Parametrii filtrului (9 dec, 27.324 de predicții reale): zgomotul de accelerație q = 6, zgomotul GPS r = 16 m².
    private static let kQ = 6.0, kR = 16.0
    /// Parametrii estimării (12 dec, aleși pe 11 dec, verificați pe 10 dec – vezi sus).
    static let speedFactor = 0.9, stopBrake = 1.5, spring = 1.2, maxAccel = 3.0, maxDecel = 5.0

    /// Segmentul de 1 s pe care îl parcurge autobuzul pe ecran.
    private struct Keyframe {
        let shapeID: String?
        let t0: TimeInterval
        let a0: Double, a1: Double                       // pe traseu (m)
        let c0: CLLocationCoordinate2D, c1: CLLocationCoordinate2D   // fără traseu
        let v: Double                                    // viteza afișată la sfârșitul secundei (starea arcului)
        /// Durează 1,05 s, nu 1 s: timerul de 1 Hz mai întârzie câteva zeci de ms, iar autobuzele stăteau pe loc în
        /// golul ăsta (o mică sacadare la fiecare secundă). Diferența de viteză (5%) se recuperează la fiecare tick.
        func u(_ now: TimeInterval) -> Double { min(1, max(0, (now - t0) / 1.05)) }
    }

    let shapes: ShapeStore
    private var tracks: [String: Track] = [:]
    private var frames: [String: Keyframe] = [:]
    private var snapNext = true
    /// Cât estimăm înainte fără poziție nouă (s). În Economie pozițiile vin la 20 s, deci mai mult.
    var horizon: Double = 30

    init(shapes: ShapeStore) { self.shapes = shapes }

    // MARK: - Date noi
    func update(id: String, lat: Double, lon: Double, shapeID: String?, gpsTime: Date, receivedAt: Date) {
        let tr = tracks[id] ?? { let x = Track(); tracks[id] = x; return x }()
        let sid = shapeID.flatMap { shapes.shapes[$0] != nil ? $0 : nil }
        if tr.shapeID != sid {                                         // altă cursă / alt traseu: de la zero pe el
            tr.shapeID = sid
            tr.kT = nil
            tr.lastAlong = tr.count > 0 ? project(sid, tr.lastLat, tr.lastLon, near: nil) : nil
            tr.gate = tr.lastAlong.flatMap { a in sid.flatMap { shapes.nextStop($0, after: a + 3) } }
        }
        let t = gpsTime.timeIntervalSince1970
        if tr.count > 0, t <= tr.lastT + 0.5 { return }                // aceeași poziție, primită din nou
        tr.count += 1
        tr.lastT = t; tr.lastLat = lat; tr.lastLon = lon
        guard let sid, let a = project(sid, lat, lon, near: tr.lastAlong) else {
            tr.lastAlong = nil; tr.kT = nil; tr.gate = nil             // în afara traseului (> 60 m): linie dreaptă
            return
        }
        kalman(tr, t: t, z: a)
        var held = a
        if let p = tr.lastAlong, a < p, p - a < 300 { held = p }       // zgomot GPS înapoi → pe loc
        tr.lastAlong = held
        tr.gate = shapes.nextStop(sid, after: held + 3)               // stația asta e confirmată → poarta trece mai departe
    }

    /// Schimbă doar traseul (din `vehicles_live`), fără poziție nouă.
    func setShape(id: String, shapeID: String?) {
        guard let tr = tracks[id], tr.count > 0 else { return }
        update(id: id, lat: tr.lastLat, lon: tr.lastLon, shapeID: shapeID, gpsTime: Date(timeIntervalSince1970: tr.lastT), receivedAt: Date())
    }

    func remove(id: String) { tracks[id] = nil; frames[id] = nil }
    func resync() { snapNext = true }

    /// Cât de veche e ultima poziție GPS a autobuzului (s) – pentru diagnostic.
    func dataAge(_ id: String, now: TimeInterval) -> TimeInterval? { tracks[id].map { now - $0.lastT } }
    /// Cât e desenat înaintea ultimei poziții GPS (m pe traseu) – pentru diagnostic.
    func lead(_ id: String, now: TimeInterval) -> Double? {
        guard let tr = tracks[id], let a = tr.lastAlong, let pos = along(id, now: now), pos.shapeID == tr.shapeID else { return nil }
        return pos.along - a
    }

    private func project(_ sid: String?, _ lat: Double, _ lon: Double, near: Double?) -> Double? {
        guard let sid, let shape = shapes.shapes[sid] else { return nil }
        let p = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        if let near {
            if let pr = shape.project(p, near: near), pr.dist <= 60 { return pr.along }
            // a sărit peste fereastra de ±400 m (sursa a înghețat ~1,5 min): prima trecere pe lângă punct de aici
            // înainte – nu „în afara traseului” (înainte: linie dreaptă până la poziția următoare, 17 dec)
            if let a = shape.projectAhead(p, from: max(0, near - 100), maxDist: 60) { return a }
        }
        guard let pr = shape.project(p), pr.dist <= 60 else { return nil }
        return pr.along
    }

    /// Kalman 1D cu viteză constantă (ca la Uber: „Kalman filtering” peste poziții rare și zgomotoase):
    /// netezește saltul GPS și dă viteza pentru estimare (dead reckoning).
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

    // MARK: - Estimarea „acum”
    /// Unde estimăm că e autobuzul pe traseu la momentul `t` (m).
    private func estimate(_ tr: Track, _ t: TimeInterval, length: Double) -> Double {
        guard let s = tr.lastAlong else { return 0 }
        let fresh = tr.kT.map { abs($0 - tr.lastT) < 0.5 } ?? false
        // pornim din poziția filtrată, dar niciodată în urma ultimei poziții reale, cel mult 15 m înaintea ei
        // și niciodată dincolo de stația neconfirmată
        let s0 = min(fresh ? min(s + 15, max(s, tr.kS)) : s, tr.gate ?? .infinity)
        let v = fresh ? max(0, tr.kV) * Self.speedFactor : 0
        let dt = min(max(0, t - tr.lastT), horizon)
        guard v >= 0.3 else { return min(s0, length) }
        let p: Double
        if let g = tr.gate {
            p = Self.brakeInto(stop: g, from: s0, speed: v, dt: dt, brake: Self.stopBrake)
        } else if let sid = tr.shapeID, shapes.hasStops(sid) {
            p = s0 + v * dt                                              // după ultima stație: viteză constantă
        } else {
            p = s0 + v * 30 * (1 - exp(-dt / 30))                        // stațiile încă necunoscute: frânare prudentă
        }
        return min(p, length)
    }

    /// Viteză constantă, apoi frânare lină (`brake` m/s²) ca să oprească exact la stația `g`; niciodată dincolo de ea.
    static func brakeInto(stop g: Double, from s0: Double, speed v: Double, dt: Double, brake b0: Double) -> Double {
        let gap = g - s0
        guard gap > 0, v > 0 else { return min(s0, g) }
        var b = b0, bd = v * v / (2 * b0)
        if gap < bd { b = v * v / (2 * gap); bd = gap }                 // prea aproape pentru frânarea obișnuită
        let tb = (gap - bd) / v
        if dt <= tb { return s0 + v * dt }
        let tau = min(dt - tb, v / b)
        return min(g, s0 + v * tb + v * tau - 0.5 * b * tau * tau)
    }

    // MARK: - O dată pe secundă
    func tick(now date: Date = Date()) {
        let now = date.timeIntervalSince1970, snap = snapNext
        snapNext = false
        for (id, tr) in tracks {
            guard tr.count > 0 else { continue }
            let prev = frames[id]
            if let sid = tr.shapeID, let shape = shapes.shapes[sid], tr.lastAlong != nil {
                let length = shape.length
                // prima dată / după o pauză / alt traseu: direct la locul estimat, fără „recuperare” pe hartă
                guard !snap, let k = prev, k.shapeID == sid else {
                    let p = estimate(tr, now, length: length)
                    let v = max(0, estimate(tr, now + 1, length: length) - p)
                    let c = shape.point(at: p).0
                    frames[id] = Keyframe(shapeID: sid, t0: now, a0: p, a1: p, c0: c, c1: c, v: v)
                    continue
                }
                var d = k.a0 + (k.a1 - k.a0) * k.u(now), vel = k.v, a0 = d
                let cap = max(18, 1.6 * max(0, tr.kV)), w = Self.spring, h = 0.05
                for i in 0..<21 {
                    let t = now + Double(i) * h
                    let p = estimate(tr, t, length: length)
                    let vp = (estimate(tr, t + 0.2, length: length) - p) / 0.2
                    let err = p - d
                    if err > 600 || err < -300 { d = p; vel = vp; a0 = p; continue }   // salt mare: mutare directă
                    let acc = min(Self.maxAccel, max(-Self.maxDecel, w * w * err + 2 * w * (vp - vel)))
                    vel = min(cap, max(0, vel + acc * h))                // niciodată înapoi
                    d += vel * h
                    if let g = tr.gate, d > g, d > a0 { d = max(a0, g); vel = 0 }   // nu trece de stația neconfirmată
                }
                d = min(d, length)
                frames[id] = Keyframe(shapeID: sid, t0: now, a0: a0, a1: d, c0: shape.point(at: a0).0, c1: shape.point(at: d).0, v: vel)
            } else {
                // fără traseu: alunecă spre ultima poziție reală (cel mult 25 m/s; > 400 m → mutare directă)
                let target = CLLocationCoordinate2D(latitude: tr.lastLat, longitude: tr.lastLon)
                var c0 = target
                if !snap, let p = prev, p.shapeID == nil {
                    let u = p.u(now)
                    c0 = CLLocationCoordinate2D(latitude: p.c0.latitude + (p.c1.latitude - p.c0.latitude) * u,
                                                longitude: p.c0.longitude + (p.c1.longitude - p.c0.longitude) * u)
                }
                let mLon = 111_320 * cos(target.latitude * .pi / 180)
                let dist = hypot((target.latitude - c0.latitude) * 111_320, (target.longitude - c0.longitude) * mLon)
                var c1 = target
                if dist > 400 { c0 = target }
                else if dist > 25 {
                    let f = 25 / dist
                    c1 = CLLocationCoordinate2D(latitude: c0.latitude + (target.latitude - c0.latitude) * f,
                                                longitude: c0.longitude + (target.longitude - c0.longitude) * f)
                }
                frames[id] = Keyframe(shapeID: nil, t0: now, a0: 0, a1: 0, c0: c0, c1: c1, v: 0)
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
        if k.shapeID != nil { return abs(k.a1 - k.a0) }                 // keyframe-ul acoperă ~1 s
        let dy = (k.c1.latitude - k.c0.latitude) * 111_320
        let dx = (k.c1.longitude - k.c0.longitude) * 111_320 * cos(k.c0.latitude * .pi / 180)
        return hypot(dx, dy)
    }

    /// Se mișcă autobuzul în secunda asta? (harta redesenează doar dacă se mișcă unul din ecran)
    func isMoving(_ id: String, now: TimeInterval) -> Bool {
        guard let k = frames[id] else { return false }
        return k.u(now) < 1 && (k.a1 != k.a0 || k.c0.latitude != k.c1.latitude || k.c0.longitude != k.c1.longitude)
    }
}
