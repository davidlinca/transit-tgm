import MapKit
import UIKit

/// Un singur proprietar al camerei (ca la Uber): utilizatorul, urmărirea unui autobuz sau „locația mea”.
/// Oricine vrea să miște harta trece pe aici; un gest al utilizatorului îi dă lui camera imediat.
/// Zona liberă a hărții = ecranul fără bara de sus și fără foaia de jos (centrările țin cont de ea).
final class CameraDirector {
    enum Owner: Equatable { case user, follow(String), myLocation }
    private(set) var owner: Owner = .user {
        didSet {
            // butonul „Locația mea” e plin cât timp harta te urmărește (ca în Apple Maps)
            let on = owner == .myLocation
            if on != app.cameraOnMe { DispatchQueue.main.async { [app] in app.cameraOnMe = on } }
        }
    }
    weak var map: MKMapView?
    let app: AppState
    let live: LiveStore
    private var lastFit: CFTimeInterval = 0
    private var focusedStop: String?
    /// „Locația mea” apăsat înainte de prima poziție: centrăm când vine.
    private var pendingCenter = false
    /// Prima poziție din sesiune: harta se centrează o dată pe tine (ca la Uber), dacă n-ai atins harta și n-ai ales nimic.
    private(set) var autoCentered = false
    /// Cere coordonatorului un calcul imediat (fără să aștepte secunda următoare).
    var requestTick: (() -> Void)?

    init(app: AppState, live: LiveStore) { self.app = app; self.live = live }

    /// Reduce Motion: camera sare direct, fără animații.
    private var animate: Bool { !UIAccessibility.isReduceMotionEnabled }

    /// Zona liberă (puncte): sub bara de stare + pastilă, deasupra foii. Cu foaia sus (harta acoperită) socotim foaia
    /// la cel mult 60% din ecran – camera rămâne liniștită în spatele ei, gata pentru când cobori foaia.
    var insets: UIEdgeInsets {
        guard let map else { return .zero }
        let sheet = min(app.sheetHeight, map.bounds.height * 0.6)
        return UIEdgeInsets(top: map.safeAreaInsets.top + 56, left: 20,
                            bottom: max(sheet, map.safeAreaInsets.bottom) + 20, right: 20)
    }

    /// Utilizatorul a mișcat harta cu degetul.
    func userTookOver() {
        pendingCenter = false
        autoCentered = true
        guard owner != .user else { return }
        owner = .user
        if app.following { DispatchQueue.main.async { [app] in app.following = false } }
    }

    /// Aplicația iese din ecran: camera nu mai urmărește locația.
    func released() {
        pendingCenter = false
        if owner == .myLocation { owner = .user }
    }

    // MARK: Centrare în zona liberă
    /// Pune `c` în mijlocul zonei libere; cu `zoom`, se apropie cel puțin până acolo (nu se îndepărtează).
    func center(on c: CLLocationCoordinate2D, zoom z: Double? = nil, animated: Bool = true) {
        guard let map, map.bounds.width > 0 else { return }
        let mppNow = MapMath.metersPerPoint(map)
        var mpp = mppNow
        if let z { mpp = min(mppNow, MapMath.metersPerPoint(zoom: z, latitude: c.latitude)) }
        let ins = insets
        place(c, at: CGPoint(x: (ins.left + map.bounds.width - ins.right) / 2, y: (ins.top + map.bounds.height - ins.bottom) / 2),
              metersPerPoint: mpp, animated: animated)
    }

    /// Camera astfel încât `c` să ajungă în punctul `p` de pe ecran, la `mpp` metri pe punct.
    /// MapKit așază centrul camerei în mijlocul zonei fără marginile lui (safe area + layoutMargins), nu în mijlocul
    /// ecranului (măsurat 17 dec în Simulator) – deci măsurăm unde e acum, ca să nu-l socotim de două ori.
    private func place(_ c: CLLocationCoordinate2D, at p: CGPoint, metersPerPoint mpp: Double, animated: Bool) {
        guard let map else { return }
        let mppNow = MapMath.metersPerPoint(map)
        let anchor = map.convert(map.centerCoordinate, toPointTo: map)
        guard anchor.x.isFinite, anchor.y.isFinite else { return }
        let k = mpp / MKMetersPerMapPointAtLatitude(c.latitude)
        let cam = map.camera.copy() as! MKMapCamera
        cam.centerCoordinate = MapMath.center(for: c, screenOffset: CGVector(dx: p.x - anchor.x, dy: p.y - anchor.y),
                                              mapPointsPerPoint: k, heading: map.camera.heading)
        if mppNow > 0 { cam.centerCoordinateDistance = map.camera.centerCoordinateDistance * mpp / mppNow }
        map.setCamera(cam, animated: animated && animate)
    }

    /// Încadrează dreptunghiul în zona liberă (calculat de noi: marginile MapKit nu se mai adună peste ale noastre).
    func fit(_ rect: MKMapRect, extra: UIEdgeInsets = .zero, animated: Bool = true) {
        guard let map, !rect.isNull, map.bounds.width > 0 else { return }
        var ins = insets
        ins.top += extra.top; ins.left += extra.left; ins.bottom += extra.bottom; ins.right += extra.right
        let area = map.bounds.inset(by: ins)
        guard area.width > 40, area.height > 40 else { return }
        // cel puțin ~250 m în cadru (nu intrăm prea aproape)
        var r = rect
        let minSide = 250 * MKMapPointsPerMeterAtLatitude(rect.origin.coordinate.latitude)
        if r.width < minSide { r = r.insetBy(dx: -(minSide - r.width) / 2, dy: 0) }
        if r.height < minSide { r = r.insetBy(dx: 0, dy: -(minSide - r.height) / 2) }
        // cu harta rotită, dreptunghiul ocupă pe ecran cutia lui rotită
        let h = map.camera.heading * .pi / 180
        let w = r.width * abs(cos(h)) + r.height * abs(sin(h))
        let hh = r.width * abs(sin(h)) + r.height * abs(cos(h))
        let k = max(w / Double(area.width), hh / Double(area.height))          // puncte de hartă pe punct de ecran
        let mid = MKMapPoint(x: r.midX, y: r.midY).coordinate
        place(mid, at: CGPoint(x: area.midX, y: area.midY), metersPerPoint: k * MKMetersPerMapPointAtLatitude(mid.latitude),
              animated: animated)
    }

    // MARK: Urmărire
    func follow(_ id: String?) {
        guard let id else { if case .follow = owner { owner = .user }; return }
        guard owner != .follow(id) else { return }
        owner = .follow(id)
        autoCentered = true
        lastFit = 0
        // spre stația ta: încadrarea autobuz + stație o face calculul de secundă, imediat
        if app.followStop != nil { DispatchQueue.main.async { [weak self] in self?.requestTick?() }; return }
        if let p = live.motion.pose(id, now: Date().timeIntervalSince1970) { center(on: p.coordinate, zoom: 15.5) }
    }

    /// O dată pe secundă: dacă urmărim, încadrăm (spre stația ta) sau ținem autobuzul în ecran „leneș” (camera stă cât
    /// timp autobuzul e în zona din mijloc – ca la Uber, unde harta nu „curge”); „locația mea” la fel.
    func tick(fit: [CLLocationCoordinate2D]?, user: CLLocationCoordinate2D?, now: TimeInterval) {
        guard let map else { return }
        if !autoCentered, owner == .user, let c = user {
            autoCentered = true
            if app.lineFilter == nil, app.selectedStop == nil, app.selectedVehicleID == nil, Self.inCity(c) {
                center(on: c, zoom: 15)
                return
            }
        }
        let area = map.bounds.inset(by: insets)
        if owner == .myLocation, let c = user {
            if pendingCenter { pendingCenter = false; center(on: c, zoom: 16); return }
            if Self.needsRecenter(map.convert(c, toPointTo: map), visible: area) { center(on: c) }
            return
        }
        guard case .follow(let id) = owner else { return }
        if let fit { overview(fit, map: map); return }
        guard let p = live.motion.pose(id, now: now) else { return }
        guard Self.needsRecenter(map.convert(p.coordinate, toPointTo: map), visible: area) else { return }
        center(on: p.coordinate)
    }

    /// În zona rețelei (≤ 25 km de centrul orașului) – altfel nu mutăm harta „la tine” (ex. ești în alt oraș).
    static func inCity(_ c: CLLocationCoordinate2D) -> Bool {
        let dy = (c.latitude - Config.center.latitude) * 111_320
        let dx = (c.longitude - Config.center.longitude) * 111_320 * cos(c.latitude * .pi / 180)
        return hypot(dx, dy) <= 25_000
    }

    /// Recentrăm când punctul iese din dreptunghiul din mijloc (jumătate din lățime și din înălțime).
    static func needsRecenter(_ pt: CGPoint, visible area: CGRect) -> Bool {
        !area.insetBy(dx: area.width * 0.25, dy: area.height * 0.25).contains(pt)
    }

    /// Camera „de ansamblu”: autobuzul și stația ta în zona liberă. Reîncadrează doar când unul iese din zonă sau,
    /// după câteva secunde, când s-au apropiat destul – nu la fiecare secundă.
    private func overview(_ pts: [CLLocationCoordinate2D], map: MKMapView) {
        let safe = map.bounds.inset(by: insets)
        let screen = pts.map { map.convert($0, toPointTo: map) }
        let t = CACurrentMediaTime()
        let decision = Self.refit(screen: screen, safe: safe, zoom: MapMath.zoom(metersPerPoint: MapMath.metersPerPoint(map), latitude: map.centerCoordinate.latitude),
                                  sinceLast: lastFit == 0 ? nil : t - lastFit)
        guard decision != .none else { return }
        lastFit = t
        fit(MapMath.rect(pts), extra: UIEdgeInsets(top: 30, left: 24, bottom: 20, right: 24))
    }

    enum Refit: Equatable { case none, urgent, calm }
    /// Regula de reîncadrare (testată): prima dată sau ceva iese din zona sigură → imediat; dacă totul ocupă sub 40%
    /// din zonă și n-am reîncadrat de 4 s → apropiere lină; altfel camera stă pe loc (fără „dans” la fiecare secundă).
    static func refit(screen: [CGPoint], safe: CGRect, zoom: Double, sinceLast: Double?) -> Refit {
        guard let sinceLast else { return .urgent }
        if screen.contains(where: { !safe.contains($0) }) { return .urgent }
        let xs = screen.map(\.x), ys = screen.map(\.y)
        let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
        let small = max(w / max(safe.width, 1), h / max(safe.height, 1)) < 0.4 && zoom < 16.8
        return small && sinceLast > 4 ? .calm : .none
    }

    // MARK: Încadrări cerute de foaie
    func focus(stop p: Platform?) {
        guard p?.platform_id != focusedStop else { return }
        focusedStop = p?.platform_id
        guard let p else { return }
        owner = .user
        autoCentered = true
        center(on: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), zoom: 16)
    }

    func fit(line rect: MKMapRect) {
        owner = .user
        autoCentered = true
        fit(rect, extra: UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
    }

    // MARK: Locația mea
    /// Centrează pe punctul albastru (al MapKit) și îl urmărește leneș până muți harta cu degetul.
    func locateMe(user: CLLocationCoordinate2D?) {
        app.following = false
        owner = .myLocation
        autoCentered = true
        if let c = user { pendingCenter = false; center(on: c, zoom: 16) } else { pendingCenter = true }
    }
}
