import CoreLocation
import Observation
import QuartzCore

/// Locația utilizatorului – o singură sursă pentru toată aplicația (12 dec, ca la Uber: un singur „location provider”,
/// filtrat, cu niveluri de precizie după ce ecran o cere). Locația rămâne pe telefon: serverul primește doar coordonatele
/// pentru căutarea stațiilor apropiate, fără să le păstreze; pe hartă punctul albastru e desenat local.
///
/// | Cine cere        | Precizie                     | Actualizare           | Direcție         |
/// |------------------|------------------------------|-----------------------|------------------|
/// | Hartă pe ecran   | cea mai bună (GPS)           | fiecare poziție       | busolă / curs    |
/// | Hartă, Economie  | ca sus, doar 30 s după „locația mea” | fiecare poziție | busolă / curs |
/// | „Aproape”        | ~100 m (Wi-Fi / celulă)      | după 50 m (Economie 100 m) | –           |
/// | fundal           | oprită                       | –                     | –                |
///
/// Înainte: harta folosea punctul albastru al MapLibre (alt GPS, pornit doar la buton și oprit după 2 min), iar „Aproape”
/// avea precizie de 100 m – două surse, nefiltrate, pe baze de timp diferite față de autobuze.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    /// Ultima poziție bună (filtrată) – pentru „Aproape” și pentru încadrări. Se publică doar la schimbări reale
    /// (≥ 15 m, precizie mult mai bună sau după 30 s), ca ecranele să nu se redeseneze la fiecare secundă.
    private(set) var location: CLLocation?
    private(set) var status: CLAuthorizationStatus
    /// Utilizatorul a ales „Locație aproximativă” (iOS 14+): cerem precizie completă temporar, doar pe hartă.
    private(set) var reducedAccuracy = false
    /// Punctul albastru desenat pe hartă (fără observare: se schimbă de multe ori pe secundă).
    @ObservationIgnored let puck = UserPuck()
    @ObservationIgnored private let manager: CLLocationManager
    @ObservationIgnored private var filter = LocationFilter()
    @ObservationIgnored private var nearby = false
    @ObservationIgnored private var mapVisible = false
    @ObservationIgnored private var preciseUntil: Date?
    @ObservationIgnored private var askedFullAccuracy = false
    @ObservationIgnored private var running: Config?
    @ObservationIgnored private var offTimer: Timer?

    enum Need: Int { case off, coarse, precise }
    private struct Config: Equatable { let need: Need; let economy: Bool }

    override init() {
        let m = CLLocationManager()
        manager = m
        status = m.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .otherNavigation        // în autobuz / pe jos, nu șofer (fără „snap” pe drumuri)
        manager.headingFilter = 5
        reducedAccuracy = m.accuracyAuthorization == .reducedAccuracy
    }

    var denied: Bool { status == .denied || status == .restricted }
    var authorized: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }

    /// Economie: harta cere GPS doar 30 s după „locația mea”; „Aproape” se actualizează abia după 100 m.
    @ObservationIgnored var economy = false { didSet { if economy != oldValue { apply() } } }

    /// „Aproape” e pe ecran.
    func start() { nearby = true; askIfNeeded(); apply() }
    func stop() { nearby = false; apply() }
    /// Harta e pe ecran (și aplicația activă).
    func setMap(visible: Bool) { guard visible != mapVisible else { return }; mapVisible = visible; apply() }
    /// Butonul „locația mea”: cere permisiunea dacă n-a fost cerută; în Economie pornește GPS-ul pentru 30 s.
    func locate() {
        askIfNeeded()
        if economy {
            preciseUntil = Date().addingTimeInterval(30)
            offTimer?.invalidate()
            offTimer = Timer.scheduledTimer(withTimeInterval: 30.5, repeats: false) { [weak self] _ in self?.apply() }
        }
        apply()
    }
    /// Aplicația iese din ecran: totul se oprește (GPS-ul nu rămâne pornit în fundal).
    func stopAll() { nearby = false; mapVisible = false; preciseUntil = nil; apply() }

    var need: Need {
        if mapVisible, !economy || (preciseUntil.map { $0 > Date() } ?? false) { return .precise }
        return nearby ? .coarse : .off
    }

    private func askIfNeeded() { if status == .notDetermined { manager.requestWhenInUseAuthorization() } }

    private func apply() {
        let cfg = Config(need: authorized ? need : .off, economy: economy)
        guard cfg != running else { return }
        running = cfg
        switch cfg.need {
        case .off:
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
            puck.clear()
        case .coarse:
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = economy ? 100 : 50
            manager.pausesLocationUpdatesAutomatically = true
            manager.stopUpdatingHeading()
            manager.startUpdatingLocation()
            puck.clear()
        case .precise:
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = kCLDistanceFilterNone
            manager.pausesLocationUpdatesAutomatically = false   // altfel iOS oprește GPS-ul cât stai în stație
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
            if manager.accuracyAuthorization == .reducedAccuracy, !askedFullAccuracy {
                askedFullAccuracy = true                            // o dată pe sesiune, doar pentru hartă
                manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "HartaPrecisa")
            }
        }
    }

    // MARK: CLLocationManagerDelegate
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        status = m.authorizationStatus
        reducedAccuracy = m.accuracyAuthorization == .reducedAccuracy
        running = nil
        apply()
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        let now = Date()
        filter.maxAccuracy = reducedAccuracy ? 5_000 : 1_000
        for l in locs {
            guard filter.accept(l, now: now) else { continue }
            if running?.need == .precise { puck.set(l, now: CACurrentMediaTime()) }
            if Self.shouldPublish(l, after: location) { location = l }
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) { puck.setCompass(h) }
    func locationManagerShouldDisplayHeadingCalibration(_ m: CLLocationManager) -> Bool { false }
    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    static func shouldPublish(_ l: CLLocation, after p: CLLocation?) -> Bool {
        guard let p else { return true }
        return l.distance(from: p) >= 15 || l.horizontalAccuracy < p.horizontalAccuracy - 20 || l.timestamp.timeIntervalSince(p.timestamp) >= 30
    }
}

/// Ce poziții de la iOS acceptăm (testat): iOS dă uneori poziții vechi din cache, salturi pe Wi-Fi / celulă după o
/// poziție GPS bună sau poziții „imposibile” – pe hartă ar sări punctul albastru de colo-colo.
struct LocationFilter {
    private(set) var last: CLLocation?
    /// Precizia maximă acceptată (m): 1 km; 5 km cu „Locație aproximativă”.
    var maxAccuracy: Double = 1_000

    mutating func accept(_ l: CLLocation, now: Date) -> Bool {
        guard l.horizontalAccuracy >= 0, l.horizontalAccuracy <= maxAccuracy else { return false }   // invalidă
        guard now.timeIntervalSince(l.timestamp) <= 15 else { return false }                         // veche (din cache)
        if let p = last {
            let dt = l.timestamp.timeIntervalSince(p.timestamp)
            guard dt > 0 else { return false }                                                       // nu e mai nouă
            // mult mai imprecisă decât una bună de acum câteva secunde: salt Wi-Fi / celulă
            if dt < 10, p.horizontalAccuracy <= 30, l.horizontalAccuracy > max(65, 3 * p.horizontalAccuracy) { return false }
            // deplasare imposibilă (> 60 m/s), dincolo de precizia celor două poziții
            let beyond = l.distance(from: p) - l.horizontalAccuracy - p.horizontalAccuracy
            if dt < 30, beyond > 60 * dt { return false }
        }
        last = l
        return true
    }
}

/// Punctul albastru desenat (ca la Uber / Apple Maps): ultima poziție bună, dusă „acum” cu viteza și cursul de la iOS
/// (cel mult 2 s), cu o alunecare de 0,5 s la fiecare poziție nouă – aceeași bază de timp ca autobuzele (now-casting).
/// Direcția: cursul când mergi (≥ 2 m/s – busola minte într-un autobuz sau într-o mașină), busola când stai.
final class UserPuck {
    struct State {
        let coordinate: CLLocationCoordinate2D
        let accuracy: Double            // m
        let heading: Double?            // grade (0 = nord)
        let headingAccuracy: Double?    // grade
        let fromCompass: Bool
    }
    private(set) var fix: CLLocation?
    private var fixAt: CFTimeInterval = 0
    private var from: CLLocationCoordinate2D?
    private var compass: (deg: Double, acc: Double)?

    func set(_ l: CLLocation, now: CFTimeInterval) {
        from = state(now)?.coordinate
        fix = l
        fixAt = now
    }
    func setCompass(_ h: CLHeading) {
        let deg = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        compass = h.headingAccuracy >= 0 ? (deg, h.headingAccuracy) : nil
    }
    func setCompass(degrees: Double, accuracy: Double) { compass = (degrees, accuracy) }
    func clear() { fix = nil; from = nil }

    /// Se mișcă punctul acum (alunecare sau mers)? Harta redesenează doar atunci.
    func animating(_ now: CFTimeInterval) -> Bool {
        guard let f = fix else { return false }
        return now - fixAt < 0.5 || (Self.moving(f) && now - fixAt < 2)
    }

    func state(_ now: CFTimeInterval) -> State? {
        guard let f = fix else { return nil }
        var c = f.coordinate
        if Self.moving(f) { c = Self.offset(c, meters: f.speed * min(2, max(0, now - fixAt)), bearing: f.course) }
        if let from, now - fixAt < 0.5 {
            let u = Self.easeOut((now - fixAt) / 0.5)
            c = CLLocationCoordinate2D(latitude: from.latitude + (c.latitude - from.latitude) * u,
                                       longitude: from.longitude + (c.longitude - from.longitude) * u)
        }
        if f.speed >= 2, f.course >= 0 {
            return State(coordinate: c, accuracy: f.horizontalAccuracy, heading: f.course,
                         headingAccuracy: f.courseAccuracy >= 0 ? f.courseAccuracy : 25, fromCompass: false)
        }
        return State(coordinate: c, accuracy: f.horizontalAccuracy, heading: compass?.deg, headingAccuracy: compass?.acc, fromCompass: compass != nil)
    }

    static func moving(_ f: CLLocation) -> Bool { f.speed >= 0.5 && f.course >= 0 && (f.courseAccuracy < 0 || f.courseAccuracy <= 45) }
    static func easeOut(_ x: Double) -> Double { let u = min(1, max(0, x)); return 1 - (1 - u) * (1 - u) }
    static func offset(_ c: CLLocationCoordinate2D, meters d: Double, bearing: Double) -> CLLocationCoordinate2D {
        let b = bearing * .pi / 180
        return CLLocationCoordinate2D(latitude: c.latitude + d * cos(b) / 111_320,
                                      longitude: c.longitude + d * sin(b) / (111_320 * cos(c.latitude * .pi / 180)))
    }
}
