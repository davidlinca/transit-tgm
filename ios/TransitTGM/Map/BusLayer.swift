import UIKit
import MapLibre
import CoreLocation

/// Stratul autobuzelor: o sursă cu un punct pe autobuz (doar cele din ecran + margine), desenată din display link.
/// - macheta 3D în stilul Uber (36 de direcții, camera la 56°), colorată de hartă (mască SDF + `iconColor`);
/// - autobuzele nu se suprapun și arată cum stau de fapt (`Declutter`): în coadă unul după altul, depășire pe stânga,
///   sens opus pe dreapta, cedare în intersecții;
/// - în modul 3D, de aproape: macheta ridicată (fill-extrusion) printre clădiri;
/// - insigna liniei ca imagine (nu text: textul se re-așează la fiecare mutare și costă procesor);
/// - autobuzul ales: halou + bula „Actualizat acum 8 s”, deasupra celorlalte.
/// Nu redesenăm nimic dacă nu se mișcă (sau nu se rotește / nu ocolește) un autobuz din ecran.
final class BusLayer {
    let env: MapEnv
    var showIdle = false
    // referințe tari (nu ne bazăm pe cine mai ține obiectul sursei în MapLibre); stilul nou le înlocuiește
    private var source: MLNShapeSource?
    private var solids: MLNShapeSource?
    private var shownBearing: [String: Double] = [:]
    /// Ocolirea afișată acum: lateral (m, + = la dreapta) și înapoi pe traseu (m) – se apropie lin de țintă.
    private var shownOffset: [String: Double] = [:]
    private var shownPush: [String: Double] = [:]
    private var drawOrder: [String: Int] = [:]
    /// Ține minte deciziile (coadă / depășire / alături / cedare) cât timp o pereche e aproape.
    private let declutter = Declutter()
    /// Unde e desenat fiecare autobuz acum (cu ocolirea) – pentru apăsări.
    private(set) var displayed: [String: CLLocationCoordinate2D] = [:]
    private var lastFrame: CFTimeInterval = 0
    private var lastCount = -1
    private var shown3D = false
    private var lastUpd = ""
    /// Pentru diagnostic și pentru ritmul de desenare (FrameRate).
    private(set) var drawn = 0
    private(set) var maxVisibleSpeed: Double = 0      // m/s, cel mai rapid autobuz din ecran
    private(set) var animating = false                // se rotește / ocolește ceva chiar acum
    private(set) var dodging = 0                      // câte autobuze sunt deplasate lateral
    /// Macheta 3D (cadrele randate) dacă e în aplicație; altfel macheta văzută de sus; altfel cea desenată în cod.
    private let use3DModel = BusSprite.has3DModel
    private let useModel = BusSprite.hasModel

    /// Mărimea machetei pe ecran după zoom (aceleași valori ca în stil – și pentru ocolire).
    static let scaleStops: [Double: Double] = [11: 0.5, 14: 0.75, 16: 1.0, 18: 1.35]
    static func scale(atZoom z: Double) -> Double {
        let s = scaleStops.sorted { $0.key < $1.key }
        guard let first = s.first, let last = s.last else { return 1 }
        if z <= first.key { return first.value }
        if z >= last.key { return last.value }
        for k in 1..<s.count where z <= s[k].key {
            let a = s[k - 1], b = s[k]
            return a.value + (b.value - a.value) * (z - a.key) / (b.key - a.key)
        }
        return last.value
    }

    init(env: MapEnv) { self.env = env }

    // MARK: Straturi (sub stații)
    func installBody(_ style: MLNStyle) {
        let zoom = MapEnv.zoom
        // macheta ridicată (doar în modul 3D, de aproape): caroserie, geamuri, acoperiș, aer condiționat
        let b3 = MLNShapeSource(identifier: "bus3d", shape: nil, options: nil)
        style.addSource(b3)
        solids = b3
        for part in ["body", "glass", "roof", "ac"] {
            let l = MLNFillExtrusionStyleLayer(identifier: "bus3d-" + part, source: b3)
            l.predicate = NSPredicate(format: "part == %@", part)
            switch part {
            case "glass": l.fillExtrusionColor = NSExpression(forConstantValue: env.darkMap ? UIColor(hex: "#0A0E13")! : UIColor(hex: "#1B232C")!)
            case "ac": l.fillExtrusionColor = NSExpression(forConstantValue: UIColor(hex: "#E6E9ED")!)
            default: l.fillExtrusionColor = NSExpression(format: "CAST(color, 'UIColor')")
            }
            l.fillExtrusionBase = NSExpression(forKeyPath: "base")
            l.fillExtrusionHeight = NSExpression(forKeyPath: "top")
            style.addLayer(l)
        }

        // Sursa de puncte se reface de multe ori pe secundă: indexată doar până la zoom 14 (mai departe MapLibre
        // mărește aceleași plăci; precizie ~0,3 m) → mai puțină muncă la fiecare actualizare când ești aproape.
        let src = MLNShapeSource(identifier: "buses", shape: nil, options: [.maximumZoomLevel: 14])
        style.addSource(src)
        source = src
        let halo = MLNCircleStyleLayer(identifier: "bus-sel", source: src)
        halo.predicate = NSPredicate(format: "sel == YES")
        halo.circleColor = NSExpression(format: "CAST(color, 'UIColor')")
        halo.circleOpacity = NSExpression(forConstantValue: 0.22)
        halo.circleRadius = zoom([11: 14, 15: 22, 18: 30])
        halo.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
        halo.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
        halo.circlePitchAlignment = NSExpression(forConstantValue: "map")
        style.addLayer(halo)

        // două straturi cu aceleași puncte: culoarea liniei (masca SDF), apoi baza (alb, geamuri, umbre) deasupra
        for (id, key) in [("bus-color", "mask"), ("bus-icon", "icon")] {
            let l = MLNSymbolStyleLayer(identifier: id, source: src)
            l.iconImageName = NSExpression(forKeyPath: key)
            if key == "mask" { l.iconColor = NSExpression(format: "CAST(color, 'UIColor')") }
            l.iconRotation = NSExpression(forKeyPath: "rot")
            l.iconRotationAlignment = NSExpression(forConstantValue: "map")
            // macheta 3D e deja „în perspectivă” (stă cu fața la cameră); cea văzută de sus stă culcată pe hartă
            l.iconPitchAlignment = NSExpression(forConstantValue: use3DModel ? "viewport" : "map")
            l.iconScale = use3DModel || useModel ? zoom(Self.scaleStops) : zoom([11: 0.42, 14: 0.62, 16: 0.82, 18: 1.15])
            l.iconOpacity = NSExpression(forKeyPath: "opacity")
            l.symbolSortKey = NSExpression(forKeyPath: "z")                    // autobuzul ales deasupra celorlalte
            MapEnv.floating(l)
            style.addLayer(l)
        }
    }

    // MARK: Straturi (deasupra stațiilor)
    func installLabels(_ style: MLNStyle) {
        guard let src = source else { return }
        let zoom = MapEnv.zoom
        let badge = MLNSymbolStyleLayer(identifier: "bus-badge", source: src)
        badge.iconImageName = NSExpression(forKeyPath: "badge")
        badge.iconAnchor = NSExpression(forConstantValue: "bottom")
        badge.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -16)))
        badge.iconScale = zoom([13: 0.8, 16: 1.0, 18: 1.15])
        badge.iconOpacity = NSExpression(forKeyPath: "opacity")
        badge.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
        badge.symbolSortKey = NSExpression(forKeyPath: "z")
        MapEnv.floating(badge)
        badge.minimumZoomLevel = 13          // de departe doar autobuzele, fără zeci de insigne
        style.addLayer(badge)

        let upd = MLNSymbolStyleLayer(identifier: "bus-updated", source: src)
        upd.iconImageName = NSExpression(forKeyPath: "upd")
        upd.iconAnchor = NSExpression(forConstantValue: "bottom")
        upd.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -40)))
        upd.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
        upd.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(upd)
        style.addLayer(upd)
    }

    /// După o schimbare de stil: totul se redesenează.
    func reset() { lastCount = -1; shown3D = false; lastUpd = "" }

    func prune() {
        let live = env.live.vehicles
        if shownBearing.count > live.count + 20 { shownBearing = shownBearing.filter { live[$0.key] != nil } }
        if shownOffset.count > live.count + 20 { shownOffset = shownOffset.filter { live[$0.key] != nil } }
        if shownPush.count > live.count + 20 { shownPush = shownPush.filter { live[$0.key] != nil } }
        if displayed.count > live.count + 20 { displayed = displayed.filter { live[$0.key] != nil } }
    }

    // MARK: Un cadru
    /// Întoarce true dacă a actualizat sursa (pentru măsurători).
    @discardableResult
    func render(_ t: CFTimeInterval, now: TimeInterval) -> Bool {
        guard let map = env.map, let source, let style = map.style else { return false }
        let live = env.live, app = env.app
        let dt = lastFrame > 0 ? min(0.5, t - lastFrame) : 0.033
        var changed = t < env.redrawUntil
        let sel = app.selectedVehicleID, only = app.lineFilter?.route_id
        let onlyDir = only == nil ? nil : app.currentPattern?.direction_id
        let vb = map.visibleCoordinateBounds
        let padLat = (vb.ne.latitude - vb.sw.latitude) * 0.25, padLon = (vb.ne.longitude - vb.sw.longitude) * 0.25
        let center = map.centerCoordinate
        let mpp = map.metersPerPoint(atLatitude: center.latitude)
        let mLat = 111_320.0, mLon = 111_320.0 * cos(center.latitude * .pi / 180)
        // macheta ridicată: doar în modul 3D și de aproape; mărită ca să se vadă (~44 pt), între 1× și 4×
        let use3D = env.threeD && map.zoomLevel >= 15.5
        if use3D != shown3D {
            shown3D = use3D; changed = true
            if !use3D { solids?.shape = nil }
        }
        let scale3D = use3D ? max(1, min(4, 44 * mpp / 12)) : 1
        // mărimea machetei pe ecran, în metri (pentru ocolire)
        let s = Self.scale(atZoom: map.zoomLevel)
        let body = use3DModel ? BusSprite.model3DBody : BusSprite.modelBody
        let bodyL = use3D ? 12 * scale3D : body.length * s * mpp
        let bodyW = use3D ? 2.55 * scale3D * 1.6 : body.width * s * mpp

        // 1. cine e în ecran, unde și încotro
        struct Item { let id: String; let v: Vehicle; let c: CLLocationCoordinate2D; let bearing: Double }
        var items: [Item] = []
        var maxSpeed = 0.0
        var turning = false
        for (id, v) in live.vehicles {
            if let only, id != sel, v.route_id != only || (onlyDir != nil && v.direction_id != onlyDir) { continue }  // doar linia + sensul ales
            if v.route_id == nil, !showIdle, id != sel { continue }      // garaj / tranzit: ascunse implicit
            guard let p = live.motion.pose(id, now: now) else { continue }
            let c = p.coordinate
            guard id == sel || (c.latitude > vb.sw.latitude - padLat && c.latitude < vb.ne.latitude + padLat
                  && c.longitude > vb.sw.longitude - padLon && c.longitude < vb.ne.longitude + padLon) else { continue }
            // direcția se rotește lin (≈ 0,25 s), nu dintr-odată la colțurile traseului
            var br = shownBearing[id] ?? p.bearing ?? 0
            if let target = p.bearing {
                let d = ((target - br + 540).truncatingRemainder(dividingBy: 360)) - 180
                if abs(d) > 0.5 { changed = true; turning = true }
                br = (br + d * (1 - exp(-dt / 0.25)) + 360).truncatingRemainder(dividingBy: 360)
            }
            shownBearing[id] = br
            if live.motion.isMoving(id, now: now) {
                changed = true
                maxSpeed = max(maxSpeed, live.motion.speed(id))
            }
            items.append(Item(id: id, v: v, c: c, bearing: br))
        }

        // 2. ocolirea (`Declutter`): ținte – înapoi pe traseu (coadă, intersecții) și lateral (sens opus, alături,
        //    depășire); apoi apropiere lină (τ 0,3 s). Revenirea înainte (după o coadă sau o intersecție) e limitată la
        //    1,5 lungimi de machetă pe secundă – autobuzul „pornește” după cel din față, nu sare.
        let targets = declutter.solve(items.map {
            Declutter.Bus(id: $0.id, x: ($0.c.longitude - center.longitude) * mLon, y: ($0.c.latitude - center.latitude) * mLat,
                          heading: $0.bearing, selected: $0.id == sel)
        }, length: bodyL, width: bodyW, now: t)
        var nudging = false, dodgingNow = 0
        let k = 1 - exp(-dt / 0.3)
        drawOrder.removeAll(keepingCapacity: true)
        for it in items {
            let target = targets[it.id] ?? Declutter.Out()
            drawOrder[it.id] = target.z
            // lateral
            let cur = shownOffset[it.id] ?? 0
            var next = cur + (target.lateral - cur) * k
            if abs(target.lateral - next) < bodyW * 0.01 { next = target.lateral }
            // înapoi / înainte pe traseu
            let curP = shownPush[it.id] ?? 0
            var nextP = target.push >= curP ? curP + (target.push - curP) * k
                                           : max(target.push, curP - min((curP - target.push) * k, 1.5 * bodyL * dt))
            if abs(target.push - nextP) < bodyL * 0.005 { nextP = target.push }
            if next != cur || nextP != curP { nudging = true; changed = true }
            shownOffset[it.id] = next == 0 ? nil : next
            shownPush[it.id] = nextP == 0 ? nil : nextP
            if next != 0 || nextP != 0 { dodgingNow += 1 }
        }

        // 3. punctele (și machetele ridicate) – doar dacă s-a schimbat ceva
        if items.count != lastCount { changed = true }
        if let sel, items.contains(where: { $0.id == sel }) {           // bula „actualizat acum N s” se schimbă singură
            let txt = VehiclePanelContent.updatedText(age: live.gpsAge(sel))
            if txt != lastUpd { lastUpd = txt; changed = true }
        }
        maxVisibleSpeed = maxSpeed
        animating = turning || nudging
        dodging = dodgingNow
        guard changed else { return false }
        var features: [MLNPointFeature] = []
        var blocks: [MLNPolygonFeature] = []
        features.reserveCapacity(items.count + 1)
        for it in items {
            let id = it.id, v = it.v
            var c = it.c, br = it.bearing
            if let push = shownPush[id] {
                // înapoi (sau înainte) pe TRASEUL lui, ca să rămână pe stradă și la curbe; fără traseu: în linie dreaptă
                if let pos = live.motion.along(id, now: now), let shape = live.shapes.shapes[pos.shapeID] {
                    let (pc, pb) = shape.point(at: pos.along - push)
                    c = pc
                    let d = ((pb - br + 540).truncatingRemainder(dividingBy: 360)) - 180
                    br = (br + d + 360).truncatingRemainder(dividingBy: 360)
                } else {
                    let h = br * .pi / 180
                    c = CLLocationCoordinate2D(latitude: c.latitude - push * cos(h) / mLat, longitude: c.longitude - push * sin(h) / mLon)
                }
            }
            if let o = shownOffset[id] {                                  // la dreapta direcției de mers
                let h = br * .pi / 180
                c = CLLocationCoordinate2D(latitude: c.latitude - o * sin(h) / mLat, longitude: c.longitude + o * cos(h) / mLon)
            }
            displayed[id] = c
            let hex = v.route_color ?? "#94A3B8"
            // culoarea se citește doar când facem o imagine nouă (nu la fiecare cadru)
            let color = { UIColor(hex: hex) ?? .systemGray }
            var iconName: String?, maskName: String?, rot = br
            if !use3D, use3DModel {
                // cadrul cel mai apropiat de direcție + rotirea fină rămasă (cel mult ±5°)
                let (i, r) = BusSprite.bus3DIndex(br)
                let b = BusSprite.bus3DBaseName(i), m = BusSprite.bus3DMaskName(i)
                if env.image(b, in: style, make: { BusSprite.bus3DBase(i) }),
                   env.image(m, in: style, make: { BusSprite.bus3DMask(i) }) {
                    iconName = b; maskName = m; rot = r
                }
            }
            if !use3D, iconName == nil {
                if useModel {
                    let n = BusSprite.modelName(hex)
                    if env.image(n, in: style, make: { BusSprite.model(color: color()) }) { iconName = n }
                }
                if iconName == nil {
                    let n = BusSprite.name(hex)
                    if env.image(n, in: style, make: { BusSprite.image(color: color()) }) { iconName = n }
                }
            }
            let badgeName = BusSprite.badgeName(v.label, hex)
            _ = env.image(badgeName, in: style) {
                BusSprite.badge(v.label, color: color(), text: UIColor(hex: v.route_text_color) ?? .white)
            }
            let f = MLNPointFeature()
            f.coordinate = c
            let opacity: Double = v.route_id == nil ? 0.5 : live.gpsAge(id) > 60 ? 0.65 : 1.0
            // ordinea de desenare: autobuzul ales deasupra, apoi cel din față al unei cozi peste cel din spate
            var attrs: [String: Any] = ["id": id, "badge": badgeName, "sel": id == sel, "color": hex, "opacity": opacity,
                                        "z": id == sel ? 1000 : (drawOrder[id] ?? 0)]
            if use3D { blocks += Self.blocks(c, bearing: br, hex: hex, id: id, scale: scale3D) }
            else if let iconName {
                attrs["icon"] = iconName; attrs["rot"] = rot
                if let maskName { attrs["mask"] = maskName }
            }
            f.attributes = attrs
            features.append(f)
            // autobuzul ales: bula „Actualizat acum 8 s” deasupra lui (sursa e mereu vizibilă)
            if id == sel {
                let txt = lastUpd
                let un = "upd-\(txt)-\(env.darkMap ? 1 : 0)"
                _ = env.image(un, in: style) { BusSprite.bubble(txt.prefix(1).uppercased() + txt.dropFirst(), dark: env.darkMap) }
                env.useTransient(un, kind: "upd")
                let u = MLNPointFeature(); u.coordinate = c; u.attributes = ["upd": un, "z": 1001]
                features.append(u)
            }
        }
        lastCount = items.count
        lastFrame = t
        source.shape = MLNShapeCollectionFeature(shapes: features)
        if use3D { solids?.shape = MLNShapeCollectionFeature(shapes: blocks) }
        drawn = features.count
        return true
    }

    /// Macheta ridicată a unui autobuz (12 × 2,55 m, înmulțit cu `scale`): caroserie, bandă de geamuri, acoperiș și
    /// două aparate de aer condiționat. Fiecare bucată e un poligon ridicat între `base` și `top` metri.
    static func blocks(_ c: CLLocationCoordinate2D, bearing: Double, hex: String, id: String, scale s: Double) -> [MLNPolygonFeature] {
        func part(_ name: String, _ len: Double, _ wid: Double, _ ch: Double, _ off: Double, _ base: Double, _ top: Double) -> MLNPolygonFeature {
            var pts = BusSprite.footprint(c, bearing: bearing, length: len * s, width: wid * s, chamfer: ch * s, offset: off * s)
            let f = MLNPolygonFeature(coordinates: &pts, count: UInt(pts.count))
            f.attributes = ["part": name, "color": hex, "base": base * s, "top": top * s, "id": id]
            return f
        }
        return [part("body", 12, 2.55, 0.7, 0, 0.2, 1.15),
                part("glass", 12, 2.55, 0.7, 0, 1.15, 2.55),
                part("roof", 12, 2.55, 0.7, 0, 2.55, 2.95),
                part("ac", 2.6, 1.6, 0.2, 2.4, 2.95, 3.3),
                part("ac", 1.8, 1.6, 0.2, -2.8, 2.95, 3.25)]
    }
}
