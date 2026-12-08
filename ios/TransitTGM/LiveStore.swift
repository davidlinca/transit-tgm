import Foundation
import Observation

/// Un rând din view-ul `vehicles_live` (Supabase). Cursa, traseul și sensul le decide serverul.
struct Vehicle: Decodable, Identifiable, Equatable {
    let vehicle_id: String
    let route_id: String?
    let route_short_name: String?
    let route_color: String?
    let route_text_color: String?
    let headsign: String?
    let lat: Double
    let lon: Double
    let speed: Double?
    let bearing: Double?
    let gps_ts: Date
    let delay_s: Int?
    let at_terminus: Bool?
    let departs_at: Date?
    let departs_headsign: String?

    var id: String { vehicle_id }
    /// Fără route_id = autobuz în afara serviciului (garaj, tranzit).
    var label: String { route_id == nil ? "–" : (route_short_name ?? "–") }
}

/// Ține ultimele poziții primite și le dă motorului de mișcare.
@Observable
final class LiveStore {
    private(set) var vehicles: [String: Vehicle] = [:]
    private(set) var lastUpdate: Date?
    private(set) var error: String?
    let motion = MotionEngine()

    private var task: Task<Void, Never>?
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        let f1 = ISO8601DateFormatter(); f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let f2 = ISO8601DateFormatter(); f2.formatOptions = [.withInternetDateTime]
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let x = f1.date(from: s) ?? f2.date(from: s) { return x }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "dată invalidă: \(s)"))
        }
        return d
    }()

    func start() {
        guard task == nil else { return }
        motion.resync()   // după o pauză: fără să „recupereze” pe hartă tot ce s-a întâmplat între timp
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(Config.pollSeconds))
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    @MainActor
    func refresh() async {
        var req = URLRequest(url: Config.supabaseURL.appending(path: "rest/v1/vehicles_live").appending(queryItems: [.init(name: "select", value: "*")]))
        req.setValue(Config.supabaseKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(Config.supabaseKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 8
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { error = "Serverul nu răspunde"; return }
            let rows = try decoder.decode([Vehicle].self, from: data)
            let now = Date()
            var next: [String: Vehicle] = [:]
            for v in rows {
                next[v.vehicle_id] = v
                motion.update(id: v.vehicle_id, lat: v.lat, lon: v.lon, gpsTime: v.gps_ts, receivedAt: now)
            }
            for id in vehicles.keys where next[id] == nil { motion.remove(id: id) }
            vehicles = next
            lastUpdate = now
            error = nil
        } catch {
            self.error = "Fără conexiune"
        }
    }
}
