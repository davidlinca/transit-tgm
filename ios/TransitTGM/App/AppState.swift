import SwiftUI
import Observation

/// Starea navigării (17 dec – o singură hartă cu foaia de jos peste ea, ca Apple Maps / Transit):
/// foaia e un NavigationStack, iar harta arată ce e în vârful lui – stația aleasă, autobuzul ales, linia aleasă.
/// Înapoi în foaie = înapoi pe hartă; o apăsare pe hartă schimbă vârful foii. O singură sursă de adevăr.
@Observable
final class AppState {
    enum Route: Hashable {
        case stop(Platform)
        case line(RouteInfo)
        case vehicle(String)
        case timetable(RouteInfo, RoutePattern)
        case about
    }

    /// Ce e deschis în foaie, de jos în sus.
    var path: [Route] = [] { didSet { if path != oldValue { pathChanged(old: oldValue) } } }
    /// Înălțimea foii: mică (harta în prim-plan), jumătate, sus (lista în prim-plan).
    var detent: PresentationDetent = AppState.half
    /// Căutarea deschisă (foaia urcă sus).
    var searching = false {
        didSet { if searching != oldValue { detent = searching ? .large : (path.isEmpty ? Self.half : Self.detent(for: path.last)) } }
    }
    /// Unde începe foaia pe ecran și cât de înalt e ecranul (puncte, în fereastră) – harta își lasă zona liberă deasupra.
    var sheetTop: CGFloat = 0
    var windowHeight: CGFloat = 0
    var sheetHeight: CGFloat { windowHeight > 0 && sheetTop > 0 ? max(0, windowHeight - sheetTop) : 0 }
    /// „Locația mea” (butonul de pe hartă) și dacă harta te urmărește acum (butonul plin).
    var locateTick = 0
    var cameraOnMe = false
    /// Un link primit cu aplicația deja deschisă (acțiunile de pe iconiță) – îl tratează RootView.
    var incomingURL: URL?

    /// Autobuzul ales e urmărit de cameră.
    var following = false
    /// Stația ta când urmărești un autobuz: harta arată traseul rămas până la ea, minutele în dreptul stației și
    /// încadrează autobuzul + stația (ca la Uber: „ajunge în 3 min”).
    struct FollowStop: Equatable {
        let platform: Platform
        var arrival: Date?
        var source: String?
    }
    var followStop: FollowStop?
    /// Cât mai are autobuzul urmărit până la stația ta (m, rotunjit la 10 m) – îl calculează harta o dată pe secundă.
    var followRemaining: Int?

    /// Sensul liniei alese (Tur / Retur) – același în foaie și pe hartă.
    var lineDirection = 0
    private(set) var linePatterns: [RoutePattern] = []
    @ObservationIgnored private var patternsFor: String?

    /// Pentru Siri / Comenzi rapide (App Intents), care deschid aplicația la o stație.
    nonisolated(unsafe) static weak var shared: AppState?
    init() { Self.shared = self }

    static let peek = PresentationDetent.height(124)
    static let half = PresentationDetent.medium
    static let detents: Set<PresentationDetent> = [peek, half, .large]

    // MARK: Ce arată harta (din vârful foii)
    var selectedVehicleID: String? { if case .vehicle(let id)? = path.last { return id }; return nil }
    var selectedStop: Platform? { if case .stop(let p)? = path.last { return p }; return nil }
    /// Linia aleasă: cea mai de sus din foaie (o stație deschisă din linie păstrează linia pe hartă).
    var lineFilter: RouteInfo? {
        for r in path.reversed() { if case .line(let x) = r { return x } }
        return nil
    }

    /// Sensurile liniei: pentru fiecare direcție, varianta principală (cele mai multe curse).
    var lineDirections: [RoutePattern] {
        Dictionary(grouping: linePatterns, by: \.direction_id).values
            .compactMap { ps in ps.max { (($0.is_main ?? false) ? 1 : 0, $0.trips ?? 0) < (($1.is_main ?? false) ? 1 : 0, $1.trips ?? 0) } }
            .sorted { $0.direction_id < $1.direction_id }
    }
    var currentPattern: RoutePattern? { lineDirections.first { $0.direction_id == lineDirection } ?? lineDirections.first }

    static func detent(for r: Route?) -> PresentationDetent {
        switch r {
        case .vehicle?: return peek            // autobuzul tău: harta în prim-plan
        case .timetable?, .about?: return .large
        default: return half
        }
    }

    private func pathChanged(old: [Route]) {
        // autobuzul nu mai e în vârf (sau altul) → nu mai urmărim
        if old.last != path.last {
            if case .vehicle(let a)? = old.last, selectedVehicleID != a {
                following = false; followStop = nil; followRemaining = nil
            }
            if !searching { detent = Self.detent(for: path.last) }
        }
        let l = lineFilter
        if l?.route_id != patternsFor { loadPatterns(l) }
    }

    private func loadPatterns(_ r: RouteInfo?) {
        patternsFor = r?.route_id
        linePatterns = []
        lineDirection = 0
        guard let r else { return }
        Task { @MainActor in
            if let p: [RoutePattern] = try? await TransitAPI.rpc("route_patterns", ["p_route_id": r.route_id]), patternsFor == r.route_id {
                linePatterns = p
            }
        }
    }

    // MARK: Acțiuni
    /// Din foaie (liste): deschide pagina peste cea de acum.
    func open(_ r: Route) {
        searching = false
        if path.last == r { return }
        path.append(r)
    }

    /// De pe hartă: o stație / un autobuz înlocuiește cardul deschis tot de pe hartă (nu se adună zeci de pagini),
    /// dar o linie deschisă rămâne dedesubt (Înapoi te duce la ea).
    func showFromMap(_ r: Route) {
        searching = false
        switch path.last {
        case .stop?, .vehicle?: path[path.count - 1] = r
        default: path.append(r)
        }
    }

    /// Apăsare pe hartă în gol: se închide cardul stației / autobuzului.
    func mapDeselected() {
        switch path.last {
        case .stop?, .vehicle?: path.removeLast()
        default: break
        }
    }

    func closeTop() { if !path.isEmpty { path.removeLast() } }
    func goHome() { searching = false; path = [] }

    /// Din „Aproape”: du-mă la autobuz (îl urmărește până la stația mea) sau, dacă nu e live, la stație.
    func show(departure d: Departure, line: NearbyLine) {
        let stop = Platform(platform_id: line.platform_id, stop_id: line.stop_id, name: line.stop_name,
                            lat: line.stop_lat, lon: line.stop_lon, routes: nil, toward: nil)
        if let v = d.vehicle_id, d.source == "gps" {
            follow(vehicle: v, to: stop, arrival: d.arrival_at, source: d.source)
        } else {
            open(.stop(stop))
        }
    }

    /// Urmărește autobuzul `v` până la stația ta (fără stație: doar îl urmărește).
    func follow(vehicle v: String, to stop: Platform?, arrival: Date?, source: String?) {
        searching = false
        if case .vehicle? = path.last { path[path.count - 1] = .vehicle(v) } else { path.append(.vehicle(v)) }
        followStop = stop.map { FollowStop(platform: $0, arrival: arrival, source: source) }
        followRemaining = nil
        following = true
    }

    /// Linia (din căutare, din cardul stației): pagina liniei + linia pe hartă; opțional sensul.
    func open(line r: RouteInfo, direction: Int? = nil) {
        open(.line(r))
        if let direction { lineDirection = direction }
    }

    /// Link-urile aplicației (widget, Live Activity, Control Center, Comenzi rapide):
    /// transittgm://stop/<platform_id>, transittgm://line/<nume>, transittgm://vehicle/<id>?stop=<platform_id>,
    /// transittgm://home.
    func handle(_ url: URL, catalog: CatalogStore) {
        guard url.scheme == "transittgm" else { return }
        let id = url.pathComponents.dropFirst().first ?? ""
        switch url.host() {
        case "stop": if let p = catalog.platform(id) { goHome(); open(.stop(p)) }
        case "line": if let r = catalog.route(named: id) { goHome(); open(line: r) }
        case "vehicle" where !id.isEmpty:
            let stopID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stop" }?.value
            goHome()
            follow(vehicle: id, to: stopID.flatMap { catalog.platform($0) }, arrival: nil, source: nil)
        case "home": goHome()
        case "search": goHome(); searching = true
        default: break
        }
    }
}
