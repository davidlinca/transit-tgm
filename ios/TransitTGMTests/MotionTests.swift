import XCTest
import CoreLocation
@testable import TransitTGM

/// Mișcarea autobuzelor: un traseu drept spre nord (Târgu Mureș), autobuz la 5 m/s, poziții la 10 s.
final class MotionTests: XCTestCase {
    private let lat0 = 46.54, lon0 = 24.56
    /// 2 km spre nord, un punct la ~111 m.
    private func northShape() -> RouteShape {
        RouteShape(lonLat: (0...20).map { [lon0, lat0 + Double($0) * 0.001] })
    }
    private func coord(along m: Double) -> (lat: Double, lon: Double) { (lat0 + m / 111_320, lon0) }

    private func engine() -> MotionEngine {
        let store = ShapeStore()
        store.add("S", northShape())
        return MotionEngine(shapes: store)
    }

    /// 7 poziții (0…300 m), ultima acum 5 s.
    private func feed(_ e: MotionEngine, now: TimeInterval, id: String = "B1", shape: String? = "S") {
        for k in 0...6 {
            let t = now - 5 - Double(6 - k) * 10
            let c = coord(along: Double(k) * 50)
            e.update(id: id, lat: c.lat, lon: c.lon, shapeID: shape, gpsTime: Date(timeIntervalSince1970: t),
                     receivedAt: Date(timeIntervalSince1970: t + 2))
        }
    }

    func testSnapsToLastRealPositionAfterResync() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))          // prima dată: direct la ultima poziție reală
        let a = try XCTUnwrap(e.along("B1", now: now + 1))
        XCTAssertEqual(a.shapeID, "S")
        XCTAssertEqual(a.along, 300, accuracy: 2)
        let p = try XCTUnwrap(e.pose("B1", now: now + 1))
        XCTAssertEqual(p.coordinate.latitude, coord(along: 300).lat, accuracy: 0.00003)
        XCTAssertEqual(try XCTUnwrap(p.bearing), 0, accuracy: 1)   // spre nord
    }

    func testNeverMovesBackwardAndBrakesWithinLimit() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))
        var last = -Double.infinity
        for s in 1...90 {                                        // 90 s fără poziție nouă
            let t = now + Double(s)
            e.tick(now: Date(timeIntervalSince1970: t))
            for f in stride(from: 0.0, through: 1.0, by: 0.25) {
                let a = try XCTUnwrap(e.along("B1", now: t + f)).along
                XCTAssertGreaterThanOrEqual(a, last - 1e-6, "înapoi la t+\(s)s")
                last = a
            }
        }
        // fără poziții noi: cel mult 150 m de frânare peste ultima poziție (300 m)
        XCTAssertLessThanOrEqual(last, 300 + 150 + 1)
        XCTAssertGreaterThan(last, 300)                          // dar a continuat cu viteza lui
    }

    func testGPSNoiseBackwardKeepsBusInPlace() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        let back = coord(along: 280)                             // 20 m „înapoi” (zgomot GPS)
        e.update(id: "B1", lat: back.lat, lon: back.lon, shapeID: "S", gpsTime: Date(timeIntervalSince1970: now - 1),
                 receivedAt: Date(timeIntervalSince1970: now))
        e.resync()
        e.tick(now: Date(timeIntervalSince1970: now))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(e.along("B1", now: now + 1)).along, 299)
    }

    func testDuplicatePositionIgnored() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        let c = coord(along: 300)
        // aceeași poziție primită din nou (push + listă completă) nu strică nimic
        e.update(id: "B1", lat: c.lat, lon: c.lon, shapeID: "S", gpsTime: Date(timeIntervalSince1970: now - 5),
                 receivedAt: Date(timeIntervalSince1970: now))
        e.tick(now: Date(timeIntervalSince1970: now))
        XCTAssertEqual(try XCTUnwrap(e.along("B1", now: now + 1)).along, 300, accuracy: 2)
    }

    func testOffRouteFallsBackToStraightLine() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now, id: "G", shape: nil)                   // garaj / ocol: fără traseu
        e.tick(now: Date(timeIntervalSince1970: now))
        XCTAssertNil(e.along("G", now: now + 1))
        let p = try XCTUnwrap(e.pose("G", now: now + 1))
        XCTAssertEqual(p.coordinate.latitude, coord(along: 300).lat, accuracy: 0.00003)
    }

    func testUnknownShapeIsTreatedAsOffRoute() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now, id: "X", shape: "NU-EXISTA")
        e.tick(now: Date(timeIntervalSince1970: now))
        XCTAssertNil(e.along("X", now: now + 1))
        XCTAssertNotNil(e.pose("X", now: now + 1))
    }

    func testRemove() {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))
        e.remove(id: "B1")
        e.tick(now: Date(timeIntervalSince1970: now + 1))
        XCTAssertNil(e.pose("B1", now: now + 2))
    }

    func testIsMovingOnlyWhileTravelling() {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))           // snap: a0 == a1 → stă
        XCTAssertFalse(e.isMoving("B1", now: now + 0.5))
    }
}
