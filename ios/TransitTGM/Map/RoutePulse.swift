import UIKit
import MapLibre
import CoreLocation

/// Ruta care „pulsează” (ca la Uber după ce alegi destinația): o undă luminoasă parcurge traseul în sensul de mers,
/// peste linia colorată – arată dintr-o privire încotro merge linia aleasă, sau autobuzul tău spre stația ta.
/// - unda: ~18% din drum (80–600 m), 1,6–3,2 s de la un capăt la altul (după lungime), apoi 1,4 s pauză;
/// - „gradient” din 6 bucăți tot mai luminoase spre capul undei (fără `line-gradient`, care cere date speciale);
/// - doar cât e aleasă o linie sau urmărești un autobuz spre stația ta; oprită cu Reduce Motion, în Economie și cât
///   timp harta e acoperită (traseul rămâne, fără animație);
/// - pe cadru doar o felie de traseu (`RouteShape.slice`); în pauză harta nu se redesenează deloc.
final class RoutePulse {
    let env: MapEnv
    private var source: MLNShapeSource?
    private var path: RouteShape?
    private var range: (from: Double, to: Double) = (0, 0)
    private var pathKey: String?
    private var started: CFTimeInterval = 0
    private var wave = 2.0
    private var shown = false
    /// False: Reduce Motion, Economie sau hartă acoperită.
    var enabled = true
    static let pause = 1.4

    init(env: MapEnv) { self.env = env }

    // MARK: Straturi (peste traseu, sub autobuze)
    func install(_ style: MLNStyle) {
        let src = MLNShapeSource(identifier: "route-pulse", shape: nil, options: nil)
        style.addSource(src)
        source = src
        let zoom = MapEnv.zoom
        let glow = MapEnv.lineLayer("route-pulse-glow", src, color: NSExpression(forConstantValue: UIColor.white), width: zoom([11: 7, 16: 14]))
        glow.lineOpacity = NSExpression(format: "o * 0.4")
        glow.lineBlur = NSExpression(forConstantValue: 4)
        glow.lineCap = NSExpression(forConstantValue: "butt")       // bucățile nu se suprapun la capete
        style.addLayer(glow)
        let core = MapEnv.lineLayer("route-pulse", src, color: NSExpression(forConstantValue: UIColor.white), width: zoom([11: 2, 16: 4]))
        core.lineOpacity = NSExpression(format: "o * 0.9")
        core.lineCap = NSExpression(forConstantValue: "butt")
        style.addLayer(core)
    }

    func reset() { shown = false }

    /// Drumul pe care pulsează (nil = nimic), între `from` și `to` (m pe traseu), în sensul de mers.
    func set(path shape: RouteShape?, key: String?, from: Double = 0, to: Double? = nil) {
        if key != pathKey {
            pathKey = key
            path = shape
            started = CACurrentMediaTime()
        }
        range = (from, to ?? shape?.length ?? 0)
        wave = min(3.2, max(1.6, (range.to - range.from) / 3_000))
    }

    /// Cere cadre doar în timpul undei (în pauză harta stă).
    var wantsFrames: Bool { enabled && path != nil && phase(CACurrentMediaTime()) != nil }

    /// Faza undei: 0…1 în timpul undei, nil în pauză.
    func phase(_ t: CFTimeInterval) -> Double? {
        let cycle = wave + Self.pause
        let x = (t - started).truncatingRemainder(dividingBy: cycle)
        return x >= 0 && x < wave ? x / wave : nil
    }

    /// Fereastra undei pe un drum de lungime `length` (m), la faza `u`: intră de dinaintea începutului și iese după
    /// capăt, pornește și se oprește lin.
    static func window(phase u: Double, length: Double) -> (from: Double, to: Double) {
        let band = min(600, max(80, length * 0.18))
        let x = min(1, max(0, u)), e = x * x * (3 - 2 * x)
        let head = -band * 0.2 + e * (length + band * 1.2)
        return (max(0, head - band), min(length, head))
    }

    /// Un cadru: true dacă a actualizat sursa.
    @discardableResult
    func render(_ t: CFTimeInterval) -> Bool {
        guard let source else { return false }
        guard enabled, let path, range.to - range.from > 30, let u = phase(t) else {
            if shown { source.shape = nil; shown = false; return true }
            return false
        }
        let w = Self.window(phase: u, length: range.to - range.from)
        guard w.to - w.from > 1 else {
            if shown { source.shape = nil; shown = false; return true }
            return false
        }
        let n = 6
        var parts: [MLNPolylineFeature] = []
        for i in 0..<n {
            let a = range.from + w.from + (w.to - w.from) * Double(i) / Double(n)
            let b = range.from + w.from + (w.to - w.from) * Double(i + 1) / Double(n)
            var c = path.slice(from: a, to: b)
            guard c.count > 1 else { continue }
            let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
            f.attributes = ["o": 0.15 + 0.85 * Double(i + 1) / Double(n)]
            parts.append(f)
        }
        source.shape = MLNShapeCollectionFeature(shapes: parts)
        shown = true
        return true
    }
}
