import UIKit
import MapLibre

// Arhitectura hărții (9 dec, ca la Uber – aplicația „Carbon” pentru șoferi): harta e un fundal permanent, iar
// fiecare funcție are STRATUL ei (BusLayer, StopLayer, FollowLayer), un singur PROPRIETAR al camerei
// (CameraController) și panoul de jos dă spațiu hărții (contentInset). Coordonatorul doar le leagă între ele.

/// Ce împart straturile hărții: datele, starea aplicației, harta și imaginile deja puse în stil.
final class MapEnv {
    let live: LiveStore
    let app: AppState
    weak var map: MLNMapView?
    var darkMap = false
    var energy: EnergyMode = .normal
    var threeD = false
    /// Imaginile deja adăugate în stilul curent (se golește la fiecare schimbare de stil).
    var images = Set<String>()
    /// Până când redesenăm autobuzele chiar dacă nu se mișcă (după o schimbare pe hartă).
    var redrawUntil: CFTimeInterval = 0

    init(live: LiveStore, app: AppState) { self.live = live; self.app = app }

    // MARK: Imaginile care se schimbă des (bula „actualizat acum N s” – o imagine nouă pe secundă, bula cu minutele)
    // Bug găsit 9 dec seara: rămâneau toate în stil – ~150 KB pe secundă cât timp e ales un autobuz (~9 MB pe minut).
    // Acum păstrăm doar ultimele două de fiecare fel; restul le scoatem o dată pe secundă.
    private var transient: [String: [String]] = [:]
    func useTransient(_ name: String, kind: String) {
        var l = transient[kind] ?? []
        guard l.last != name else { return }
        l.append(name)
        if l.count > 2 { l.removeFirst(l.count - 2) }
        transient[kind] = l
    }
    func pruneTransient(in style: MLNStyle) {
        let keep = Set(transient.values.joined())
        let stale = images.filter { ($0.hasPrefix("upd-") || $0.hasPrefix("eta-")) && !keep.contains($0) }
        for name in stale { style.removeImage(forName: name); images.remove(name) }
    }
    /// Stil nou: imaginile vechi au dispărut odată cu el.
    func styleChanged() { images.removeAll(); transient.removeAll() }

    /// Pune o imagine în stil o singură dată.
    func image(_ name: String, in style: MLNStyle, make: () -> UIImage?) -> Bool {
        if images.contains(name) { return true }
        guard let img = make() else { return false }
        style.setImage(img, forName: name)
        images.insert(name)
        return true
    }

    /// Valoare care crește liniar cu zoomul (interpolare la nivelul de sus al expresiei – singura formă sigură pe iOS).
    static func zoom(_ stops: [Double: Double]) -> NSExpression {
        NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", stops)
    }

    static func lineLayer(_ id: String, _ src: MLNSource, color: NSExpression, width: NSExpression) -> MLNLineStyleLayer {
        let l = MLNLineStyleLayer(identifier: id, source: src)
        l.lineColor = color
        l.lineWidth = width
        l.lineJoin = NSExpression(forConstantValue: "round")
        l.lineCap = NSExpression(forConstantValue: "round")
        return l
    }

    static func floating(_ l: MLNSymbolStyleLayer) {
        l.iconAllowsOverlap = NSExpression(forConstantValue: true)
        l.iconIgnoresPlacement = NSExpression(forConstantValue: true)
    }
}

/// Măsurători pe telefon (mod diagnostic din Setări): cât costă desenarea, ca fiecare decizie să fie măsurată.
final class MapDiagnostics {
    static let shared = MapDiagnostics()
    /// Timpul mediu al unui cadru de autobuze (ms) și cel mai mare din ultima secundă.
    private(set) var frameMs: Double = 0
    private(set) var frameMaxMs: Double = 0
    /// Cadre rulate / actualizări ale sursei pe secundă, autobuze desenate, imagini în stil.
    private(set) var framesPerSec = 0
    private(set) var updatesPerSec = 0
    private(set) var buses = 0
    private(set) var images = 0
    private(set) var tickMs: Double = 0
    private var frames = 0, updates = 0, maxMs: Double = 0, windowStart = CACurrentMediaTime()

    /// Ritmul cerut acum (cadre/s), cel mai rapid autobuz din ecran (m/s), câte autobuze ocolesc.
    private(set) var targetFPS: Float = 0
    private(set) var maxSpeed: Double = 0
    private(set) var dodging = 0
    func target(fps: Float, speed: Double, dodging d: Int) { targetFPS = fps; maxSpeed = speed; dodging = d }

    /// Verificarea pe teren (12 dec): precizia locației tale și autobuzul cel mai apropiat de tine, așa cum e DESENAT
    /// (cât de veche e poziția lui GPS și cât l-am dus înainte prin estimare). Doar în modul diagnostic.
    var userAccuracy: Double?
    var userCompass = false
    var nearestBus: (label: String, meters: Double, age: TimeInterval?, lead: Double?)?

    func frame(ms: Double, updated: Bool, buses b: Int, images i: Int) {
        frameMs = frameMs * 0.9 + ms * 0.1
        maxMs = max(maxMs, ms)
        frames += 1
        if updated { updates += 1; buses = b; images = i }
        let t = CACurrentMediaTime()
        if t - windowStart >= 1 {
            framesPerSec = frames; updatesPerSec = updates; frameMaxMs = maxMs
            frames = 0; updates = 0; maxMs = 0; windowStart = t
        }
    }
    func tick(ms: Double) { tickMs = tickMs * 0.8 + ms * 0.2 }
}
