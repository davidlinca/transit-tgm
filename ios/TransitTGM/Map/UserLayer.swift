import SwiftUI
import UIKit
import MapLibre
import CoreLocation

/// Punctul albastru (ca la Uber / Apple Maps), desenat de noi, nu de MapLibre (12 dec):
/// - poziția filtrată (`LocationFilter`) și estimată pentru momentul desenării (`UserPuck`) – aceeași bază de timp ca
///   autobuzele (now-casting), deci autobuzul din fața ta apare în fața ta;
/// - cercul de precizie în metri reali (cât de sigur e GPS-ul acum), conul direcției (busola când stai, cursul când
///   mergi; ascuns dacă direcția e nesigură, > 45°);
/// - se redesenează doar cât timp punctul se mișcă (alunecarea de 0,5 s la o poziție nouă, mersul).
/// Înainte: punctul MapLibre, cu propriul GPS pornit doar la butonul „locația mea” și oprit după 2 minute.
final class UserLayer {
    let env: MapEnv
    let puck: UserPuck
    private var dotSource: MLNShapeSource?
    private var haloSource: MLNShapeSource?
    private var last: (lat: Double, lon: Double, acc: Double, head: Double?)?
    /// Unde e desenat punctul acum (pentru „locația mea” și diagnostic).
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var accuracy: Double?
    private(set) var headingFromCompass = false

    init(env: MapEnv, puck: UserPuck) { self.env = env; self.puck = puck }

    // MARK: Straturi
    /// Cercul de precizie: sub autobuze (nu le acoperă).
    func installHalo(_ style: MLNStyle) {
        let src = MLNShapeSource(identifier: "user-halo", shape: nil, options: nil)
        style.addSource(src)
        haloSource = src
        let fill = MLNFillStyleLayer(identifier: "user-halo", source: src)
        fill.fillColor = NSExpression(forConstantValue: UIColor(Color.mapAccent).withAlphaComponent(0.12))
        fill.fillOutlineColor = NSExpression(forConstantValue: UIColor(Color.mapAccent).withAlphaComponent(0.4))
        style.addLayer(fill)
    }

    /// Conul și punctul: cel mai sus (ca la Uber, tu ești mereu vizibil).
    func installPuck(_ style: MLNStyle) {
        let src = MLNShapeSource(identifier: "user", shape: nil, options: nil)
        style.addSource(src)
        dotSource = src
        style.setImage(Self.coneImage(), forName: "user-cone")
        style.setImage(Self.dotImage(), forName: "user-dot")
        let cone = MLNSymbolStyleLayer(identifier: "user-cone", source: src)
        cone.predicate = NSPredicate(format: "cone == YES")
        cone.iconImageName = NSExpression(forConstantValue: "user-cone")
        cone.iconRotation = NSExpression(forKeyPath: "rot")
        cone.iconRotationAlignment = NSExpression(forConstantValue: "map")
        cone.iconPitchAlignment = NSExpression(forConstantValue: "map")
        cone.iconOpacity = NSExpression(forKeyPath: "coneOpacity")
        MapEnv.floating(cone)
        style.addLayer(cone)
        let dot = MLNSymbolStyleLayer(identifier: "user-dot", source: src)
        dot.iconImageName = NSExpression(forConstantValue: "user-dot")
        dot.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
        MapEnv.floating(dot)
        style.addLayer(dot)
    }

    /// Stil nou: sursele s-au refăcut, punctul se redesenează.
    func reset() { last = nil }

    /// Se mișcă punctul acum? (ritmul de desenare)
    func animating(_ t: CFTimeInterval) -> Bool { puck.animating(t) }

    // MARK: Un cadru
    /// Întoarce true dacă a actualizat sursele.
    @discardableResult
    func render(_ t: CFTimeInterval) -> Bool {
        guard let dotSource, let haloSource else { return false }
        guard let s = puck.state(t) else {
            guard last != nil || coordinate != nil else { return false }
            dotSource.shape = nil; haloSource.shape = nil
            last = nil; coordinate = nil; accuracy = nil
            return true
        }
        let c = s.coordinate
        coordinate = c
        accuracy = s.accuracy
        headingFromCompass = s.fromCompass
        let head: Double? = (s.headingAccuracy ?? 90) <= 45 ? s.heading : nil
        if let l = last, abs(l.lat - c.latitude) < 2e-6, abs(l.lon - c.longitude) < 3e-6, abs(l.acc - s.accuracy) < 1,
           (l.head == nil) == (head == nil), abs(BusHeading.delta(l.head ?? 0, head ?? 0)) < 2 { return false }
        last = (c.latitude, c.longitude, s.accuracy, head)
        let f = MLNPointFeature()
        f.coordinate = c
        f.attributes = ["cone": head != nil, "rot": head ?? 0, "coneOpacity": s.fromCompass ? 0.8 : 1.0]
        dotSource.shape = f
        haloSource.shape = s.accuracy >= 8 ? Self.circle(c, radius: min(s.accuracy, 3_000)) : nil
        return true
    }

    /// Cercul de precizie ca poligon în metri reali (48 de laturi): rămâne corect la orice zoom.
    static func circle(_ c: CLLocationCoordinate2D, radius r: Double) -> MLNPolygonFeature {
        var pts = circlePoints(c, radius: r)
        return MLNPolygonFeature(coordinates: &pts, count: UInt(pts.count))
    }
    /// Punctele cercului (primul spre nord, închis: 49 de puncte).
    static func circlePoints(_ c: CLLocationCoordinate2D, radius r: Double) -> [CLLocationCoordinate2D] {
        let mLon = 111_320 * cos(c.latitude * .pi / 180)
        return (0...48).map { i -> CLLocationCoordinate2D in
            let a = Double(i) / 48 * 2 * .pi
            return CLLocationCoordinate2D(latitude: c.latitude + r * cos(a) / 111_320, longitude: c.longitude + r * sin(a) / mLon)
        }
    }

    // MARK: Desenele (o dată pe stil)
    /// Punctul: alb cu centrul #007DC9 (accentul din design), umbră discretă.
    static func dotImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 26, height: 26)).image { ctx in
            let cg = ctx.cgContext
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 3, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 3, y: 3, width: 20, height: 20)).fill()
            cg.restoreGState()
            UIColor(Color.mapAccent).setFill()
            UIBezierPath(ovalIn: CGRect(x: 6.5, y: 6.5, width: 13, height: 13)).fill()
        }
    }

    /// Conul direcției: ±32° în sus (nord), care se stinge spre margine; harta îl rotește după direcție.
    static func coneImage() -> UIImage {
        let size: CGFloat = 96, r: CGFloat = 46
        let c = CGPoint(x: size / 2, y: size / 2)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            let cg = ctx.cgContext
            let half: CGFloat = 32 * .pi / 180
            let wedge = UIBezierPath()
            wedge.move(to: c)
            wedge.addArc(withCenter: c, radius: r, startAngle: -.pi / 2 - half, endAngle: -.pi / 2 + half, clockwise: true)
            wedge.close()
            wedge.addClip()
            let accent = UIColor(Color.mapAccent)
            let colors = [accent.withAlphaComponent(0.5).cgColor, accent.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
            }
        }
    }
}
