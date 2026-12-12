import UIKit
import MapLibre
import CoreLocation

/// Stratul stațiilor și al liniei alese:
/// - traseul liniei alese (DOAR sensul ales), sub tot;
/// - stațiile orașului pe niveluri (12 dec, „să nu încărcăm harta”): de departe nimic; de la zoom 13,5 puncte mici
///   (alb cu inel închis); de aproape (≥ 16,5) pinul plin cu autobuz, ca în Londra; numele de la zoom 16.
///   Pe harta obișnuită stau SUB autobuzele plate (un autobuz oprit în stație rămâne lizibil); zona de apăsare rămâne
///   mare (MapTap, 64 pt), oricât de mic e punctul;
/// - stațiile liniei alese ca puncte pe traseu (capetele mai mari);
/// - stația aleasă: pin înalt, ca să vezi clar ce ai apăsat.
final class StopLayer {
    let env: MapEnv
    private(set) var stops: [Platform] = []
    private var stopsKey = ""
    private(set) var lineStops: [Platform] = []
    private var lineKey: String?
    private var lineFitted: String?
    private var linePlatforms: [Platform] = []
    private(set) var selected: Platform?

    init(env: MapEnv) { self.env = env }

    // MARK: Straturi
    /// Sub autobuze: traseul liniei + sursele stațiilor.
    func installRoute(_ style: MLNStyle) {
        let zoom = MapEnv.zoom
        let routeSrc = MLNShapeSource(identifier: "route", shape: nil, options: nil)
        style.addSource(routeSrc)
        style.addLayer(MapEnv.lineLayer("route-casing", routeSrc,
                                        color: NSExpression(forConstantValue: env.darkMap ? UIColor.black : UIColor.white),
                                        width: zoom([11: 5, 16: 10])))
        style.addLayer(MapEnv.lineLayer("route-line", routeSrc, color: NSExpression(format: "CAST(color, 'UIColor')"),
                                        width: zoom([11: 3, 16: 6])))
        style.addSource(MLNShapeSource(identifier: "line-stops", shape: nil, options: nil))
        style.addSource(MLNShapeSource(identifier: "stops", shape: nil, options: nil))
        style.addSource(MLNShapeSource(identifier: "sel-stop", shape: nil, options: nil))
        style.setImage(BusSprite.stopPin(dark: env.darkMap), forName: "stop-pin")
        style.setImage(BusSprite.stopDot(dark: env.darkMap), forName: "stop-dot")
        style.setImage(BusSprite.stopPinSelected(dark: env.darkMap), forName: "stop-pin-selected")
    }

    /// Deasupra autobuzelor: pinii stațiilor, numele, stațiile liniei.
    func installPins(_ style: MLNStyle) {
        guard let stopSrc = style.source(withIdentifier: "stops"), let lsSrc = style.source(withIdentifier: "line-stops") else { return }
        let zoom = MapEnv.zoom
        let dark = env.darkMap
        let small = MLNSymbolStyleLayer(identifier: "stop-dot", source: stopSrc)
        small.iconImageName = NSExpression(forConstantValue: "stop-dot")
        small.iconScale = zoom([13.5: 0.6, 15: 0.8, 16.5: 1.0])
        small.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(small)
        small.minimumZoomLevel = 13.5
        small.maximumZoomLevel = 16.5
        style.addLayer(small)
        let dot = MLNSymbolStyleLayer(identifier: "stop-pin", source: stopSrc)
        dot.iconImageName = NSExpression(forConstantValue: "stop-pin")
        dot.iconScale = zoom([16.5: 0.75, 18: 0.95, 19: 1.1])
        dot.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(dot)
        dot.minimumZoomLevel = 16.5
        style.addLayer(dot)
        let stopName = MLNSymbolStyleLayer(identifier: "stop-name", source: stopSrc)
        stopName.text = NSExpression(forKeyPath: "name")
        stopName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
        stopName.textFontSize = zoom([16: 11.5, 18: 13.5])
        stopName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.6)))
        stopName.textAnchor = NSExpression(forConstantValue: "top")
        stopName.textColor = NSExpression(forConstantValue: dark ? UIColor.white : UIColor(hex: "#111111")!)
        stopName.textHaloColor = NSExpression(forConstantValue: dark ? UIColor.black : UIColor.white)
        stopName.textHaloWidth = NSExpression(forConstantValue: 2)
        stopName.minimumZoomLevel = 16
        style.addLayer(stopName)

        for (id, end) in [("line-stop-dot", false), ("line-stop-end", true)] {    // capetele de linie: puncte mai mari
            let d = MLNCircleStyleLayer(identifier: id, source: lsSrc)
            d.predicate = NSPredicate(format: end ? "end == YES" : "end == NO")
            d.circleRadius = end ? zoom([11: 6, 16: 10]) : zoom([11: 4, 16: 7.5])
            d.circleColor = NSExpression(forConstantValue: dark ? UIColor(white: 0.12, alpha: 1) : UIColor.white)
            d.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
            d.circleStrokeWidth = zoom([11: 2, 16: 3])
            d.circlePitchAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(d)
        }
        let lsName = MLNSymbolStyleLayer(identifier: "line-stop-name", source: lsSrc)
        lsName.text = NSExpression(forKeyPath: "name")
        lsName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
        lsName.textFontSize = zoom([14: 11, 17: 13])
        lsName.textAnchor = NSExpression(forConstantValue: "left")
        lsName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0.9, dy: 0)))
        lsName.textColor = NSExpression(forConstantValue: dark ? UIColor(white: 0.9, alpha: 1) : UIColor(white: 0.2, alpha: 1))
        lsName.textHaloColor = NSExpression(forConstantValue: dark ? UIColor.black : UIColor.white)
        lsName.textHaloWidth = NSExpression(forConstantValue: 1.5)
        lsName.minimumZoomLevel = 14
        style.addLayer(lsName)
    }

    /// Cel mai sus: pinul stației alese.
    func installSelected(_ style: MLNStyle) {
        guard let selSrc = style.source(withIdentifier: "sel-stop") else { return }
        let selPin = MLNSymbolStyleLayer(identifier: "sel-stop-pin", source: selSrc)
        selPin.iconImageName = NSExpression(forConstantValue: "stop-pin-selected")
        selPin.iconAnchor = NSExpression(forConstantValue: "bottom")
        selPin.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 4)))
        selPin.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(selPin)
        style.addLayer(selPin)
    }

    /// După o schimbare de stil: datele se pun din nou în sursele noi. Întoarce limitele liniei dacă n-a fost
    /// încă încadrată (ex. linie aleasă înainte să se încarce harta).
    func restore() -> MLNCoordinateBounds? {
        stopsKey = ""; setStops(stops)
        lineKey = "#"
        let fit = setLine(env.app.lineFilter, pattern: env.app.currentPattern, platforms: linePlatforms, shapes: env.live.shapes)
        let s = selected; selected = nil; showSelected(s)
        return fit
    }

    // MARK: Date
    func setStops(_ p: [Platform]) {
        stops = p
        let key = "\(p.count)|\(p.first?.platform_id ?? "")"
        guard key != stopsKey, let src = env.map?.style?.source(withIdentifier: "stops") as? MLNShapeSource else { return }
        stopsKey = key
        src.shape = MLNShapeCollectionFeature(shapes: p.map { s in
            let f = MLNPointFeature(); f.coordinate = .init(latitude: s.lat, longitude: s.lon)
            f.attributes = ["id": s.platform_id, "name": s.name]; return f
        })
    }

    /// Linia aleasă: DOAR sensul ales – traseul (varianta aliniată la stradă, dacă o avem), stațiile ca puncte.
    /// Întoarce limitele traseului când trebuie încadrat (linie sau sens nou); camera decide încadrarea.
    func setLine(_ r: RouteInfo?, pattern: RoutePattern?, platforms: [Platform], shapes: ShapeStore) -> MLNCoordinateBounds? {
        linePlatforms = platforms
        let key = r.map { "\($0.route_id)|\(pattern?.shape_id ?? "-")|\(shapes.shapes.count)|\(platforms.count)" }
        guard key != lineKey, let style = env.map?.style,
              let src = style.source(withIdentifier: "route") as? MLNShapeSource,
              let stopSrc = style.source(withIdentifier: "line-stops") as? MLNShapeSource else { return nil }
        lineKey = key
        guard let r, let pattern else { src.shape = nil; stopSrc.shape = nil; lineStops = []; lineFitted = nil; return nil }
        let color = r.display_color ?? "#0F766E"
        var coords: [CLLocationCoordinate2D] = shapes.shapes[pattern.shape_id]?.coords
            ?? (pattern.coords ?? []).compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
        guard coords.count > 1 else { src.shape = nil; stopSrc.shape = nil; return nil }
        let lineF = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
        lineF.attributes = ["color": color]
        src.shape = lineF

        // stațiile: coordonatele peronului (partea corectă a străzii); altfel punctul de pe traseu
        let byID = Dictionary(platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
        let shape = RouteShape(lonLat: coords.map { [$0.longitude, $0.latitude] })
        lineStops = (pattern.stops ?? []).compactMap { s in
            if let pid = s.platform_id, let p = byID[pid] { return p }
            guard let a = s.along_m else { return nil }
            let c = shape.point(at: a).0
            return Platform(platform_id: s.platform_id ?? "\(pattern.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                            lat: c.latitude, lon: c.longitude, routes: nil, toward: pattern.toward)
        }
        let n = lineStops.count
        stopSrc.shape = MLNShapeCollectionFeature(shapes: lineStops.enumerated().map { i, p in
            let f = MLNPointFeature(); f.coordinate = .init(latitude: p.lat, longitude: p.lon)
            f.attributes = ["id": p.platform_id, "name": p.name, "color": color, "end": i == 0 || i == n - 1]
            return f
        })
        env.redrawUntil = CACurrentMediaTime() + 1
        // încadrăm traseul doar când se schimbă linia sau sensul (nu la fiecare reîncărcare de date)
        let fitKey = key?.split(separator: "|").prefix(2).joined(separator: "|")
        guard lineFitted != fitKey else { return nil }
        lineFitted = fitKey
        return lineF.overlayBounds
    }

    func showSelected(_ p: Platform?) {
        guard p?.platform_id != selected?.platform_id || (p == nil) != (selected == nil) else { return }
        selected = p
        guard let src = env.map?.style?.source(withIdentifier: "sel-stop") as? MLNShapeSource else { return }
        if let p {
            let f = MLNPointFeature(); f.coordinate = .init(latitude: p.lat, longitude: p.lon)
            f.attributes = ["id": p.platform_id]
            src.shape = f
        } else { src.shape = nil }
    }

    /// Stația după id (orașul, linia aleasă sau stația aleasă) – pentru apăsări.
    func platform(id: String) -> Platform? {
        lineStops.first(where: { $0.platform_id == id }) ?? stops.first(where: { $0.platform_id == id })
            ?? (selected?.platform_id == id ? selected : nil)
    }
}
