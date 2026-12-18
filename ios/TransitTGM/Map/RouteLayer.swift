import MapKit
import UIKit

/// Un traseu desenat pe hartă (polilinie MapKit): conturul, linia plină sau traseul estompat.
final class RoutePolyline: MKPolyline {
    enum Role { case casing, line, faded, aheadCasing, ahead }
    var role: Role = .line
    var color: UIColor = .systemTeal
    /// Traseul nou al liniei se „desenează” de la capăt la capăt (ca rutele din Apple Maps): pornește gol.
    var drawsIn = false
    private(set) weak var renderer: MKPolylineRenderer?

    static func make(_ coords: [CLLocationCoordinate2D], role: Role, color: UIColor) -> RoutePolyline {
        let p = RoutePolyline(coordinates: coords, count: coords.count)
        p.role = role
        p.color = color
        return p
    }

    /// Desenul (grosimi în puncte de ecran, ca în design: linia 5–6 pt pe un contur de 9–11 pt).
    func renderer(dark: Bool) -> MKPolylineRenderer {
        // linia plină poartă unda pe rută (gradient de-a lungul ei); restul: linii simple
        let r: MKPolylineRenderer
        if role == .line || role == .ahead {
            let g = MKGradientPolylineRenderer(polyline: self)
            g.setColors([color, color], locations: [0, 1])
            r = g
        } else {
            r = MKPolylineRenderer(polyline: self)
        }
        r.lineCap = .round
        r.lineJoin = .round
        let casing = dark ? UIColor(white: 0.08, alpha: 1) : .white
        switch role {
        case .casing: r.strokeColor = casing; r.lineWidth = 9
        case .line: r.strokeColor = color; r.lineWidth = 5
        case .faded: r.strokeColor = color.withAlphaComponent(0.3); r.lineWidth = 5
        case .aheadCasing: r.strokeColor = casing; r.lineWidth = 11
        case .ahead: r.strokeColor = color; r.lineWidth = 7
        }
        if drawsIn { r.strokeEnd = 0 }
        renderer = r
        return r
    }
}

/// Traseul liniei alese (doar sensul ales) și urmărirea unui autobuz (ca la Uber când vine mașina / ca în Londra):
/// tot traseul lui, estompat; bucata rămasă până la stația ta, plină; stația ta cu bula de minute.
final class RouteController {
    weak var map: MKMapView?
    let live: LiveStore
    let app: AppState
    var dark = false { didSet { if dark != oldValue { redraw() } } }

    private var lineOverlays: [RoutePolyline] = []
    private(set) var lineKey: String?
    private var fadedOverlay: RoutePolyline?
    private var aheadOverlays: [RoutePolyline] = []
    private var fadedKey: String?
    private var aheadDrawn: (key: String, from: Double, to: Double)?
    private var stopAlong: (key: String, along: Double?)?
    private let stopBubble = FollowStopAnnotation()
    private var bubbleOnMap = false
    /// Drumul rămas până la stația ta (pentru unda pe rută), sau nil.
    private(set) var pulseRange: (key: String, shapeID: String, from: Double, to: Double)?
    /// Desenarea traseului nou (0,7 s, încetinește spre final); fără ea cu Reduce Motion.
    private var drawStart: CFTimeInterval?
    var reduceMotion = false
    var drawing: Bool { drawStart != nil }
    /// Linia pe care trece unda: bucata rămasă până la stația ta (când urmărim), altfel linia aleasă.
    var pulseCarrier: RoutePolyline? { pulseRange != nil ? aheadOverlays.last : lineOverlays.last }

    init(live: LiveStore, app: AppState) { self.live = live; self.app = app }

    // MARK: Linia aleasă
    /// Traseul liniei (sensul ales); întoarce dreptunghiul de încadrat când linia sau sensul s-au schimbat.
    func setLine(key: String?, coords: [CLLocationCoordinate2D], color: UIColor) -> MKMapRect? {
        guard key != lineKey, let map else { return nil }
        let fitKeyOld = lineKey?.split(separator: "|").prefix(2).joined(separator: "|")
        lineKey = key
        map.removeOverlays(lineOverlays)
        lineOverlays = []
        guard key != nil, coords.count > 1 else { return nil }
        lineOverlays = [RoutePolyline.make(coords, role: .casing, color: color), RoutePolyline.make(coords, role: .line, color: color)]
        let animate = !reduceMotion && !UIAccessibility.isReduceMotionEnabled
        for o in lineOverlays { o.drawsIn = animate }
        drawStart = animate ? CACurrentMediaTime() : nil
        map.addOverlays(lineOverlays, level: .aboveRoads)
        let fitKey = key?.split(separator: "|").prefix(2).joined(separator: "|")
        return fitKey != fitKeyOld ? lineOverlays[1].boundingMapRect : nil
    }

    /// Un cadru din desenarea traseului: true cât timp mai e de desenat.
    @discardableResult
    func animateDraw(_ t: CFTimeInterval) -> Bool {
        guard let start = drawStart else { return false }
        let u = min(1, max(0, (t - start) / 0.7))
        let e = CGFloat(1 - pow(1 - u, 3))
        for o in lineOverlays {
            guard let r = o.renderer else { continue }
            r.strokeEnd = e
            r.setNeedsDisplay()
        }
        if u >= 1 {
            drawStart = nil
            for o in lineOverlays { o.drawsIn = false }
        }
        return true
    }

    private func redraw() {
        guard let map else { return }
        let all = lineOverlays + aheadOverlays + [fadedOverlay].compactMap { $0 }
        map.removeOverlays(all)
        map.addOverlays(all, level: .aboveRoads)
        if bubbleOnMap, let v = map.view(for: stopBubble) as? EtaBubbleView { v.refresh() }
    }

    // MARK: O dată pe secundă
    /// Întoarce punctele de încadrat (traseul rămas, autobuzul și stația) sau nil dacă nu urmărim spre o stație.
    func updateFollow(now: TimeInterval) -> [CLLocationCoordinate2D]? {
        guard let map else { return nil }
        pulseRange = nil
        guard let id = app.selectedVehicleID, let v = live.vehicles[id], let pose = live.motion.pose(id, now: now) else {
            clearFollow()
            if app.followRemaining != nil { app.followRemaining = nil }
            return nil
        }
        let color = UIColor(hex: v.route_color) ?? .systemTeal
        let pos = live.motion.along(id, now: now)
        let shape = pos.flatMap { live.shapes.shapes[$0.shapeID] }

        // tot traseul, estompat – o dată pe traseu (doar dacă nu e deja desenată linia aleasă)
        let fk = pos.map { $0.shapeID + (app.lineFilter == nil ? "" : "#line") }
        if fk != fadedKey {
            fadedKey = fk
            if let f = fadedOverlay { map.removeOverlay(f); fadedOverlay = nil }
            if let shape, app.lineFilter == nil {
                let f = RoutePolyline.make(shape.coords, role: .faded, color: color)
                map.addOverlay(f, level: .aboveRoads)
                fadedOverlay = f
            }
        }

        // autobuz ales fără „stația ta” (ca în Londra): drumul lui de aici până la capăt, plin
        guard let fs = app.followStop else {
            if let pos, let shape { setAhead(key: id + "|" + pos.shapeID, shape: shape, from: pos.along, to: shape.length, color: color) }
            else { clearAhead() }
            showBubble(nil)
            stopAlong = nil
            if app.followRemaining != nil { app.followRemaining = nil }
            return nil
        }

        let stopC = CLLocationCoordinate2D(latitude: fs.platform.lat, longitude: fs.platform.lon)
        var ahead: [CLLocationCoordinate2D] = [pose.coordinate, stopC]
        var remaining: Double?
        if let pos, let shape {
            let key = pos.shapeID + "|" + fs.platform.platform_id
            if stopAlong?.key != key { stopAlong = (key, shape.projectAhead(stopC, from: max(0, pos.along - 50))) }
            if let sa = stopAlong?.along {
                let left = sa - pos.along
                if left < -40 {
                    // autobuzul a trecut de stația ta: rămâne doar urmărirea autobuzului
                    DispatchQueue.main.async { [app] in app.followStop = nil; app.followRemaining = nil }
                    return nil
                }
                remaining = max(0, left)
                ahead = shape.slice(from: pos.along, to: sa)
                setAhead(key: id + "|" + key, shape: shape, from: pos.along, to: sa, color: color)
                if left > 30 { pulseRange = (id + "|" + key, pos.shapeID, pos.along, sa) }
            }
        }
        if remaining == nil { clearAhead() }          // fără traseu: doar stația și bula
        let m = remaining.map { Int(($0 / 10).rounded()) * 10 }
        if app.followRemaining != m { app.followRemaining = m }

        // bula: minutele de la server; „acum” / „în stație” după distanța GPS rămasă (aceleași reguli ca în liste)
        let text: EtaBubbleView.Content? = fs.arrival.map { at in
            let t = Catch.etaText(Departure(arrival_at: at, source: fs.source ?? "orar", vehicle_id: id, trip_id: nil,
                                            bus_m: m, delay_s: nil), now: Date())
            return EtaBubbleView.Content(big: t.big, small: t.small, live: fs.source == "gps", ring: color)
        }
        stopBubble.coordinate = stopC
        showBubble(text ?? EtaBubbleView.Content(big: "", small: nil, live: false, ring: color))

        let step = max(1, ahead.count / 24)
        var pts = stride(from: 0, to: ahead.count, by: step).map { ahead[$0] }
        pts.append(pose.coordinate)
        pts.append(stopC)
        return pts
    }

    /// Bucata rămasă se redesenează doar când autobuzul a înaintat ≥ 12 m (nu la fiecare secundă – fără pâlpâiri).
    private func setAhead(key: String, shape: RouteShape, from: Double, to: Double, color: UIColor) {
        if let d = aheadDrawn, d.key == key, abs(d.from - from) < 12, abs(d.to - to) < 1 { return }
        guard let map else { return }
        let coords = shape.slice(from: from, to: to)
        guard coords.count > 1 else { clearAhead(); return }
        let new = [RoutePolyline.make(coords, role: .aheadCasing, color: color), RoutePolyline.make(coords, role: .ahead, color: color)]
        map.addOverlays(new, level: .aboveRoads)          // întâi cele noi, apoi scoatem vechile (fără clipire)
        map.removeOverlays(aheadOverlays)
        aheadOverlays = new
        aheadDrawn = (key, from, to)
    }

    private func clearAhead() {
        guard !aheadOverlays.isEmpty else { return }
        map?.removeOverlays(aheadOverlays)
        aheadOverlays = []
        aheadDrawn = nil
    }

    private func showBubble(_ c: EtaBubbleView.Content?) {
        guard let map else { return }
        if let c {
            stopBubble.content = c
            if !bubbleOnMap { map.addAnnotation(stopBubble); bubbleOnMap = true }
            (map.view(for: stopBubble) as? EtaBubbleView)?.refresh()
        } else if bubbleOnMap {
            map.removeAnnotation(stopBubble)
            bubbleOnMap = false
        }
    }

    private func clearFollow() {
        guard let map else { return }
        if let f = fadedOverlay { map.removeOverlay(f); fadedOverlay = nil }
        fadedKey = nil
        clearAhead()
        showBubble(nil)
        stopAlong = nil
        pulseRange = nil
    }
}

/// Stația ta, când urmărești un autobuz până la ea: punctul stației și bula cu minutele deasupra (ca la Uber).
final class FollowStopAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    var content = EtaBubbleView.Content(big: "", small: nil, live: false, ring: .systemTeal)
    var title: String? { content.big.isEmpty ? nil : content.big + (content.small.map { " " + $0 } ?? "") }
}

final class EtaBubbleView: MKAnnotationView {
    static let reuseID = "eta"
    struct Content: Equatable { let big: String; let small: String?; let live: Bool; let ring: UIColor }

    private let ring = CAShapeLayer()
    private let pill = UIView()
    private let tip = CAShapeLayer()
    private let dot = UIView()
    private let big = UILabel()
    private let small = UILabel()
    private var shown: Content?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 120, height: 60)
        centerOffset = CGPoint(x: 0, y: -21)            // punctul stației (jos) cade pe stație
        canShowCallout = false
        displayPriority = .required
        zPriority = MKAnnotationViewZPriority(rawValue: 900)
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 60, y: 51), radius: 8, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        ring.lineWidth = 4
        layer.addSublayer(ring)
        pill.layer.cornerRadius = 14
        pill.layer.cornerCurve = .continuous
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.3
        pill.layer.shadowRadius = 3
        pill.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        addSubview(pill)
        tip.lineJoin = .round
        layer.addSublayer(tip)
        dot.backgroundColor = .systemGreen
        dot.layer.cornerRadius = 3.5
        pill.addSubview(dot)
        big.font = .onest(15, .heavy)
        small.font = .onest(11, .semibold)
        pill.addSubview(big)
        pill.addSubview(small)
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: EtaBubbleView, _: UITraitCollection) in v.refresh(force: true) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var annotation: MKAnnotation? { didSet { refresh(force: true) } }

    func refresh(force: Bool = false) {
        guard let a = annotation as? FollowStopAnnotation else { return }
        let c = a.content
        guard force || c != shown else { return }
        let changedText = shown.map { $0.big != c.big || $0.small != c.small } ?? false
        shown = c
        let dark = traitCollection.userInterfaceStyle == .dark
        let bg = dark ? UIColor.white : UIColor(red: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)
        let fg = dark ? UIColor(red: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1) : UIColor.white
        ring.fillColor = (dark ? UIColor(white: 0.12, alpha: 1) : UIColor.white).cgColor
        ring.strokeColor = c.ring.cgColor
        pill.backgroundColor = bg
        tip.fillColor = bg.cgColor
        big.textColor = fg; small.textColor = fg
        let apply = {
            self.big.text = c.big
            self.small.text = c.small
            self.layoutPill(live: c.live)
        }
        if changedText, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: pill, duration: 0.2, options: .transitionCrossDissolve, animations: apply)
        } else { apply() }
        pill.isHidden = c.big.isEmpty
        tip.isHidden = c.big.isEmpty
        accessibilityLabel = c.big.isEmpty ? String(localized: "Stația ta") :
            String(localized: "Stația ta: autobuzul ajunge \(Catch.spokenETA((c.big, c.small))), \(c.live ? String(localized: "live") : String(localized: "după orar"))")
    }

    private func layoutPill(live: Bool) {
        big.sizeToFit(); small.sizeToFit()
        let dotW: CGFloat = live ? 11 : 0
        let w = ceil(12 + dotW + big.bounds.width + (small.text == nil ? 0 : 3 + small.bounds.width) + 12)
        pill.frame = CGRect(x: 60 - w / 2, y: 4, width: w, height: 28)
        dot.isHidden = !live
        dot.frame = CGRect(x: 12, y: 10.5, width: 7, height: 7)
        big.frame.origin = CGPoint(x: 12 + dotW, y: 14 - big.bounds.height / 2)
        small.frame.origin = CGPoint(x: big.frame.maxX + 3, y: 14 - small.bounds.height / 2 + 1.5)
        let t = UIBezierPath()
        t.move(to: CGPoint(x: 54, y: 31)); t.addLine(to: CGPoint(x: 60, y: 38)); t.addLine(to: CGPoint(x: 66, y: 31)); t.close()
        tip.path = t.cgPath
    }
}

/// Ruta care „pulsează” (ca la Uber după ce alegi destinația), acum ca strat Core Animation peste MapKit: o undă
/// luminoasă parcurge traseul în sensul de mers (linia aleasă, sau drumul autobuzului tău spre stația ta).
/// - unda: ~18% din drum (80–600 m), 1,6–3,2 s de la un capăt la altul, apoi 1,4 s pauză;
/// - desenată ca 5 bucăți tot mai luminoase spre capul undei (strălucire + miez), sub autobuze și stații;
/// - oprită cu Reduce Motion, în Economie și cât e harta acoperită de foaie; în pauză nu se desenează nimic.
/// Unda pe rută (ca la Uber când vine mașina): o lumină care trece pe linia plină de la un capăt la altul, cu coadă
/// moale și cap luminos, apoi o pauză. Desenată de MapKit în chiar linia traseului – `MKGradientPolylineRenderer`, culorile
/// de-a lungul liniei – deci lipită de hartă la pan / zoom / rotire, sub autobuze și stații; noi doar mutăm gradientul la
/// fiecare cadru cât trece (≤ 60/s; în pauză nimic). Înainte (12–18 dec): 5 bucăți albe desenate de noi peste hartă,
/// recalculate pe cadru din coordonate – în trepte, sacadat la mișcarea hărții (David, 18 dec: „chiar nu arată bine”).
final class PulseController {
    /// False: Reduce Motion, Economie sau hartă acoperită.
    var enabled = true { didSet { if enabled != oldValue, !enabled { rest() } } }
    /// Linia care pulsează acum (bucata rămasă până la stația ta sau linia aleasă).
    var carrier: () -> RoutePolyline? = { nil }
    private var key: String?
    private var length: Double = 0            // m, lungimea liniei care pulsează
    private var started: CFTimeInterval = 0
    private var wave = 2.0
    private weak var litRenderer: MKGradientPolylineRenderer?
    private var litColor: UIColor = .clear
    static let pause = 1.4

    func set(key: String?, length: Double) {
        if key != self.key {
            self.key = key
            started = CACurrentMediaTime()
            if key == nil { rest() }
        }
        self.length = max(0, length)
        wave = min(3.2, max(1.6, self.length / 3_000))
    }

    /// Cere cadre doar în timpul undei (în pauză harta stă).
    var wantsFrames: Bool { enabled && key != nil && length > 30 && phase(CACurrentMediaTime()) != nil }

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

    /// Gradientul liniei la faza `u`: culoarea liniei peste tot, iar pe fereastra undei o lumină care crește spre cap
    /// (coada moale) și se oprește scurt în față. Pozițiile: fracțiuni din lungime, crescătoare, în 0…1.
    static func gradient(base: UIColor, phase u: Double, length: Double) -> (colors: [UIColor], locations: [CGFloat])? {
        guard length > 30 else { return nil }
        let band = min(600, max(80, length * 0.18))
        let x = min(1, max(0, u)), e = x * x * (3 - 2 * x)
        let head = -band * 0.2 + e * (length + band * 1.2)          // m pe linie (poate fi înainte de 0 / după capăt)
        let front = min(12, band * 0.08)                             // cât de scurt se stinge în față
        guard head > 0, head - band < length else { return nil }
        func f(_ m: Double) -> CGFloat { CGFloat(min(1, max(0, m / length))) }
        // capul aproape alb, coada se stinge moale (18 dec: pe video, 0,75 se vedea prea puțin pe liniile închise)
        let stops: [(Double, CGFloat)] = [(head - band, 0), (head - band * 0.45, 0.35), (head, 0.9), (head + front, 0)]
        var colors: [UIColor] = [base], locations: [CGFloat] = [0]
        for (m, light) in stops {
            let l = max(locations.last ?? 0, f(m))
            colors.append(Self.mix(base, light)); locations.append(l)
        }
        colors.append(base); locations.append(1)
        return (colors, locations)
    }

    /// Culoarea liniei amestecată cu alb (`light` 0…1).
    static func mix(_ c: UIColor, _ light: CGFloat) -> UIColor {
        guard light > 0 else { return c }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard c.getRed(&r, green: &g, blue: &b, alpha: &a) else { return c }
        return UIColor(red: r + (1 - r) * light, green: g + (1 - g) * light, blue: b + (1 - b) * light, alpha: a)
    }

    /// Un cadru: true dacă a schimbat ceva.
    @discardableResult
    func render(_ t: CFTimeInterval) -> Bool {
        guard enabled, key != nil, let u = phase(t), let line = carrier(),
              let r = line.renderer as? MKGradientPolylineRenderer,
              let g = Self.gradient(base: line.color, phase: u, length: length) else { return rest() }
        if r !== litRenderer { rest() }
        r.setColors(g.colors, locations: g.locations)
        r.setNeedsDisplay()
        litRenderer = r; litColor = line.color
        return true
    }

    /// Linia înapoi la culoarea plină (în pauză, la oprire sau când alta preia unda).
    @discardableResult
    private func rest() -> Bool {
        guard let r = litRenderer else { return false }
        r.setColors([litColor, litColor], locations: [0, 1])
        r.setNeedsDisplay()
        litRenderer = nil
        return true
    }
}
