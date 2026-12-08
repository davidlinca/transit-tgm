import CoreLocation
import Observation

/// Locația utilizatorului – economă: doar „cât timp folosești aplicația”, precizie de ~100 m (ajunge pentru
/// stațiile din apropiere), actualizare doar după 50 m de mers; oprită în fundal. Locația rămâne pe telefon:
/// serverul primește doar coordonatele pentru căutarea stațiilor apropiate, fără să le păstreze.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private(set) var location: CLLocation?
    private(set) var status: CLAuthorizationStatus
    @ObservationIgnored private let manager: CLLocationManager

    override init() {
        let m = CLLocationManager()
        manager = m
        status = m.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 50
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = true
    }

    var denied: Bool { status == .denied || status == .restricted }

    /// Economie: actualizare abia după 100 m de mers (altfel 50 m).
    @ObservationIgnored var economy = false {
        didSet { if economy != oldValue { manager.distanceFilter = economy ? 100 : 50 } }
    }

    func start() {
        if status == .notDetermined { manager.requestWhenInUseAuthorization(); return }
        guard !denied else { return }
        manager.startUpdatingLocation()
    }

    func stop() { manager.stopUpdatingLocation() }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        status = m.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways { m.startUpdatingLocation() }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let l = locs.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 500 else { return }
        location = l
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}
}
