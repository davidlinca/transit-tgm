import SwiftUI
import CoreLocation
import Observation

/// O stație salvată (favorită / Acasă / Serviciu). Păstrăm doar ce trebuie ca s-o afișăm fără internet.
struct FavStop: Codable, Hashable, Identifiable {
    let platform_id: String
    let stop_id: String?
    let name: String
    let lat: Double
    let lon: Double
    var id: String { platform_id }
    init(_ p: Platform) { platform_id = p.platform_id; stop_id = p.stop_id; name = p.name; lat = p.lat; lon = p.lon }
    var platform: Platform { Platform(platform_id: platform_id, stop_id: stop_id, name: name, lat: lat, lon: lon, routes: nil, toward: nil) }
}

/// Favoritele (stații, linii) și „Acasă” / „Serviciu” – doar pe telefon (UserDefaults), fără cont.
/// O stație e aceeași dacă are același nume (ambele sensuri sunt arătate oricum).
@Observable
final class FavoritesStore {
    private(set) var home: FavStop?
    private(set) var work: FavStop?
    private(set) var stops: [FavStop] = []
    private(set) var lines: [String] = []            // route_id
    @ObservationIgnored private let key = "favorites.v1"

    private struct Saved: Codable { var home: FavStop?; var work: FavStop?; var stops: [FavStop]; var lines: [String] }

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            home = s.home; work = s.work; stops = s.stops; lines = s.lines
        }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(Saved(home: home, work: work, stops: stops, lines: lines)) {
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    func isFavorite(_ p: Platform) -> Bool { stops.contains { $0.name == p.name } }
    func toggle(_ p: Platform) {
        if isFavorite(p) { stops.removeAll { $0.name == p.name } } else { stops.append(FavStop(p)) }
        save()
    }
    func isFavorite(line id: String) -> Bool { lines.contains(id) }
    func toggle(line id: String) {
        if lines.contains(id) { lines.removeAll { $0 == id } } else { lines.append(id) }
        save()
    }
    func setHome(_ p: Platform?) { home = p.map(FavStop.init); save() }
    func setWork(_ p: Platform?) { work = p.map(FavStop.init); save() }
}

/// Sosirile unei stații din AMBELE sensuri: toate stop_id-urile cu același nume pe o rază de 300 m
/// (în GTFS fiecare sens are de obicei stația lui). Folosit de panoul stației și de favorite.
enum StopArrivalsLoader {
    static func stopIDs(for p: Platform, catalog: CatalogStore) -> [String] {
        var ids = Set<String>()
        if let s = p.stop_id { ids.insert(s) }
        let here = CLLocation(latitude: p.lat, longitude: p.lon)
        for q in catalog.platforms where q.name == p.name {
            if let s = q.stop_id, CLLocation(latitude: q.lat, longitude: q.lon).distance(from: here) <= 300 { ids.insert(s) }
        }
        return Array(ids)
    }

    static func load(_ p: Platform, catalog: CatalogStore, limit: Int = 10) async -> [StopArrival] {
        let ids = stopIDs(for: p, catalog: catalog)
        let calls: [[String: Any]] = ids.isEmpty
            ? [["p_platform_id": p.platform_id, "p_horizon_min": 90, "p_limit": limit]]
            : ids.map { ["p_stop_id": $0, "p_horizon_min": 90, "p_limit": limit] }
        var all: [StopArrival] = []
        await withTaskGroup(of: [StopArrival].self) { g in
            for c in calls { g.addTask { (try? await API.rpc("stop_arrivals", c)) ?? [] } }
            for await r in g { all += r }
        }
        var seen = Set<String>()
        return all.filter { $0.arrival_at > Date().addingTimeInterval(-30) && seen.insert($0.id).inserted }
                  .sorted { $0.arrival_at < $1.arrival_at }
    }
}

// MARK: - Secțiunea de favorite de pe „Aproape”

/// Sus pe „Aproape” (ca la Google Maps / Tranzy): Acasă, Serviciu, stațiile favorite cu următoarele sosiri,
/// liniile favorite ca insigne. Apăsare → harta cu stația / pagina liniei.
struct FavoritesSection: View {
    @Environment(FavoritesStore.self) private var favs
    @Environment(CatalogStore.self) private var catalog
    @Environment(AppState.self) private var app
    let pickStop: (_ forHome: Bool) -> Void
    let openLine: (RouteInfo) -> Void

    var body: some View {
        Section {
            FavStopRow(stop: favs.home, title: "Acasă", icon: "house.fill") { pickStop(true) }
            FavStopRow(stop: favs.work, title: "Serviciu", icon: "briefcase.fill") { pickStop(false) }
            ForEach(favs.stops) { s in
                FavStopRow(stop: s, title: nil, icon: "star.fill") {}
                    .swipeActions { Button(role: .destructive) { favs.toggle(s.platform) } label: { Label("Șterge", systemImage: "star.slash") } }
            }
            let routes = favs.lines.compactMap { catalog.route($0) }
            if !routes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(routes) { r in
                            Button { openLine(r) } label: {
                                RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Linia \(r.short_name)")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("Favorite").textCase(nil)
        }
    }
}

/// Un rând de stație favorită: iconița (Acasă / Serviciu / stea), numele și primele 3 sosiri (insignă + minute).
/// Fără stație setată: „Adaugă stația” (deschide căutarea).
private struct FavStopRow: View {
    let stop: FavStop?
    let title: String?
    let icon: String
    let onAdd: () -> Void
    @Environment(CatalogStore.self) private var catalog
    @Environment(AppState.self) private var app
    @State private var arrivals: [StopArrival] = []

    var body: some View {
        Button {
            if let s = stop { app.select(line: nil); app.selectedStop = s.platform; app.tab = .map } else { onAdd() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.onest(.body, .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.brand, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(title.map { t in stop.map { "\(t) · \($0.name)" } ?? t } ?? stop?.name ?? "")
                        .font(.onest(.body, .semibold)).lineLimit(1)
                    if stop == nil {
                        Text("Adaugă stația").font(.onest(.subheadline)).foregroundStyle(Color.brand)
                    } else if arrivals.isEmpty {
                        Text("Nicio sosire în următoarea oră").font(.onest(.subheadline)).foregroundStyle(.secondary)
                    } else {
                        TimelineView(.periodic(from: .now, by: 15)) { ctx in
                            HStack(spacing: 10) {
                                ForEach(arrivals.prefix(3)) { a in
                                    let t = Catch.etaText(a.asDeparture, now: ctx.date)
                                    HStack(spacing: 4) {
                                        RouteBadge(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: .small)
                                        Text(t.big + (t.small.map { " " + $0 } ?? "")).font(.onest(.subheadline, .semibold)).monospacedDigit()
                                            .foregroundStyle(a.source == "gps" ? Color.green : Color.primary)
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: stop?.platform_id) {
            guard let s = stop else { arrivals = []; return }
            while !Task.isCancelled {
                arrivals = await StopArrivalsLoader.load(s.platform, catalog: catalog, limit: 6)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}
