import XCTest
import CoreLocation
@testable import TransitTGM

/// Mișcarea autobuzelor: un traseu drept spre nord (Târgu Mureș), autobuz la 5 m/s, poziții la 10 s.
/// v4 (12 dec): autobuzul e desenat unde e ACUM (estimare din ultima poziție), nu cu 8–22 s în urmă.
/// Valorile așteptate au fost calculate cu un port Python al motorului (aceleași formule).
final class MotionTests: XCTestCase {
    private let lat0 = 46.54, lon0 = 24.56
    /// 2 km spre nord, un punct la ~111 m.
    private func northShape() -> RouteShape {
        RouteShape(lonLat: (0...20).map { [lon0, lat0 + Double($0) * 0.001] })
    }
    private func coord(along m: Double) -> (lat: Double, lon: Double) { (lat0 + m / 111_320, lon0) }

    private func engine(stops: [Double]? = nil) -> MotionEngine {
        let store = ShapeStore()
        store.add("S", northShape(), stops: stops)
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

    func testSnapsToEstimatedPresentAfterResync() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))          // prima dată: direct la locul estimat ACUM
        let a = try XCTUnwrap(e.along("B1", now: now + 1))
        XCTAssertEqual(a.shapeID, "S")
        // ultima poziție (300 m) e de acum 5 s, la 5 m/s: 300 + 0,9 × 5 m/s × ~4,6 s (frânare prudentă: stațiile
        // traseului de test nu sunt cunoscute) ≈ 320,7 m – nu 300 m, unde era autobuzul acum 5 s
        XCTAssertEqual(a.along, 320.7, accuracy: 3)
        let p = try XCTUnwrap(e.pose("B1", now: now + 1))
        XCTAssertEqual(p.coordinate.latitude, coord(along: a.along).lat, accuracy: 0.00003)
        XCTAssertEqual(try XCTUnwrap(p.bearing), 0, accuracy: 1)   // spre nord
    }

    /// David în oraș (11 dec): autobuzul era în fața lui, iar pe hartă apărea cu ~200 m în urmă. Acum e desenat
    /// înaintea ultimei poziții GPS, cât a mers de atunci.
    func testDrawnAheadOfLastGPSWhileMoving() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        for s in 0...5 { e.tick(now: Date(timeIntervalSince1970: now + Double(s))) }
        let a = try XCTUnwrap(e.along("B1", now: now + 5.5)).along
        XCTAssertGreaterThan(a, 325)                             // port Python: 339,7 m
        XCTAssertLessThan(a, 360)
        XCTAssertEqual(try XCTUnwrap(e.lead("B1", now: now + 5.5)), a - 300, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(e.dataAge("B1", now: now + 5.5)), 10.5, accuracy: 0.01)
    }

    /// Poarta: autobuzul nu e desenat trecut de următoarea stație până nu o confirmă o poziție GPS; spre ea frânează
    /// lin (fără smucituri) și oprește exact la stație.
    func testNeverDrawnPastNextUnconfirmedStop() throws {
        let e = engine(stops: [330, 1200]), now = 1_800_000_000.0
        feed(e, now: now)
        var maxA = -Double.infinity, prevSpeed: Double?
        for s in 0...60 {
            let t = now + Double(s)
            e.tick(now: Date(timeIntervalSince1970: t))
            for f in stride(from: 0.0, through: 1.0, by: 0.25) { maxA = max(maxA, try XCTUnwrap(e.along("B1", now: t + f)).along) }
            let v = e.speed("B1") / 1.05
            if let pv = prevSpeed { XCTAssertLessThanOrEqual(abs(v - pv), 5.5, "smucitură la t+\(s)s") }
            prevSpeed = v
        }
        XCTAssertLessThanOrEqual(maxA, 330 + 0.01)              // niciodată dincolo de stație
        XCTAssertEqual(try XCTUnwrap(e.along("B1", now: now + 61)).along, 330, accuracy: 0.5)   // a ajuns și așteaptă

        // o poziție GPS dincolo de stație o confirmă: poarta trece la stația următoare și autobuzul merge mai departe
        let c = coord(along: 345)
        e.update(id: "B1", lat: c.lat, lon: c.lon, shapeID: "S", gpsTime: Date(timeIntervalSince1970: now + 40),
                 receivedAt: Date(timeIntervalSince1970: now + 61))
        for s in 61...80 { e.tick(now: Date(timeIntervalSince1970: now + Double(s))) }
        XCTAssertGreaterThan(try XCTUnwrap(e.along("B1", now: now + 81)).along, 340)
    }

    /// Fără poziții noi, estimarea se oprește după orizont (30 s): autobuzul rămâne pe loc, nu „pleacă” pe ghicite.
    func testEstimateStopsAfterHorizon() throws {
        let e = engine(stops: [2000]), now = 1_800_000_000.0
        feed(e, now: now)
        for s in 0...120 { e.tick(now: Date(timeIntervalSince1970: now + Double(s))) }
        let a100 = try XCTUnwrap(e.along("B1", now: now + 100.5)).along
        let a120 = try XCTUnwrap(e.along("B1", now: now + 120.5)).along
        XCTAssertEqual(a100, a120, accuracy: 0.5)
        let limit: Double = 300 + 15 + 0.9 * 5 * 30 + 1                // port Python: 436,1 m
        XCTAssertLessThanOrEqual(a120, limit)
    }

    func testBrakeIntoStopIsExactAndMonotone() {
        // 10 m/s, stația la 100 m: merge, frânează cu 1,5 m/s² și oprește exact la 100 m
        var last = 0.0
        for k in 0...400 {
            let p = MotionEngine.brakeInto(stop: 100, from: 0, speed: 10, dt: Double(k) * 0.05, brake: 1.5)
            XCTAssertGreaterThanOrEqual(p, last - 1e-9)
            XCTAssertLessThanOrEqual(p, 100 + 1e-9)
            last = p
        }
        XCTAssertEqual(last, 100, accuracy: 1e-6)
        XCTAssertEqual(MotionEngine.brakeInto(stop: 100, from: 0, speed: 10, dt: 2, brake: 1.5), 20, accuracy: 1e-9)  // încă în mers
        XCTAssertEqual(MotionEngine.brakeInto(stop: 5, from: 0, speed: 10, dt: 3, brake: 1.5), 5, accuracy: 1e-9)    // prea aproape: frânează mai tare
        XCTAssertEqual(MotionEngine.brakeInto(stop: 100, from: 120, speed: 10, dt: 3, brake: 1.5), 100, accuracy: 1e-9) // deja la poartă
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
        // fără poziții noi: estimare cel mult 30 s, cu frânare prudentă (stații necunoscute) – port Python: 385,6 m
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
        let e = engine(), ref = engine(), now = 1_800_000_000.0
        feed(e, now: now); feed(ref, now: now)
        let c = coord(along: 300)
        // aceeași poziție primită din nou (push + listă completă) nu schimbă nimic
        e.update(id: "B1", lat: c.lat, lon: c.lon, shapeID: "S", gpsTime: Date(timeIntervalSince1970: now - 5),
                 receivedAt: Date(timeIntervalSince1970: now))
        e.tick(now: Date(timeIntervalSince1970: now)); ref.tick(now: Date(timeIntervalSince1970: now))
        XCTAssertEqual(try XCTUnwrap(e.along("B1", now: now + 1)).along, try XCTUnwrap(ref.along("B1", now: now + 1)).along, accuracy: 1e-9)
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

    /// Sursa de poziții îngheață ~1,5 min (de ~2 ori pe oră), apoi poziția reală e mult mai înainte: autobuzul
    /// recuperează cu viteză de autobuz (≤ 18 m/s sau 1,6 × viteza lui), nu sare sute de metri într-o secundă.
    func testCatchUpAfterFeedStallIsCapped() throws {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)                                        // 0…300 m, 5 m/s, ultima acum 5 s
        e.tick(now: Date(timeIntervalSince1970: now))
        for s in 1...85 { e.tick(now: Date(timeIntervalSince1970: now + Double(s))) }   // nu vine nimic
        let c = coord(along: 900)                                // revine: autobuzul era deja la 900 m
        e.update(id: "B1", lat: c.lat, lon: c.lon, shapeID: "S", gpsTime: Date(timeIntervalSince1970: now + 83),
                 receivedAt: Date(timeIntervalSince1970: now + 85.5))
        var last = try XCTUnwrap(e.along("B1", now: now + 86)).along
        for s in 86...130 {
            let t = now + Double(s)
            e.tick(now: Date(timeIntervalSince1970: t))
            // poziția desenată chiar înainte de tick-ul următor (capătul planificat al secundei nu se mai desenează)
            let a = try XCTUnwrap(e.along("B1", now: t + 1.0)).along
            XCTAssertLessThanOrEqual(a - last, 1.6 * 20 + 0.5, "salt la t+\(s)s")   // niciodată sute de metri deodată
            XCTAssertGreaterThanOrEqual(a, last - 1e-6)                                  // și niciodată înapoi
            last = a
        }
        XCTAssertGreaterThan(last, 850)                          // dar ajunge din urmă
    }

    /// Ritmul de desenare citește viteza din secunda asta – și în cele câteva ms dintre două tick-uri (altfel
    /// toate autobuzele păreau oprite și harta trecea pe 1 cadru/s).
    func testSpeedSurvivesEndOfKeyframe() {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        for s in 0...12 { e.tick(now: Date(timeIntervalSince1970: now + Double(s))) }   // după pornire, în mers (5 m/s)
        XCTAssertTrue(e.isMoving("B1", now: now + 12.5))
        XCTAssertGreaterThan(e.speed("B1"), 1)
        XCTAssertFalse(e.isMoving("B1", now: now + 14))          // secunda s-a terminat (tick-ul întârzie)…
        XCTAssertGreaterThan(e.speed("B1"), 1)                   // …dar viteza rămâne până la următorul tick
    }

    func testIsMovingOnlyWhileTravelling() {
        let e = engine(), now = 1_800_000_000.0
        feed(e, now: now)
        e.tick(now: Date(timeIntervalSince1970: now))           // snap: a0 == a1 → stă
        XCTAssertFalse(e.isMoving("B1", now: now + 0.5))
    }
}
