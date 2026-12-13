import SwiftUI
import CoreLocation
import Observation

/// O stație salvată (steaua). Păstrăm doar ce trebuie ca s-o afișăm fără internet.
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

/// Stațiile salvate – doar pe telefon (UserDefaults), fără cont. O stație e aceeași dacă are același nume (ambele
/// sensuri sunt arătate oricum).
///
/// Simplificare 13 dec: un singur fel de „salvat” – stația. „Acasă” / „Serviciu” (două rânduri goale „Adaugă stația”
/// pentru oricine nu le setează) și liniile favorite (o linie se găsește din căutare în două atingeri) au ieșit.
/// Datele vechi nu se pierd: Acasă și Serviciu devin primele stații salvate.
@Observable
final class FavoritesStore {
    private(set) var stops: [FavStop] = []
    @ObservationIgnored private let key = "favorites.v1"
    @ObservationIgnored private let defaults: UserDefaults

    /// Forma salvată. `home`, `work`, `lines` = forma veche (până la 12 dec): doar citite, apoi rescrise fără ele.
    private struct Saved: Codable { var home: FavStop?; var work: FavStop?; var stops: [FavStop]; var lines: [String]? }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let d = defaults.data(forKey: key), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        stops = Self.unique([s.home, s.work].compactMap { $0 } + s.stops)
        if s.home != nil || s.work != nil || s.lines != nil { save() }      // o singură dată, la prima pornire
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Saved(home: nil, work: nil, stops: stops, lines: nil)) {
            defaults.set(d, forKey: key)
        }
    }

    /// Fără dubluri (după nume), în ordinea în care au fost salvate.
    static func unique(_ list: [FavStop]) -> [FavStop] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.name).inserted }
    }

    /// Stațiile de pe server se mai corectează (13 dec: poziții după GPS-ul autobuzelor, nume la dublurile unite), așa
    /// că stațiile salvate iau poziția și numele de acum, după id. Un peron unit cu altul nu mai e în catalog: rămâne
    /// cum era, iar sosirile lui vin oricum (serverul știe cu ce s-a unit).
    func refresh(from platforms: [Platform]) {
        guard !platforms.isEmpty, !stops.isEmpty else { return }
        let byID = Dictionary(platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        let updated = stops.map { s -> FavStop in
            guard let p = byID[s.platform_id], p.name != s.name || p.lat != s.lat || p.lon != s.lon else { return s }
            changed = true
            return FavStop(p)
        }
        guard changed else { return }
        stops = Self.unique(updated)
        save()
    }

    func isFavorite(_ p: Platform) -> Bool { stops.contains { $0.name == p.name } }
    func toggle(_ p: Platform) {
        if isFavorite(p) { stops.removeAll { $0.name == p.name } } else { stops.append(FavStop(p)) }
        save()
    }
}

/// Sosirile unei stații din AMBELE sensuri: toate stop_id-urile cu același nume pe o rază de 300 m
/// (în GTFS fiecare sens are de obicei stația lui). Folosit de cardul stației și de stațiile salvate.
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
        // Peronul însuși: serverul adaugă și liniile care opresc aici sub alt nume (dubluri unite, 13 dec – ex. linia 22
        // la „Corina 2” oprește la Corina). Apelurile după stop_id aduc și sensul opus. Dublurile dispar mai jos (id).
        var calls: [[String: Any]] = [["p_platform_id": p.platform_id, "p_horizon_min": 90, "p_limit": limit]]
        calls += ids.map { ["p_stop_id": $0, "p_horizon_min": 90, "p_limit": limit] }
        var all: [StopArrival] = []
        await withTaskGroup(of: [StopArrival].self) { g in
            for c in calls { g.addTask { (try? await API.rpc("stop_arrivals", c)) ?? [] } }
            for await r in g { all += r }
        }
        return merged(all, now: Date())
    }

    /// Aceeași cursă vine acum din două apeluri (peronul + stația lui), iar serverul calculează „acum” la fiecare apel
    /// (greatest(now(), …)) → ora poate diferi cu câteva secunde. O cursă = o sosire (în 3 min); varianta live câștigă.
    static func merged(_ all: [StopArrival], now: Date) -> [StopArrival] {
        var kept: [StopArrival] = []
        for a in all.filter({ $0.arrival_at > now.addingTimeInterval(-30) }).sorted(by: { $0.arrival_at < $1.arrival_at }) {
            if let i = kept.firstIndex(where: { k in
                k.id == a.id || (a.trip_id != nil && k.trip_id == a.trip_id && abs(k.arrival_at.timeIntervalSince(a.arrival_at)) < 180)
            }) {
                if kept[i].source != "gps" && a.source == "gps" { kept[i] = a }
            } else {
                kept.append(a)
            }
        }
        return kept.sorted { $0.arrival_at < $1.arrival_at }
    }
}

// MARK: - Stațiile salvate, sus pe „Aproape”

/// Stațiile salvate care NU sunt deja în lista din jur (cele din jur apar acolo, primele, cu steaua plină) – ca să
/// nu vezi aceeași stație de două ori. De acasă: stația de acasă e în listă; de la serviciu: aici, cu sosirile la zi.
/// Fără stații salvate secțiunea nu există (nimic de citit pentru cine nu folosește steaua).
struct SavedStopsSection: View {
    @Environment(FavoritesStore.self) private var favs
    /// Stațiile din lista „din jur” (nu le repetăm aici).
    let nearby: [NearbyGroup]

    var body: some View {
        let rest = favs.stops.filter { s in !nearby.contains { $0.matches(s) } }
        if !rest.isEmpty {
            Section {
                ForEach(rest) { s in
                    SavedStopRow(stop: s)
                        .swipeActions { Button(role: .destructive) { favs.toggle(s.platform) } label: { Label("Șterge", systemImage: "star.slash") } }
                        .contextMenu { Button(role: .destructive) { favs.toggle(s.platform) } label: { Label("Scoate din salvate", systemImage: "star.slash") } }
                }
            } header: {
                Text("Stații salvate").textCase(nil)
            }
        }
    }
}

/// Un rând de stație salvată: steaua, numele și primele 3 sosiri (insignă + minute; verde = live).
/// Apăsare → harta cu stația și toate sosirile.
private struct SavedStopRow: View {
    let stop: FavStop
    @Environment(CatalogStore.self) private var catalog
    @Environment(AppState.self) private var app
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false

    var body: some View {
        Button {
            app.select(line: nil); app.selectedStop = stop.platform; app.tab = .map
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "star.fill").font(.onest(.body, .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.brand, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(stop.name).font(.onest(.body, .semibold)).lineLimit(1)
                    if !loaded {
                        Text("Caut sosirile…").font(.onest(.subheadline)).foregroundStyle(.secondary)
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
        .accessibilityHint("Deschide stația pe hartă, cu toate sosirile")
        .task(id: stop.platform_id) {
            while !Task.isCancelled {
                arrivals = await StopArrivalsLoader.load(stop.platform, catalog: catalog, limit: 6)
                loaded = true
                try? await Task.sleep(for: .seconds(30 * EnergyStore.current.refreshScale))
            }
        }
    }
}
