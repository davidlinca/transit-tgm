import UIKit
import MapLibre
import CoreLocation

/// Urmărirea unui autobuz (ca la Uber când vine șoferul / ca în Londra pentru un autobuz ales):
/// - tot traseul autobuzului, estompat (doar când nu e deja desenată linia aleasă);
/// - bucata rămasă până la stația ta (sau până la capăt), plină, cu contur;
/// - stația ta ca punct mare + bula cu minutele (sursa sosirii mereu vizibilă: GPS sau orar).
/// Se calculează o dată pe secundă (nu la fiecare cadru).
final class FollowLayer {
    let env: MapEnv
    private var drawn: String?
    private var stopAlong: (key: String, along: Double?)?
    private var routeKey: String?
    /// Drumul rămas până la stația ta (pentru ruta care pulsează), sau nil.
    private(set) var pulseRange: (key: String, shapeID: String, from: Double, to: Double)?

    init(env: MapEnv) { self.env = env }

    // MARK: Straturi
    /// Sub autobuze.
    func installLines(_ style: MLNStyle) {
        let zoom = MapEnv.zoom
        let dark = env.darkMap
        let routeSrc = MLNShapeSource(identifier: "follow-route", shape: nil, options: nil)
        style.addSource(routeSrc)
        let fr = MapEnv.lineLayer("follow-route", routeSrc, color: NSExpression(format: "CAST(color, 'UIColor')"),
                                  width: zoom([11: 3, 16: 6]))
        fr.lineOpacity = NSExpression(forConstantValue: 0.3)
        style.addLayer(fr)
        let aheadSrc = MLNShapeSource(identifier: "follow-ahead", shape: nil, options: nil)
        style.addSource(aheadSrc)
        style.addLayer(MapEnv.lineLayer("follow-ahead-casing", aheadSrc,
                                        color: NSExpression(forConstantValue: dark ? UIColor.black : UIColor.white),
                                        width: zoom([11: 7, 16: 13])))
        style.addLayer(MapEnv.lineLayer("follow-ahead", aheadSrc, color: NSExpression(format: "CAST(color, 'UIColor')"),
                                        width: zoom([11: 4, 16: 8])))
        let fStop = MLNShapeSource(identifier: "follow-stop", shape: nil, options: nil)
        style.addSource(fStop)
        let fd = MLNCircleStyleLayer(identifier: "follow-stop-dot", source: fStop)
        fd.circleRadius = zoom([11: 6, 16: 9])
        fd.circleColor = NSExpression(forConstantValue: dark ? UIColor(white: 0.12, alpha: 1) : UIColor.white)
        fd.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
        fd.circleStrokeWidth = zoom([11: 3, 16: 4])
        fd.circlePitchAlignment = NSExpression(forConstantValue: "map")
        style.addLayer(fd)
    }

    /// Cel mai sus: bula cu minutele.
    func installETA(_ style: MLNStyle) {
        guard let fStop = style.source(withIdentifier: "follow-stop") else { return }
        let eta = MLNSymbolStyleLayer(identifier: "follow-eta", source: fStop)
        eta.iconImageName = NSExpression(forKeyPath: "eta")
        eta.iconAnchor = NSExpression(forConstantValue: "bottom")
        eta.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -9)))
        eta.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
        eta.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(eta)
        style.addLayer(eta)
    }

    func reset() { drawn = nil; routeKey = nil; stopAlong = nil; pulseRange = nil }

    // MARK: O dată pe secundă
    /// Întoarce punctele de încadrat (traseul rămas, autobuzul și stația) sau nil dacă nu urmărim spre o stație.
    func update(now: TimeInterval) -> [CLLocationCoordinate2D]? {
        let live = env.live, app = env.app
        guard let style = env.map?.style,
              let routeSrc = style.source(withIdentifier: "follow-route") as? MLNShapeSource,
              let aheadSrc = style.source(withIdentifier: "follow-ahead") as? MLNShapeSource,
              let stopSrc = style.source(withIdentifier: "follow-stop") as? MLNShapeSource else { return nil }
        pulseRange = nil
        guard let id = app.selectedVehicleID, let v = live.vehicles[id],
              let pose = live.motion.pose(id, now: now) else {
            if drawn != nil {
                reset()
                routeSrc.shape = nil; aheadSrc.shape = nil; stopSrc.shape = nil
                env.redrawUntil = CACurrentMediaTime() + 0.2
            }
            if app.followRemaining != nil { app.followRemaining = nil }
            return nil
        }
        drawn = id
        let hex = v.route_color ?? "#0F766E"
        let pos = live.motion.along(id, now: now)
        let shape = pos.flatMap { live.shapes.shapes[$0.shapeID] }

        // tot traseul, estompat – o singură dată pe traseu (nu la fiecare secundă)
        if let pos, let shape {
            let rk = pos.shapeID + (app.lineFilter == nil ? "" : "#line")
            if routeKey != rk {
                routeKey = rk
                if app.lineFilter == nil { routeSrc.shape = Self.polyline(shape.coords, hex) } else { routeSrc.shape = nil }
            }
        } else if routeKey != nil {
            routeKey = nil; routeSrc.shape = nil
        }

        // autobuz ales fără „stația ta” (ca în Londra): drumul lui de aici până la capăt, plin
        guard let fs = app.followStop else {
            if let pos, let shape { aheadSrc.shape = Self.polyline(shape.slice(from: pos.along, to: shape.length), hex) }
            else { aheadSrc.shape = nil }
            if stopSrc.shape != nil { stopSrc.shape = nil }
            stopAlong = nil
            if app.followRemaining != nil { app.followRemaining = nil }
            return nil
        }

        let stopC = CLLocationCoordinate2D(latitude: fs.platform.lat, longitude: fs.platform.lon)
        var ahead: [CLLocationCoordinate2D] = [pose.coordinate, stopC]
        var remaining: Double?
        if let pos, let shape {
            // unde e stația ta pe traseu (prima trecere după autobuz) – o dată pe cursă
            let key = pos.shapeID + "|" + fs.platform.platform_id
            if stopAlong?.key != key { stopAlong = (key, shape.projectAhead(stopC, from: max(0, pos.along - 50))) }
            if let sa = stopAlong?.along {
                let left = sa - pos.along
                if left < -40 {
                    // autobuzul a trecut de stația ta: rămâne doar urmărirea autobuzului
                    DispatchQueue.main.async { app.followStop = nil; app.followRemaining = nil }
                    return nil
                }
                remaining = max(0, left)
                ahead = shape.slice(from: pos.along, to: sa)
                if left > 30 { pulseRange = (id + "|" + key, pos.shapeID, pos.along, sa) }
            }
        }
        // fără traseu (ocol, cursă nepotrivită): doar stația și bula, fără linia „rămasă”
        aheadSrc.shape = remaining != nil ? Self.polyline(ahead, hex) : nil
        let m = remaining.map { Int(($0 / 10).rounded()) * 10 }
        if app.followRemaining != m { app.followRemaining = m }

        // bula: minutele de la server; „acum” / „în stație” după distanța GPS rămasă (aceleași reguli ca în liste)
        let sp = MLNPointFeature()
        sp.coordinate = stopC
        var attrs: [String: Any] = ["color": hex]
        if let at = fs.arrival {
            let t = Catch.etaText(Departure(arrival_at: at, source: fs.source ?? "orar", vehicle_id: id, trip_id: nil,
                                            bus_m: m, delay_s: nil), now: Date())
            let gps = fs.source == "gps"
            let name = BusSprite.etaName(t.big, t.small, live: gps, dark: env.darkMap)
            if env.image(name, in: style, make: { BusSprite.eta(t.big, t.small, live: gps, dark: env.darkMap) }) {
                attrs["eta"] = name
                env.useTransient(name, kind: "eta")
            }
        }
        sp.attributes = attrs
        stopSrc.shape = sp

        // de încadrat: traseul rămas (rărit), plus autobuzul și stația
        let step = max(1, ahead.count / 24)
        var pts = stride(from: 0, to: ahead.count, by: step).map { ahead[$0] }
        pts.append(pose.coordinate)
        pts.append(stopC)
        return pts
    }

    private static func polyline(_ coords: [CLLocationCoordinate2D], _ hex: String) -> MLNPolylineFeature? {
        guard coords.count > 1 else { return nil }
        var c = coords
        let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
        f.attributes = ["color": hex]
        return f
    }
}
