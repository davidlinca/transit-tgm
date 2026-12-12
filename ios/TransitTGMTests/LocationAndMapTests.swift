import XCTest
import CoreLocation
@testable import TransitTGM

/// Geolocalizarea nouă (12 dec): ce poziții acceptăm de la iOS și cum e desenat punctul albastru.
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

    // MARK: Punctul albastru
    func testPuckEstimatesPresentWhileMovingAtMost2s() throws {
        let p = UserPuck()
        let now = Date()
        p.set(loc(0, acc: 5, t: now, speed: 10, course: 0), now: 100)       // 10 m/s spre nord
        let s0 = try XCTUnwrap(p.state(100))
        XCTAssertEqual(s0.coordinate.latitude, c0.latitude, accuracy: 1e-7)
        let s1 = try XCTUnwrap(p.state(101))                                 // 1 s mai târziu: +10 m (estimat)
        XCTAssertEqual((s1.coordinate.latitude - c0.latitude) * 111_320, 10, accuracy: 0.1)
        let s5 = try XCTUnwrap(p.state(105))                                 // estimarea se oprește după 2 s
        XCTAssertEqual((s5.coordinate.latitude - c0.latitude) * 111_320, 20, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(s1.heading), 0, accuracy: 1e-9)         // în mers: cursul
        XCTAssertFalse(s1.fromCompass)
        XCTAssertTrue(p.animating(101))
        XCTAssertFalse(p.animating(103))
    }

    func testPuckGlidesToNewFixInsteadOfJumping() throws {
        let p = UserPuck()
        let now = Date()
        p.set(loc(0, acc: 5, t: now), now: 100)                              // stă pe loc
        p.set(loc(20, acc: 5, t: now.addingTimeInterval(1)), now: 101)       // poziție nouă, 20 m la nord
        let m = (try XCTUnwrap(p.state(101.25)).coordinate.latitude - c0.latitude) * 111_320
        XCTAssertGreaterThan(m, 5)                                           // alunecă (ease-out: ~15 m)…
        XCTAssertLessThan(m, 20)                                             // …nu sare
        XCTAssertEqual((try XCTUnwrap(p.state(101.6)).coordinate.latitude - c0.latitude) * 111_320, 20, accuracy: 0.01)
    }

    func testCompassWhenStandingCourseWhenMoving() throws {
        let p = UserPuck()
        let now = Date()
        p.setCompass(degrees: 90, accuracy: 15)
        p.set(loc(0, acc: 5, t: now, speed: 0.2, course: 10), now: 100)      // aproape pe loc: busola
        let s = try XCTUnwrap(p.state(100))
        XCTAssertEqual(try XCTUnwrap(s.heading), 90, accuracy: 1e-9)
        XCTAssertTrue(s.fromCompass)
        p.set(loc(5, acc: 5, t: now.addingTimeInterval(1), speed: 5, course: 10), now: 101)   // în mers: cursul
        let m = try XCTUnwrap(p.state(102))
        XCTAssertEqual(try XCTUnwrap(m.heading), 10, accuracy: 1e-9)
        XCTAssertFalse(m.fromCompass)
        p.clear()
        XCTAssertNil(p.state(103))
    }
}

/// Harta nouă (12 dec): unda rutei, poarta stațiilor, autobuzul plat.
final class MapV4Tests: XCTestCase {
    func testPulseWindowEntersTravelsAndLeaves() {
        let w0 = RoutePulse.window(phase: 0, length: 2_000)
        XCTAssertLessThanOrEqual(w0.to - w0.from, 0)                          // încă nu a intrat
        let w = RoutePulse.window(phase: 0.5, length: 2_000)
        XCTAssertEqual(w.to - w.from, 360, accuracy: 1e-9)                    // unda: 18% din drum
        XCTAssertGreaterThan(w.from, 0)
        XCTAssertLessThan(w.to, 2_000)
        let w1 = RoutePulse.window(phase: 1, length: 2_000)
        XCTAssertLessThanOrEqual(w1.to - w1.from, 0)                          // a ieșit după capăt
        var last = -Double.infinity
        for k in 0...20 {                                                     // merge mereu înainte
            let x = RoutePulse.window(phase: Double(k) / 20, length: 2_000)
            XCTAssertGreaterThanOrEqual(x.to, last - 1e-9)
            last = x.to
        }
        XCTAssertEqual(RoutePulse.window(phase: 0.5, length: 300).to - RoutePulse.window(phase: 0.5, length: 300).from, 80, accuracy: 1e-9)  // minim 80 m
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

    func testFlatBusScaleAndImages() {
        XCTAssertEqual(BusLayer.flatScale(atZoom: 10), 0.42, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.flatScale(atZoom: 14), 0.75, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.flatScale(atZoom: 15.75), 0.95, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.flatScale(atZoom: 20), 1.15, accuracy: 1e-9)
        XCTAssertEqual(BusSprite.flat(color: .systemRed).size, BusSprite.flatSize)
        XCTAssertGreaterThan(BusSprite.flatLabel("10B", text: .white).size.width, BusSprite.flatLabel("2", text: .white).size.width)
        XCTAssertNotEqual(BusSprite.flatName("#F60043"), BusSprite.flatName("#2064FA"))
    }

    func testAutoCenterOnlyInCity() {
        XCTAssertTrue(CameraController.inCity(CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)))
        XCTAssertFalse(CameraController.inCity(CLLocationCoordinate2D(latitude: 46.77, longitude: 23.59)))   // Cluj
    }

    func testAccuracyCircleHasRealRadius() {
        let c = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)
        let pts = UserLayer.circlePoints(c, radius: 50)
        XCTAssertEqual(pts.count, 49)
        XCTAssertEqual((pts[0].latitude - c.latitude) * 111_320, 50, accuracy: 0.01)          // primul punct: spre nord
        let east = pts[12]                                                                      // un sfert de cerc: spre est
        XCTAssertEqual((east.longitude - c.longitude) * 111_320 * cos(c.latitude * .pi / 180), 50, accuracy: 0.01)
    }
}
