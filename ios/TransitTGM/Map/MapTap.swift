import UIKit
import MapLibre
import CoreLocation

/// Apăsarea pe hartă: câștigă elementul cel mai apropiat de deget, iar stațiile au prioritate (sunt fixe, autobuzele
/// se mișcă sub deget). Înainte câștiga mereu autobuzul, deci o stație cu un autobuz alături nu se putea deschide.
enum MapTap {
    enum Target { case bus(String, CLLocationCoordinate2D), stop(Platform), followStop }
    enum Kind: Equatable { case stop, bus }

    static let stopLayers: Set<String> = ["stop-pin", "stop-name", "sel-stop-pin", "line-stop-dot", "line-stop-end", "line-stop-name"]
    static let followLayers: Set<String> = ["follow-eta", "follow-stop-dot"]
    static let busLayers: Set<String> = ["bus-icon", "bus-color", "bus3d-body", "bus3d-glass", "bus3d-roof"]
    static let badgeLayers: Set<String> = ["bus-badge"]
    /// Zona de apăsare: 64 × 64 pt în jurul degetului (mai mare decât minimul de 44 pt din ghidurile Apple).
    static let radius: CGFloat = 32

    /// Regula (10 dec, corectată 9 dec seara, testată):
    /// 1. o stație la ≤ 32 pt de deget câștigă, dacă nu ai apăsat chiar pe un autobuz (≤ 10 pt);
    /// 2. ai apăsat chiar pe un autobuz: câștigă el, doar dacă stația nu e la fel de aproape (autobuz oprit în stație →
    ///    pinul e desenat deasupra lui, deci stația); înainte, aici câștiga aproape mereu stația (avantajul de 20 pt);
    /// 3. altfel câștigă cel mai apropiat, cu 20 pt avantaj pentru stații (sunt fixe, autobuzele se mișcă sub deget).
    static func choose(stop: CGFloat?, bus: CGFloat?) -> Kind? {
        switch (stop, bus) {
        case (nil, nil): return nil
        case (_?, nil): return .stop
        case (nil, _?): return .bus
        case (let s?, let b?):
            if s <= 32, b > 10 { return .stop }
            if b <= 10 { return b < s - 6 ? .bus : .stop }
            return b < s - 20 ? .bus : .stop
        }
    }

    static func resolve(at p: CGPoint, map: MLNMapView, env: MapEnv, stops: StopLayer, buses: BusLayer) -> Target? {
        let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        func dist(_ c: CLLocationCoordinate2D) -> CGFloat { let q = map.convert(c, toPointTo: map); return hypot(q.x - p.x, q.y - p.y) }
        let now = Date().timeIntervalSince1970

        // cea mai apropiată stație (orașul, linia aleasă, pinul stației alese, stația ta)
        var nearStop: (d: CGFloat, target: Target)?
        func offerStop(_ d: CGFloat, _ t: Target) { if nearStop == nil || d < nearStop!.d { nearStop = (d, t) } }
        for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: stopLayers) {
            guard let id = f.attribute(forKey: "id") as? String, let pl = stops.platform(id: id) else { continue }
            offerStop(dist(.init(latitude: pl.lat, longitude: pl.lon)), .stop(pl))
        }
        if let fs = env.app.followStop, !map.visibleFeatures(in: rect, styleLayerIdentifiers: followLayers).isEmpty {
            offerStop(dist(.init(latitude: fs.platform.lat, longitude: fs.platform.lon)), .followStop)
        }
        // cel mai apropiat autobuz (după centrul machetei, acolo unde e DESENAT – cu ocolirea; insigna e deasupra lui,
        // deci −24 pt)
        var nearBus: (d: CGFloat, target: Target)?
        func offerBus(_ d: CGFloat, _ t: Target) { if nearBus == nil || d < nearBus!.d { nearBus = (d, t) } }
        func busAt(_ id: String) -> CLLocationCoordinate2D? { buses.displayed[id] ?? env.live.motion.pose(id, now: now)?.coordinate }
        for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: busLayers) {
            guard let id = f.attribute(forKey: "id") as? String, let c = busAt(id) else { continue }
            offerBus(dist(c), .bus(id, c))
        }
        for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: badgeLayers) {
            guard let id = f.attribute(forKey: "id") as? String, let c = busAt(id) else { continue }
            offerBus(max(0, dist(c) - 24), .bus(id, c))
        }
        switch choose(stop: nearStop?.d, bus: nearBus?.d) {
        case .stop?: return nearStop?.target
        case .bus?: return nearBus?.target
        case nil: return nil
        }
    }
}
