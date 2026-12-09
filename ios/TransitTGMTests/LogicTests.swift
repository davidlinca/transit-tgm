import XCTest
import CoreLocation
import UIKit
@testable import TransitTGM

// MARK: - Traseele
final class RouteShapeTests: XCTestCase {
    private let lat0 = 46.54, lon0 = 24.56
    /// L: 0,001° spre nord (~111 m), apoi 0,001° spre est (~76,6 m).
    private var shapeL: RouteShape { RouteShape(lonLat: [[lon0, lat0], [lon0, lat0 + 0.001], [lon0 + 0.001, lat0 + 0.001]]) }

    func testLengthAndBearings() {
        let s = shapeL
        let east = 0.001 * 111_320 * cos((lat0 + 0.001) * .pi / 180)   // kx e calculat la punctul din mijloc
        XCTAssertEqual(s.length, 111.32 + east, accuracy: 0.5)
        XCTAssertEqual(s.point(at: 10).1, 0, accuracy: 0.5)            // nord
        XCTAssertEqual(s.point(at: s.length - 5).1, 90, accuracy: 0.5) // est
        // capetele: valorile din afara traseului se opresc la capete
        XCTAssertEqual(s.point(at: -50).0.latitude, lat0, accuracy: 1e-9)
        XCTAssertEqual(s.point(at: 1e6).0.longitude, lon0 + 0.001, accuracy: 1e-9)
    }

    func testProjectFindsAlongAndDistance() throws {
        let s = shapeL
        let mid = CLLocationCoordinate2D(latitude: lat0 + 0.0005, longitude: lon0 + 10 / (111_320 * cos(lat0 * .pi / 180)))
        let pr = try XCTUnwrap(s.project(mid))
        XCTAssertEqual(pr.along, 55.66, accuracy: 0.5)
        XCTAssertEqual(pr.dist, 10, accuracy: 0.3)
    }

    func testSliceKeepsCornerAndEnds() {
        let s = shapeL
        let part = s.slice(from: 50, to: 150)
        XCTAssertEqual(part.count, 3)                                  // început, colțul, sfârșit
        XCTAssertEqual(part[1].latitude, lat0 + 0.001, accuracy: 1e-9)
        XCTAssertEqual(part[1].longitude, lon0, accuracy: 1e-9)
        XCTAssertEqual(s.slice(from: 150, to: 50).count, 2)            // invers → un punct (de două ori), fără crash
    }

    /// Traseu dus-întors pe aceeași stradă: întoarcerea e pe cealaltă parte (alt peron). Măsurat pe date (9 dec):
    /// nicio stație din Târgu Mureș nu e servită de două ori pe aceeași cursă, deci după ce autobuzul a trecut,
    /// răspunsul corect e „a trecut” (`from`), nu trecerea de la întoarcere.
    func testProjectAheadFirstPassThenPassed() throws {
        let s = RouteShape(lonLat: [[lon0, lat0], [lon0, lat0 + 0.002], [lon0, lat0]])   // 222 m dus, 222 m întors
        let stop = CLLocationCoordinate2D(latitude: lat0 + 50 / 111_320, longitude: lon0)
        XCTAssertEqual(try XCTUnwrap(s.projectAhead(stop, from: 0)), 50, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(s.projectAhead(stop, from: 100)), 100, accuracy: 0.01)
        let far = CLLocationCoordinate2D(latitude: lat0, longitude: lon0 + 0.01)                 // ~765 m lateral
        XCTAssertNil(s.projectAhead(far, from: 0))
    }

    /// O stradă paralelă la ~70 m nu „fură” stația rămasă în urmă.
    func testProjectAheadIgnoresParallelStreet() throws {
        let par = RouteShape(lonLat: [[lon0, lat0], [lon0, lat0 + 0.004], [lon0 + 0.0009, lat0 + 0.004], [lon0 + 0.0009, lat0]])
        let stop = CLLocationCoordinate2D(latitude: lat0 + 50 / 111_320, longitude: lon0)
        XCTAssertEqual(try XCTUnwrap(par.projectAhead(stop, from: 100)), 100, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(par.projectAhead(stop, from: 0)), 50, accuracy: 1)
    }
}

// MARK: - Textele sosirilor și datele de la server
final class TextTests: XCTestCase {
    private func dep(_ inSec: Double, _ source: String, bus: Int? = nil, now: Date) -> Departure {
        Departure(arrival_at: now.addingTimeInterval(inSec), source: source, vehicle_id: "1", trip_id: nil, bus_m: bus, delay_s: nil)
    }

    func testETAText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Catch.etaText(dep(40, "gps", bus: 20, now: now), now: now).big, "în stație")
        XCTAssertEqual(Catch.etaText(dep(50, "gps", bus: 120, now: now), now: now).big, "acum")
        let five = Catch.etaText(dep(300, "orar", now: now), now: now)
        XCTAssertEqual(five.big, "5"); XCTAssertEqual(five.small, "min")
        XCTAssertEqual(Catch.etaText(dep(10, "orar", now: now), now: now).big, "1")       // niciodată „0 min”
        XCTAssertEqual(Catch.etaText(dep(-30, "gps", bus: 400, now: now), now: now).big, "1") // în trecut, încă departe
        XCTAssertNil(Catch.etaText(dep(3600, "orar", now: now), now: now).small)          // > 45 min → ora
    }

    func testCatchStatus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Catch.status(dep(120, "gps", now: now), walk: 5, now: now), .missed)
        XCTAssertEqual(Catch.status(dep(6 * 60 + 30, "gps", now: now), walk: 5, now: now), .goNow)
        XCTAssertEqual(Catch.status(dep(10 * 60, "orar", now: now), walk: 3, now: now), .leaveIn(6))
        XCTAssertEqual(Catch.walkMinutes(0), 1)
        XCTAssertEqual(Catch.walkMinutes(320), 5)                       // 320 m × 1,25 / 80 m/min
    }

    func testParseDate() throws {
        let ref = Date(timeIntervalSince1970: 1_796_824_641)            // 2026-12-09 13:57:21 UTC
        let a = try XCTUnwrap(RealtimeClient.parseDate("2026-12-09 13:57:21.474367+00"))
        XCTAssertEqual(a.timeIntervalSince1970, ref.timeIntervalSince1970 + 0.474, accuracy: 0.002)
        XCTAssertEqual(try XCTUnwrap(RealtimeClient.parseDate("2026-12-09T13:57:21Z")), ref)
        XCTAssertEqual(try XCTUnwrap(RealtimeClient.parseDate("2026-12-09T15:57:21+02:00")), ref)
        XCTAssertNil(RealtimeClient.parseDate("nu e o dată"))
    }

    func testUpdatedText() {
        XCTAssertEqual(VehiclePanelContent.updatedText(age: 8), "actualizat acum 8 s")
        XCTAssertEqual(VehiclePanelContent.updatedText(age: 125), "actualizat acum 2 min")
        XCTAssertEqual(VehiclePanelContent.updatedText(age: .infinity), "actualizat acum 0 s")
        XCTAssertEqual(VehiclePanelContent.updatedText(age: .nan), "actualizat acum 0 s")
        XCTAssertEqual(VehiclePanelContent.updatedText(age: -3), "actualizat acum 0 s")
    }
}

// MARK: - Consumul
final class EnergyTests: XCTestCase {
    func testBusFPSOrderedAndBounded() {
        for z in stride(from: 10.0, through: 20.0, by: 0.5) {
            let e = EnergyMode.economy.busFPS(zoom: z), n = EnergyMode.normal.busFPS(zoom: z), f = EnergyMode.fluid.busFPS(zoom: z)
            XCTAssertLessThanOrEqual(e, 4)
            XCTAssertLessThanOrEqual(e, n)
            XCTAssertLessThanOrEqual(n, f)
            XCTAssertLessThanOrEqual(f, 60)
            XCTAssertGreaterThanOrEqual(e, 1)
        }
        XCTAssertEqual(EnergyMode.economy.refreshScale, 2)
        XCTAssertEqual(EnergyMode.normal.refreshScale, 1)
    }
}

// MARK: - Harta: apăsarea, camera, bugetul de imagini
final class MapLogicTests: XCTestCase {
    func testTapRule() {
        XCTAssertNil(MapTap.choose(stop: nil, bus: nil))
        XCTAssertEqual(MapTap.choose(stop: 20, bus: nil), .stop)
        XCTAssertEqual(MapTap.choose(stop: nil, bus: 30), .bus)
        XCTAssertEqual(MapTap.choose(stop: 25, bus: 15), .stop)    // stație aproape, autobuzul nu chiar sub deget
        XCTAssertEqual(MapTap.choose(stop: 25, bus: 8), .bus)      // ai apăsat chiar pe autobuz
        XCTAssertEqual(MapTap.choose(stop: 9, bus: 8), .stop)      // autobuz oprit în stație: pinul e deasupra → stația
        XCTAssertEqual(MapTap.choose(stop: 32, bus: 11), .stop)    // limitele regulii
        XCTAssertEqual(MapTap.choose(stop: 40, bus: 25), .stop)    // 40 − 20 = 20 < 25
        XCTAssertEqual(MapTap.choose(stop: 50, bus: 25), .bus)     // 50 − 20 = 30 > 25
        XCTAssertEqual(MapTap.choose(stop: 45, bus: 25), .stop)    // la egalitate câștigă stația (e fixă)
    }

    func testRefitRule() {
        let safe = CGRect(x: 0, y: 0, width: 300, height: 500)
        let inside = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 400)]
        XCTAssertEqual(CameraController.refit(screen: inside, safe: safe, zoom: 15, sinceLast: nil), .urgent)  // prima dată
        XCTAssertEqual(CameraController.refit(screen: inside, safe: safe, zoom: 15, sinceLast: 10), .none)     // stă pe loc
        XCTAssertEqual(CameraController.refit(screen: [CGPoint(x: 310, y: 10)] + inside, safe: safe, zoom: 15, sinceLast: 1), .urgent)
        let small = [CGPoint(x: 140, y: 240), CGPoint(x: 160, y: 260)]
        XCTAssertEqual(CameraController.refit(screen: small, safe: safe, zoom: 15, sinceLast: 5), .calm)       // apropiere lină
        XCTAssertEqual(CameraController.refit(screen: small, safe: safe, zoom: 15, sinceLast: 2), .none)       // nu prea des
        XCTAssertEqual(CameraController.refit(screen: small, safe: safe, zoom: 17, sinceLast: 5), .none)       // deja aproape
    }

    func testPOIFilterKeepsRiverNames() {
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("poi_r1"))
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("poi-level-2"))
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("label_poi"))
        XCTAssertFalse(TransitMapView.Coordinator.isPOI("water_name_point_label"))   // numele Mureșului rămâne
        XCTAssertFalse(TransitMapView.Coordinator.isPOI("place_point"))
    }

    func testEvictionOrder() {
        let use: [String: CFTimeInterval] = ["a": 0, "b": 10, "c": 50, "d": 55]
        XCTAssertEqual(MapEnv.evictionOrder(use, now: 60, keep: 2, idle: 30), ["a", "b"])
        XCTAssertEqual(MapEnv.evictionOrder(use, now: 60, keep: 3, idle: 30), ["a"])       // cele mai vechi întâi
        XCTAssertEqual(MapEnv.evictionOrder(use, now: 60, keep: 4, idle: 30), [])          // sub buget
        XCTAssertEqual(MapEnv.evictionOrder(use, now: 60, keep: 0, idle: 30), ["a", "b"])  // cele folosite rămân
        XCTAssertEqual(MapEnv.evictionOrder(use, now: 60, keep: 0, idle: 2), ["a", "b", "c", "d"])
    }
}

// MARK: - Macheta 3D
final class BusModelTests: XCTestCase {
    func testHeadingIndex() {
        func idx(_ b: Double) -> (Int, Double) { let r = BusSprite.bus3DIndex(b); return (r.index, r.residual) }
        XCTAssertEqual(idx(0).0, 0)
        XCTAssertEqual(idx(7.4).0, 0); XCTAssertEqual(idx(7.4).1, 7.4, accuracy: 1e-9)
        XCTAssertEqual(idx(7.6).0, 1); XCTAssertEqual(idx(7.6).1, -7.4, accuracy: 1e-9)
        XCTAssertEqual(idx(359).0, 0); XCTAssertEqual(idx(359).1, -1, accuracy: 1e-9)
        XCTAssertEqual(idx(-10).0, 23); XCTAssertEqual(idx(-10).1, 5, accuracy: 1e-9)
        XCTAssertEqual(idx(720 + 90).0, 6)
        for b in stride(from: -360.0, through: 720.0, by: 0.7) {
            let (i, r) = idx(b)
            XCTAssertTrue((0..<BusSprite.headings).contains(i))
            XCTAssertLessThanOrEqual(abs(r), 7.5 + 1e-9, "rotirea rămasă prea mare la \(b)")
        }
    }

    func testModelNameRoundTrip() throws {
        let n = BusSprite.bus3DName("#0057b8", 7)
        XCTAssertEqual(n, "b3-0057B8-7")
        let p = try XCTUnwrap(BusSprite.parseBus3DName(n))
        XCTAssertEqual(p.hex, "#0057B8"); XCTAssertEqual(p.index, 7)
        XCTAssertNil(BusSprite.parseBus3DName("bus-0057B8"))
        XCTAssertNil(BusSprite.parseBus3DName("b3-0057B8-24"))
        XCTAssertNil(BusSprite.parseBus3DName("badge-12-0057B8"))
    }

    /// Toate cele 24 de cadre (bază + mască) sunt în aplicație și se compun într-o imagine de 56 × 56 pt.
    func testRenderedModelInBundle() throws {
        XCTAssertTrue(BusSprite.has3DModel)
        for i in 0..<BusSprite.headings {
            let n = String(format: "%02d", i)
            XCTAssertNotNil(UIImage(named: "bus3d-base-\(n)"), "lipsește bus3d-base-\(n)")
            XCTAssertNotNil(UIImage(named: "bus3d-mask-\(n)"), "lipsește bus3d-mask-\(n)")
        }
        let img = try XCTUnwrap(BusSprite.bus3D(color: .systemBlue, index: 6))
        XCTAssertEqual(img.size.width, 56, accuracy: 0.5)
        XCTAssertEqual(img.size.height, 56, accuracy: 0.5)
    }

    func testFootprintCentredAndSized() {
        let c = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)
        let pts = BusSprite.footprint(c, bearing: 90, length: 12, width: 2.55, chamfer: 0.7)
        XCTAssertEqual(pts.count, 7)
        XCTAssertEqual(pts.first!.latitude, pts.last!.latitude, accuracy: 1e-12)   // poligon închis
        let mLon = 111_320 * cos(46.54 * .pi / 180)
        let xs = pts.map { ($0.longitude - c.longitude) * mLon }, ys = pts.map { ($0.latitude - c.latitude) * 111_320 }
        XCTAssertEqual(xs.max()! - xs.min()!, 12, accuracy: 0.01)                 // spre est: lungimea pe axa est
        XCTAssertEqual(ys.max()! - ys.min()!, 2.55, accuracy: 0.01)
    }
}

// MARK: - Stilurile hărții din aplicație
final class MapStyleTests: XCTestCase {
    func testBundledStylesAreValid() throws {
        for name in ["tgm-light", "tgm-dark"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "json"), "lipsește \(name).json")
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            XCTAssertEqual(json["version"] as? Int, 8)
            XCTAssertNil(json["sprite"], "fără sprite (pictogramele POI sunt scoase)")
            let layers = try XCTUnwrap(json["layers"] as? [[String: Any]])
            XCTAssertGreaterThan(layers.count, 20)
            XCTAssertEqual(Set(layers.compactMap { $0["id"] as? String }).count, layers.count, "id-uri de straturi duplicate")
            let sources = try XCTUnwrap(json["sources"] as? [String: Any])
            XCTAssertNotNil(sources["openmaptiles"], "clădirile 3D au nevoie de sursa openmaptiles")
        }
    }
}
