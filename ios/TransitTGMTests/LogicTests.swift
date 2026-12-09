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

// MARK: - Ritmul de desenare (după viteza reală pe ecran)
final class FrameRateTests: XCTestCase {
    private func fps(_ v: Double, _ mpp: Double, _ m: EnergyMode = .normal, anim: Bool = false, cam: Bool = false,
                     covered: Bool = false, close3D: Bool = false) -> Float {
        FrameRate.buses(maxSpeed: v, metersPerPoint: mpp, mode: m, animating: anim, cameraMoving: cam, covered: covered, threeDClose: close3D)
    }

    func testFollowsOnScreenSpeed() {
        XCTAssertEqual(fps(12, 13.2), 1)            // zoom ~12: tot orașul, pași sub 1 pt la 1/s
        XCTAssertEqual(fps(12, 3.29), 4)            // zoom ~14
        XCTAssertEqual(fps(12, 0.82), 15)           // zoom ~16
        XCTAssertEqual(fps(12, 0.41), 20)           // zoom ~17: limita Normal
        XCTAssertEqual(fps(0, 0.41), 1)             // toate autobuzele din ecran stau
    }

    func testModes() {
        XCTAssertEqual(fps(12, 0.41, .economy), 4)
        XCTAssertEqual(fps(12, 3.29, .economy), 2)  // pași de 2 pt
        XCTAssertEqual(fps(12, 0.41, .fluid), 59)   // pași de 0,5 pt
        XCTAssertEqual(fps(30, 0.41, .fluid), 60)
        for m in EnergyMode.allCases {               // ordinea: Economie ≤ Normal ≤ Fluid, mereu ≥ 1
            for mpp in [13.2, 3.29, 0.82, 0.41] {
                let e = fps(10, mpp, .economy), n = fps(10, mpp, .normal), f = fps(10, mpp, .fluid)
                XCTAssertLessThanOrEqual(e, n); XCTAssertLessThanOrEqual(n, f); XCTAssertGreaterThanOrEqual(fps(10, mpp, m), 1)
            }
        }
        XCTAssertEqual(EnergyMode.economy.refreshScale, 2)
    }

    func testSmoothingCameraCoveredAnd3D() {
        XCTAssertEqual(fps(0, 13.2, anim: true), 10)                 // rotire / ocolire în curs
        XCTAssertEqual(fps(0, 13.2, cam: true), 10)                  // harta se mișcă: autobuzele noi intră în ecran
        XCTAssertEqual(fps(12, 0.41, covered: true), 2)              // panou mare / foi peste hartă
        XCTAssertEqual(fps(12, 0.41, close3D: true), 10)             // macheta ridicată costă mai mult
        XCTAssertEqual(fps(.infinity, 0.41), 1)                      // date stricate → minimul, nu un crash
    }
}

// MARK: - Autobuzele nu se suprapun și arată cum stau de fapt (coadă, depășire, sens opus, intersecție)
final class DeclutterTests: XCTestCase {
    private let L = 33.0, W = 12.0          // macheta la zoom 16, în metri
    private func bus(_ id: String, _ x: Double, _ y: Double, _ h: Double, sel: Bool = false) -> Declutter.Bus {
        .init(id: id, x: x, y: y, heading: h, selected: sel)
    }
    private func once(_ b: [Declutter.Bus]) -> [String: Declutter.Out] { Declutter.solveOnce(b, length: L, width: W) }

    /// Unul în spatele altuia → rămân în linie (cel din spate se trage înapoi), NU alături.
    func testQueueStaysInLine() {
        let o = once([bus("A", 0, 0, 0), bus("B", 0, -15, 0)])
        XCTAssertEqual(o["A"]?.push ?? 0, 0, accuracy: 1e-9)                    // cel din față rămâne pe loc
        XCTAssertEqual(o["B"]?.push ?? 0, 0.92 * L - 15, accuracy: 1e-6)         // „bară la bară”
        XCTAssertEqual(o["A"]?.lateral ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["B"]?.lateral ?? 0, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(o["A"]?.z ?? 0, o["B"]?.z ?? 0)                    // cel din față deasupra
    }

    func testThreeInQueueAndCap() {
        let o = once([bus("a", 0, 0, 0), bus("b", 0, -10, 0), bus("c", 0, -20, 0)])
        XCTAssertEqual(o["b"]?.push ?? 0, 0.92 * L - 10, accuracy: 1e-6)
        XCTAssertEqual(o["c"]?.push ?? 0, 2 * 0.92 * L - 20, accuracy: 1e-6)
        let many = once((0..<6).map { bus("\($0)", 0, -Double($0) * 2, 0) })
        XCTAssertTrue(many.values.allSatisfy { $0.push <= 1.5 * L + 1e-9 })      // niciodată mai mult de 1,5 lungimi
    }

    /// Autobuzul ales rămâne exact unde e; cel din fața lui se mută puțin înainte.
    func testSelectedBusNeverMoves() {
        let o = once([bus("A", 0, 0, 0), bus("B", 0, -15, 0, sel: true)])
        XCTAssertEqual(o["B"]?.push ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["B"]?.lateral ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["A"]?.push ?? 0, -(0.92 * L - 15), accuracy: 1e-6)
    }

    func testOppositeDirectionsKeepRight() {
        let o = once([bus("a", 0, 0, 0), bus("b", 0, 10, 180)])
        XCTAssertEqual(o["a"]?.lateral ?? 0, W * 0.55, accuracy: 0.01)
        XCTAssertEqual(o["b"]?.lateral ?? 0, W * 0.55, accuracy: 0.01)
        XCTAssertEqual(o["a"]?.push ?? 0, 0, accuracy: 1e-9)
    }

    /// Chiar alături (benzi, străzi paralele) → rămân alături, în aceeași ordine.
    func testSideBySideStaysSideBySide() {
        let o = once([bus("A", 0, 0, 0), bus("B", 8, 3, 0)])
        XCTAssertLessThan(o["A"]?.lateral ?? 0, 0)
        XCTAssertGreaterThan(o["B"]?.lateral ?? 0, 0)
        XCTAssertEqual((o["B"]?.lateral ?? 0) - (o["A"]?.lateral ?? 0) + 8, W * 1.1, accuracy: 1e-6)
        XCTAssertEqual(o["B"]?.push ?? 0, 0, accuracy: 1e-9)
    }

    /// Depășire: stă la coadă până ajunge la nivelul celuilalt, apoi trece pe stânga; după ce se despart, revin.
    func testOvertakeQueuesThenPassesOnTheLeft() {
        let d = Declutter()
        var o = d.solve([bus("A", 0, 0, 0), bus("B", 0, -20, 0)], length: L, width: W, now: 0)
        XCTAssertEqual(d.mode("A", "B"), .queue)
        XCTAssertGreaterThan(o["B"]?.push ?? 0, 0)
        o = d.solve([bus("A", 0, 0, 0), bus("B", 0, -3, 0)], length: L, width: W, now: 1)
        XCTAssertEqual(d.mode("A", "B"), .passing)
        XCTAssertEqual(o["B"]?.push ?? 0, 0, accuracy: 1e-9)
        XCTAssertLessThan(o["B"]?.lateral ?? 0, 0)                                // pe stânga
        XCTAssertLessThan(abs(o["A"]?.lateral ?? 0), abs(o["B"]?.lateral ?? 0))  // se mută mai ales cel care depășește
        o = d.solve([bus("A", 0, 0, 0), bus("B", 0, 10, 0)], length: L, width: W, now: 2)
        XCTAssertEqual(d.mode("A", "B"), .passing)                               // a trecut: încă pe stânga, fără salt
        XCTAssertLessThan(o["B"]?.lateral ?? 0, 0)
        o = d.solve([bus("A", 0, 0, 0), bus("B", 0, 40, 0)], length: L, width: W, now: 3)
        XCTAssertNil(o["A"]); XCTAssertNil(o["B"])                                // despărțiți: fiecare la locul lui
    }

    /// Coadă la stație: cel din spate vine și oprește în spatele celui din față → rămâne coadă (nu alături).
    func testQueueAtStopStaysQueue() {
        let d = Declutter()
        for (t, y) in [(0.0, -30.0), (1, -20), (2, -12), (3, -12), (4, -12)] {
            let o = d.solve([bus("A", 0, 0, 0), bus("B", 0.5, y, 0)], length: L, width: W, now: t)
            XCTAssertEqual(d.mode("A", "B"), .queue)
            XCTAssertEqual(o["B"]?.lateral ?? 0, 0, accuracy: 1e-9)
        }
    }

    /// Intersecție: cel mai departe de punctul de întâlnire cedează (se trage înapoi pe traseul lui).
    func testIntersectionYield() {
        let o = once([bus("A", 0, -5, 0), bus("B", -20, 0, 90)])
        XCTAssertEqual(o["A"]?.push ?? 0, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(o["B"]?.push ?? 0, 0)
        XCTAssertGreaterThan(o["A"]?.z ?? 0, o["B"]?.z ?? 0)
    }

    func testDeterministicAndOverlapHelper() {
        let a = once([bus("A", 0, 0, 0), bus("B", 0, 0, 0)])
        let b = once([bus("B", 0, 0, 0), bus("A", 0, 0, 0)])
        XCTAssertEqual(a["A"], b["A"]); XCTAssertEqual(a["B"], b["B"])
        let sq = [(0.0, 0.0), (2, 0), (2, 2), (0, 2)]
        XCTAssertTrue(Declutter.overlap(sq, sq.map { ($0.0 + 1, $0.1 + 1) }))
        XCTAssertFalse(Declutter.overlap(sq, sq.map { ($0.0 + 3, $0.1) }))
        XCTAssertTrue(once([bus("a", 0, 0, 0)]).isEmpty)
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

    func testLazyFollowRecenterRule() {
        let area = CGRect(x: 0, y: 110, width: 400, height: 500)
        XCTAssertFalse(CameraController.needsRecenter(CGPoint(x: 200, y: 360), visible: area))   // în mijloc: camera stă
        XCTAssertFalse(CameraController.needsRecenter(CGPoint(x: 290, y: 480), visible: area))
        XCTAssertTrue(CameraController.needsRecenter(CGPoint(x: 310, y: 360), visible: area))    // a ieșit din mijloc
        XCTAssertTrue(CameraController.needsRecenter(CGPoint(x: 200, y: 600), visible: area))
    }

    func testBusScaleMatchesStyleStops() {
        XCTAssertEqual(BusLayer.scale(atZoom: 10), 0.5, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.scale(atZoom: 14), 0.75, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.scale(atZoom: 15), 0.875, accuracy: 1e-9)
        XCTAssertEqual(BusLayer.scale(atZoom: 20), 1.35, accuracy: 1e-9)
    }

    func testPOIFilterKeepsRiverNames() {
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("poi_r1"))
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("poi-level-2"))
        XCTAssertTrue(TransitMapView.Coordinator.isPOI("label_poi"))
        XCTAssertFalse(TransitMapView.Coordinator.isPOI("water_name_point_label"))   // numele Mureșului rămâne
        XCTAssertFalse(TransitMapView.Coordinator.isPOI("place_point"))
    }
}

// MARK: - Macheta 3D (stilul Uber, 36 de direcții) + rezerva văzută de sus
final class BusModelTests: XCTestCase {
    func testHeadingIndex() {
        func idx(_ b: Double) -> (Int, Double) { let r = BusSprite.bus3DIndex(b); return (r.index, r.residual) }
        XCTAssertEqual(BusSprite.headings, 36)
        XCTAssertEqual(idx(0).0, 0)
        XCTAssertEqual(idx(4.9).0, 0); XCTAssertEqual(idx(4.9).1, 4.9, accuracy: 1e-9)
        XCTAssertEqual(idx(5.1).0, 1); XCTAssertEqual(idx(5.1).1, -4.9, accuracy: 1e-9)
        XCTAssertEqual(idx(359).0, 0); XCTAssertEqual(idx(359).1, -1, accuracy: 1e-9)
        XCTAssertEqual(idx(-10).0, 35)
        XCTAssertEqual(idx(720 + 90).0, 9)
        for b in stride(from: -360.0, through: 720.0, by: 0.7) {
            let (i, r) = idx(b)
            XCTAssertTrue((0..<BusSprite.headings).contains(i))
            XCTAssertLessThanOrEqual(abs(r), 5 + 1e-9, "rotirea rămasă prea mare la \(b)")
        }
    }

    /// Toate cele 36 de direcții (bază + mască) sunt în aplicație; masca e „template” (o colorează harta).
    func testRendered3DModelInBundle() throws {
        XCTAssertTrue(BusSprite.has3DModel)
        for i in 0..<BusSprite.headings {
            let b = try XCTUnwrap(BusSprite.bus3DBase(i), "lipsește bus3d-b-\(i)")
            let m = try XCTUnwrap(BusSprite.bus3DMask(i), "lipsește bus3d-m-\(i)")
            XCTAssertEqual(m.renderingMode, .alwaysTemplate)
            XCTAssertEqual(b.size, m.size, "baza și masca au aceeași mărime (același centru de rotire)")
            XCTAssertLessThanOrEqual(max(b.size.width, b.size.height), 60)
        }
        XCTAssertEqual(BusSprite.bus3DBaseName(7), "b3b-07")
        XCTAssertEqual(BusSprite.bus3DMaskName(35), "b3m-35")
    }

    func testSingleModelInBundle() throws {
        XCTAssertTrue(BusSprite.hasModel)
        XCTAssertNotNil(UIImage(named: "bus-top-base"))
        XCTAssertNotNil(UIImage(named: "bus-top-mask"))
        let img = try XCTUnwrap(BusSprite.model(color: .systemBlue))
        XCTAssertEqual(img.size.width, BusSprite.modelSize.width, accuracy: 0.5)
        XCTAssertEqual(img.size.height, BusSprite.modelSize.height, accuracy: 0.5)
        XCTAssertEqual(BusSprite.modelName("#0057b8"), "bm-0057B8")    // o imagine pe culoare de linie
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
