import AppIntents
import Foundation

/// O stație salvată, ca parametru pentru widget, Control Center și Comenzi rapide (citită din App Group).
struct StopEntity: AppEntity, Identifiable, Hashable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Stație") }
    static var defaultQuery: StopQuery { StopQuery() }

    /// platform_id
    let id: String
    let name: String
    var stopIDs: [String] = []

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: "bus.fill"))
    }

    init(id: String, name: String, stopIDs: [String] = []) { self.id = id; self.name = name; self.stopIDs = stopIDs }
    init(_ s: SharedStore.SavedStop) { self.init(id: s.platformID, name: s.name, stopIDs: s.stopIDs ?? s.stopID.map { [$0] } ?? []) }

    /// Link-ul aplicației către stație (transittgm://stop/<platform_id>).
    var url: URL { TransitLinks.stop(id) }
}

struct StopQuery: EntityQuery {
    init() {}
    func entities(for identifiers: [StopEntity.ID]) async throws -> [StopEntity] {
        SharedStore.savedStops().filter { identifiers.contains($0.platformID) }.map(StopEntity.init)
    }
    func suggestedEntities() async throws -> [StopEntity] { SharedStore.savedStops().map(StopEntity.init) }
    func defaultResult() async -> StopEntity? { SharedStore.savedStops().first.map(StopEntity.init) }
}

/// Link-urile aplicației (widget, Live Activity, Control Center, Comenzi rapide).
enum TransitLinks {
    static let home = URL(string: "transittgm://home")!
    static func stop(_ platformID: String) -> URL {
        URL(string: "transittgm://stop/" + (platformID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? platformID)) ?? home
    }
    static func vehicle(_ id: String, stop platformID: String?) -> URL {
        var c = URLComponents()
        c.scheme = "transittgm"; c.host = "vehicle"; c.path = "/" + id
        if let platformID { c.queryItems = [URLQueryItem(name: "stop", value: platformID)] }
        return c.url ?? home
    }
}

/// Configurarea widget-ului „Stația mea”: una dintre stațiile salvate (implicit prima).
struct SelectStopIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Stația" }
    static var description: IntentDescription { IntentDescription("Sosirile la una dintre stațiile tale salvate. Fără stație aleasă: automat, cea salvată de lângă tine.") }

    @Parameter(title: "Stația", description: "Gol = automat (stația salvată de lângă tine)") var stop: StopEntity?

    init() {}
    init(stop: StopEntity?) { self.stop = stop }
}

/// Deschide aplicația la stație (Control Center, Comenzi rapide, Spotlight).
struct OpenStopIntent: AppIntent {
    static var title: LocalizedStringResource { "Deschide stația" }
    static var description: IntentDescription { IntentDescription("Deschide Transit TGM la o stație salvată, cu toate sosirile.") }

    @Parameter(title: "Stația") var stop: StopEntity?

    init() {}
    init(stop: StopEntity?) { self.stop = stop }

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(stop?.url ?? TransitLinks.home))
    }
}

/// Butonul „reîncarcă” din widget: după rulare, WidgetKit cere sosirile din nou.
struct ReloadArrivalsIntent: AppIntent {
    static var title: LocalizedStringResource { "Reîncarcă sosirile" }
    static var isDiscoverable: Bool { false }
    init() {}
    func perform() async throws -> some IntentResult { .result() }
}
