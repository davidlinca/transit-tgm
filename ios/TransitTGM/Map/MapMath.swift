import MapKit
import QuartzCore

/// Calculele hărții (MapKit), separate de desen – testate în TransitTGMTests.
enum MapMath {
    static let earth = 40_075_016.686

    /// „Zoom-ul” în scara folosită de toate regulile hărții din 8–13 dec (plăci de 512 pt, ca în MapLibre / Mapbox):
    /// zoom 14 ≈ cartier, 16 ≈ stradă, 18 ≈ stație. MapKit nu are zoom, are metri pe punct.
    static func zoom(metersPerPoint mpp: Double, latitude: Double) -> Double {
        guard mpp > 0 else { return 20 }
        return log2(earth * cos(latitude * .pi / 180) / (512 * mpp))
    }

    static func metersPerPoint(zoom z: Double, latitude: Double) -> Double {
        earth * cos(latitude * .pi / 180) / (512 * pow(2, z))
    }

    /// Metri pe punct în mijlocul hărții (corect și cu harta rotită / înclinată).
    static func metersPerPoint(_ map: MKMapView) -> Double {
        let c = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
        let a = map.convert(CGPoint(x: c.x - 50, y: c.y), toCoordinateFrom: map)
        let b = map.convert(CGPoint(x: c.x + 50, y: c.y), toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(a), CLLocationCoordinate2DIsValid(b) else {
            return map.visibleMapRect.width / max(1, Double(map.bounds.width)) * MKMetersPerMapPointAtLatitude(map.centerCoordinate.latitude)
        }
        return distance(a, b) / 100
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let mLon = 111_320 * cos((a.latitude + b.latitude) / 2 * .pi / 180)
        return hypot((b.latitude - a.latitude) * 111_320, (b.longitude - a.longitude) * mLon)
    }

    /// Unde trebuie pus centrul hărții ca punctul `c` să apară în mijlocul zonei libere (fără foaia de jos și fără
    /// bara de sus): vectorul de pe ecran (puncte) e rotit după direcția camerei și trecut în puncte de hartă.
    static func center(for c: CLLocationCoordinate2D, screenOffset: CGVector, mapPointsPerPoint k: Double, heading: Double) -> CLLocationCoordinate2D {
        let h = heading * .pi / 180
        let sx = Double(screenOffset.dx), sy = Double(screenOffset.dy)
        // ecran → hartă (x spre est, y spre sud, în puncte de hartă)
        let mx = (sx * cos(h) - sy * sin(h)) * k
        let my = (sx * sin(h) + sy * cos(h)) * k
        let p = MKMapPoint(c)
        return MKMapPoint(x: p.x - mx, y: p.y - my).coordinate
    }

    /// Dreptunghiul de hartă care cuprinde punctele.
    static func rect(_ pts: [CLLocationCoordinate2D]) -> MKMapRect {
        pts.reduce(MKMapRect.null) { r, c in
            let p = MKMapPoint(c)
            return r.union(MKMapRect(x: p.x, y: p.y, width: 0, height: 0))
        }
    }
}

/// Măsurători pe telefon (mod diagnostic din opțiunile de testare): cât costă desenarea, ca fiecare decizie de
/// performanță să fie măsurată, nu „pare mai lin”.
final class MapDiagnostics {
    static let shared = MapDiagnostics()
    private(set) var frameMs: Double = 0
    private(set) var frameMaxMs: Double = 0
    private(set) var framesPerSec = 0
    private(set) var updatesPerSec = 0
    private(set) var buses = 0
    private(set) var tickMs: Double = 0
    private var frames = 0, updates = 0, maxMs: Double = 0, windowStart = CACurrentMediaTime()

    private(set) var targetFPS: Float = 0
    private(set) var maxSpeed: Double = 0
    private(set) var dodging = 0
    private(set) var zoom: Double = 0
    func target(fps: Float, speed: Double, dodging d: Int, zoom z: Double) { targetFPS = fps; maxSpeed = speed; dodging = d; zoom = z }

    /// Verificarea pe teren: autobuzul cel mai apropiat de tine, așa cum e DESENAT (vechimea poziției lui GPS și cât
    /// l-am dus înainte prin estimare). Doar în modul diagnostic.
    var userAccuracy: Double?
    var nearestBus: (label: String, meters: Double, age: TimeInterval?, lead: Double?)?

    func frame(ms: Double, updated: Bool, buses b: Int) {
        frameMs = frameMs * 0.9 + ms * 0.1
        maxMs = max(maxMs, ms)
        frames += 1
        if updated { updates += 1; buses = b }
        let t = CACurrentMediaTime()
        if t - windowStart >= 1 {
            framesPerSec = frames; updatesPerSec = updates; frameMaxMs = maxMs
            frames = 0; updates = 0; maxMs = 0; windowStart = t
        }
    }
    func tick(ms: Double) { tickMs = tickMs * 0.8 + ms * 0.2 }
}
