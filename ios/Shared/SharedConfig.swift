import Foundation

/// Ce împart aplicația și widget-ul (ținta TransitTGMWidgets): adresa Supabase, cheia publică, citirea datelor și
/// App Group-ul în care aplicația lasă stațiile salvate (widget-ul le citește de acolo).
enum SupabaseConfig {
    static let url = URL(string: "https://bsnolotunngmugfkmjzr.supabase.co")!
    /// Cheie publică (doar citire, protejată de RLS) – aceeași ca pe web.
    static let key = "sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt"
}

/// Datele de la Supabase vin ca text Postgres („2026-12-08 18:12:20.123+00”) sau ISO; le acceptăm pe amândouă.
/// Formatoarele se creează o singură dată (audit 9 dec: înainte, două la fiecare dată citită).
enum TransitDate {
    static func parse(_ s: String) -> Date? {
        var x = s.replacingOccurrences(of: " ", with: "T")
        if let r = x.range(of: #"[+-]\d{2}$"#, options: .regularExpression) { x.replaceSubrange(r, with: String(x[r]) + ":00") }
        x = x.replacingOccurrences(of: #"\.(\d{3})\d+"#, with: ".$1", options: .regularExpression)   // microsecunde → milisecunde
        return isoFrac.date(from: x) ?? iso.date(from: x)
    }
    nonisolated(unsafe) private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let x = parse(s) { return x }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "dată invalidă: \(s)"))
        }
        return d
    }()
}

/// Stațiile salvate, în App Group: aplicația le scrie la fiecare schimbare, widget-ul și Siri le citesc.
enum SharedStore {
    static let groupID = "group.ro.transittgm.app"
    static var defaults: UserDefaults { UserDefaults(suiteName: groupID) ?? .standard }
    private static let savedKey = "savedStops.v1"

    struct SavedStop: Codable, Hashable, Identifiable {
        let platformID: String
        let stopID: String?
        let name: String
        let lat: Double
        let lon: Double
        /// stop_id-urile ambelor sensuri (peroanele cu același nume, ≤ 300 m) – widget-ul arată ce arată și aplicația.
        var stopIDs: [String]? = nil
        var id: String { platformID }
    }

    static func savedStops() -> [SavedStop] {
        guard let d = defaults.data(forKey: savedKey) else { return [] }
        return (try? JSONDecoder().decode([SavedStop].self, from: d)) ?? []
    }

    static func setSavedStops(_ stops: [SavedStop]) {
        if let d = try? JSONEncoder().encode(stops) { defaults.set(d, forKey: savedKey) }
    }

    // MARK: Widget-ul „Automat” (18 dec)
    // „Vine în X minute la stația mea”, pe ecranul de blocare, fără să alegi stația: widget-ul ia stația salvată de lângă
    // tine (acasă dimineața, la serviciu seara). Totul rămâne pe telefon: locul tău nu pleacă nicăieri; serverul vede doar
    // stația cerută, ca până acum.
    private static let placeKey = "lastPlace.v1", platformsKey = "platforms.v1"

    /// Ultimul loc văzut de aplicație (rotunjit la ~10 m), pentru widget când nu are o locație a lui.
    struct Place: Codable, Equatable { let lat: Double; let lon: Double; let at: Date }

    static func lastPlace() -> Place? {
        defaults.data(forKey: placeKey).flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
    }
    static func setLastPlace(lat: Double, lon: Double, at: Date = Date()) {
        let p = Place(lat: (lat * 10_000).rounded() / 10_000, lon: (lon * 10_000).rounded() / 10_000, at: at)
        if let d = try? JSONEncoder().encode(p) { defaults.set(d, forKey: placeKey) }
    }

    /// Toate peroanele (nume, coordonate, stop_id-uri) – pentru „cea mai apropiată stație” când nu ai nimic salvat.
    static func platforms() -> [SavedStop] {
        defaults.data(forKey: platformsKey).flatMap { try? JSONDecoder().decode([SavedStop].self, from: $0) } ?? []
    }
    static func setPlatforms(_ p: [SavedStop]) {
        guard let d = try? JSONEncoder().encode(p), d != defaults.data(forKey: platformsKey) else { return }
        defaults.set(d, forKey: platformsKey)
    }

    /// Stația aleasă automat: cea salvată mai aproape de tine (≤ 1,5 km); altfel, dacă ești în alt cartier, peronul cel mai
    /// apropiat (≤ 700 m); altfel cea salvată mai aproape; fără loc cunoscut – prima salvată. Nil: nimic de arătat.
    static func automaticStop(saved: [SavedStop], platforms: [SavedStop], lat: Double?, lon: Double?) -> SavedStop? {
        guard let lat, let lon else { return saved.first }
        func d(_ s: SavedStop) -> Double {                      // metri, suficient de exact la scara unui oraș
            let ky = 111_320.0, kx = 111_320.0 * cos(lat * .pi / 180)
            return hypot((s.lat - lat) * ky, (s.lon - lon) * kx)
        }
        let nearSaved = saved.min { d($0) < d($1) }
        if let s = nearSaved, d(s) <= 1_500 { return s }
        if let p = platforms.min(by: { d($0) < d($1) }), d(p) <= 700 { return p }
        return nearSaved
    }
}

/// O sosire, așa cum o întoarce `stop_arrivals` (folosită și de widget și de Siri – fără restul aplicației).
struct ArrivalRow: Decodable, Hashable, Identifiable {
    let route_id: String?
    let route_short_name: String?
    let route_color: String?
    let route_text_color: String?
    let headsign: String?
    let trip_id: String?
    let vehicle_id: String?
    let arrival_at: Date
    let source: String
    let distance_m: Int?
    var id: String { "\(trip_id ?? route_id ?? "?")|\(arrival_at.timeIntervalSince1970)" }

    /// Aceeași cursă vine din mai multe apeluri (peronul + stațiile lui), iar serverul calculează „acum” la fiecare apel
    /// (greatest(now(), …)) → ora poate diferi cu câteva secunde. O cursă = o sosire (în 3 min); varianta live câștigă.
    static func merged(_ all: [ArrivalRow], now: Date) -> [ArrivalRow] {
        var kept: [ArrivalRow] = []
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

/// Citiri simple (fără SDK), comune aplicației și widget-ului.
enum TransitAPI {
    static func request(_ url: URL, timeout: TimeInterval = 10) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(SupabaseConfig.key, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(SupabaseConfig.key)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = timeout
        return r
    }

    static func rpc<T: Decodable>(_ name: String, _ params: [String: Any], timeout: TimeInterval = 10) async throws -> T {
        var r = request(SupabaseConfig.url.appending(path: "rest/v1/rpc/\(name)"), timeout: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: params)
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try TransitDate.decoder.decode(T.self, from: data)
    }

    static func get<T: Decodable>(_ path: String, _ query: [String: String], timeout: TimeInterval = 10) async throws -> T {
        let url = SupabaseConfig.url.appending(path: "rest/v1/\(path)")
            .appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        let (data, resp) = try await URLSession.shared.data(for: request(url, timeout: timeout))
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try TransitDate.decoder.decode(T.self, from: data)
    }

    /// Următoarele sosiri la o stație, din ambele sensuri: peronul (serverul adaugă și liniile unite cu el) + fiecare
    /// stop_id cu același nume; apelurile merg în paralel, dublurile dispar. Eroare doar dacă toate apelurile au eșuat.
    static func arrivals(platformID: String, stopIDs: [String] = [], horizonMinutes: Int = 90, limit: Int = 10) async throws -> [ArrivalRow] {
        var calls: [[String: Any]] = [["p_platform_id": platformID, "p_horizon_min": horizonMinutes, "p_limit": limit]]
        calls += Set(stopIDs).sorted().map { ["p_stop_id": $0, "p_horizon_min": horizonMinutes, "p_limit": limit] }
        var all: [ArrivalRow] = []
        var failed = 0
        await withTaskGroup(of: [ArrivalRow]?.self) { g in
            for c in calls {
                g.addTask {
                    do { let rows: [ArrivalRow] = try await rpc("stop_arrivals", c); return rows } catch { return nil }
                }
            }
            for await r in g { if let r { all += r } else { failed += 1 } }
        }
        if failed == calls.count { throw URLError(.cannotConnectToHost) }
        return ArrivalRow.merged(all, now: Date())
    }
}

/// Textele de sosire, aceleași peste tot (aplicație, widget, Live Activity, Siri).
enum ArrivalText {
    /// „4” + „min”, „acum”, „în stație”, „14:35” (peste 45 min).
    static func eta(arrival: Date, source: String, busMeters: Int?, now: Date = Date()) -> (big: String, small: String?) {
        let eta = max(0, arrival.timeIntervalSince(now))
        if source == "gps", let m = busMeters {
            if m <= 30 { return (String(localized: "în stație"), nil) }
            if m <= 150 && eta <= 60 { return (String(localized: "acum"), nil) }
        }
        let min = max(1, Int((eta / 60).rounded()))
        if min > 45 { return (arrival.formatted(date: .omitted, time: .shortened), nil) }
        return ("\(min)", String(localized: "min"))
    }

    /// Sursa sosirii, scurt (mereu vizibilă – regula proiectului).
    static func source(_ s: String) -> String {
        switch s {
        case "gps": return String(localized: "live")
        case "estimat": return String(localized: "estimat")
        case "neconfirmat": return String(localized: "neconfirmat")
        default: return String(localized: "orar")
        }
    }

    /// Pentru Comenzi rapide / Siri: „20 spre Tudor în 4 min (live); 44 în 7 min (orar)” – primele `max` sosiri.
    static func summary(_ rows: [ArrivalRow], now: Date = Date(), max: Int = 3) -> String {
        let next = rows.filter { $0.arrival_at > now.addingTimeInterval(-30) }.prefix(max)
        guard !next.isEmpty else { return String(localized: "Nicio sosire în următoarea oră și jumătate.") }
        return next.map { a in
            let t = eta(arrival: a.arrival_at, source: a.source, busMeters: a.distance_m, now: now)
            let when: String
            if let small = t.small { when = String(localized: "în \(t.big) \(small)") }
            else if t.big.contains(":") { when = String(localized: "la \(t.big)") }
            else { when = t.big }
            let line = a.route_short_name ?? "?"
            let to = a.headsign.map { String(localized: " spre \($0)") } ?? ""
            return "\(line)\(to) \(when) (\(source(a.source)))"
        }.joined(separator: "; ")
    }
}

extension String {
    /// „#0F766E” → (r, g, b) 0…1; nil dacă nu e o culoare validă.
    var rgb: (Double, Double, Double)? {
        var s = trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { return nil }
        return (Double((n >> 16) & 0xFF) / 255, Double((n >> 8) & 0xFF) / 255, Double(n & 0xFF) / 255)
    }
}
