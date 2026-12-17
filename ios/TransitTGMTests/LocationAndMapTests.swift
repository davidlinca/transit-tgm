import XCTest
import CoreLocation
@testable import TransitTGM

/// Geolocalizarea (12 dec): ce poziții acceptăm de la iOS (punctul albastru e acum cel nativ, al MapKit).
final class LocationFilterTests: XCTestCase {
    private let c0 = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)

    /// O poziție la `dNorth` m spre nord de c0.
    private func loc(_ dNorth: Double, acc: Double, t: Date, speed: Double = -1, course: Double = -1) -> CLLocation {
        CLLocation(coordinate: CLLocationCoordinate2D(latitude: c0.latitude + dNorth / 111_320, longitude: c0.longitude),
                   altitude: 0, horizontalAccuracy: acc, verticalAccuracy: -1,
                   course: course, courseAccuracy: course >= 0 ? 10 : -1,
                   speed: speed, speedAccuracy: speed >= 0 ? 1 : -1, timestamp: t)
    }

    func testRejectsInvalidImpreciseStaleAndOlder() {
        var f = LocationFilter()
        let now = Date()
        XCTAssertFalse(f.accept(loc(0, acc: -1, t: now), now: now))                            // invalidă
        XCTAssertFalse(f.accept(loc(0, acc: 2_000, t: now), now: now))                         // prea imprecisă
        XCTAssertFalse(f.accept(loc(0, acc: 10, t: now.addingTimeInterval(-60)), now: now))    // veche, din cache
        XCTAssertTrue(f.accept(loc(0, acc: 10, t: now), now: now))
        XCTAssertFalse(f.accept(loc(5, acc: 10, t: now.addingTimeInterval(-1)), now: now))     // mai veche decât ultima
    }

    func testRejectsWifiJumpAfterGoodGPS() {
        var f = LocationFilter()
        let now = Date()
        XCTAssertTrue(f.accept(loc(0, acc: 8, t: now), now: now))
        XCTAssertFalse(f.accept(loc(150, acc: 120, t: now.addingTimeInterval(2)), now: now.addingTimeInterval(2)))   // salt Wi-Fi
        XCTAssertTrue(f.accept(loc(12, acc: 9, t: now.addingTimeInterval(3)), now: now.addingTimeInterval(3)))       // GPS bun
    }

    func testRejectsImpossibleJumpButRecovers() {
        var f = LocationFilter()
        let now = Date()
        XCTAssertTrue(f.accept(loc(0, acc: 5, t: now), now: now))
        XCTAssertFalse(f.accept(loc(800, acc: 5, t: now.addingTimeInterval(5)), now: now.addingTimeInterval(5)))     // 160 m/s
        XCTAssertTrue(f.accept(loc(800, acc: 5, t: now.addingTimeInterval(40)), now: now.addingTimeInterval(40)))    // după 30 s, da
    }

    func testApproximateLocationIsAcceptedWhenChosen() {
        var f = LocationFilter()
        f.maxAccuracy = 5_000                                  // „Locație aproximativă” (iOS): ~1–3 km
        let now = Date()
        XCTAssertTrue(f.accept(loc(0, acc: 3_000, t: now), now: now))
    }

    func testPublishOnlyRealChanges() {
        let now = Date()
        let a = loc(0, acc: 10, t: now)
        XCTAssertTrue(LocationService.shouldPublish(a, after: nil))
        XCTAssertFalse(LocationService.shouldPublish(loc(5, acc: 10, t: now.addingTimeInterval(1)), after: a))      // 5 m: nu
        XCTAssertTrue(LocationService.shouldPublish(loc(20, acc: 10, t: now.addingTimeInterval(2)), after: a))      // 20 m
        XCTAssertTrue(LocationService.shouldPublish(loc(1, acc: 10, t: now.addingTimeInterval(31)), after: a))      // după 30 s
        XCTAssertTrue(LocationService.shouldPublish(loc(1, acc: 5, t: now.addingTimeInterval(1)), after: loc(0, acc: 50, t: now)))  // mult mai precisă
    }
}

/// Harta nouă (12 dec): unda rutei, poarta stațiilor, autobuzul plat.
final class MapV4Tests: XCTestCase {
    func testPulseWindowEntersTravelsAndLeaves() {
        let w0 = PulseController.window(phase: 0, length: 2_000)
        XCTAssertLessThanOrEqual(w0.to - w0.from, 0)                          // încă nu a intrat
        let w = PulseController.window(phase: 0.5, length: 2_000)
        XCTAssertEqual(w.to - w.from, 360, accuracy: 1e-9)                    // unda: 18% din drum
        XCTAssertGreaterThan(w.from, 0)
        XCTAssertLessThan(w.to, 2_000)
        let w1 = PulseController.window(phase: 1, length: 2_000)
        XCTAssertLessThanOrEqual(w1.to - w1.from, 0)                          // a ieșit după capăt
        var last = -Double.infinity
        for k in 0...20 {                                                     // merge mereu înainte
            let x = PulseController.window(phase: Double(k) / 20, length: 2_000)
            XCTAssertGreaterThanOrEqual(x.to, last - 1e-9)
            last = x.to
        }
        XCTAssertEqual(PulseController.window(phase: 0.5, length: 300).to - PulseController.window(phase: 0.5, length: 300).from, 80, accuracy: 1e-9)  // minim 80 m
    }

    func testNextStopIsStrictlyAhead() {
        let s = ShapeStore()
        s.add("X", RouteShape(lonLat: [[24.56, 46.54], [24.56, 46.55]]), stops: [500, 100, 900])
        XCTAssertEqual(s.nextStop("X", after: 0), 100)
        XCTAssertEqual(s.nextStop("X", after: 100), 500)                      // strict după
        XCTAssertEqual(s.nextStop("X", after: 899), 900)
        XCTAssertNil(s.nextStop("X", after: 900))
        XCTAssertNil(s.nextStop("Y", after: 0))
        XCTAssertTrue(s.hasStops("X"))
        XCTAssertFalse(s.hasStops("Y"))
    }

    /// Autobuzul de pe hartă: mic de departe, plin de aproape; numărul liniei doar de aproape.
    func testBusScaleFollowsZoom() {
        XCTAssertEqual(BusController.scale(atZoom: 10), 0.42, accuracy: 1e-9)
        XCTAssertEqual(BusController.scale(atZoom: 14), 0.75, accuracy: 1e-9)
        XCTAssertEqual(BusController.scale(atZoom: 15.75), 0.95, accuracy: 1e-9)
        XCTAssertEqual(BusController.scale(atZoom: 20), 1.15, accuracy: 1e-9)
        var last = 0.0
        for z in stride(from: 9.0, through: 21.0, by: 0.25) {               // crește lin, fără salturi
            let k = BusController.scale(atZoom: z)
            XCTAssertGreaterThanOrEqual(k, last - 1e-9)
            last = k
        }
        XCTAssertEqual(BusController.labelMinZoom, 14.5)
    }

    func testAutoCenterOnlyInCity() {
        XCTAssertTrue(CameraDirector.inCity(CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)))
        XCTAssertFalse(CameraDirector.inCity(CLLocationCoordinate2D(latitude: 46.77, longitude: 23.59)))   // Cluj
    }
}
