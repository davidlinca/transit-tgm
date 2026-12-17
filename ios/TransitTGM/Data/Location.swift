import CoreLocation
import Observation

/// Locația utilizatorului pentru stațiile din jur („Aproape”, foaia de jos). Locația rămâne pe telefon: serverul
/// primește doar coordonatele pentru căutarea stațiilor apropiate, fără să le păstreze.
///
/// 17 dec (harta nativă): punctul albastru de pe hartă e al MapKit (GPS precis cât e harta pe ecran, oprit în fundal,
/// cu netezirea Apple); aici rămâne doar precizia de ~100 m, suficientă pentru „ce stații am lângă mine”.
///
/// | Cine cere   | Precizie                | Actualizare                 |
/// |-------------|-------------------------|-----------------------------|
/// | „Aproape”   | ~100 m (Wi-Fi / celulă) | după 50 m (Economie 100 m)  |
/// | fundal      | oprită                  | –                           |
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    /// Ultima poziție bună (filtrată). Se publică doar la schimbări reale (≥ 15 m, precizie mult mai bună sau după
    /// 30 s), ca foaia să nu se redeseneze la fiecare secundă.
    private(set) var location: CLLocation?
    private(set) var status: CLAuthorizationStatus
    /// Utilizatorul a ales „Locație aproximativă” (iOS 14+): pe hartă cerem precizie completă temporar, o dată.
    private(set) var reducedAccuracy = false
    @ObservationIgnored private let manager: CLLocationManager
    @ObservationIgnored private var filter = LocationFilter()
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var running: Bool?
    @ObservationIgnored private var askedFullAccuracy = false

    override init() {
        let m = CLLocationManager()
        manager = m
        status = m.authorizationStatus
        super.init()
        manager.delegate = self
        manager.activityType = .otherNavigation        // în autobuz / pe jos, nu șofer (fără „snap” pe drumuri)
        manager.pausesLocationUpdatesAutomatically = true
        reducedAccuracy = m.accuracyAuthorization == .reducedAccuracy
    }

    var denied: Bool { status == .denied || status == .restricted }
    var authorized: Bool { status == .authorizedWhenInUse || status == .authorizedAlways }

    /// Economie: „Aproape” se actualizează abia după 100 m.
    @ObservationIgnored var economy = false { didSet { if economy != oldValue { running = nil; apply() } } }

    /// Aplicația e pe ecran.
    func start() { wanted = true; askIfNeeded(); apply() }
    /// Aplicația iese din ecran: totul se oprește (GPS-ul nu rămâne pornit în fundal).
    func stopAll() { wanted = false; apply() }

    /// Harta vrea să te arate exact (butonul „locația mea”): cu „Locație aproximativă”, cerem o dată precizia completă.
    func requestPreciseOnce() {
        askIfNeeded()
        guard authorized, manager.accuracyAuthorization == .reducedAccuracy, !askedFullAccuracy else { return }
        askedFullAccuracy = true
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "HartaPrecisa")
    }

    private func askIfNeeded() { if status == .notDetermined { manager.requestWhenInUseAuthorization() } }

    private func apply() {
        let on = wanted && authorized
        guard on != running else { return }
        running = on
        if on {
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = economy ? 100 : 50
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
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
            if Self.shouldPublish(l, after: location) { location = l }
        }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    static func shouldPublish(_ l: CLLocation, after p: CLLocation?) -> Bool {
        guard let p else { return true }
        return l.distance(from: p) >= 15 || l.horizontalAccuracy < p.horizontalAccuracy - 20 || l.timestamp.timeIntervalSince(p.timestamp) >= 30
    }
}

/// Ce poziții de la iOS acceptăm (testat): iOS dă uneori poziții vechi din cache, salturi pe Wi-Fi / celulă după o
/// poziție GPS bună sau poziții „imposibile”.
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
