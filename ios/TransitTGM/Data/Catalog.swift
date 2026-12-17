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
    func route(named n: String) -> RouteInfo? { routes.first { $0.short_name == n } }
    func platform(_ id: String) -> Platform? { platforms.first { $0.platform_id == id } }

    @MainActor
    func load() async {
        // platforms-v2 (13 dec): stațiile corectate după GPS-ul autobuzelor + dublurile unite → descărcate din nou la
        // prima pornire, fără să așteptăm expirarea de 24 h a copiei vechi.
        let rf = dir.appending(path: "routes-v2.json"), pf = dir.appending(path: "platforms-v2.json")
        if let d = try? Data(contentsOf: rf), let r = try? TransitDate.decoder.decode([RouteInfo].self, from: d) { routes = Self.sorted(r) }
        if let d = try? Data(contentsOf: pf), let p = try? TransitDate.decoder.decode([Platform].self, from: d) { platforms = p }
        let age = (try? pf.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
        guard age > 86_400 || routes.isEmpty || platforms.isEmpty else { return }
        if let r: [RouteInfo] = try? await TransitAPI.rpc("routes_overview", [:]) {
            routes = Self.sorted(r)
            try? JSONEncoder().encode(r.map(RouteRow.init)).write(to: rf)
        }
        if let p: [Platform] = try? await TransitAPI.rpc("list_platforms", [:]) {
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
