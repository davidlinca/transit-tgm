import XCTest
import CoreLocation
@testable import TransitTGM

// MARK: - „Aproape” grupat pe stație (simplificare 13 dec)
final class NearbyGroupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    // Piața Trandafirilor: două peroane (sensuri) la ~40 m; Bd. 1848 mai aproape; altă „Piața Trandafirilor” la ~950 m
    private let a1 = (46.5450, 24.5600), a2 = (46.5453, 24.5603), b = (46.5470, 24.5620), far = (46.5500, 24.5700)

    private func line(_ route: String, stop: String, at c: (Double, Double), walk: Int, in mins: [Double],
                      source: String = "orar") -> NearbyLine {
        NearbyLine(route_id: route, route_short_name: route, route_color: nil, route_text_color: nil, headsign: "Capăt \(route)",
                   platform_id: "\(stop)|\(c.0)|\(route)", stop_id: nil, stop_name: stop, stop_lat: c.0, stop_lon: c.1, walk_m: walk,
                   departures: mins.map { Departure(arrival_at: now.addingTimeInterval($0 * 60), source: source, vehicle_id: nil,
                                                    trip_id: nil, bus_m: nil, delay_s: nil) })
    }

    private var lines: [NearbyLine] {
        [line("20", stop: "Piața Trandafirilor", at: a1, walk: 300, in: [2, 15]),     // 2 min: nu ajungi (5 min pe jos) → 15
         line("26", stop: "Piața Trandafirilor", at: a2, walk: 320, in: [10]),
         line("44", stop: "Piața Trandafirilor", at: a1, walk: 310, in: [1]),         // singura plecare: nu mai ajungi
         line("7", stop: "Bd. 1848", at: b, walk: 150, in: [8]),
         line("3", stop: "Piața Trandafirilor", at: far, walk: 650, in: [12])]
    }

    private func fav(_ name: String, _ c: (Double, Double)) -> FavStop {
        FavStop(Platform(platform_id: "fav-\(name)", stop_id: nil, name: name, lat: c.0, lon: c.1, routes: nil, toward: nil))
    }

    func testGroupsByStopNameAndDistance() {
        let g = NearbyGroup.make(lines, saved: [], now: now)
        XCTAssertEqual(g.map(\.name), ["Bd. 1848", "Piața Trandafirilor", "Piața Trandafirilor"])   // cea mai apropiată prima
        XCTAssertEqual(g[1].lines.count, 3)                       // ambele sensuri (peroane la ~40 m) = aceeași stație
        XCTAssertEqual(g[1].walk_m, 300)
        XCTAssertEqual(g[2].lines.map(\.route_id), ["3"])         // același nume, dar la ~950 m: altă stație
        XCTAssertEqual(Set(g.map(\.id)).count, 3)                 // id-uri unice (ForEach)
        XCTAssertEqual(g[1].id, "Piața Trandafirilor#0")
        XCTAssertEqual(g[2].id, "Piața Trandafirilor#1")
    }

    func testInsideAStopCatchableFirstMissedLast() {
        let g = NearbyGroup.make(lines, saved: [], now: now)
        // 26 în 10 min, apoi 20 (prima nu se mai prinde → 15 min), la final 44 (nu mai ajungi)
        XCTAssertEqual(g[1].lines.map(\.route_id), ["26", "20", "44"])
    }

    func testSavedStopComesFirstAndMatchesOnlyNearby() {
        let saved = [fav("Piața Trandafirilor", a1)]
        let g = NearbyGroup.make(lines, saved: saved, now: now)
        XCTAssertEqual(g.first?.name, "Piața Trandafirilor")
        XCTAssertEqual(g.first?.saved, true)
        XCTAssertEqual(g.first?.lines.count, 3)
        XCTAssertEqual(g.filter(\.saved).count, 1)                // cea de la ~950 m nu e „a ta”
        XCTAssertFalse(g.first { $0.name == "Bd. 1848" }?.saved ?? true)
        XCTAssertTrue(g[0].matches(saved[0]))
        XCTAssertFalse(g[2].matches(saved[0]))
    }

    func testNoLinesNoGroups() {
        XCTAssertTrue(NearbyGroup.make([], saved: [fav("Gara", a1)], now: now).isEmpty)
    }

    func testRowStatusOnlyWhenActionable() {
        XCTAssertEqual(NearbyRow.statusText(.goNow), "Pleacă acum")
        XCTAssertEqual(NearbyRow.statusText(.missed), "Nu mai ajungi")
        XCTAssertNil(NearbyRow.statusText(.leaveIn(6)))           // minutele + mersul pe jos din antet spun deja asta
    }

    func testSpokenETA() {
        XCTAssertEqual(Catch.spokenETA((big: "1", small: "min")), "într-un minut")
        XCTAssertEqual(Catch.spokenETA((big: "5", small: "min")), "în 5 minute")
        XCTAssertEqual(Catch.spokenETA((big: "25", small: "min")), "în 25 de minute")
        XCTAssertEqual(Catch.spokenETA((big: "14:35", small: nil)), "la 14:35")
        XCTAssertEqual(Catch.spokenETA((big: "acum", small: nil)), "acum")
        XCTAssertEqual(Catch.spokenETA((big: "în stație", small: nil)), "în stație")
        XCTAssertEqual(SourceTag.spoken("orar"), "după orar")
        XCTAssertEqual(SourceTag.spoken("gps"), "live")
    }
}

// MARK: - Stațiile salvate (Acasă / Serviciu / linii favorite → stații, 13 dec)
final class SavedStopsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "test-favorites-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    /// Datele de până la 12 dec nu se pierd: Acasă și Serviciu devin primele stații salvate, fără dubluri;
    /// liniile favorite dispar; datele se rescriu o dată în forma nouă.
    func testOldFavoritesBecomeSavedStops() throws {
        let old = """
        {"home":{"platform_id":"p1","stop_id":"s1","name":"Gara","lat":46.53,"lon":24.55},
         "work":{"platform_id":"p2","name":"Teatru","lat":46.54,"lon":24.56},
         "stops":[{"platform_id":"p3","name":"Gara","lat":46.53,"lon":24.55},{"platform_id":"p4","name":"Unirii","lat":46.55,"lon":24.57}],
         "lines":["20"]}
        """
        defaults.set(Data(old.utf8), forKey: "favorites.v1")
        let store = FavoritesStore(defaults: defaults)
        XCTAssertEqual(store.stops.map(\.name), ["Gara", "Teatru", "Unirii"])
        XCTAssertEqual(store.stops.first?.platform_id, "p1")                       // Acasă câștigă dublura

        let data = try XCTUnwrap(defaults.data(forKey: "favorites.v1"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["home"]); XCTAssertNil(json["work"]); XCTAssertNil(json["lines"])
        XCTAssertEqual((json["stops"] as? [Any])?.count, 3)
        XCTAssertEqual(FavoritesStore(defaults: defaults).stops.map(\.name), ["Gara", "Teatru", "Unirii"])   // la repornire
    }

    func testToggleSavesByName() {
        let store = FavoritesStore(defaults: defaults)
        XCTAssertTrue(store.stops.isEmpty)
        let p = Platform(platform_id: "p9", stop_id: nil, name: "Spitalul Județean", lat: 46.54, lon: 24.55, routes: nil, toward: nil)
        let otherSide = Platform(platform_id: "p10", stop_id: nil, name: "Spitalul Județean", lat: 46.5402, lon: 24.5502, routes: nil, toward: nil)
        store.toggle(p)
        XCTAssertTrue(store.isFavorite(otherSide))                                 // celălalt sens = aceeași stație
        XCTAssertEqual(FavoritesStore(defaults: defaults).stops.map(\.platform_id), ["p9"])
        store.toggle(otherSide)
        XCTAssertFalse(store.isFavorite(p))
        XCTAssertTrue(FavoritesStore(defaults: defaults).stops.isEmpty)
    }

    /// 13 dec: stațiile corectate pe server (poziția după GPS, numele la dublurile unite) ajung și în stațiile salvate.
    func testRefreshTakesCorrectedPositionAndName() {
        let store = FavoritesStore(defaults: defaults)
        store.toggle(Platform(platform_id: "530:a", stop_id: "530", name: "Corina 1", lat: 46.5332, lon: 24.5883, routes: nil, toward: nil))
        store.toggle(Platform(platform_id: "595:b", stop_id: "595", name: "Tisei", lat: 46.5568, lon: 24.5475, routes: nil, toward: nil))
        store.toggle(Platform(platform_id: "538:c", stop_id: "538", name: "Corina 2", lat: 46.5327, lon: 24.5899, routes: nil, toward: nil))
        store.refresh(from: [
            Platform(platform_id: "530:a", stop_id: "530", name: "Corina", lat: 46.5332, lon: 24.5883, routes: nil, toward: nil),
            Platform(platform_id: "595:b", stop_id: "595", name: "Tisei", lat: 46.55754, lon: 24.54787, routes: nil, toward: nil),
        ])
        XCTAssertEqual(store.stops.map(\.name), ["Corina", "Tisei", "Corina 2"])        // peronul unit („538:c”) rămâne
        XCTAssertEqual(store.stops[1].lat, 46.55754, accuracy: 1e-9)
        XCTAssertEqual(FavoritesStore(defaults: defaults).stops.map(\.name), ["Corina", "Tisei", "Corina 2"])   // salvat
        store.refresh(from: [])                                                          // fără catalog: nu se schimbă nimic
        XCTAssertEqual(store.stops.count, 3)
    }

    /// 13 dec: sosirile vin din apelul pe peron + apelurile pe stație → aceeași cursă o singură dată, chiar dacă
    /// „acum”-ul serverului diferă cu câteva secunde între apeluri; varianta live câștigă.
    func testArrivalsFromSeveralCallsAreMergedPerTrip() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func a(_ trip: String, _ s: TimeInterval, _ source: String) -> StopArrival {
            StopArrival(route_id: "22", route_short_name: "22", route_color: nil, route_text_color: nil, headsign: "Unirii",
                        trip_id: trip, vehicle_id: nil, arrival_at: now.addingTimeInterval(s), source: source, distance_m: nil)
        }
        let out = StopArrivalsLoader.merged([
            a("t1", 0, "orar"), a("t2", 600, "orar"),                  // apelul pe peron
            a("t1", 2, "gps"), a("t2", 600, "orar"), a("t3", 300, "orar"), // apelul pe stație (aceleași curse + sensul opus)
            a("t4", -120, "orar"),                                      // trecută → nu apare
            a("t2", 2400, "orar"),                                      // aceeași cursă, altă trecere (buclă) → rămâne
        ], now: now)
        XCTAssertEqual(out.map { $0.trip_id ?? "" }, ["t1", "t3", "t2", "t2"])
        XCTAssertEqual(out.first?.source, "gps")
    }
}
