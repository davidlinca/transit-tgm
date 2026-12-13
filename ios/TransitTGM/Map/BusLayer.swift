import UIKit
import MapLibre
import CoreLocation

/// Stratul autobuzelor: o sursă cu un punct pe autobuz (doar cele din ecran + margine), desenată din display link.
/// - harta obișnuită (12 dec): autobuzul PLAT – cerc în culoarea liniei cu un „nas” spre direcția de mers și numărul
///   liniei drept deasupra (de la zoom 14,5); de departe, doar puncte colorate. Se citește ușor, nu încarcă harta;
/// - harta imersivă (3D, experimental, din Setări): macheta 3D în stilul Uber (36 de direcții), colorată de hartă
///   (mască SDF + `iconColor`); înclinată, aceeași machetă văzută din unghiul hărții (setul `bus3dt`);
/// - autobuzele nu se suprapun și arată cum stau de fapt (`Declutter`, după CONTURUL desenat al fiecăruia);
/// - direcția: netezită, cu viteză limitată, fără întoarceri pe loc și fără pâlpâirea cadrelor (`BusHeading`);
/// - numărul liniei pe acoperiș (imagine, nu text: textul se re-așează la fiecare mutare și costă procesor);
/// - cel mai de jos pe ecran e desenat deasupra (e „mai aproape” de cameră – macheta e văzută din sud);
/// - autobuzul ales: halou + bula „Actualizat acum 8 s”, deasupra celorlalte.
/// Nu redesenăm nimic dacă nu se mișcă (sau nu se rotește / nu ocolește) un autobuz din ecran.
final class BusLayer {
    let env: MapEnv
    var showIdle = false
    // referință tare (nu ne bazăm pe cine mai ține obiectul sursei în MapLibre); stilul nou o înlocuiește
    private var source: MLNShapeSource?
    /// Direcția „adevărată” (pentru ocolire) și cea desenată (la locul în care e desenat – poate fi tras înapoi pe traseu).
    private var trueBearing: [String: Double] = [:]
    private var drawBearing: [String: Double] = [:]
    private var frameIndex: [String: Int] = [:]
    /// Ocolirea afișată acum: lateral (m, + = la dreapta) și înapoi pe traseu (m) – se apropie lin de țintă.
    private var shownOffset: [String: Double] = [:]
    private var shownPush: [String: Double] = [:]
    /// Când a fost desenat ultima oară (un autobuz care reintră în ecran pornește de la zero, nu de la starea veche).
    private var lastSeen: [String: CFTimeInterval] = [:]
    /// Ține minte deciziile (coadă / depășire / alături / cedare) cât timp o pereche e aproape.
    private let declutter = Declutter()
    /// Unde e desenat fiecare autobuz acum (cu ocolirea) – pentru apăsări.
    private(set) var displayed: [String: CLLocationCoordinate2D] = [:]
    private var lastFrame: CFTimeInterval = 0
    private var lastCount = -1
    /// Setul de cadre din stil: false = harta plată, true = înclinată (modul 3D).
    private var shownTilted: Bool?
    /// Setul vechi iese din stil după 1 s (nu în același cadru: MapLibre încă îl mai desenează o clipă → pâlpâire).
    private var retiring: (tilted: Bool, since: CFTimeInterval)?
    private var lastUpd = ""
    /// Pentru diagnostic și pentru ritmul de desenare (FrameRate).
    private(set) var drawn = 0
    private(set) var maxVisibleSpeed: Double = 0      // m/s, cel mai rapid autobuz din ecran
    private(set) var animating = false                // se rotește / ocolește ceva chiar acum
    private(set) var dodging = 0                      // câte autobuze sunt deplasate
    /// Harta imersivă: macheta 3D (cadrele randate) dacă e în aplicație, altfel cea văzută de sus.
    /// Harta obișnuită: autobuzul plat (`BusSprite.flat`).
    let immersive: Bool
    private let use3DModel: Bool
    private let useTilted: Bool
    private let useModel: Bool
    private var flat: Bool { !use3DModel && !useModel }

    /// Mărimea machetei pe ecran după zoom (aceleași valori ca în stil – și pentru ocolire).
    static let scaleStops: [Double: Double] = [11: 0.5, 14: 0.75, 16: 1.0, 18: 1.35]
    /// Insigna de pe acoperiș: de la zoom 13, puțin mai mică decât înainte (stă pe autobuz, nu deasupra lui).
    static let badgeStops: [Double: Double] = [13: 0.75, 16: 0.9, 18: 1.05]
    static let badgeMinZoom = 13.0
    static func scale(atZoom z: Double) -> Double { interpolate(scaleStops, z) }
    static func badgeScale(atZoom z: Double) -> Double { interpolate(badgeStops, z) }
    static func interpolate(_ stops: [Double: Double], _ z: Double) -> Double {
        let s = stops.sorted { $0.key < $1.key }
        guard let first = s.first, let last = s.last else { return 1 }
        if z <= first.key { return first.value }
        if z >= last.key { return last.value }
        for k in 1..<s.count where z <= s[k].key {
            let a = s[k - 1], b = s[k]
            return a.value + (b.value - a.value) * (z - a.key) / (b.key - a.key)
        }
        return last.value
    }
    /// Cât ocolim, după zoom (9 dec seara, David: „la distanță se clusterizează foarte tare”): de departe autobuzele stau
    /// EXACT unde sunt (se pot suprapune, ca mașinile din Uber); ocolirea crește treptat între zoom 14,5 și 15,5.
    /// De departe macheta acoperă 100–300 m de stradă, deci ca să nu se atingă le mutam până la ~150 m de locul real
    /// – grămezi și „trenuri” de autobuze care nu existau. Și calculul (toate perechile din oraș) dispare de departe.
    static func declutterStrength(atZoom z: Double) -> Double { max(0, min(1, z - 14.5)) }
    /// Harta înclinată folosește setul văzut din unghiul ei (cu histerezis, ca să nu se schimbe la fiecare grad).
    static func wantsTilted(pitch: Double, threeD: Bool, shown: Bool) -> Bool { threeD && pitch >= (shown ? 42 : 48) }
    /// Autobuzul plat: punct de ~10 pt de departe, cerc de ~25 pt cu numărul liniei de aproape (numărul de la 14,5).
    static let flatScaleStops: [Double: Double] = [11: 0.42, 13: 0.55, 14: 0.75, 15: 0.9, 16.5: 1.0, 19: 1.15]
    static let flatLabelMinZoom = 14.5
    static func flatScale(atZoom z: Double) -> Double { interpolate(flatScaleStops, z) }

    init(env: MapEnv, immersive: Bool = false) {
        self.env = env
        self.immersive = immersive
        use3DModel = immersive && BusSprite.has3DModel
        useTilted = immersive && BusSprite.hasTiltedModel
        useModel = immersive && !BusSprite.has3DModel && BusSprite.hasModel
    }

    // MARK: Straturi (sub stații)
    func installBody(_ style: MLNStyle) {
        let zoom = MapEnv.zoom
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

        if flat {
            // autobuzul plat: o singură imagine pe culoare de linie, rotită (doar nasul se vede rotindu-se), culcată pe hartă
            let l = MLNSymbolStyleLayer(identifier: "bus-icon", source: src)
            l.iconImageName = NSExpression(forKeyPath: "icon")
            l.iconRotation = NSExpression(forKeyPath: "rot")
            l.iconRotationAlignment = NSExpression(forConstantValue: "map")
            l.iconPitchAlignment = NSExpression(forConstantValue: "map")
            l.iconScale = zoom(Self.flatScaleStops)
            l.iconOpacity = NSExpression(forKeyPath: "opacity")
            l.symbolSortKey = NSExpression(forKeyPath: "z")
            MapEnv.floating(l)
            style.addLayer(l)
            return
        }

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
            l.symbolSortKey = NSExpression(forKeyPath: "z")
            MapEnv.floating(l)
            style.addLayer(l)
        }
    }

    // MARK: Straturi (deasupra stațiilor)
    func installLabels(_ style: MLNStyle) {
        guard let src = source else { return }
        let zoom = MapEnv.zoom
        // numărul liniei pe acoperiș (centrul machetei): înainte stătea deasupra autobuzului și acoperea vecinii
        let badge = MLNSymbolStyleLayer(identifier: "bus-badge", source: src)
        badge.iconImageName = NSExpression(forKeyPath: "badge")
        badge.iconAnchor = NSExpression(forConstantValue: "center")
        badge.iconScale = flat ? zoom(Self.flatScaleStops) : zoom(Self.badgeStops)
        badge.iconOpacity = NSExpression(forKeyPath: "opacity")
        badge.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
        badge.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        badge.symbolSortKey = NSExpression(forKeyPath: "z")
        MapEnv.floating(badge)
        badge.minimumZoomLevel = Float(flat ? Self.flatLabelMinZoom : Self.badgeMinZoom)   // de departe doar autobuzele
        style.addLayer(badge)

        let upd = MLNSymbolStyleLayer(identifier: "bus-updated", source: src)
        upd.iconImageName = NSExpression(forKeyPath: "upd")
        upd.iconAnchor = NSExpression(forConstantValue: "bottom")
        upd.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -28)))
        upd.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
        upd.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(upd)
        style.addLayer(upd)
    }

    /// După o schimbare de stil: totul se redesenează (imaginile s-au dus odată cu stilul).
    func reset() { lastCount = -1; shownTilted = nil; retiring = nil; lastUpd = "" }

    func prune() {
        let live = env.live.vehicles
        func keep<T>(_ d: inout [String: T]) { if d.count > live.count + 20 { d = d.filter { live[$0.key] != nil } } }
        keep(&trueBearing); keep(&drawBearing); keep(&frameIndex); keep(&shownOffset); keep(&shownPush)
        keep(&lastSeen); keep(&displayed)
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
        let zoomLevel = map.zoomLevel, pitch = Double(map.camera.pitch)
        // setul de cadre: harta înclinată (modul 3D) → macheta văzută din unghiul ei
        let tilted = use3DModel && useTilted && Self.wantsTilted(pitch: pitch, threeD: env.threeD, shown: shownTilted ?? false)
        let oldSet = shownTilted
        if oldSet != tilted { shownTilted = tilted; changed = true }
        // setul celălalt iese din stil după 1 s (≈ 4–5 MB dacă apăruseră toate direcțiile)
        if let r = retiring, t - r.since > 1 {
            retiring = nil
            if r.tilted != tilted {
                for i in 0..<BusSprite.headings {
                    for name in [BusSprite.bus3DBaseName(i, tilted: r.tilted), BusSprite.bus3DMaskName(i, tilted: r.tilted)] where env.images.contains(name) {
                        style.removeImage(forName: name); env.images.remove(name)
                    }
                }
            }
        }
        let shapes = tilted ? BusShapes.tilted : BusShapes.flat
        let s = flat ? Self.flatScale(atZoom: zoomLevel) : Self.scale(atZoom: zoomLevel)
        let badgeOn = zoomLevel >= (flat ? Self.flatLabelMinZoom : Self.badgeMinZoom), bs = Self.badgeScale(atZoom: zoomLevel)
        let body = flat ? BusSprite.flatBody : use3DModel ? BusSprite.model3DBody : BusSprite.modelBody
        let bodyL = body.length * s * mpp, bodyW = body.width * s * mpp
        let toMeters = ScreenToMeters(map: map, mpp: mpp, pitch: pitch, south: vb.sw.latitude - padLat, north: vb.ne.latitude + padLat,
                                      lon: center.longitude, mLat: mLat, mLon: mLon)

        // 1. cine e în ecran, unde și încotro (direcția netezită, cu viteză limitată; oprit = nu se întoarce pe loc)
        struct Item { let id: String; let v: Vehicle; let c: CLLocationCoordinate2D; let bearing: Double; let raw: Double?
                      let moving: Bool; let fresh: Bool }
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
            // a lipsit din ecran mai mult de 2 s → pornește de la zero (direcție, ocolire), nu din starea veche
            let fresh = lastSeen[id].map { t - $0 > 2 } ?? true
            if fresh { trueBearing[id] = nil; drawBearing[id] = nil; frameIndex[id] = nil; shownOffset[id] = nil; shownPush[id] = nil }
            lastSeen[id] = t
            let moving = live.motion.isMoving(id, now: now)
            // viteza din secunda asta, chiar dacă secunda tocmai s-a terminat: înainte o citeam doar „în mers”, iar în
            // cele câteva ms dintre două tick-uri toate păreau oprite → ritmul cădea la 1 cadru/s pentru o secundă
            // (autobuzele „înghețau” și apoi săreau, toate odată)
            maxSpeed = max(maxSpeed, live.motion.speed(id))
            var br = trueBearing[id] ?? p.bearing ?? 0
            if let target = BusHeading.target(current: trueBearing[id], wanted: p.bearing, moving: moving) {
                br = BusHeading.approach(br, to: target, dt: dt, tau: 0.25, maxRate: 240)
            }
            trueBearing[id] = br
            if moving { changed = true }
            items.append(Item(id: id, v: v, c: c, bearing: br, raw: p.bearing, moving: moving, fresh: fresh))
        }

        // 2. ocolirea (`Declutter`), după conturul DESENAT (cadrul de acum + rotirea fină + insigna, în metri pe hartă):
        //    ținte înapoi pe traseu (coadă, intersecții, ce a rămas) și lateral (sens opus, alături, depășire). Apropierea:
        //    o țintă care se mișcă lin (cel din spate ținut la coadă cât înaintează, rampa laterală) e urmată EXACT – până
        //    la 15 m/s, peste orice autobuz din oraș; înainte rămânea în urmă ~0,3 s și intra în cel din față (măsurat:
        //    67 de cadre suprapuse la o coadă în stație → 0); un salt al țintei devine o alunecare (τ 0,3 s). Revenirea
        //    înainte: cel mult 1,5 lungimi pe secundă și abia după ce s-a dat lateral (la depășire: întâi iese din rând,
        //    apoi trece – 73 → 1 cadre suprapuse). Un autobuz nou în ecran apare direct la locul lui.
        let strength = Self.declutterStrength(atZoom: zoomLevel)
        let targets = strength == 0 ? [:] : declutter.solve(items.map { it -> Declutter.Bus in
            var b = Declutter.Bus(id: it.id, x: (it.c.longitude - center.longitude) * mLon, y: (it.c.latitude - center.latitude) * mLat,
                                  heading: it.bearing, selected: it.id == sel)
            if use3DModel {
                let (fi, r) = BusHeading.frame(drawBearing[it.id] ?? it.bearing, current: frameIndex[it.id])
                b.hull = Self.hull(shapes[fi], residual: r, scale: s,
                                   badge: badgeOn ? BusSprite.badgeSize(it.v.label) : nil, badgeScale: bs)
                    .map { toMeters.convert($0, at: it.c.latitude) }
            }
            return b
        }, length: bodyL, width: bodyW, now: t)
        var nudging = false, dodgingNow = 0
        let k = 1 - exp(-dt / 0.3), track = 15 * dt
        for it in items {
            var target = targets[it.id] ?? Declutter.Out()
            target.push *= strength; target.lateral *= strength
            if it.fresh {
                shownOffset[it.id] = target.lateral == 0 ? nil : target.lateral
                shownPush[it.id] = target.push == 0 ? nil : target.push
            } else {
                // lateral
                let cur = shownOffset[it.id] ?? 0, dl = target.lateral - cur
                let next = cur + (dl >= 0 ? 1 : -1) * min(abs(dl), max(abs(dl) * k, track))
                // înapoi pe traseu: urmărit exact; înainte: limitat și doar cât s-a dat deja lateral
                let curP = shownPush[it.id] ?? 0
                let aside = target.lateral == 0 ? 1 : max(0, 1 - abs(target.lateral - next) / abs(target.lateral))
                let nextP = target.push >= curP ? curP + min(target.push - curP, max((target.push - curP) * k, track))
                                               : max(target.push, curP - min((curP - target.push) * k, 1.5 * bodyL * dt * aside))
                if next != cur || nextP != curP { nudging = true; changed = true }
                shownOffset[it.id] = next == 0 ? nil : next
                shownPush[it.id] = nextP == 0 ? nil : nextP
            }
            if shownOffset[it.id] != nil || shownPush[it.id] != nil { dodgingNow += 1 }
        }

        // 3. unde e desenat fiecare și încotro e întors ACOLO (tras înapoi pe traseu → direcția traseului în punctul acela,
        //    netezită – înainte era luată brusc, de aici o parte din rotirile „fără motiv”)
        struct Placed { let it: Item; let c: CLLocationCoordinate2D; let bearing: Double }
        var placed: [Placed] = []
        placed.reserveCapacity(items.count)
        for it in items {
            let id = it.id
            var c = it.c
            var want = it.raw
            if let push = shownPush[id] {
                // înapoi (sau înainte) pe TRASEUL lui, ca să rămână pe stradă și la curbe; fără traseu: în linie dreaptă
                if let pos = live.motion.along(id, now: now), let shape = live.shapes.shapes[pos.shapeID] {
                    c = shape.point(at: pos.along - push).0
                    want = shape.heading(at: pos.along - push)
                } else {
                    let h = it.bearing * .pi / 180
                    c = CLLocationCoordinate2D(latitude: c.latitude - push * cos(h) / mLat, longitude: c.longitude - push * sin(h) / mLon)
                }
            }
            var br = drawBearing[id] ?? want ?? it.bearing
            if let target = BusHeading.target(current: drawBearing[id], wanted: want ?? it.bearing, moving: it.moving) {
                let next = BusHeading.approach(br, to: target, dt: dt, tau: 0.2, maxRate: 360)
                if abs(BusHeading.delta(br, next)) > 0.05 { turning = true; changed = true }
                br = next
            }
            drawBearing[id] = br
            if let o = shownOffset[id] {                                  // la dreapta direcției de mers
                let h = br * .pi / 180
                c = CLLocationCoordinate2D(latitude: c.latitude - o * sin(h) / mLat, longitude: c.longitude + o * cos(h) / mLon)
            }
            displayed[id] = c
            placed.append(Placed(it: it, c: c, bearing: br))
        }

        // 4. punctele – doar dacă s-a schimbat ceva
        if items.count != lastCount { changed = true }
        if let sel, items.contains(where: { $0.id == sel }) {           // bula „actualizat acum N s” se schimbă singură
            // doar când poziția e veche (≥ 30 s): proaspătă, autobuzul care se mișcă spune destul (13 dec)
            let txt = VehiclePanelContent.staleText(age: live.gpsAge(sel)) ?? ""
            if txt != lastUpd { lastUpd = txt; changed = true }
        }
        maxVisibleSpeed = maxSpeed
        animating = turning || nudging
        dodging = dodgingNow
        lastFrame = t
        guard changed else { return false }
        // ordinea de desenare: cel mai de jos pe ecran deasupra (macheta e văzută din sud, ca în realitate); alesul peste toți
        let zOrder = Dictionary(uniqueKeysWithValues: placed.sorted { ($0.c.latitude, $0.it.id) > ($1.c.latitude, $1.it.id) }
            .enumerated().map { ($0.element.it.id, $0.offset + 1) })
        var features: [MLNPointFeature] = []
        features.reserveCapacity(items.count + 1)
        for pl in placed {
            let id = pl.it.id, v = pl.it.v, c = pl.c, br = pl.bearing
            let hex = v.route_color ?? "#94A3B8"
            // culoarea se citește doar când facem o imagine nouă (nu la fiecare cadru)
            let color = { UIColor(hex: hex) ?? .systemGray }
            var iconName: String?, maskName: String?, rot = br
            if use3DModel {
                // cadrul (cu histerezis) + rotirea fină rămasă (cel mult ±6,5°)
                let (i, r) = BusHeading.frame(br, current: frameIndex[id])
                frameIndex[id] = i
                let b = BusSprite.bus3DBaseName(i, tilted: tilted), m = BusSprite.bus3DMaskName(i, tilted: tilted)
                if env.image(b, in: style, make: { BusSprite.bus3DBase(i, tilted: tilted) }),
                   env.image(m, in: style, make: { BusSprite.bus3DMask(i, tilted: tilted) }) {
                    iconName = b; maskName = m; rot = r
                }
            }
            if iconName == nil, flat {
                let n = BusSprite.flatName(hex)
                if env.image(n, in: style, make: { BusSprite.flat(color: color()) }) { iconName = n }
            }
            if iconName == nil {
                if useModel {
                    let n = BusSprite.modelName(hex)
                    if env.image(n, in: style, make: { BusSprite.model(color: color()) }) { iconName = n }
                }
                if iconName == nil {
                    let n = BusSprite.name(hex)
                    if env.image(n, in: style, make: { BusSprite.image(color: color()) }) { iconName = n }
                }
            }
            var badgeName: String?
            if flat {
                // numărul doar pentru autobuzele în cursă (cele fără linie sunt gri, fără număr)
                if v.route_id != nil {
                    let n = BusSprite.flatLabelName(v.label, v.route_text_color)
                    if env.image(n, in: style, make: { BusSprite.flatLabel(v.label, text: UIColor(hex: v.route_text_color) ?? .white) }) { badgeName = n }
                }
            } else {
                let n = BusSprite.badgeName(v.label, hex)
                if env.image(n, in: style, make: { BusSprite.badge(v.label, color: color(), text: UIColor(hex: v.route_text_color) ?? .white) }) { badgeName = n }
            }
            let f = MLNPointFeature()
            f.coordinate = c
            let opacity: Double = v.route_id == nil ? 0.5 : live.gpsAge(id) > 60 ? 0.65 : 1.0
            var attrs: [String: Any] = ["id": id, "sel": id == sel, "color": hex, "opacity": opacity,
                                        "z": id == sel ? 1000 : (zOrder[id] ?? 0)]
            if let badgeName { attrs["badge"] = badgeName }
            if let iconName {
                attrs["icon"] = iconName; attrs["rot"] = rot
                if let maskName { attrs["mask"] = maskName }
            }
            f.attributes = attrs
            features.append(f)
            // autobuzul ales, cu poziția veche: bula „Actualizat acum 45 s” deasupra lui
            if id == sel, !lastUpd.isEmpty {
                let txt = lastUpd
                let un = "upd-\(txt)-\(env.darkMap ? 1 : 0)"
                _ = env.image(un, in: style) { BusSprite.bubble(txt.prefix(1).uppercased() + txt.dropFirst(), dark: env.darkMap) }
                env.useTransient(un, kind: "upd")
                let u = MLNPointFeature(); u.coordinate = c; u.attributes = ["upd": un, "z": 1001]
                features.append(u)
            }
        }
        lastCount = items.count
        source.shape = MLNShapeCollectionFeature(shapes: features)
        drawn = features.count
        if let old = oldSet, old != tilted { retiring = (old, t) }
        return true
    }

    /// Conturul cadrului `points` (pt, y în jos), rotit cu rotirea fină a cadrului și mărit ca pe hartă, plus insigna
    /// de pe acoperiș (dreptunghi, nerotit – stă mereu drept).
    static func hull(_ points: [(Double, Double)], residual r: Double, scale s: Double, badge: CGSize?, badgeScale bs: Double) -> [(Double, Double)] {
        let a = r * .pi / 180, ca = cos(a), sa = sin(a)
        var pts = points.map { ((($0.0 * ca) - ($0.1 * sa)) * s, (($0.0 * sa) + ($0.1 * ca)) * s) }   // rotire în sensul acelor (y în jos)
        if let badge {
            let hw = Double(badge.width) / 2 * bs, hh = Double(badge.height) / 2 * bs
            pts += [(-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh)]
            return Declutter.convexHull(pts)
        }
        return pts
    }
}

/// Din puncte pe ecran (față de autobuz, y în jos) în metri pe hartă (est, nord) – pentru ocolire.
/// Harta plată: același raport peste tot. Harta înclinată (modul 3D): mai sus pe ecran e mai departe – un punct acoperă
/// mai mulți metri, iar MapLibre micșorează și imaginile (doar pe jumătate: 0,5 + 0,5 × raportul distanțelor). Calculăm
/// raportul pe 9 benzi orizontale (harta nu se rotește, deci depinde doar de cât de sus e pe ecran) – 27 de conversii
/// pe cadru, oricâte autobuze ar fi.
struct ScreenToMeters {
    private struct Row { let lat: Double; let a: Double, b: Double, c: Double, d: Double }   // inversa jacobianului, cu micșorarea
    private var rows: [Row] = []
    private let mpp: Double

    init(map: MLNMapView, mpp: Double, pitch: Double, south: Double, north: Double, lon: Double, mLat: Double, mLon: Double) {
        self.mpp = mpp
        guard pitch > 1, north > south, mpp > 0 else { return }
        for k in 0...8 {
            let lat = south + (north - south) * Double(k) / 8
            let p0 = map.convert(CLLocationCoordinate2D(latitude: lat, longitude: lon), toPointTo: map)
            let pe = map.convert(CLLocationCoordinate2D(latitude: lat, longitude: lon + 10 / mLon), toPointTo: map)
            let pn = map.convert(CLLocationCoordinate2D(latitude: lat + 10 / mLat, longitude: lon), toPointTo: map)
            // pt pe metru spre est și spre nord, în punctul ăsta
            let ex = Double(pe.x - p0.x) / 10, ey = Double(pe.y - p0.y) / 10
            let nx = Double(pn.x - p0.x) / 10, ny = Double(pn.y - p0.y) / 10
            let det = ex * ny - nx * ey
            guard det.isFinite, abs(det) > 1e-9, ex > 0 else { continue }
            let shrink = max(0.25, min(4, 0.5 + 0.5 * ex * mpp))              // cât micșorează MapLibre imaginea aici
            rows.append(Row(lat: lat, a: ny / det * shrink, b: -nx / det * shrink, c: -ey / det * shrink, d: ex / det * shrink))
        }
    }

    func convert(_ p: (Double, Double), at lat: Double) -> (Double, Double) {
        guard let first = rows.first, let last = rows.last else { return (p.0 * mpp, -p.1 * mpp) }
        var r = first
        if lat >= last.lat { r = last }
        else if lat > first.lat, let j = rows.firstIndex(where: { $0.lat >= lat }), j > 0 {
            let a = rows[j - 1], b = rows[j], u = (lat - a.lat) / (b.lat - a.lat)
            func m(_ x: Double, _ y: Double) -> Double { x + (y - x) * u }
            r = Row(lat: lat, a: m(a.a, b.a), b: m(a.b, b.b), c: m(a.c, b.c), d: m(a.d, b.d))
        }
        return (r.a * p.0 + r.b * p.1, r.c * p.0 + r.d * p.1)
    }
}
