import MapKit
import UIKit

/// O stație pe hartă: a orașului sau a liniei alese (atunci are culoarea liniei; capetele sunt mai mari).
final class StopAnnotation: NSObject, MKAnnotation {
    enum Kind: Equatable { case city, line(color: String, end: Bool) }
    let platform: Platform
    let kind: Kind
    let coordinate: CLLocationCoordinate2D

    init(_ p: Platform, kind: Kind = .city) {
        platform = p
        self.kind = kind
        coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)
    }
    var title: String? { platform.name }
    var subtitle: String? { platform.toward.map { String(localized: "spre \($0)") } }
}

/// Stația pe niveluri (12 dec, „să nu încărcăm harta”), acum cu MapKit:
/// - departe (zoom < 13,5): nimic;
/// - 13,5–16,5: punct mic (alb cu inel închis) – MapKit ascunde singur punctele care se ating (coliziune nativă);
/// - de aproape: pinul plin cu autobuz (ca în Londra) și numele sub el;
/// - aleasă: pinul înalt, ridicat cu un arc, ca să vezi clar ce ai apăsat;
/// - linia aleasă: cerc alb cu inel în culoarea liniei, numele alături.
/// Ținta de apăsare rămâne de 44 pt, oricât de mic e desenul.
final class StopAnnotationView: MKAnnotationView {
    static let reuseID = "stop"
    enum Level: Int, Comparable {
        case hidden, dot, pin
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    private let dot = CAShapeLayer()
    private let pin = CAShapeLayer()
    private let glyph = CALayer()
    private let tall = CALayer()
    private let name = UILabel()
    private(set) var level: Level = .dot
    private var showName = false
    private var kind: StopAnnotation.Kind = .city

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        canShowCallout = false
        collisionMode = .circle
        isAccessibilityElement = true
        accessibilityTraits = .button
        let c = CGPoint(x: 22, y: 22)
        dot.path = UIBezierPath(arcCenter: c, radius: 6, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        dot.lineWidth = 2.5
        dot.shadowColor = UIColor.black.cgColor; dot.shadowOpacity = 0.22; dot.shadowRadius = 1.5; dot.shadowOffset = .zero
        dot.shadowPath = dot.path
        layer.addSublayer(dot)
        pin.path = UIBezierPath(arcCenter: c, radius: 14.5, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
        pin.lineWidth = 2.5
        pin.shadowColor = UIColor.black.cgColor; pin.shadowOpacity = 0.35; pin.shadowRadius = 2; pin.shadowOffset = CGSize(width: 0, height: 1)
        pin.shadowPath = pin.path
        layer.addSublayer(pin)
        glyph.frame = CGRect(x: 22 - 7.5, y: 22 - 7.5, width: 15, height: 15)
        glyph.contentsGravity = .resizeAspect
        layer.addSublayer(glyph)
        tall.frame = CGRect(x: 6, y: -21, width: 32, height: 54)   // punctul de jos al capsulei (y 43) cade pe stație
        tall.opacity = 0
        layer.addSublayer(tall)
        name.font = .onest(11.5, .semibold)
        name.textAlignment = .center
        name.numberOfLines = 2
        name.layer.shadowColor = UIColor.systemBackground.cgColor
        name.layer.shadowOpacity = 1
        name.layer.shadowRadius = 2
        name.layer.shadowOffset = .zero
        name.alpha = 0
        addSubview(name)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: StopAnnotationView, _: UITraitCollection) in v.applyColors() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var annotation: MKAnnotation? {
        didSet {
            guard let s = annotation as? StopAnnotation else { return }
            kind = s.kind
            name.text = s.platform.name
            layoutName()
            applyColors()
            accessibilityLabel = [String(localized: "Stația \(s.platform.name)"), s.subtitle].compactMap { $0 }.joined(separator: ", ")
            accessibilityHint = String(localized: "Arată sosirile")
        }
    }

    private func layoutName() {
        let w: CGFloat = 140
        let s = name.sizeThatFits(CGSize(width: w, height: 40))
        if case .line = kind {
            name.textAlignment = .left
            name.frame = CGRect(x: 32, y: 22 - s.height / 2, width: min(w, s.width + 2), height: s.height)
        } else {
            name.textAlignment = .center
            name.frame = CGRect(x: 22 - w / 2, y: 40, width: w, height: s.height)
        }
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let ink = dark ? UIColor.white : UIColor(red: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        let paper = dark ? UIColor(red: 38 / 255, green: 40 / 255, blue: 43 / 255, alpha: 1) : UIColor.white
        CATransaction.begin(); CATransaction.setDisableActions(true)
        switch kind {
        case .city:
            dot.fillColor = paper.cgColor; dot.strokeColor = ink.cgColor
            pin.fillColor = ink.cgColor; pin.strokeColor = paper.cgColor
            glyph.contents = Self.busGlyph(paper)?.cgImage
        case .line(let hex, let end):
            let c = UIColor(hex: hex) ?? .systemTeal
            dot.fillColor = paper.cgColor; dot.strokeColor = c.cgColor
            dot.lineWidth = end ? 4 : 3
            let r: CGFloat = end ? 8 : 6
            dot.path = UIBezierPath(arcCenter: CGPoint(x: 22, y: 22), radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath
            dot.shadowPath = dot.path
            pin.fillColor = ink.cgColor; pin.strokeColor = paper.cgColor
            glyph.contents = Self.busGlyph(paper)?.cgImage
        }
        tall.contents = Self.tallPin(dark: dark).cgImage
        name.textColor = ink
        name.layer.shadowColor = (dark ? UIColor.black : UIColor.white).cgColor
        CATransaction.commit()
        apply(animated: false)
    }

    /// Nivelul după zoom; numele de la zoom 16 (stațiile liniei: de la 14).
    func setLevel(_ l: Level, showName n: Bool, animated: Bool) {
        guard l != level || n != showName else { return }
        level = l; showName = n
        apply(animated: animated)
    }

    private func apply(animated: Bool) {
        let selected = isSelected
        let motion = animated && !UIAccessibility.isReduceMotionEnabled
        let isLine: Bool = { if case .line = kind { return true }; return false }()
        let showDot = !selected && (level == .dot || (isLine && level != .hidden))
        let showPin = !selected && level == .pin && !isLine
        CATransaction.begin()
        CATransaction.setDisableActions(!motion)
        CATransaction.setAnimationDuration(0.22)
        dot.opacity = showDot ? 1 : 0
        pin.opacity = showPin ? 1 : 0
        glyph.opacity = showPin ? 1 : 0
        tall.opacity = selected ? 1 : 0
        CATransaction.commit()
        let nameOn = selected || (showName && level != .hidden)
        if motion { UIView.animate(withDuration: 0.22) { self.name.alpha = nameOn ? 1 : 0 } } else { name.alpha = nameOn ? 1 : 0 }
        isEnabled = level != .hidden || selected
        displayPriority = selected ? .required : isLine ? .defaultHigh : level == .pin ? .defaultHigh : .defaultLow
        zPriority = selected ? .max : MKAnnotationViewZPriority(rawValue: isLine ? 450 : 300)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        apply(animated: animated)
        if selected, animated, !UIAccessibility.isReduceMotionEnabled {
            let a = CASpringAnimation(keyPath: "transform.translation.y")
            a.fromValue = 18; a.toValue = 0; a.damping = 11; a.stiffness = 240
            a.duration = a.settlingDuration
            tall.add(a, forKey: "lift")
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        tall.removeAllAnimations()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        return bounds.insetBy(dx: -4, dy: -4).contains(point) || (isSelected && tall.frame.contains(point))
    }

    // MARK: Desenele (o dată pe temă)
    nonisolated(unsafe) private static var glyphs: [Bool: UIImage] = [:]
    static func busGlyph(_ color: UIColor) -> UIImage? {
        let key = color == .white
        if let g = glyphs[key] { return g }
        let g = UIImage(systemName: "bus.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
        glyphs[key] = g
        return g
    }

    nonisolated(unsafe) private static var tallPins: [Bool: UIImage] = [:]
    /// Stația aleasă: capsulă cu autobuzul sus și un punct jos (ca în Londra), 32 × 54 pt, ancorată pe stație.
    static func tallPin(dark: Bool) -> UIImage {
        if let p = tallPins[dark] { return p }
        let ink = dark ? UIColor.white : UIColor(red: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        let fill = dark ? UIColor(red: 38 / 255, green: 40 / 255, blue: 43 / 255, alpha: 1) : UIColor.white
        let img = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 54)).image { ctx in
            let cap = CGRect(x: 1, y: 1, width: 30, height: 52)
            fill.setFill(); UIBezierPath(roundedRect: cap, cornerRadius: 15).fill()
            ink.setStroke(); let o = UIBezierPath(roundedRect: cap.insetBy(dx: 1.25, dy: 1.25), cornerRadius: 14); o.lineWidth = 2.5; o.stroke()
            if let g = UIImage(systemName: "bus.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))?
                .withTintColor(UIColor(red: 0, green: 125 / 255, blue: 201 / 255, alpha: 1), renderingMode: .alwaysOriginal) {
                g.draw(in: CGRect(x: 16 - g.size.width / 2, y: 16 - g.size.height / 2, width: g.size.width, height: g.size.height))
            }
            ink.setFill(); UIBezierPath(ovalIn: CGRect(x: 11, y: 38, width: 10, height: 10)).fill()
            _ = ctx
        }
        tallPins[dark] = img
        return img
    }
}

/// Stațiile pe hartă: ale orașului (când nu e aleasă o linie) sau ale liniei alese, plus selecția.
final class StopController {
    weak var map: MKMapView?
    private var city: [String: StopAnnotation] = [:]
    private var cityKey = ""
    /// Stațiile orașului sunt pe hartă doar de la zoom 13,5 (de departe nu se văd oricum): fără ~600 de view-uri
    /// ascunse pe care MapKit să le așeze și să le compare la fiecare mișcare a hărții.
    private var cityOnMap = false
    private var line: [StopAnnotation] = []
    private(set) var lineKey: String?
    private var zoom: Double = 13

    static func level(zoom z: Double, line: Bool) -> StopAnnotationView.Level {
        if line { return z < 11.5 ? .hidden : .dot }
        if z < 13.5 { return .hidden }
        return z < 16.5 ? .dot : .pin
    }
    static func showsName(zoom z: Double, line: Bool) -> Bool { z >= (line ? 14 : 16) }

    /// Stațiile orașului (toate peroanele); goale cât e aleasă o linie.
    func setCity(_ platforms: [Platform]) {
        let key = "\(platforms.count)|\(platforms.first?.platform_id ?? "")|\(platforms.last?.platform_id ?? "")"
        guard key != cityKey, let map else { return }
        cityKey = key
        map.removeAnnotations(Array(city.values))
        cityOnMap = false
        city = Dictionary(platforms.map { ($0.platform_id, StopAnnotation($0)) }, uniquingKeysWith: { a, _ in a })
        updateCityVisibility()
    }

    /// Cu histerezis (intră la 13,5, iese sub 13,2), ca să nu pâlpâie la limită; stația aleasă rămâne mereu.
    private func updateCityVisibility() {
        guard let map, !city.isEmpty else { return }
        let want = cityOnMap ? zoom >= 13.2 : zoom >= 13.5
        guard want != cityOnMap else { return }
        cityOnMap = want
        let onMap = Set(map.annotations.compactMap { ($0 as? StopAnnotation).map(ObjectIdentifier.init) })
        if want {
            map.addAnnotations(city.values.filter { !onMap.contains(ObjectIdentifier($0)) })
        } else {
            let selected = Set(map.selectedAnnotations.compactMap { ($0 as? StopAnnotation).map(ObjectIdentifier.init) })
            map.removeAnnotations(city.values.filter { !selected.contains(ObjectIdentifier($0)) })
        }
    }

    /// Stațiile liniei alese (sensul ales), în ordine; nil = nicio linie.
    func setLine(key: String?, stops: [Platform], color: String) {
        guard key != lineKey, let map else { return }
        lineKey = key
        map.removeAnnotations(line)
        let n = stops.count
        line = stops.enumerated().map { i, p in StopAnnotation(p, kind: .line(color: color, end: i == 0 || i == n - 1)) }
        map.addAnnotations(line)
    }

    /// Adnotarea unei stații (a liniei, dacă e aleasă una, altfel a orașului); dacă nu e pe hartă, o adăugăm.
    func annotation(for p: Platform) -> StopAnnotation? {
        if let a = line.first(where: { $0.platform.platform_id == p.platform_id }) { return a }
        guard let map else { return nil }
        if let a = city[p.platform_id] {
            if !cityOnMap, !map.annotations.contains(where: { $0 === a }) { map.addAnnotation(a) }   // de departe: doar ea
            return a
        }
        let a = StopAnnotation(p)
        city[p.platform_id] = a
        map.addAnnotation(a)
        return a
    }

    func prepare(_ v: StopAnnotationView, for s: StopAnnotation) {
        let isLine: Bool = { if case .line = s.kind { return true }; return false }()
        v.setLevel(Self.level(zoom: zoom, line: isLine), showName: Self.showsName(zoom: zoom, line: isLine), animated: false)
    }

    func cameraChanged(zoom z: Double) {
        let old = zoom
        zoom = z
        updateCityVisibility()
        guard let map else { return }
        let changed = [13.5, 16.5, 16, 14, 11.5].contains { (old < $0) != (z < $0) }
        guard changed else { return }
        for case let s as StopAnnotation in map.annotations(in: map.visibleMapRect.insetBy(dx: -map.visibleMapRect.width * 0.2, dy: -map.visibleMapRect.height * 0.2)) {
            guard let v = map.view(for: s) as? StopAnnotationView else { continue }
            prepare(v, for: s)
        }
    }
}
