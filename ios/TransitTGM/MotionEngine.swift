import Foundation
import CoreLocation

/// Motorul de mișcare – prima versiune nativă (8 dec).
/// Aceeași idee ca v3 de pe web (app/src/utils/motion.ts): redăm traseul real cu o mică întârziere,
/// ca între două poziții GPS autobuzul să meargă continuu, fără blocări și fără salturi.
/// Întârzierea e pe vehicul: cuantila 80% a intervalului dintre poziții + latența + 1 s (între 8 și 22 s).
/// De portat în etapa următoare: mersul pe traseu (shape) + profilul de viteză + frânare/accelerare.
final class MotionEngine {
    struct Pose { let coordinate: CLLocationCoordinate2D; let bearing: Double }

    private struct Fix { let t: TimeInterval; let lat: Double; let lon: Double }
    private final class Track {
        var fixes: [Fix] = []
        var intervals: [Double] = []
        var latencies: [Double] = []
        var lag: Double = 15
        var bearing: Double = 0
    }

    private var tracks: [String: Track] = [:]
    private var snapNext = false

    func update(id: String, lat: Double, lon: Double, gpsTime: Date, receivedAt: Date) {
        let tr = tracks[id] ?? { let x = Track(); tracks[id] = x; return x }()
        let t = gpsTime.timeIntervalSince1970
        if let last = tr.fixes.last {
            guard t > last.t + 0.5 else { return }                 // aceeași poziție, primită din nou
            tr.intervals.append(t - last.t); if tr.intervals.count > 20 { tr.intervals.removeFirst() }
        }
        tr.latencies.append(max(0, receivedAt.timeIntervalSince1970 - t)); if tr.latencies.count > 20 { tr.latencies.removeFirst() }
        tr.fixes.append(Fix(t: t, lat: lat, lon: lon))
        if tr.fixes.count > 12 { tr.fixes.removeFirst(tr.fixes.count - 12) }
        let target = min(22, max(8, Self.q80(tr.intervals, fallback: 12) + Self.q80(tr.latencies, fallback: 3) + 1))
        tr.lag += (target - tr.lag) * 0.2                            // se schimbă lin, nu dintr-odată
    }

    func remove(id: String) { tracks[id] = nil }
    func resync() { snapNext = true }

    /// Pozițiile de afișat acum (se cheamă la fiecare cadru).
    func frame(now: Date = Date()) -> [String: Pose] {
        var out: [String: Pose] = [:]
        let tNow = now.timeIntervalSince1970
        for (id, tr) in tracks {
            guard let last = tr.fixes.last else { continue }
            let t = snapNext ? last.t : tNow - tr.lag
            var lat = last.lat, lon = last.lon
            if let i = tr.fixes.lastIndex(where: { $0.t <= t }), i + 1 < tr.fixes.count {
                let a = tr.fixes[i], b = tr.fixes[i + 1]
                // ușor accelerat la plecare și frânat la sosire (smoothstep), ca mișcarea să nu pară mecanică
                let u = Self.ease((t - a.t) / (b.t - a.t))
                lat = a.lat + (b.lat - a.lat) * u
                lon = a.lon + (b.lon - a.lon) * u
                let br = Self.bearing(a.lat, a.lon, b.lat, b.lon, minMeters: 5)
                if let br { tr.bearing = Self.turn(tr.bearing, toward: br, k: 0.15) }
            } else if t < (tr.fixes.first?.t ?? t), let first = tr.fixes.first {
                lat = first.lat; lon = first.lon
            }
            out[id] = Pose(coordinate: .init(latitude: lat, longitude: lon), bearing: tr.bearing)
        }
        snapNext = false
        return out
    }

    // MARK: - utilitare
    private static func q80(_ xs: [Double], fallback: Double) -> Double {
        guard !xs.isEmpty else { return fallback }
        let s = xs.sorted(); return s[min(s.count - 1, Int(Double(s.count) * 0.8))]
    }
    private static func ease(_ x: Double) -> Double { let u = min(1, max(0, x)); return u * u * (3 - 2 * u) * 0.35 + u * 0.65 }
    private static func bearing(_ la1: Double, _ lo1: Double, _ la2: Double, _ lo2: Double, minMeters: Double) -> Double? {
        let dy = (la2 - la1) * 111_320, dx = (lo2 - lo1) * 111_320 * cos(la1 * .pi / 180)
        guard hypot(dx, dy) >= minMeters else { return nil }
        return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
    private static func turn(_ from: Double, toward to: Double, k: Double) -> Double {
        let d = ((to - from + 540).truncatingRemainder(dividingBy: 360)) - 180
        return (from + d * k + 360).truncatingRemainder(dividingBy: 360)
    }
}
