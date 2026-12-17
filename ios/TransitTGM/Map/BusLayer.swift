import CoreText
import MapKit
import UIKit

/// Cum arată un autobuz pe hartă (se schimbă rar – la cursă nouă sau când poziția devine veche).
struct BusStyle: Equatable {
    var label: String
    var color: String
    var text: String?
    var headsign: String?
    /// Fără linie (garaj / tranzit): gri, fără număr.
    var idle: Bool
    /// Poziția GPS are peste 60 s: mai estompat (sursa înghețată se vede și în pastilă).
    var stale: Bool
}

/// Autobuzul ca adnotare MapKit: coordonata se mută din display link (cât timp e în ecran) – MapKit așază view-ul
/// exact la coordonată, și în timpul gesturilor (o animație Core Animation între poziții „pluteşte” când muți harta).
final class BusAnnotation: NSObject, MKAnnotation {
    let id: String
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var style: BusStyle
    /// Direcția desenată (grade, 0 = nord), după netezire.
    var heading: Double = 0
    /// Prima apariție (animația de intrare o singură dată).
    var appeared = false

    init(id: String, coordinate: CLLocationCoordinate2D, style: BusStyle) {
        self.id = id
        self.coordinate = coordinate
        self.style = style
    }

    var title: String? { style.idle ? String(localized: "Autobuz fără cursă") : String(localized: "Linia \(style.label)") }
    var subtitle: String? { style.headsign.map { String(localized: "spre \($0)") } }
}

/// Autobuzul plat (12 dec, păstrat pe MapKit): cerc în culoarea liniei, contur alb, „nasul” spre direcția de mers,
/// numărul liniei drept (de la zoom 14,5); de departe, un punct colorat. Desenat din straturi Core Animation (fără
/// imagini): rotirea, mărirea și selecția sunt doar transformări – le face placa grafică.
final class BusAnnotationView: MKAnnotationView {
    static let reuseID = "bus"
    /// Raza cercului la scara 1 (pt) – și pentru ocolire (Declutter): 25 pt diametru.
    static let radius: CGFloat = 12.5
    static let body = (length: 25.0, width: 25.0)

    private let content = CALayer()          // se mărește după zoom
    private let halo = CAShapeLayer()         // selecția
    private let rotor = CALayer()             // se rotește după direcție
    private let outline = CAShapeLayer()      // conturul alb + umbra
    private let fill = CAShapeLayer()         // culoarea liniei
    private let label = CATextLayer()
    private var scale: CGFloat = 1
    private var labelVisible = true
    private var rotation: CGFloat = 0
    private var styleKey: BusStyle?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        canShowCallout = false
        displayPriority = .required
        // autobuzele nu ascund stațiile când trec pe lângă ele (ar pâlpâi); sunt oricum desenate deasupra
        collisionMode = .none
        zPriority = MKAnnotationViewZPriority(rawValue: 600)
        isAccessibilityElement = true
        accessibilityTraits = .button
        setupLayers()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: BusAnnotationView, _: UITraitCollection) in v.applyColors() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayers() {
        let c = CGPoint(x: 22, y: 22), r = Self.radius
        content.frame = bounds
        layer.addSublayer(content)

        halo.path = UIBezierPath(arcCenter: c, radius: 21, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        halo.lineWidth = 1.5
        halo.opacity = 0
        content.addSublayer(halo)

        rotor.frame = bounds
        content.addSublayer(rotor)
        let path = Self.shape(center: c, radius: r)
        outline.path = path
        outline.lineWidth = 4.5
        outline.lineJoin = .round
        outline.fillColor = UIColor.white.cgColor
        outline.strokeColor = UIColor.white.cgColor
        outline.shadowPath = path
        outline.shadowColor = UIColor.black.cgColor
        outline.shadowOpacity = 0.3
        outline.shadowRadius = 1.5
        outline.shadowOffset = CGSize(width: 0, height: 0.5)
        rotor.addSublayer(outline)
        fill.path = path
        rotor.addSublayer(fill)

        label.alignmentMode = .center
        label.contentsScale = 3
        label.truncationMode = .none
        content.addSublayer(label)
    }

    /// Cercul + nasul (vârful la 5,5 pt deasupra cercului, baza în interior), botul în sus = nord.
    static func shape(center c: CGPoint, radius r: CGFloat) -> CGPath {
        let p = UIBezierPath(arcCenter: c, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
        let nose = UIBezierPath()
        nose.move(to: CGPoint(x: c.x, y: c.y - r - 5.5))
        nose.addLine(to: CGPoint(x: c.x + 6.5, y: c.y - r + 3))
        nose.addLine(to: CGPoint(x: c.x - 6.5, y: c.y - r + 3))
        nose.close()
        p.append(nose)
        return p.cgPath
    }

    override var annotation: MKAnnotation? {
        didSet { if let b = annotation as? BusAnnotation { configure(b.style) } }
    }

    func configure(_ s: BusStyle) {
        guard s != styleKey else { return }
        styleKey = s
        CATransaction.begin(); CATransaction.setDisableActions(true)
        applyColors()
        let text = s.idle ? "" : s.label
        let font = UIFont.onest(text.count >= 3 ? 10.5 : 12.5, .heavy)
        label.font = CTFontCreateWithName(font.fontName as CFString, font.pointSize, nil)
        label.fontSize = font.pointSize
        label.string = text
        let h = ceil(font.lineHeight)
        label.frame = CGRect(x: 0, y: 22 - h / 2, width: 44, height: h)
        CATransaction.commit()
        accessibilityLabel = [s.idle ? String(localized: "Autobuz fără cursă") : String(localized: "Linia \(s.label)"),
                              s.headsign.map { String(localized: "spre \($0)") },
                              s.stale ? String(localized: "poziție veche") : String(localized: "live")]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func applyColors() {
        guard let s = styleKey else { return }
        let color = s.idle ? UIColor(red: 0.58, green: 0.64, blue: 0.72, alpha: 1) : (UIColor(hex: s.color) ?? .systemTeal)
        let dark = traitCollection.userInterfaceStyle == .dark
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fill.fillColor = color.cgColor
        outline.fillColor = (dark ? UIColor(white: 0.12, alpha: 1) : .white).cgColor
        outline.strokeColor = outline.fillColor
        halo.fillColor = color.withAlphaComponent(0.22).cgColor
        halo.strokeColor = color.cgColor
        label.foregroundColor = (UIColor(hex: s.text) ?? .white).cgColor
        rotor.opacity = s.idle ? 0.5 : s.stale ? 0.65 : 1
        label.opacity = labelVisible && !s.idle ? 1 : 0
        CATransaction.commit()
    }

    /// Direcția față de ecran (grade): direcția de mers minus direcția camerei.
    func setRotation(_ deg: Double) {
        let r = CGFloat(deg * .pi / 180)
        guard abs(r - rotation) > 0.002 else { return }
        rotation = r
        CATransaction.begin(); CATransaction.setDisableActions(true)
        rotor.setAffineTransform(CGAffineTransform(rotationAngle: r))
        CATransaction.commit()
    }

    /// Mărimea după zoom și numărul liniei (doar de aproape). Numărul apare / dispare cu o estompare scurtă.
    func setScale(_ s: CGFloat, labels: Bool) {
        if abs(s - scale) > 0.005 {
            scale = s
            CATransaction.begin(); CATransaction.setDisableActions(true)
            content.transform = CATransform3DMakeScale(s, s, 1)
            CATransaction.commit()
        }
        if labels != labelVisible {
            labelVisible = labels
            CATransaction.begin(); CATransaction.setAnimationDuration(0.2)
            label.opacity = labels && !(styleKey?.idle ?? false) ? 1 : 0
            CATransaction.commit()
        }
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        zPriority = selected ? .max : MKAnnotationViewZPriority(rawValue: 600)
        let motion = animated && !UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setDisableActions(!motion)
        halo.opacity = selected ? 1 : 0
        CATransaction.commit()
        if motion && selected {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.4; a.toValue = 1; a.damping = 12; a.stiffness = 220
            a.duration = a.settlingDuration
            halo.add(a, forKey: "pop")
            let b = CASpringAnimation(keyPath: "transform.scale")
            b.fromValue = 1.18; b.toValue = 1; b.damping = 10; b.stiffness = 260
            b.duration = b.settlingDuration
            rotor.add(b, forKey: "pop")
        }
    }

    /// Intrarea pe hartă: o singură dată pe autobuz (nu la fiecare refolosire a view-ului când muți harta).
    func animateEntrance() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 0.3; a.toValue = 1; a.damping = 14; a.stiffness = 200
        a.duration = a.settlingDuration
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = 0; f.toValue = 1; f.duration = 0.25
        layer.add(a, forKey: "enter-scale")
        layer.add(f, forKey: "enter-fade")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        layer.removeAllAnimations()
        halo.removeAllAnimations()
        rotor.removeAllAnimations()
    }

    /// Ținta de apăsare: tot pătratul de 44 pt (ghidurile Apple), oricât de mic e desenat autobuzul de departe.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -4, dy: -4).contains(point)
    }
}

/// Autobuzele pe hartă (port 1:1 al stratului din 9–12 dec, fără MapLibre): poziția „acum” din MotionEngine, direcția
/// netezită (BusHeading), ocolirea după cum stau de fapt (Declutter) – doar pentru cele din ecran, din display link.
/// Cele din afara ecranului se mută o dată pe secundă (MapKit nu le are încă view-uri).
final class BusController {
    weak var map: MKMapView?
    let live: LiveStore
    let app: AppState
    var showIdle = false

    private(set) var annotations: [String: BusAnnotation] = [:]
    private var trueBearing: [String: Double] = [:]
    private var drawBearing: [String: Double] = [:]
    private var shownOffset: [String: Double] = [:]
    private var shownPush: [String: Double] = [:]
    private var lastSeen: [String: CFTimeInterval] = [:]
    private let declutter = Declutter()
    /// Unde e desenat fiecare autobuz acum (cu ocolirea) – pentru diagnostic și pentru „cel mai apropiat de tine”.
    private(set) var displayed: [String: CLLocationCoordinate2D] = [:]
    private var lastFrame: CFTimeInterval = 0
    private(set) var drawn = 0
    private(set) var maxVisibleSpeed: Double = 0
    private(set) var animating = false
    private(set) var dodging = 0

    /// Starea camerei (actualizată la fiecare schimbare de regiune).
    private var cameraHeading: Double = 0
    private var zoom: Double = 13
    private var mpp: Double = 10
    private var scale: CGFloat = 1
    private var labels = false

    /// Mărimea autobuzului plat după zoom (ca în stilul din 12 dec): punct de ~10 pt de departe, 25 pt de aproape.
    static let scaleStops: [Double: Double] = [11: 0.42, 13: 0.55, 14: 0.75, 15: 0.9, 16.5: 1.0, 19: 1.15]
    static let labelMinZoom = 14.5
    static func scale(atZoom z: Double) -> Double { interpolate(scaleStops, z) }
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
    /// Cât ocolim, după zoom (9 dec seara, David: „la distanță se clusterizează foarte tare”): de departe autobuzele
    /// stau EXACT unde sunt; ocolirea crește treptat între zoom 14,5 și 15,5.
    static func declutterStrength(atZoom z: Double) -> Double { max(0, min(1, z - 14.5)) }

    init(live: LiveStore, app: AppState) { self.live = live; self.app = app }

    // MARK: Camera
    func cameraChanged(zoom z: Double, metersPerPoint m: Double, heading h: Double) {
        zoom = z; mpp = m
        let headingChanged = abs(BusHeading.delta(cameraHeading, h)) > 0.05
        cameraHeading = h
        let s = CGFloat(Self.scale(atZoom: z)), l = z >= Self.labelMinZoom
        let scaleChanged = abs(s - scale) > 0.005 || l != labels
        scale = s; labels = l
        guard headingChanged || scaleChanged, let map else { return }
        for case let b as BusAnnotation in map.annotations(in: map.visibleMapRect) {
            guard let v = map.view(for: b) as? BusAnnotationView else { continue }
            v.setScale(scale, labels: labels)
            if headingChanged { v.setRotation(b.heading - cameraHeading) }
        }
    }

    /// Pentru un view nou (MapKit îl creează când autobuzul intră în ecran).
    func prepare(_ v: BusAnnotationView, for b: BusAnnotation) {
        v.configure(b.style)
        v.setScale(scale, labels: labels)
        v.setRotation(b.heading - cameraHeading)
        if !b.appeared { b.appeared = true; v.animateEntrance() }
    }

    // MARK: O dată pe secundă: ce autobuze sunt pe hartă și cum arată
    func sync(now: TimeInterval) {
        guard let map else { return }
        let sel = app.selectedVehicleID
        let only = app.lineFilter?.route_id
        let onlyDir = only == nil ? nil : app.currentPattern?.direction_id
        var wanted: [String: (Vehicle, BusStyle)] = [:]
        for (id, v) in live.vehicles {
            if let only, id != sel, v.route_id != only || (onlyDir != nil && v.direction_id != onlyDir) { continue }  // doar linia + sensul ales
            if v.route_id == nil, !showIdle, id != sel { continue }      // garaj / tranzit: ascunse implicit
            let style = BusStyle(label: v.label, color: v.route_color ?? "#94A3B8", text: v.route_text_color,
                                 headsign: v.departs_headsign ?? v.headsign, idle: v.route_id == nil,
                                 stale: live.gpsAge(id) > 60)
            wanted[id] = (v, style)
        }
        var add: [BusAnnotation] = [], remove: [BusAnnotation] = []
        for (id, a) in annotations where wanted[id] == nil { remove.append(a); annotations[id] = nil }
        let vr = map.visibleMapRect
        for (id, (v, style)) in wanted {
            let pose = live.motion.pose(id, now: now)
            if let a = annotations[id] {
                if a.style != style {
                    a.style = style
                    (map.view(for: a) as? BusAnnotationView)?.configure(style)
                }
                // în afara ecranului: o dată pe secundă (în ecran îl mută display link-ul, cu ocolirea)
                if let p = pose, !vr.contains(MKMapPoint(a.coordinate)) {
                    a.coordinate = p.coordinate
                    if let br = p.bearing { a.heading = br }
                }
            } else {
                let a = BusAnnotation(id: id, coordinate: pose?.coordinate ?? CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon), style: style)
                a.heading = pose?.bearing ?? v.bearing ?? 0
                annotations[id] = a
                add.append(a)
            }
        }
        if !remove.isEmpty { map.removeAnnotations(remove) }
        if !add.isEmpty { map.addAnnotations(add) }
        prune()
    }

    func annotation(_ id: String?) -> BusAnnotation? { id.flatMap { annotations[$0] } }

    private func prune() {
        func keep<T>(_ d: inout [String: T]) { if d.count > annotations.count + 20 { d = d.filter { annotations[$0.key] != nil } } }
        keep(&trueBearing); keep(&drawBearing); keep(&shownOffset); keep(&shownPush); keep(&lastSeen); keep(&displayed)
    }

    // MARK: Un cadru
    /// True dacă a mutat sau a rotit ceva (pentru măsurători și pentru ritmul de desenare).
    @discardableResult
    func render(_ t: CFTimeInterval, now: TimeInterval) -> Bool {
        guard let map else { return false }
        let dt = lastFrame > 0 ? min(0.5, t - lastFrame) : 0.033
        lastFrame = t
        let sel = app.selectedVehicleID
        let vr = map.visibleMapRect
        let pad = map.visibleMapRect.insetBy(dx: -vr.width * 0.25, dy: -vr.height * 0.25)
        let center = map.centerCoordinate
        let mLat = 111_320.0, mLon = 111_320.0 * cos(center.latitude * .pi / 180)

        // 1. cine e în ecran, unde și încotro (direcția netezită, cu viteză limitată; oprit = nu se întoarce pe loc)
        struct Item { let a: BusAnnotation; let c: CLLocationCoordinate2D; let bearing: Double; let raw: Double?
                      let moving: Bool; let fresh: Bool }
        var items: [Item] = []
        var maxSpeed = 0.0, turning = false
        for (id, a) in annotations {
            guard let p = live.motion.pose(id, now: now) else { continue }
            guard id == sel || pad.contains(MKMapPoint(p.coordinate)) else { continue }
            let fresh = lastSeen[id].map { t - $0 > 2 } ?? true
            if fresh { trueBearing[id] = nil; drawBearing[id] = nil; shownOffset[id] = nil; shownPush[id] = nil }
            lastSeen[id] = t
            let moving = live.motion.isMoving(id, now: now)
            maxSpeed = max(maxSpeed, live.motion.speed(id))
            var br = trueBearing[id] ?? p.bearing ?? a.heading
            if let target = BusHeading.target(current: trueBearing[id], wanted: p.bearing, moving: moving) {
                br = BusHeading.approach(br, to: target, dt: dt, tau: 0.25, maxRate: 240)
            }
            trueBearing[id] = br
            items.append(Item(a: a, c: p.coordinate, bearing: br, raw: p.bearing, moving: moving, fresh: fresh))
        }

        // 2. ocolirea (Declutter): ținte înapoi pe traseu și lateral; urmărite exact până la 15 m/s (fără să intre
        //    unul în altul), revenirea înainte limitată și abia după ce s-a dat lateral; un autobuz nou – direct
        let strength = Self.declutterStrength(atZoom: zoom)
        let bodyM = BusAnnotationView.body.length * Double(scale) * mpp
        let targets = strength == 0 ? [:] : declutter.solve(items.map { it in
            Declutter.Bus(id: it.a.id, x: (it.c.longitude - center.longitude) * mLon, y: (it.c.latitude - center.latitude) * mLat,
                          heading: it.bearing, selected: it.a.id == sel)
        }, length: bodyM, width: bodyM, now: t)
        var nudging = false, dodgingNow = 0
        let k = 1 - exp(-dt / 0.3), track = 15 * dt
        for it in items {
            let id = it.a.id
            var target = targets[id] ?? Declutter.Out()
            target.push *= strength; target.lateral *= strength
            if it.fresh {
                shownOffset[id] = target.lateral == 0 ? nil : target.lateral
                shownPush[id] = target.push == 0 ? nil : target.push
            } else {
                let cur = shownOffset[id] ?? 0, dl = target.lateral - cur
                let next = cur + (dl >= 0 ? 1 : -1) * min(abs(dl), max(abs(dl) * k, track))
                let curP = shownPush[id] ?? 0
                let aside = target.lateral == 0 ? 1 : max(0, 1 - abs(target.lateral - next) / abs(target.lateral))
                let nextP = target.push >= curP ? curP + min(target.push - curP, max((target.push - curP) * k, track))
                                               : max(target.push, curP - min((curP - target.push) * k, 1.5 * bodyM * dt * aside))
                if next != cur || nextP != curP { nudging = true }
                shownOffset[id] = next == 0 ? nil : next
                shownPush[id] = nextP == 0 ? nil : nextP
            }
            if shownOffset[id] != nil || shownPush[id] != nil { dodgingNow += 1 }
        }

        // 3. unde e desenat fiecare și încotro e întors ACOLO; apoi mutarea adnotării (doar dacă s-a mișcat)
        var changed = 0
        for it in items {
            let id = it.a.id
            var c = it.c
            var want = it.raw
            if let push = shownPush[id] {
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
                if abs(BusHeading.delta(br, next)) > 0.05 { turning = true }
                br = next
            }
            drawBearing[id] = br
            if let o = shownOffset[id] {                                  // la dreapta direcției de mers
                let h = br * .pi / 180
                c = CLLocationCoordinate2D(latitude: c.latitude - o * sin(h) / mLat, longitude: c.longitude + o * cos(h) / mLon)
            }
            displayed[id] = c
            let a = it.a
            if abs(a.coordinate.latitude - c.latitude) > 1e-7 || abs(a.coordinate.longitude - c.longitude) > 1e-7 {
                a.coordinate = c
                changed += 1
            }
            if abs(BusHeading.delta(a.heading, br)) > 0.1 {
                a.heading = br
                (map.view(for: a) as? BusAnnotationView)?.setRotation(br - cameraHeading)
                changed += 1
            }
        }
        maxVisibleSpeed = maxSpeed
        animating = turning || nudging
        dodging = dodgingNow
        drawn = items.count
        return changed > 0
    }
}

extension UIColor {
    convenience init?(hex: String?) {
        guard let (r, g, b) = hex?.rgb else { return nil }
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}
