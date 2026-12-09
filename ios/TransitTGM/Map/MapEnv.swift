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

    // MARK: Machetele colorate (o imagine pe culoare × direcție, 168×168 px ≈ 113 KB fiecare)
    /// Când a fost folosită ultima dată fiecare machetă (pentru a le scoate pe cele care nu mai sunt pe ecran).
    private var modelUse: [String: CFTimeInterval] = [:]
    var modelCount: Int { modelUse.count }
    func touchModel(_ name: String, at t: CFTimeInterval) { modelUse[name] = t }
    /// Bugetul de memorie (măsurat pe date reale, 9 dec, 3 ore, ~70 autobuze): tot orașul folosește ~105 combinații
    /// culoare × direcție pe minut, 312 în 3 ore (≈ 35 MB dacă nu scoatem nimic). Scoatem machetele nefolosite de
    /// `idle` secunde, cele mai vechi întâi, cât timp sunt peste `keep` → rămân ~70–80 (≈ 9 MB) cu tot orașul pe ecran.
    func evictModels(in style: MLNStyle, keep: Int = 64, idle: Double = 30) {
        guard modelUse.count > keep else { return }
        let now = CACurrentMediaTime()
        let victims = Self.evictionOrder(modelUse, now: now, keep: keep, idle: idle)
        for name in victims {
            style.removeImage(forName: name)
            images.remove(name)
            modelUse[name] = nil
        }
        if !victims.isEmpty { redrawUntil = now + 0.3 }
    }
    /// Ce scoatem (testat): doar machete nefolosite de `idle` secunde, cele mai vechi întâi, până rămân `keep`.
    static func evictionOrder(_ use: [String: CFTimeInterval], now: CFTimeInterval, keep: Int, idle: Double) -> [String] {
        let extra = use.count - keep
        guard extra > 0 else { return [] }
        return use.filter { now - $0.value > idle }.sorted { $0.value < $1.value }.prefix(extra).map(\.key)
    }
    /// Stil nou: imaginile vechi au dispărut odată cu el.
    func styleChanged() { images.removeAll(); modelUse.removeAll() }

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
    private(set) var models = 0
    private(set) var tickMs: Double = 0
    private var frames = 0, updates = 0, maxMs: Double = 0, windowStart = CACurrentMediaTime()

    func frame(ms: Double, updated: Bool, buses b: Int, images i: Int, models m: Int) {
        frameMs = frameMs * 0.9 + ms * 0.1
        maxMs = max(maxMs, ms)
        frames += 1
        if updated { updates += 1; buses = b; images = i; models = m }
        let t = CACurrentMediaTime()
        if t - windowStart >= 1 {
            framesPerSec = frames; updatesPerSec = updates; frameMaxMs = maxMs
            frames = 0; updates = 0; maxMs = 0; windowStart = t
        }
    }
    func tick(ms: Double) { tickMs = tickMs * 0.8 + ms * 0.2 }
}
