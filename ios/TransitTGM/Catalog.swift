import SwiftUI
import Observation

struct RouteInfo: Decodable, Identifiable, Hashable {
    let route_id: String
    let short_name: String
    let display_color: String?
    let display_text_color: String?
    let sort_order: Int?
    var from_name: String? = nil
    var to_name: String? = nil
    var id: String { route_id }
    /// „Mureșeni Sat – SMURD” (capetele liniei), ca în lista de trasee din Tranzy.
    var terminals: String? {
        guard let a = from_name, let b = to_name else { return nil }
        return "\(a) – \(b)"
    }
}

struct Platform: Decodable, Identifiable, Hashable {
    let platform_id: String
    let stop_id: String?
    let name: String
    let lat: Double
    let lon: Double
    let routes: [String]?
    let toward: String?
    var id: String { platform_id }
}

/// Un sens al liniei (din `route_patterns`): traseul și stațiile în ordine.
struct RoutePattern: Decodable, Identifiable, Hashable {
    struct Stop: Decodable, Hashable { let seq: Int; let name: String; let along_m: Double?; let stop_id: String?; let platform_id: String? }
    let direction_id: Int
    let shape_id: String
    let is_main: Bool?
    let trips: Int?
    let headsign: String?
    let from_name: String?
    let to_name: String?
    let coords: [[Double]]?
    let stops: [Stop]?
    var id: String { shape_id }
    /// „spre Plopilor” – destinația sensului.
    var toward: String { to_name ?? headsign ?? (direction_id == 0 ? "Tur" : "Retur") }
}

/// Liniile și stațiile (se schimbă rar): o dată pe zi de la server, altfel din cache-ul telefonului.
@Observable
final class CatalogStore {
    private(set) var routes: [RouteInfo] = []
    private(set) var platforms: [Platform] = []
    @ObservationIgnored private let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]

    func route(_ id: String?) -> RouteInfo? { id.flatMap { id in routes.first { $0.route_id == id } } }

    func load() async {
        let rf = dir.appending(path: "routes-v2.json"), pf = dir.appending(path: "platforms.json")
        if let d = try? Data(contentsOf: rf), let r = try? API.decoder.decode([RouteInfo].self, from: d) { routes = Self.sorted(r) }
        if let d = try? Data(contentsOf: pf), let p = try? API.decoder.decode([Platform].self, from: d) { platforms = p }
        let age = (try? pf.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
        guard age > 86_400 || routes.isEmpty || platforms.isEmpty else { return }
        if let r: [RouteInfo] = try? await API.rpc("routes_overview", [:]) {
            routes = Self.sorted(r)
            try? JSONEncoder().encode(r.map(RouteRow.init)).write(to: rf)
        }
        if let p: [Platform] = try? await API.rpc("list_platforms", [:]) {
            platforms = p
            try? JSONEncoder().encode(p.map(PlatformRow.init)).write(to: pf)
        }
    }

    /// Ordinea firească a liniilor: 1, 2, 2B, 3 … 10, 10B (nu 1, 10, 10B, 2).
    private static func sorted(_ r: [RouteInfo]) -> [RouteInfo] {
        r.sorted { $0.short_name.localizedStandardCompare($1.short_name) == .orderedAscending }
    }

    // Copii codabile pentru cache (modelele sunt doar Decodable).
    private struct RouteRow: Encodable {
        let route_id: String, short_name: String, display_color: String?, display_text_color: String?, sort_order: Int?
        let from_name: String?, to_name: String?
        init(_ r: RouteInfo) {
            route_id = r.route_id; short_name = r.short_name; display_color = r.display_color; display_text_color = r.display_text_color
            sort_order = r.sort_order; from_name = r.from_name; to_name = r.to_name
        }
    }
    private struct PlatformRow: Encodable {
        let platform_id: String, stop_id: String?, name: String, lat: Double, lon: Double, routes: [String]?, toward: String?
        init(_ p: Platform) { platform_id = p.platform_id; stop_id = p.stop_id; name = p.name; lat = p.lat; lon = p.lon; routes = p.routes; toward = p.toward }
    }
}

/// Căutare (ca la Google Maps / Tranzy): linii și stații, fără diacritice obligatorii („piata” găsește „Piața”).
struct SearchSheet: View {
    @Environment(CatalogStore.self) private var catalog
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// Mod „alege o stație” (Acasă / Serviciu): fără linii, apăsarea pe o stație o întoarce și închide căutarea.
    var pickTitle: String? = nil
    var onPickStop: ((Platform) -> Void)? = nil

    private func norm(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) }

    private var lines: [RouteInfo] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        return q.isEmpty ? catalog.routes : catalog.routes.filter {
            norm($0.short_name).hasPrefix(q) || (q.count >= 3 && norm($0.terminals ?? "").contains(q))
        }
    }
    /// Stațiile cu același nume (două sensuri) apar o dată; alegem peronul cu cele mai multe linii.
    private var stops: [Platform] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        guard q.count >= 2 else { return [] }
        var seen = Set<String>(), out: [Platform] = []
        for p in catalog.platforms.filter({ norm($0.name).contains(q) })
            .sorted(by: { ($0.routes?.count ?? 0) > ($1.routes?.count ?? 0) }) where !seen.contains(p.name) {
            seen.insert(p.name); out.append(p)
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                if !lines.isEmpty, onPickStop == nil {
                    Section("Linii") {
                        ForEach(lines) { r in
                            NavigationLink {
                                LinePage(route: r) { dir, stop in
                                    app.select(line: r)
                                    app.lineDirection = dir
                                    if let stop { app.selectedStop = stop }
                                    app.tab = .map
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color)
                                    Text(r.terminals ?? "Linia \(r.short_name)").font(.onest(.subheadline)).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
                if !stops.isEmpty {
                    Section("Stații") {
                        ForEach(stops) { p in
                            Button {
                                if let onPickStop { onPickStop(p); dismiss(); return }
                                app.select(line: nil); app.selectedStop = p; app.clearVehicle(); app.tab = .map; dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.circle.fill").font(.onest(.title2)).foregroundStyle(Color.brand)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).font(.onest(.body, .semibold))
                                        if let r = p.routes, !r.isEmpty {
                                            Text("Linii: " + r.joined(separator: ", ")).font(.onest(.caption)).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if (lines.isEmpty || onPickStop != nil) && stops.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Stație sau linie")
            .navigationTitle(pickTitle ?? "Caută")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Închide") { dismiss() } } }
        }
    }
}

/// Insigna liniei (culoarea liniei, numărul cu alb/negru) – folosită peste tot, ca la Tranzy.
struct RouteBadge: View {
    enum Size { case small, regular, large }
    let label: String
    let color: String?
    let text: String?
    var size: Size = .regular
    var body: some View {
        let (font, w, h) = metrics
        Text(label)
            .font(font).monospacedDigit()
            .foregroundStyle(Color(hex: text) ?? .white)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 4)
            .frame(minWidth: w, minHeight: h)
            .background(Color(hex: color) ?? .gray, in: RoundedRectangle(cornerRadius: size == .small ? 6 : 10, style: .continuous))
    }
    private var metrics: (Font, CGFloat, CGFloat) {
        switch size {
        case .small: return (.onest(.caption, .heavy), 30, 22)
        case .regular: return (.onest(.headline, .heavy), 44, 34)
        case .large: return (.onest(.title3, .heavy), 56, 44)
        }
    }
}
