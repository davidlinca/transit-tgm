import SwiftUI

@main
struct TransitTGMApp: App {
    @State private var live = LiveStore()
    @State private var app = AppState()
    @State private var location = LocationService()
    @State private var catalog = CatalogStore()
    @State private var favs = FavoritesStore()
    @State private var energy = EnergyStore()
    @AppStorage("theme") private var theme = AppTheme.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    init() { Onest.applyAppearance() }       // titluri, tab bar, controale UIKit în Onest

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(live)
                .environment(app)
                .environment(location)
                .environment(catalog)
                .environment(favs)
                .environment(energy)
                .font(.onest(.body))                         // fontul implicit al aplicației: Onest
                .preferredColorScheme(AppTheme(rawValue: theme)?.scheme)
                .onAppear { Task { await catalog.load() } }
                // Datele live (push + listă) doar cât timp harta e pe ecran și aplicația e activă;
                // în fundal: fără date, fără GPS. La revenire: autobuzele apar direct la locul lor.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        if app.tab == .map { live.start() }
                        if app.tab == .nearby { location.start() }   // „Aproape” reia locația la revenire
                        Task { await catalog.load() }            // reîncearcă dacă prima pornire a fost fără internet
                    } else { live.stop(); location.stopAll() }
                }
                .onChange(of: app.tab, initial: true) { _, tab in
                    if tab == .map { live.start() } else { live.stop() }
                }
                // Economie (aleasă sau Low Power Mode): fără push, lista la 20 s
                .onChange(of: energy.mode, initial: true) { _, m in
                    live.economy = m == .economy
                    location.economy = m == .economy
                }
        }
    }
}

/// Patru pagini: „Aproape” (ce prind de lângă mine), „Hartă”, „Alerte”, „Favorite” (+ planificare, mai târziu).
/// Tab bar-ul nativ: pe iOS 26 e automat capsula plutitoare „Liquid Glass” din design.
struct RootView: View {
    @Environment(AppState.self) private var app
    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            NearbyScreen()
                .tabItem { Label("Aproape", systemImage: "figure.walk") }
                .tag(AppState.Tab.nearby)
            MapScreen()
                .tabItem { Label("Hartă", systemImage: "map") }
                .tag(AppState.Tab.map)
            AlertsScreen()
                .tabItem { Label("Alerte", systemImage: "bell") }
                .tag(AppState.Tab.alerts)
            SavedScreen()
                .tabItem { Label("Favorite", systemImage: "star") }
                .tag(AppState.Tab.saved)
        }
        .tint(.brand)
    }
}

/// Starea comună a navigării: ce e selectat pe hartă și cine controlează camera.
@Observable
final class AppState {
    enum Tab: Hashable { case nearby, map, alerts, saved }
    var tab: Tab = .nearby
    /// Autobuzul selectat pe hartă (card jos) și dacă harta îl urmărește.
    var selectedVehicleID: String?
    var following = false
    /// Stația selectată (card cu sosirile).
    var selectedStop: Platform?
    /// Stația ta când urmărești un autobuz (din „Aproape” sau din panoul stației): harta arată traseul rămas până
    /// la ea, minutele în dreptul stației și încadrează autobuzul + stația (ca la Uber: „ajunge în 3 min”).
    struct FollowStop: Equatable {
        let platform: Platform
        var arrival: Date?
        var source: String?
    }
    var followStop: FollowStop?
    /// Cât mai are autobuzul urmărit până la stația ta (m, rotunjit la 10 m) – îl calculează harta o dată pe secundă.
    var followRemaining: Int?
    /// Centrul hărții și raza vizibilă (m) – pentru lista accesibilă „Stații pe hartă” (nu redesenează nimic).
    @ObservationIgnored var mapCenter: (lat: Double, lon: Double, radius: Double)?
    /// Doar o linie pe hartă (din căutare): un singur sens (Tur/Retur) – traseul, stațiile ca puncte, autobuzele lui.
    private(set) var lineFilter: RouteInfo?
    private(set) var linePatterns: [RoutePattern] = []
    var lineDirection = 0

    /// Sensurile liniei: pentru fiecare direcție, varianta principală (cele mai multe curse).
    var lineDirections: [RoutePattern] {
        Dictionary(grouping: linePatterns, by: \.direction_id).values
            .compactMap { ps in ps.max { (($0.is_main ?? false) ? 1 : 0, $0.trips ?? 0) < (($1.is_main ?? false) ? 1 : 0, $1.trips ?? 0) } }
            .sorted { $0.direction_id < $1.direction_id }
    }
    var currentPattern: RoutePattern? { lineDirections.first { $0.direction_id == lineDirection } ?? lineDirections.first }

    func select(line r: RouteInfo?) {
        lineFilter = r
        linePatterns = []
        lineDirection = 0
        selectedVehicleID = nil
        following = false
        selectedStop = nil
        followStop = nil
        followRemaining = nil
        guard let r else { return }
        Task { @MainActor in
            if let p: [RoutePattern] = try? await API.rpc("route_patterns", ["p_route_id": r.route_id]), lineFilter?.route_id == r.route_id {
                linePatterns = p
            }
        }
    }

    /// Din „Aproape”: du-mă la autobuz (îl urmărește) sau, dacă nu e live, la stație.
    func show(departure d: Departure, line: NearbyLine) {
        select(line: nil)
        let stop = Platform(platform_id: line.platform_id, stop_id: line.stop_id, name: line.stop_name,
                            lat: line.stop_lat, lon: line.stop_lon, routes: nil, toward: nil)
        if let v = d.vehicle_id, d.source == "gps" {
            follow(vehicle: v, to: stop, arrival: d.arrival_at, source: d.source)
        } else {
            selectedVehicleID = nil
            following = false
            selectedStop = stop
        }
        tab = .map
    }

    /// Urmărește autobuzul `v` până la stația ta (fără stație: doar îl urmărește).
    func follow(vehicle v: String, to stop: Platform?, arrival: Date?, source: String?) {
        selectedStop = nil
        selectedVehicleID = v
        followStop = stop.map { FollowStop(platform: $0, arrival: arrival, source: source) }
        followRemaining = nil
        following = true
    }

    /// Închide autobuzul selectat (și urmărirea).
    func clearVehicle() {
        selectedVehicleID = nil
        following = false
        followStop = nil
        followRemaining = nil
    }
}

enum AppTheme: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
    var title: String { self == .system ? "Automat" : self == .light ? "Luminos" : "Întunecat" }
}

enum Config {
    /// Stilurile Transit TGM (în aplicație, generate cu ios/tools/make_map_styles.py din Positron / OpenFreeMap).
    /// Dacă lipsesc din pachet (proiect negenerat) sau nu se încarcă, harta trece pe Positron / Dark de pe rețea.
    static let styleTGMLight = Bundle.main.url(forResource: "tgm-light", withExtension: "json") ?? styleLight
    static let styleTGMDark = Bundle.main.url(forResource: "tgm-dark", withExtension: "json") ?? styleDark
    static let supabaseURL = URL(string: "https://bsnolotunngmugfkmjzr.supabase.co")!
    /// Cheie publică (doar citire, protejată de RLS) – aceeași ca pe web.
    static let supabaseKey = "sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt"
    /// Stiluri de hartă: OpenFreeMap (OpenMapTiles / OpenStreetMap). Fără date Google.
    static let styleLight = URL(string: "https://tiles.openfreemap.org/styles/positron")!
    static let styleDetailed = URL(string: "https://tiles.openfreemap.org/styles/liberty")!
    static let styleDark = URL(string: "https://tiles.openfreemap.org/styles/dark")!
    static let center = (lat: 46.5425, lon: 24.5575)
}

/// Apeluri REST către Supabase (fără SDK): RPC și citiri simple.
enum API {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let x = RealtimeClient.parseDate(s) { return x }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "dată invalidă: \(s)"))
        }
        return d
    }()

    private static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(Config.supabaseKey, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(Config.supabaseKey)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 10
        return r
    }

    static func rpc<T: Decodable>(_ name: String, _ params: [String: Any]) async throws -> T {
        var r = request(Config.supabaseURL.appending(path: "rest/v1/rpc/\(name)"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: params)
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decoder.decode(T.self, from: data)
    }

    static func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        let url = Config.supabaseURL.appending(path: "rest/v1/\(path)")
            .appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        let (data, resp) = try await URLSession.shared.data(for: request(url))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decoder.decode(T.self, from: data)
    }
}

extension Color {
    /// Culoarea Transit TGM (teal, ca pe web).
    static let brand = Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255)
}
