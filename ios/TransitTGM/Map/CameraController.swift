import UIKit
import MapLibre
import CoreLocation

/// Un singur proprietar al camerei (ca la Uber): utilizatorul, urmărirea unui autobuz sau „locația mea”.
/// Oricine vrea să miște harta trece pe aici; un gest al utilizatorului îi dă lui camera imediat.
/// Spațiul ocupat de panoul de jos e `contentInset` (MapLibre îl adaugă singur la încadrări).
final class CameraController {
    enum Owner: Equatable { case user, follow(String), myLocation }
    private(set) var owner: Owner = .user
    let env: MapEnv
    private var lastFit: CFTimeInterval = 0
    private var focusedStop: String?
    /// „Locația mea” apăsat înainte de prima poziție: centrăm când vine.
    private var pendingCenter = false
    /// Prima poziție din sesiune: harta se centrează o dată pe tine (ca la Uber), dacă n-ai atins harta și n-ai ales nimic.
    private var autoCentered = false
    /// Cere coordonatorului un calcul imediat (fără să aștepte secunda următoare).
    var requestTick: (() -> Void)?
    /// Unde e desenat punctul albastru acum (UserLayer) și cererea de GPS precis (LocationService).
    var userCoordinate: (() -> CLLocationCoordinate2D?)?
    var onLocate: (() -> Void)?

    init(env: MapEnv) { self.env = env }

    /// Utilizatorul a mișcat harta cu degetul (sau a apăsat ceva pe hartă).
    func userTookOver() {
        pendingCenter = false
        autoCentered = true
        guard owner != .user else { return }
        owner = .user
        if env.app.following { DispatchQueue.main.async { [app = env.app] in app.following = false } }
    }

    /// Aplicația iese din ecran: camera nu mai urmărește locația (GPS-ul îl oprește LocationService).
    func released() {
        pendingCenter = false
        if owner == .myLocation { owner = .user }
    }

    // MARK: Urmărire
    func follow(_ id: String?) {
        guard let id else { if case .follow = owner { owner = .user }; return }
        guard owner != .follow(id) else { return }
        owner = .follow(id)
        autoCentered = true
        lastFit = 0
        // spre stația ta: încadrarea autobuz + stație o face calculul de secundă, imediat
        if env.app.followStop != nil { DispatchQueue.main.async { [weak self] in self?.requestTick?() }; return }
        // altfel: apropiem harta de autobuz, apoi camera merge cu el
        if let map = env.map, let p = env.live.motion.pose(id, now: Date().timeIntervalSince1970) {
            map.setCenter(p.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: animate)
        }
    }

    /// Reduce Motion (Setări iPhone → Accesibilitate): camera sare direct, fără animații.
    private var animate: Bool { !UIAccessibility.isReduceMotionEnabled }

    /// O dată pe secundă, după FollowLayer: dacă urmărim, încadrăm (spre stația ta) sau îl ținem pe autobuz în ecran;
    /// „locația mea”: te ținem în ecran la fel de „leneș” (camera stă cât timp ești în zona din mijloc).
    func tick(fit: [CLLocationCoordinate2D]?, now: TimeInterval) {
        if !autoCentered, owner == .user, let map = env.map, let c = userCoordinate?() {
            autoCentered = true
            let app = env.app
            if app.lineFilter == nil, app.selectedStop == nil, app.selectedVehicleID == nil, Self.inCity(c) {
                map.setCenter(c, zoomLevel: max(map.zoomLevel, 15), animated: animate)
                return
            }
        }
        if owner == .myLocation, let map = env.map, let c = userCoordinate?() {
            if pendingCenter {
                pendingCenter = false
                map.setCenter(c, zoomLevel: max(map.zoomLevel, 16), animated: animate)
                return
            }
            let area = map.bounds.inset(by: UIEdgeInsets(top: 110, left: 0, bottom: map.contentInset.bottom, right: 0))
            if Self.needsRecenter(map.convert(c, toPointTo: map), visible: area) { map.setCenter(c, animated: animate) }
            return
        }
        guard case .follow(let id) = owner, let map = env.map else { return }
        if let fit { overview(fit, map: map); return }
        guard let p = env.live.motion.pose(id, now: now) else { return }
        // Urmărire „leneșă” (9 dec seara, baterie): înainte camera aluneca odată cu autobuzul în fiecare secundă → harta
        // se redesena tot timpul (~30 de cadre/s). Acum camera stă pe loc cât timp autobuzul e în zona din mijloc a
        // hărții (deasupra panoului) și îl recentrează doar când iese din ea – ca la Uber, unde harta nu „curge”.
        // Estimare (zoom 16, 5 m/s): ~30 → ~11 cadre/s cât timp urmărești un autobuz.
        let area = map.bounds.inset(by: UIEdgeInsets(top: 110, left: 0, bottom: map.contentInset.bottom, right: 0))
        guard Self.needsRecenter(map.convert(p.coordinate, toPointTo: map), visible: area) else { return }
        map.setCenter(p.coordinate, animated: animate)
    }

    /// În zona rețelei (≤ 25 km de centrul orașului) – altfel nu mutăm harta „la tine” (ex. ești în alt oraș).
    static func inCity(_ c: CLLocationCoordinate2D) -> Bool {
        let dy = (c.latitude - Config.center.lat) * 111_320
        let dx = (c.longitude - Config.center.lon) * 111_320 * cos(c.latitude * .pi / 180)
        return hypot(dx, dy) <= 25_000
    }

    /// Recentrăm când autobuzul iese din dreptunghiul din mijloc (jumătate din lățime și din înălțime).
    static func needsRecenter(_ pt: CGPoint, visible area: CGRect) -> Bool {
        !area.insetBy(dx: area.width * 0.25, dy: area.height * 0.25).contains(pt)
    }

    /// Camera „de ansamblu”: autobuzul și stația ta în ecran, deasupra panoului. Nu mișcă harta la fiecare secundă:
    /// reîncadrează doar când unul iese din zona sigură sau, după câteva secunde, când s-au apropiat destul.
    private func overview(_ pts: [CLLocationCoordinate2D], map: MLNMapView) {
        let safe = map.bounds.inset(by: UIEdgeInsets(top: 130, left: 24, bottom: map.contentInset.bottom + 24, right: 64))
        let screen = pts.map { map.convert($0, toPointTo: map) }
        let t = CACurrentMediaTime()
        let decision = Self.refit(screen: screen, safe: safe, zoom: map.zoomLevel, sinceLast: lastFit == 0 ? nil : t - lastFit)
        guard decision != .none else { return }
        lastFit = t
        // cel puțin ~250 m în cadru (nu intrăm prea aproape când autobuzul e lângă stație)
        var coords = pts
        if let a = pts.first, let b = pts.last {
            let mid = CLLocationCoordinate2D(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
            coords.append(.init(latitude: mid.latitude + 0.0011, longitude: mid.longitude + 0.0016))
            coords.append(.init(latitude: mid.latitude - 0.0011, longitude: mid.longitude - 0.0016))
        }
        map.setVisibleCoordinates(&coords, count: UInt(coords.count),
                                  edgePadding: UIEdgeInsets(top: 150, left: 44, bottom: 44, right: 80),   // + contentInset (MapLibre)
                                  direction: 0, duration: animate ? (decision == .urgent ? 0.8 : 1.2) : 0,
                                  animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut), completionHandler: nil)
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

    // MARK: Încadrări cerute de ecran
    func focus(stop p: Platform?) {
        guard p?.platform_id != focusedStop else { return }
        focusedStop = p?.platform_id
        guard let p, let map = env.map else { return }
        owner = .user
        autoCentered = true
        map.setCenter(.init(latitude: p.lat, longitude: p.lon), zoomLevel: max(map.zoomLevel, 16), animated: animate)
    }

    func fit(line bounds: MLNCoordinateBounds) {
        guard let map = env.map else { return }
        owner = .user
        autoCentered = true
        map.setVisibleCoordinateBounds(bounds, edgePadding: UIEdgeInsets(top: 190, left: 40, bottom: 40, right: 70),  // + contentInset
                                       animated: animate, completionHandler: nil)
    }

    func center(on c: CLLocationCoordinate2D) {
        guard let map = env.map else { return }
        owner = .user
        autoCentered = true
        map.setCenter(c, zoomLevel: max(map.zoomLevel, 15.5), animated: animate)
    }

    func setPitch(_ on: Bool) {
        guard let map = env.map else { return }
        let cam = map.camera
        cam.pitch = on ? 55 : 0
        cam.heading = 0
        map.setCamera(cam, withDuration: animate ? 0.5 : 0, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
    }

    // MARK: Locația mea
    /// Centrează pe punctul albastru (al nostru – UserLayer) și îl urmărește leneș până muți harta cu degetul.
    /// Fără poziție încă (GPS-ul abia pornește): centrăm la prima poziție.
    func locateMe() {
        guard let map = env.map else { return }
        env.app.following = false
        owner = .myLocation
        autoCentered = true
        onLocate?()
        if map.direction != 0 { map.resetNorth() }
        if let c = userCoordinate?() {
            pendingCenter = false
            map.setCenter(c, zoomLevel: max(map.zoomLevel, 16), animated: animate)
        } else {
            pendingCenter = true
        }
    }
}
