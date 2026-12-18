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

    /// Vârfurile din traseu (9 dec noaptea: 17 în 14 din 69 de trasee) dispar; o întoarcere reală (dus-întors) rămâne.
    func testDespikeRemovesMicroSpikesKeepsRealTurnaround() {
        let m = 1 / 111_320.0
        // spre nord 100 m, un vârf de 6 m înapoi, apoi tot spre nord
        let spiky = RouteShape(lonLat: [[lon0, lat0], [lon0, lat0 + 100 * m], [lon0, lat0 + 94 * m], [lon0, lat0 + 200 * m]])
        XCTAssertEqual(spiky.coords.count, 3)
        XCTAssertEqual(spiky.length, 200, accuracy: 0.5)                       // nu mai face 100 + 6 + 106
        let back = RouteShape(lonLat: [[lon0, lat0], [lon0, lat0 + 0.002], [lon0, lat0]])   // 222 m dus, 222 m întors
        XCTAssertEqual(back.coords.count, 3)
        XCTAssertEqual(back.length, 445.3, accuracy: 0.5)
        // puncte dublate
        XCTAssertEqual(RouteShape(lonLat: [[lon0, lat0], [lon0, lat0], [lon0, lat0 + 0.001]]).coords.count, 2)
    }

    /// Direcția e coarda pe ±8 m: un zigzag de 1,5 m nu rotește autobuzul; un colț real da (lin, pe ~16 m).
    func testHeadingIgnoresZigzagFollowsCorner() {
        let m = 1 / 111_320.0, mx = 1 / (111_320 * cos(lat0 * .pi / 180))
        var pts: [[Double]] = []
        for k in 0...20 { pts.append([lon0 + (k % 2 == 0 ? 0 : 1.5 * mx), lat0 + Double(k) * 5 * m]) }   // zigzag spre nord
        let z = RouteShape(lonLat: pts)
        for a in stride(from: 10.0, through: 90, by: 2.5) {
            XCTAssertEqual(BusHeading.delta(0, z.heading(at: a)), 0, accuracy: 12, "la \(a) m")
        }
        let s = shapeL
        XCTAssertEqual(s.heading(at: 50), 0, accuracy: 0.5)
        XCTAssertEqual(s.heading(at: s.length - 20), 90, accuracy: 0.5)
        XCTAssertEqual(s.heading(at: 111.3), 45, accuracy: 6)                   // chiar în colț: la jumătatea virajului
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
        XCTAssertEqual(VehicleView.updatedText(age: 8), "actualizat acum 8 s")
        XCTAssertEqual(VehicleView.updatedText(age: 125), "actualizat acum 2 min")
        XCTAssertEqual(VehicleView.updatedText(age: .infinity), "actualizat acum 0 s")
        XCTAssertEqual(VehicleView.updatedText(age: .nan), "actualizat acum 0 s")
        XCTAssertEqual(VehicleView.updatedText(age: -3), "actualizat acum 0 s")
    }

    /// 13 dec: vechimea poziției se spune doar când e veche (≥ 30 s); proaspătă sau necunoscută → nimic.
    func testStaleTextOnlyForOldPositions() {
        XCTAssertNil(VehicleView.staleText(age: 8))
        XCTAssertNil(VehicleView.staleText(age: 29.9))
        XCTAssertEqual(VehicleView.staleText(age: 30), "actualizat acum 30 s")
        XCTAssertEqual(VehicleView.staleText(age: 125), "actualizat acum 2 min")
        XCTAssertNil(VehicleView.staleText(age: .infinity))
        XCTAssertNil(VehicleView.staleText(age: .nan))
    }
}

// MARK: - Ritmul de desenare (după viteza reală pe ecran)
final class FrameRateTests: XCTestCase {
    private func fps(_ v: Double, _ mpp: Double, _ m: EnergyMode = .normal, anim: Bool = false, cam: Bool = false,
                     covered: Bool = false) -> Float {
        FrameRate.buses(maxSpeed: v, metersPerPoint: mpp, mode: m, animating: anim, cameraMoving: cam, covered: covered)
    }

    func testFollowsOnScreenSpeed() {
        XCTAssertEqual(fps(12, 13.2), 3)            // zoom ~12: tot orașul, pași de un pixel (ecran @3x)
        XCTAssertEqual(fps(12, 3.29), 11)           // zoom ~14
        XCTAssertEqual(fps(12, 0.82), 30)           // zoom ~16: limita Normal
        XCTAssertEqual(fps(12, 0.41), 30)           // zoom ~17
        XCTAssertEqual(fps(0, 0.41), 1)             // toate autobuzele din ecran stau
    }

    func testModes() {
        XCTAssertEqual(fps(12, 0.41, .economy), 4)
        XCTAssertEqual(fps(12, 3.29, .economy), 2)  // pași de 2 pt
        XCTAssertEqual(fps(12, 3.29, .fluid), 22)   // pași de o jumătate de pixel
        XCTAssertEqual(fps(30, 0.41, .fluid), 60)
        for m in EnergyMode.allCases {               // ordinea: Economie ≤ Normal ≤ Fluid, mereu ≥ 1
            for mpp in [13.2, 3.29, 0.82, 0.41] {
                let e = fps(10, mpp, .economy), n = fps(10, mpp, .normal), f = fps(10, mpp, .fluid)
                XCTAssertLessThanOrEqual(e, n); XCTAssertLessThanOrEqual(n, f); XCTAssertGreaterThanOrEqual(fps(10, mpp, m), 1)
            }
        }
        XCTAssertEqual(EnergyMode.economy.refreshScale, 2)
    }

    func testSmoothingCameraAndCovered() {
        XCTAssertEqual(fps(0, 13.2, anim: true), 20)                 // rotire / ocolire în curs
        XCTAssertEqual(fps(0, 13.2, cam: true), 20)                  // harta se mișcă: autobuzele noi intră în ecran
        XCTAssertEqual(fps(12, 0.41, covered: true), 2)              // panou mare / foi peste hartă
        XCTAssertEqual(fps(12, 0.41), 30)                            // modul 3D: aceleași imagini, aceleași limite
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
        XCTAssertEqual(o["B"]?.push ?? 0, 1.02 * L - 15, accuracy: 1e-6)         // „bară la bară” (+2%)
        XCTAssertEqual(o["A"]?.lateral ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["B"]?.lateral ?? 0, 0, accuracy: 1e-9)
    }

    func testThreeInQueueAndCap() {
        let o = once([bus("a", 0, 0, 0), bus("b", 0, -10, 0), bus("c", 0, -20, 0)])
        XCTAssertEqual(o["b"]?.push ?? 0, 1.02 * L - 10, accuracy: 1e-6)
        XCTAssertEqual(o["c"]?.push ?? 0, 2 * 1.02 * L - 20, accuracy: 1e-6)
        let many = once((0..<6).map { bus("\($0)", 0, -Double($0) * 2, 0) })
        XCTAssertTrue(many.values.allSatisfy { $0.push <= 1.5 * L + 1e-9 })      // niciodată mai mult de 1,5 lungimi
    }

    /// Autobuzul ales rămâne exact unde e; cel din fața lui se mută puțin înainte.
    func testSelectedBusNeverMoves() {
        let o = once([bus("A", 0, 0, 0), bus("B", 0, -15, 0, sel: true)])
        XCTAssertEqual(o["B"]?.push ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["B"]?.lateral ?? 0, 0, accuracy: 1e-9)
        XCTAssertEqual(o["A"]?.push ?? 0, -(1.02 * L - 15), accuracy: 1e-6)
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
        XCTAssertLessThan(abs(o["B"]?.lateral ?? 0), W / 2)                       // se despart: revine treptat (rampa)
        XCTAssertLessThan(o["B"]?.lateral ?? 0, 0)
        o = d.solve([bus("A", 0, 0, 0), bus("B", 0, 45, 0)], length: L, width: W, now: 4)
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
        // exact cât să nu se mai atingă (+2%), nu în pași: B (spre est, 33 m) trebuie să-și scoată botul de la −3,5 la −6 m
        XCTAssertEqual(o["B"]?.push ?? 0, 2.5 + 0.02 * L, accuracy: 1e-6)
    }

    /// Cedarea crește continuu cât timp așteaptă (înainte: în trepte de 0,1 lungimi → autobuzul desenat mergea
    /// înainte, apoi sărea înapoi – „sacadat”).
    func testYieldGrowsContinuously() {
        let d = Declutter()
        var last = 0.0, maxStep = 0.0
        for k in 0..<40 {
            let x = -24 + Double(k) * 0.2                                         // B înaintează 0,2 m pe cadru
            let o = d.solve([bus("A", 0, -5, 0), bus("B", x, 0, 90)], length: L, width: W, now: Double(k) / 30)
            let p = o["B"]?.push ?? 0
            if k > 0 { maxStep = max(maxStep, abs(p - last)) }
            last = p
        }
        XCTAssertGreaterThan(last, 0)
        XCTAssertLessThanOrEqual(maxStep, 0.2 + 0.02 * L + 1e-6)                 // cel mult cât a înaintat (+ marja la început)
    }

    /// Conturul desenat decide distanța din coadă (nu un dreptunghi presupus): aici desenul iese 10 m în față și 20 în spate.
    func testHullDrivesQueueGap() {
        let h: [(Double, Double)] = [(-3, -20), (3, -20), (3, 10), (-3, 10)]
        var a = bus("A", 0, 0, 0), b = bus("B", 0, -15, 0)
        a.hull = h; b.hull = h
        let o = once([a, b])
        XCTAssertEqual(o["B"]?.push ?? 0, (20 + 10) * 1.02 - 15, accuracy: 1e-6)
    }

    /// Sens opus: deplasarea laterală crește lin pe măsură ce se apropie, începând înainte să se atingă (fără salturi).
    func testOppositeRampIsContinuous() {
        var prev: Double?, maxStep = 0.0
        var at: [Double: Double] = [:]
        for k in 0...90 {
            let lon = 45 - Double(k) * 0.5
            let a = once([bus("a", 0, 0, 0), bus("b", 0, lon, 180)])["a"]?.lateral ?? 0
            if let prev { maxStep = max(maxStep, abs(a - prev)) }
            prev = a; at[lon] = a
        }
        XCTAssertEqual(at[45] ?? -1, 0, accuracy: 1e-9)                          // departe: nimic
        XCTAssertGreaterThan(at[40] ?? 0, 0)                                      // a început înainte să se atingă (33 m)
        XCTAssertEqual(at[33] ?? 0, W * 0.55, accuracy: 1e-6)                     // la atingere: complet
        XCTAssertEqual(at[0] ?? 0, W * 0.55, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(maxStep, 0.41)                                   // pași mici: 0,5 m apropiere → ≤ 0,4 m lateral
    }

    /// Mai mulți alături: își păstrează ordinea reală și nu se suprapun (înainte, al doilea și al treilea se inversau).
    func testCrowdKeepsOrderWithoutOverlap() {
        for n in 3...4 {
            let buses = (0..<n).map { bus("\($0)", Double($0), 0, 0) }
            let o = once(buses)
            let xs = (0..<n).map { Double($0) + (o["\($0)"]?.lateral ?? 0) }
            XCTAssertEqual(xs, xs.sorted(), "ordinea s-a schimbat pentru \(n)")
            func rect(_ k: Int) -> [(Double, Double)] {
                let c = (xs[k], -(o["\(k)"]?.push ?? 0))
                return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { (c.0 + $0.0 * W / 2 * 0.95, c.1 + $0.1 * L / 2 * 0.95) }
            }
            for i in 0..<n { for j in (i + 1)..<n { XCTAssertFalse(Declutter.overlap(rect(i), rect(j)), "\(i)-\(j) din \(n)") } }
        }
    }

    func testOverlapIntervalAndHull() {
        let sq = [(0.0, 0.0), (2, 0), (2, 2), (0, 2)], other = sq.map { ($0.0 + 3, $0.1) }
        let iv = Declutter.overlapInterval(sq, moving: (1, 0), against: other)
        XCTAssertEqual(iv?.0 ?? -1, 1, accuracy: 1e-9)                          // se ating după 1 m spre est…
        XCTAssertEqual(iv?.1 ?? -1, 5, accuracy: 1e-9)                          // …și se despart după 5 m
        XCTAssertNil(Declutter.overlapInterval(sq, moving: (0, 1), against: other))  // spre nord nu se ating niciodată
        let hull = Declutter.convexHull(sq + [(1, 1), (0.5, 1.5)])
        XCTAssertEqual(hull.count, 4)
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

// MARK: - Harta: camera, ocolirea, pastila de stare
final class MapLogicTests: XCTestCase {
    func testRefitRule() {
        let safe = CGRect(x: 0, y: 0, width: 300, height: 500)
        let inside = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 400)]
        XCTAssertEqual(CameraDirector.refit(screen: inside, safe: safe, zoom: 15, sinceLast: nil), .urgent)  // prima dată
        XCTAssertEqual(CameraDirector.refit(screen: inside, safe: safe, zoom: 15, sinceLast: 10), .none)     // stă pe loc
        XCTAssertEqual(CameraDirector.refit(screen: [CGPoint(x: 310, y: 10)] + inside, safe: safe, zoom: 15, sinceLast: 1), .urgent)
        let small = [CGPoint(x: 140, y: 240), CGPoint(x: 160, y: 260)]
        XCTAssertEqual(CameraDirector.refit(screen: small, safe: safe, zoom: 15, sinceLast: 5), .calm)       // apropiere lină
        XCTAssertEqual(CameraDirector.refit(screen: small, safe: safe, zoom: 15, sinceLast: 2), .none)       // nu prea des
        XCTAssertEqual(CameraDirector.refit(screen: small, safe: safe, zoom: 17, sinceLast: 5), .none)       // deja aproape
    }

    func testLazyFollowRecenterRule() {
        let area = CGRect(x: 0, y: 110, width: 400, height: 500)
        XCTAssertFalse(CameraDirector.needsRecenter(CGPoint(x: 200, y: 360), visible: area))   // în mijloc: camera stă
        XCTAssertFalse(CameraDirector.needsRecenter(CGPoint(x: 290, y: 480), visible: area))
        XCTAssertTrue(CameraDirector.needsRecenter(CGPoint(x: 310, y: 360), visible: area))    // a ieșit din mijloc
        XCTAssertTrue(CameraDirector.needsRecenter(CGPoint(x: 200, y: 600), visible: area))
    }

    /// De departe autobuzele stau exact unde sunt (David: „la distanță se clusterizează foarte tare”).
    func testDeclutterOnlyCloseUp() {
        XCTAssertEqual(BusController.declutterStrength(atZoom: 12), 0)
        XCTAssertEqual(BusController.declutterStrength(atZoom: 14.5), 0)
        XCTAssertEqual(BusController.declutterStrength(atZoom: 15), 0.5, accuracy: 1e-9)
        XCTAssertEqual(BusController.declutterStrength(atZoom: 15.5), 1)
        XCTAssertEqual(BusController.declutterStrength(atZoom: 18), 1)
    }

    func testStaleFeedText() {
        XCTAssertEqual(StatusPill.staleText(70.4), "Poziții întârziate · 70 s")
        XCTAssertEqual(StatusPill.staleText(150), "Poziții întârziate · 2 min")
    }

    /// 13 dec: pastila apare doar când e ceva de spus – problemă cu datele (portocaliu) sau niciun autobuz (gri).
    func testStatusPillOnlyWhenSomethingToSay() {
        XCTAssertNil(StatusPill.message(error: nil, stale: nil, inService: 12, loaded: true, lineFiltered: false))
        XCTAssertNil(StatusPill.message(error: nil, stale: nil, inService: 0, loaded: false, lineFiltered: false))  // încă se încarcă
        let offline = StatusPill.message(error: "Fără conexiune", stale: 70, inService: 0, loaded: true, lineFiltered: false)
        XCTAssertEqual(offline?.text, "Fără conexiune"); XCTAssertEqual(offline?.warning, true)
        XCTAssertEqual(StatusPill.message(error: nil, stale: 70.4, inService: 12, loaded: true, lineFiltered: false)?.text,
                       "Poziții întârziate · 70 s")
        let none = StatusPill.message(error: nil, stale: nil, inService: 0, loaded: true, lineFiltered: false)
        XCTAssertEqual(none?.text, "Niciun autobuz în circulație acum"); XCTAssertEqual(none?.warning, false)
        XCTAssertEqual(StatusPill.message(error: nil, stale: nil, inService: 0, loaded: true, lineFiltered: true)?.text,
                       "Niciun autobuz live pe acest sens acum")
    }
}

// MARK: - Stația (foaia)
final class StopViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func arrival(_ source: String, vehicle: String? = "MS101") -> StopArrival {
        StopArrival(route_id: "32", route_short_name: "32", route_color: "#65A30D", route_text_color: "#FFFFFF",
                    headsign: "Shopping City", trip_id: "t1", vehicle_id: vehicle, arrival_at: now.addingTimeInterval(120),
                    source: source, distance_m: 900)
    }
    private func vehicle(delay: Int?) -> Vehicle {
        Vehicle(vehicle_id: "MS101", route_id: "32", route_short_name: "32", route_color: nil, route_text_color: nil,
                shape_id: nil, direction_id: 0, headsign: nil, lat: 46.54, lon: 24.56, speed: nil, bearing: nil,
                gps_ts: now.addingTimeInterval(-40), delay_s: delay, at_terminus: nil, departs_at: nil, departs_headsign: nil)
    }

    /// A doua linie a sosirii: sursa (mereu vizibilă) și, la live, vechimea poziției doar când e veche (≥ 30 s).
    /// Întârzierea față de orar a ieșit (13 dec): minutele o conțin deja.
    func testArrivalDetail() {
        XCTAssertEqual(StopView.detail(arrival("gps"), vehicle: vehicle(delay: 540), lastGPS: now.addingTimeInterval(-6), now: now), "live")
        XCTAssertEqual(StopView.detail(arrival("gps"), vehicle: vehicle(delay: 20), lastGPS: nil, now: now),
                       "live · actualizat acum 40 s")                     // gps_ts de acum 40 s
        XCTAssertEqual(StopView.detail(arrival("gps"), vehicle: vehicle(delay: -130), lastGPS: now.addingTimeInterval(-15), now: now), "live")
        XCTAssertEqual(StopView.detail(arrival("gps"), vehicle: nil, lastGPS: nil, now: now), "live")
        XCTAssertEqual(StopView.detail(arrival("orar", vehicle: nil), vehicle: nil, lastGPS: nil, now: now), "după orar")
        XCTAssertEqual(StopView.detail(arrival("estimat"), vehicle: nil, lastGPS: nil, now: now), "estimat · autobuzul e pe sensul opus")
    }
}

// MARK: - Direcția desenată (fără rotiri „fără motiv”)
final class BusHeadingTests: XCTestCase {
    func testDelta() {
        XCTAssertEqual(BusHeading.delta(350, 10), 20, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.delta(10, 350), -20, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.delta(0, 180), 180, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.delta(0, -180), 180, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.norm(-30), 330, accuracy: 1e-9)
    }

    /// Netezire, dar cel mult `maxRate` grade pe secundă (un colț e un viraj, nu un salt).
    func testApproachIsSmoothAndRateLimited() {
        let free = BusHeading.approach(0, to: 90, dt: 0.1, tau: 0.2, maxRate: 1000)
        XCTAssertEqual(free, 90 * (1 - exp(-0.5)), accuracy: 1e-9)
        XCTAssertEqual(BusHeading.approach(0, to: 90, dt: 0.1, tau: 0.2, maxRate: 240), 24, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.approach(350, to: 10, dt: 1, tau: 0.01, maxRate: 1000), 10, accuracy: 1e-6)  // pe drumul scurt
        var b = 0.0
        for _ in 0..<60 { b = BusHeading.approach(b, to: 180, dt: 1.0 / 30, tau: 0.2, maxRate: 360) }
        XCTAssertEqual(b, 180, accuracy: 1)                                        // ajunge (în 2 s)
    }

    /// Oprit: nu se întoarce pe loc (cursa nouă de la capăt, zgomot GPS); în mers sau puțin: da.
    func testStoppedBusDoesNotSpinInPlace() {
        XCTAssertEqual(BusHeading.target(current: 0, wanted: 170, moving: false), 0)
        XCTAssertEqual(BusHeading.target(current: 0, wanted: 170, moving: true), 170)
        XCTAssertEqual(BusHeading.target(current: 0, wanted: 90, moving: false), 90)
        XCTAssertEqual(BusHeading.target(current: nil, wanted: 170, moving: false), 170)
        XCTAssertEqual(BusHeading.target(current: 30, wanted: nil, moving: true), 30)
    }

    /// Cadrul nu pâlpâie când direcția tremură în jurul pragului (5°): îl păstrăm până la 6,5°.
    func testFrameHysteresis() {
        XCTAssertEqual(BusHeading.frame(5.5, current: nil).index, 1)
        XCTAssertEqual(BusHeading.frame(5.5, current: 0).index, 0)
        XCTAssertEqual(BusHeading.frame(5.5, current: 0).residual, 5.5, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.frame(6.6, current: 0).index, 1)
        XCTAssertEqual(BusHeading.frame(6.6, current: 0).residual, -3.4, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.frame(355, current: 0).index, 0)
        XCTAssertEqual(BusHeading.frame(355, current: 0).residual, -5, accuracy: 1e-9)
        XCTAssertEqual(BusHeading.frame(-10, current: nil).index, 35)
        var cur: Int?, changes = 0
        for k in 0..<200 {
            let b = 5 + 1.2 * sin(Double(k) * 0.7)                                // tremură pe prag
            let f = BusHeading.frame(b, current: cur).index
            if let c = cur, c != f { changes += 1 }
            cur = f
        }
        XCTAssertLessThanOrEqual(changes, 1)
    }
}
