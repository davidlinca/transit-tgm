import XCTest
import MapKit
import SwiftUI
@testable import TransitTGM

// MARK: - Harta MapKit: zoom-ul și centrarea în zona liberă (deasupra foii)
final class MapMathTests: XCTestCase {
    func testZoomAndMetersPerPointRoundTrip() {
        for z in stride(from: 10.0, through: 19.0, by: 0.5) {
            let mpp = MapMath.metersPerPoint(zoom: z, latitude: 46.54)
            XCTAssertEqual(MapMath.zoom(metersPerPoint: mpp, latitude: 46.54), z, accuracy: 1e-9)
        }
        // zoom 16 ≈ stradă: în jur de 0,8 m pe punct la Târgu Mureș
        XCTAssertEqual(MapMath.metersPerPoint(zoom: 16, latitude: 46.54), 0.822, accuracy: 0.01)
        XCTAssertEqual(MapMath.zoom(metersPerPoint: 0, latitude: 46.54), 20)
    }

    /// Punctul trebuie să apară cu 100 pt mai jos decât mijlocul ecranului → centrul hărții e cu 100 pt (de hartă) mai la nord.
    func testCenterForOffsetNorthUp() {
        let c = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)
        let m = MapMath.center(for: c, screenOffset: CGVector(dx: 0, dy: 100), mapPointsPerPoint: 1, heading: 0)
        let pc = MKMapPoint(c), pm = MKMapPoint(m)
        XCTAssertEqual(pm.x, pc.x, accuracy: 1e-6)
        XCTAssertEqual(pm.y, pc.y - 100, accuracy: 1e-6)
    }

    /// Cu harta rotită (estul sus), „jos pe ecran” = vest: centrul se mută spre est.
    func testCenterForOffsetRotatedMap() {
        let c = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)
        let m = MapMath.center(for: c, screenOffset: CGVector(dx: 0, dy: 100), mapPointsPerPoint: 2, heading: 90)
        let pc = MKMapPoint(c), pm = MKMapPoint(m)
        XCTAssertEqual(pm.x, pc.x + 200, accuracy: 1e-6)
        XCTAssertEqual(pm.y, pc.y, accuracy: 1e-6)
    }

    func testRectCoversPoints() {
        let pts = [CLLocationCoordinate2D(latitude: 46.54, longitude: 24.55), CLLocationCoordinate2D(latitude: 46.55, longitude: 24.57)]
        let r = MapMath.rect(pts)
        for p in pts { XCTAssertTrue(r.insetBy(dx: -1, dy: -1).contains(MKMapPoint(p))) }
        XCTAssertTrue(MapMath.rect([]).isNull)
    }

    func testDistance() {
        let a = CLLocationCoordinate2D(latitude: 46.54, longitude: 24.56)
        let b = CLLocationCoordinate2D(latitude: 46.541, longitude: 24.56)
        XCTAssertEqual(MapMath.distance(a, b), 111.32, accuracy: 0.01)
    }
}

// MARK: - Navigarea din foaie (o singură sursă de adevăr pentru foaie și hartă)
final class AppStateTests: XCTestCase {
    private func stop(_ id: String, _ name: String = "Stație") -> Platform {
        Platform(platform_id: id, stop_id: "s" + id, name: name, lat: 46.54, lon: 24.56, routes: ["20"], toward: nil)
    }
    private let line = RouteInfo(route_id: "r20", short_name: "20", display_color: "#D62828", display_text_color: "#FFFFFF", sort_order: 1)

    func testMapShowsTopOfSheet() {
        let app = AppState()
        XCTAssertNil(app.selectedStop); XCTAssertNil(app.selectedVehicleID); XCTAssertNil(app.lineFilter)
        app.open(.line(line))
        XCTAssertEqual(app.lineFilter, line)
        app.open(.stop(stop("p1")))
        XCTAssertEqual(app.selectedStop?.platform_id, "p1")
        XCTAssertEqual(app.lineFilter, line)                        // linia rămâne pe hartă sub stație
        app.closeTop()
        XCTAssertNil(app.selectedStop)
        XCTAssertEqual(app.lineFilter, line)
        app.goHome()
        XCTAssertTrue(app.path.isEmpty)
        XCTAssertNil(app.lineFilter)
    }

    /// De pe hartă: o stație / un autobuz înlocuiește cardul de pe hartă (nu se adună zeci de pagini).
    func testShowFromMapReplacesCardButKeepsLine() {
        let app = AppState()
        app.open(.line(line))
        app.showFromMap(.stop(stop("p1")))
        app.showFromMap(.stop(stop("p2")))
        app.showFromMap(.vehicle("MS1"))
        XCTAssertEqual(app.path.count, 2)
        XCTAssertEqual(app.selectedVehicleID, "MS1")
        app.mapDeselected()
        XCTAssertEqual(app.path, [.line(line)])
        app.mapDeselected()                                          // pe linie: apăsarea în gol nu închide linia
        XCTAssertEqual(app.path, [.line(line)])
    }

    /// Foaia: autobuzul → mică (harta în prim-plan), orarul și „Despre” → sus, restul la jumătate; căutarea → sus.
    func testDetentPolicy() {
        let app = AppState()
        app.open(.vehicle("MS1"))
        XCTAssertEqual(app.detent, AppState.peek)
        app.closeTop()
        XCTAssertEqual(app.detent, AppState.half)
        app.open(.about)
        XCTAssertEqual(app.detent, .large)
        app.goHome()
        app.searching = true
        XCTAssertEqual(app.detent, .large)
        app.searching = false
        XCTAssertEqual(app.detent, AppState.half)
    }

    /// Urmărirea: pornește cu autobuzul în vârf și se oprește când pleci de la el.
    func testFollowStartsAndStops() {
        let app = AppState()
        app.follow(vehicle: "MS1", to: stop("p1"), arrival: Date(timeIntervalSince1970: 100), source: "gps")
        XCTAssertTrue(app.following)
        XCTAssertEqual(app.followStop?.platform.platform_id, "p1")
        XCTAssertEqual(app.selectedVehicleID, "MS1")
        app.follow(vehicle: "MS2", to: nil, arrival: nil, source: nil)  // alt autobuz: îl înlocuiește, fără stație
        XCTAssertEqual(app.path, [.vehicle("MS2")])
        XCTAssertNil(app.followStop)
        XCTAssertTrue(app.following)
        app.closeTop()
        XCTAssertFalse(app.following)
        XCTAssertNil(app.followStop)
    }

    func testHomeLink() {
        let app = AppState()
        app.open(.about)
        app.handle(URL(string: "transittgm://home")!, catalog: CatalogStore())
        XCTAssertTrue(app.path.isEmpty)
        app.handle(URL(string: "https://example.com/stop/1")!, catalog: CatalogStore())   // alt link: nimic
        XCTAssertTrue(app.path.isEmpty)
    }

    func testVehicleLinkFollowsBus() {
        let app = AppState()
        app.handle(TransitLinks.vehicle("MS 7", stop: nil), catalog: CatalogStore())
        XCTAssertEqual(app.selectedVehicleID, "MS 7")
        XCTAssertTrue(app.following)
    }
}

// MARK: - Link-urile, textele pentru Comenzi rapide, Live Activity
final class PlatformFeatureTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ line: String, _ minutes: Double, _ source: String, to: String? = "Tudor", meters: Int? = nil) -> ArrivalRow {
        ArrivalRow(route_id: line, route_short_name: line, route_color: nil, route_text_color: nil, headsign: to,
                   trip_id: "t" + line, vehicle_id: nil, arrival_at: now.addingTimeInterval(minutes * 60), source: source, distance_m: meters)
    }

    func testLinks() {
        XCTAssertEqual(TransitLinks.stop("123_0").absoluteString, "transittgm://stop/123_0")
        XCTAssertEqual(TransitLinks.stop("a b").absoluteString, "transittgm://stop/a%20b")
        let v = TransitLinks.vehicle("MS12", stop: "p9")
        XCTAssertEqual(v.host(), "vehicle")
        XCTAssertEqual(v.pathComponents.last, "MS12")
        XCTAssertEqual(URLComponents(url: v, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "p9")
    }

    /// „Când vine autobuzul?” – linia, direcția, minutele și sursa (mereu spusă).
    func testSpokenSummary() {
        let s = ArrivalText.summary([row("20", 4, "gps"), row("44", 7, "orar", to: nil), row("3", 70, "orar", to: "Unirii")], now: now)
        XCTAssertTrue(s.hasPrefix("20 spre Tudor în 4 min (live); 44 în 7 min (orar); 3 spre Unirii la "), s)
        XCTAssertTrue(s.hasSuffix("(orar)"))
        XCTAssertEqual(ArrivalText.summary([], now: now), "Nicio sosire în următoarea oră și jumătate.")
        XCTAssertEqual(ArrivalText.summary([row("20", 0.5, "gps", meters: 20)], now: now), "20 spre Tudor în stație (live)")
        XCTAssertEqual(ArrivalText.summary([row("20", -2, "gps")], now: now), "Nicio sosire în următoarea oră și jumătate.")   // a trecut
    }

    func testSummaryLimit() {
        let rows = (1...6).map { row("\($0)", Double($0), "orar") }
        XCTAssertEqual(ArrivalText.summary(rows, now: now).components(separatedBy: "; ").count, 3)
    }

    /// Live Activity: aceleași praguri ca în liste.
    func testTripPhase() {
        typealias S = BusTripAttributes.ContentState
        XCTAssertEqual(S.phase(arrival: now.addingTimeInterval(300), source: "gps", remaining: 2000, now: now), .coming)
        XCTAssertEqual(S.phase(arrival: now.addingTimeInterval(40), source: "gps", remaining: 120, now: now), .arriving)
        XCTAssertEqual(S.phase(arrival: now.addingTimeInterval(90), source: "gps", remaining: 120, now: now), .coming)
        XCTAssertEqual(S.phase(arrival: now, source: "gps", remaining: 25, now: now), .atStop)
        XCTAssertEqual(S.phase(arrival: now, source: "orar", remaining: 25, now: now), .coming)   // fără GPS nu spunem „în stație”
    }

    /// Actualizăm ecranul de blocare doar când se vede diferența (bateria).
    func testLiveActivityUpdatesOnlyWhenVisible() {
        typealias S = BusTripAttributes.ContentState
        let base = S(arrival: now.addingTimeInterval(300), source: "gps", remaining: 2000, phase: .coming, updatedAt: now)
        func with(arrival: Double = 300, source: String = "gps", remaining: Int? = 2000, phase: S.Phase = .coming) -> S {
            S(arrival: now.addingTimeInterval(arrival), source: source, remaining: remaining, phase: phase, updatedAt: now)
        }
        XCTAssertFalse(TripActivities.significant(with(arrival: 310, remaining: 1950), since: base))
        XCTAssertTrue(TripActivities.significant(with(arrival: 325), since: base))
        XCTAssertTrue(TripActivities.significant(with(remaining: 1800), since: base))
        XCTAssertTrue(TripActivities.significant(with(phase: .arriving), since: base))
        XCTAssertTrue(TripActivities.significant(with(source: "orar"), since: base))
        XCTAssertTrue(TripActivities.significant(with(remaining: nil), since: base))
    }

    /// Widget-ul primește stop_id-urile ambelor sensuri (peroanele cu același nume, ≤ 300 m) – ca în aplicație.
    func testSharedStopsCarryBothDirections() {
        let a = Platform(platform_id: "p1", stop_id: "s1", name: "Gara", lat: 46.54, lon: 24.56, routes: nil, toward: nil)
        let b = Platform(platform_id: "p2", stop_id: "s2", name: "Gara", lat: 46.5402, lon: 24.5601, routes: nil, toward: nil)
        let far = Platform(platform_id: "p3", stop_id: "s3", name: "Gara", lat: 46.56, lon: 24.56, routes: nil, toward: nil)
        let other = Platform(platform_id: "p4", stop_id: "s4", name: "Teatru", lat: 46.54, lon: 24.56, routes: nil, toward: nil)
        let shared = FavoritesStore.shared([FavStop(a)], platforms: [a, b, far, other])
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared[0].platformID, "p1")
        XCTAssertEqual(shared[0].stopIDs, ["s1", "s2"])
        XCTAssertNil(FavoritesStore.shared([FavStop(a)], platforms: [])[0].stopIDs)   // fără catalog: doar peronul
        let e = StopEntity(shared[0])
        XCTAssertEqual(e.stopIDs, ["s1", "s2"])
        XCTAssertEqual(e.url.absoluteString, "transittgm://stop/p1")
    }

    /// Forma veche din App Group (fără stopIDs) se citește în continuare.
    func testSavedStopDecodesOldFormat() throws {
        let old = #"[{"platformID":"p1","stopID":"s1","name":"Gara","lat":46.54,"lon":24.56}]"#
        let list = try JSONDecoder().decode([SharedStore.SavedStop].self, from: Data(old.utf8))
        XCTAssertNil(list[0].stopIDs)
        XCTAssertEqual(StopEntity(list[0]).stopIDs, ["s1"])
    }
}

// MARK: - Căutarea
final class SearchTests: XCTestCase {
    private func route(_ n: String, _ from: String, _ to: String) -> RouteInfo {
        RouteInfo(route_id: "r" + n, short_name: n, display_color: nil, display_text_color: nil, sort_order: nil, from_name: from, to_name: to)
    }
    private func p(_ id: String, _ name: String, _ routes: [String]) -> Platform {
        Platform(platform_id: id, stop_id: nil, name: name, lat: 46.54, lon: 24.56, routes: routes, toward: nil)
    }

    func testLinesByNumberOrTerminalsWithoutDiacritics() {
        let routes = [route("2", "Piața Trandafirilor", "Combinat"), route("20", "Tudor", "Unirii"), route("26", "Cora", "Gară")]
        XCTAssertEqual(SearchView.lines(routes, query: "2").map(\.short_name), ["2", "20", "26"])
        XCTAssertEqual(SearchView.lines(routes, query: "20").map(\.short_name), ["20"])
        XCTAssertEqual(SearchView.lines(routes, query: "piata").map(\.short_name), ["2"])     // fără diacritice
        XCTAssertEqual(SearchView.lines(routes, query: "ga").map(\.short_name), [])          // capetele: de la 3 litere
        XCTAssertEqual(SearchView.lines(routes, query: "").count, 3)
    }

    func testStopsOncePerNamePrefixFirst() {
        let ps = [p("1", "Piața Teatrului", ["2"]), p("2", "Piața Teatrului", ["2", "20"]), p("3", "Gara Piața", ["26"]),
                  p("4", "Tudor", ["20"])]
        let r = SearchView.stops(ps, query: "piata")
        XCTAssertEqual(r.map(\.name), ["Piața Teatrului", "Gara Piața"])
        XCTAssertEqual(r.first?.platform_id, "2")                                            // peronul cu mai multe linii
        XCTAssertTrue(SearchView.stops(ps, query: "p").isEmpty)                              // de la 2 litere
    }
}

// MARK: - Traseele păstrate pe telefon
final class ShapeCacheTests: XCTestCase {
    private func rows(_ json: String) throws -> [ShapeStore.Row] { try JSONDecoder().decode([ShapeStore.Row].self, from: Data(json.utf8)) }

    /// 18 dec: după importul de noapte picat, traseele aveau doar punctele GTFS (fără cele afișate) – le folosim, dar nu le păstrăm o zi.
    func testOnlyCompleteShapesAreCached() throws {
        let ok = try rows(#"[{"shape_id":"a","route_id":"r","coords":[[24.5,46.5],[24.6,46.6]],"display_coords":[[24.5,46.5],[24.6,46.6]]}]"#)
        let bare = try rows(#"[{"shape_id":"a","route_id":"r","coords":[[24.5,46.5],[24.6,46.6]],"display_coords":null},{"shape_id":"b","route_id":"r","coords":[[24.5,46.5],[24.6,46.6]],"display_coords":[[24.5,46.5],[24.6,46.6]]}]"#)
        XCTAssertTrue(ShapeStore.cacheable(ok))
        XCTAssertFalse(ShapeStore.cacheable(bare))
        XCTAssertFalse(ShapeStore.cacheable([]))
    }
}

// MARK: - Activitatea de pe ecranul de blocare urmează urmărirea din aplicație
final class LiveActivityFollowTests: XCTestCase {
    private func o(_ vehicle: String?, _ stop: String?) -> TripActivities.Outcome {
        TripActivities.outcome(activityVehicle: "b1", activityStop: "s1", vehicleID: vehicle, followStop: stop)
    }

    func testEndsWhenYouStopFollowing() {
        XCTAssertEqual(o("b1", "s1"), .update)        // același autobuz, aceeași stație: minutele noi
        XCTAssertEqual(o(nil, nil), .endNow)          // pagina autobuzului închisă
        XCTAssertEqual(o("b2", "s1"), .endNow)        // alt autobuz ales
        XCTAssertEqual(o("b1", "s2"), .endNow)        // altă stație: activitatea era pentru cealaltă
        XCTAssertEqual(o("b1", nil), .passed)         // autobuzul a trecut de stație: „a trecut”, apoi pleacă singură
    }
}

// MARK: - Widget-ul „Automat”: stația de lângă tine
final class AutomaticStopTests: XCTestCase {
    private func s(_ id: String, _ lat: Double, _ lon: Double) -> SharedStore.SavedStop {
        SharedStore.SavedStop(platformID: id, stopID: nil, name: id, lat: lat, lon: lon)
    }
    // acasă (Tudor) și la serviciu (centru), ~3 km distanță
    private lazy var home = s("acasa", 46.5340, 24.5900)
    private lazy var work = s("serviciu", 46.5446, 24.5578)
    private lazy var other = s("peron-departe", 46.5600, 24.5200)

    func testPicksTheSavedStopNearYou() {
        let saved = [home, work]
        XCTAssertEqual(SharedStore.automaticStop(saved: saved, platforms: [], lat: 46.5342, lon: 24.5905)?.platformID, "acasa")
        XCTAssertEqual(SharedStore.automaticStop(saved: saved, platforms: [], lat: 46.5448, lon: 24.5580)?.platformID, "serviciu")
    }

    func testElsewhereUsesTheNearestPlatformThenFallsBack() {
        let saved = [home, work]
        // în alt cartier (> 1,5 km de ambele), lângă un peron: peronul de acolo
        XCTAssertEqual(SharedStore.automaticStop(saved: saved, platforms: [other], lat: 46.5601, lon: 24.5202)?.platformID, "peron-departe")
        // departe de tot: tot cea salvată mai aproape
        XCTAssertEqual(SharedStore.automaticStop(saved: saved, platforms: [], lat: 46.5601, lon: 24.5202)?.platformID, "serviciu")
        // fără loc cunoscut: prima salvată; fără nimic salvat și fără loc: nimic
        XCTAssertEqual(SharedStore.automaticStop(saved: saved, platforms: [other], lat: nil, lon: nil)?.platformID, "acasa")
        XCTAssertNil(SharedStore.automaticStop(saved: [], platforms: [other], lat: nil, lon: nil))
        // fără stații salvate, lângă un peron: peronul
        XCTAssertEqual(SharedStore.automaticStop(saved: [], platforms: [other], lat: 46.5603, lon: 24.5199)?.platformID, "peron-departe")
    }

    func testStartLocationMustBeFreshAndRoughlyRight() {
        let now = Date()
        let fresh = CLLocation(coordinate: .init(latitude: 46.54, longitude: 24.55), altitude: 0, horizontalAccuracy: 65,
                               verticalAccuracy: -1, timestamp: now.addingTimeInterval(-60))
        let old = CLLocation(coordinate: .init(latitude: 46.54, longitude: 24.55), altitude: 0, horizontalAccuracy: 65,
                             verticalAccuracy: -1, timestamp: now.addingTimeInterval(-600))
        let vague = CLLocation(coordinate: .init(latitude: 46.54, longitude: 24.55), altitude: 0, horizontalAccuracy: 3_000,
                               verticalAccuracy: -1, timestamp: now)
        XCTAssertTrue(LocationService.usableAtStart(fresh, now: now))
        XCTAssertFalse(LocationService.usableAtStart(old, now: now))
        XCTAssertFalse(LocationService.usableAtStart(vague, now: now))
    }
}

// MARK: - Unda pe rută: gradientul din linie (18 dec)
final class PulseGradientTests: XCTestCase {
    func testGradientStaysOnTheLineAndMovesForward() {
        let base = UIColor(red: 0.06, green: 0.46, blue: 0.43, alpha: 1)
        XCTAssertNil(PulseController.gradient(base: base, phase: 0.5, length: 20))          // drum prea scurt
        XCTAssertNil(PulseController.gradient(base: base, phase: 0, length: 2_000))         // încă n-a intrat
        var lastHead: CGFloat = -1
        for k in 1..<20 {
            guard let g = PulseController.gradient(base: base, phase: Double(k) / 20, length: 2_000) else { continue }
            XCTAssertEqual(g.colors.count, g.locations.count)
            XCTAssertEqual(g.locations.first, 0); XCTAssertEqual(g.locations.last, 1)
            XCTAssertEqual(g.locations, g.locations.sorted())                              // crescătoare, în 0…1
            XCTAssertTrue(g.locations.allSatisfy { $0 >= 0 && $0 <= 1 })
            let head = g.locations[g.locations.count - 3]                                  // capul luminos
            XCTAssertGreaterThanOrEqual(head, lastHead)                                    // merge doar înainte
            lastHead = head
        }
        XCTAssertGreaterThan(lastHead, 0.9)                                                // ajunge la capăt
    }

    func testHeadIsTheBrightestAndEndsAreTheLineColor() {
        let base = UIColor(red: 0.06, green: 0.46, blue: 0.43, alpha: 1)
        let g = PulseController.gradient(base: base, phase: 0.5, length: 2_000)!
        func white(_ c: UIColor) -> CGFloat { var r: CGFloat = 0, gg: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; c.getRed(&r, green: &gg, blue: &b, alpha: &a); return r + gg + b }
        XCTAssertEqual(white(g.colors.first!), white(base), accuracy: 1e-6)
        XCTAssertEqual(white(g.colors.last!), white(base), accuracy: 1e-6)
        let brightest = g.colors.indices.max { white(g.colors[$0]) < white(g.colors[$1]) }!
        XCTAssertEqual(brightest, g.colors.count - 3)                                      // capul, nu coada
    }
}
