import Foundation
import Observation

/// Un rând din view-ul `vehicles_live` (Supabase). Cursa, traseul și sensul le decide serverul.
struct Vehicle: Decodable, Identifiable, Equatable {
    let vehicle_id: String
    let route_id: String?
    let route_short_name: String?
    let route_color: String?
    let route_text_color: String?
    let shape_id: String?
    let direction_id: Int?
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

/// Ține datele live. Pozițiile vin prin push (Supabase Realtime, ~10 s pe autobuz); lista completă cu cursa/traseul
/// potrivit de server (`vehicles_live`) se reia la 30 s – sau la 10 s dacă push-ul nu merge (rezervă).
@Observable
final class LiveStore {
    private(set) var vehicles: [String: Vehicle] = [:]
    private(set) var error: String?
    private(set) var isPushLive = false
    @ObservationIgnored let shapes: ShapeStore
    @ObservationIgnored let motion: MotionEngine
    @ObservationIgnored private let realtime = RealtimeClient()
    /// Ultima poziție GPS pe vehicul (din push) – în afara observării, ca SwiftUI să nu se redeseneze la fiecare mesaj.
    @ObservationIgnored private(set) var lastGPS: [String: Date] = [:]
    /// Pentru modul diagnostic (Setări): ultimul mesaj push, ultima listă completă (cât a durat, câți octeți).
    @ObservationIgnored private(set) var lastPushAt: Date?
    @ObservationIgnored private(set) var lastRefreshAt: Date?
    @ObservationIgnored private(set) var lastRefreshMs: Double = 0
    @ObservationIgnored private(set) var lastRefreshBytes = 0

    init() {
        let s = ShapeStore(); shapes = s; motion = MotionEngine(shapes: s)
        realtime.onPosition = { [weak self] p in self?.ingest(p) }
        realtime.onStatus = { [weak self] live in self?.isPushLive = live }
        // rețeaua a revenit → lista completă imediat (nu așteptăm următoarea reîncărcare)
        realtime.onNetworkBack = { [weak self] in Task { await self?.refresh() } }
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var shapesTask: Task<Void, Never>?
    /// Economie: fără push (websocket deschis = radio activ), doar lista la 20 s.
    @ObservationIgnored var economy = false {
        didSet {
            guard economy != oldValue else { return }
            motion.horizon = economy ? 45 : 30                // pozițiile vin mai rar → estimăm puțin mai departe
            guard task != nil else { return }
            if economy { realtime.stop(); isPushLive = false } else { realtime.start() }
        }
    }
    private var decoder: JSONDecoder { TransitDate.decoder }
    /// Crește după ce traseele sunt pe telefon (harta redesenează linia aleasă / urmărirea cu traseele aliniate).
    private(set) var shapesVersion = 0

    func start() {
        guard task == nil else { return }
        motion.resync()   // după o pauză: autobuzele apar direct la locul lor, fără să „recupereze” pe hartă
        if !economy { realtime.start() }
        // traseele (o dată, apoi din cache) în PARALEL cu prima listă de autobuze: până pe 18 dec lista aștepta după
        // trasee (la pornire sau cu cache-ul expirat: 1–3 cereri în plus până apăreau autobuzele)
        if shapes.shapes.isEmpty, shapesTask == nil {
            shapesTask = Task { [weak self] in
                await self?.shapes.load()
                await MainActor.run { self?.shapesVersion += 1; self?.shapesTask = nil }
            }
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let wait: Double = (self?.economy ?? false) ? 20 : (self?.isPushLive ?? false) ? 30 : 10
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Oprit (alt tab, fundal): uităm vechimea pozițiilor, ca la revenire pastila să nu arate „întârziate” până vine lista.
    func stop() { task?.cancel(); task = nil; realtime.stop(); lastGPS.removeAll() }

    private func ingest(_ p: RealtimeClient.Position) {
        lastPushAt = Date()
        guard let v = vehicles[p.id] else { return }          // autobuz nou → apare la următoarea listă completă
        lastGPS[p.id] = p.gpsTime
        motion.update(id: p.id, lat: p.lat, lon: p.lon, shapeID: v.shape_id, gpsTime: p.gpsTime, receivedAt: Date())
    }

    /// Cât de veche e cea mai nouă poziție primită, din tot orașul (s). Normal ≤ ~20 s; peste 45 s sursa a înghețat
    /// (măsurat 9 dec: 17 înghețări ≥ 30 s în 24 h, de 1–1,5 min, pe la :20 și :50) – pastila o spune pe față.
    func feedAge(now: Date = Date()) -> TimeInterval? { lastGPS.values.max().map { now.timeIntervalSince($0) } }

    func gpsAge(_ id: String) -> TimeInterval {
        guard let t = lastGPS[id] ?? vehicles[id]?.gps_ts else { return .infinity }
        return Date().timeIntervalSince(t)
    }

    /// Doar coloanele folosite (ca la Uber: mesaje cât mai mici – contează la date mobile și baterie).
    private static let columns = "vehicle_id,route_id,route_short_name,route_color,route_text_color,shape_id,direction_id,"
        + "headsign,lat,lon,speed,bearing,gps_ts,delay_s,at_terminus,departs_at,departs_headsign"

    @MainActor
    func refresh() async {
        let req = TransitAPI.request(SupabaseConfig.url.appending(path: "rest/v1/vehicles_live")
            .appending(queryItems: [.init(name: "select", value: Self.columns)]), timeout: 8)
        let started = Date()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { error = "Serverul nu răspunde"; return }
            lastRefreshAt = Date(); lastRefreshMs = Date().timeIntervalSince(started) * 1000; lastRefreshBytes = data.count
            // un rând stricat nu strică toată lista (îl sărim)
            let rows = try decoder.decode([Lossy<Vehicle>].self, from: data).compactMap(\.value)
            let now = Date()
            var next: [String: Vehicle] = [:]
            for v in rows {
                next[v.vehicle_id] = v
                if (lastGPS[v.vehicle_id] ?? .distantPast) < v.gps_ts { lastGPS[v.vehicle_id] = v.gps_ts }
                motion.update(id: v.vehicle_id, lat: v.lat, lon: v.lon, shapeID: v.shape_id, gpsTime: v.gps_ts, receivedAt: now)
            }
            for id in vehicles.keys where next[id] == nil { motion.remove(id: id); lastGPS[id] = nil }
            if next != vehicles { vehicles = next }
            if error != nil { error = nil }
        } catch {
            self.error = "Fără conexiune"
        }
    }
}

/// Decodare tolerantă: un element invalid devine nil, restul listei rămâne.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
