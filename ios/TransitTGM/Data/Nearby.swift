import SwiftUI
import CoreLocation
import Observation

struct Departure: Decodable, Hashable {
    let arrival_at: Date
    let source: String          // gps · estimat · orar · neconfirmat
    let vehicle_id: String?
    let trip_id: String?
    let bus_m: Int?             // cât mai are autobuzul până la stație (doar gps)
    let delay_s: Int?
}

/// O linie + destinație, la stația cea mai apropiată de utilizator (din `nearby_departures`).
struct NearbyLine: Decodable, Identifiable, Hashable {
    let route_id: String?
    let route_short_name: String?
    let route_color: String?
    let route_text_color: String?
    let headsign: String?
    let platform_id: String
    let stop_id: String?
    let stop_name: String
    let stop_lat: Double
    let stop_lon: Double
    let walk_m: Int
    let departures: [Departure]
    var id: String { "\(route_id ?? "?")|\(headsign ?? "")|\(platform_id)" }
    var platform: Platform { Platform(platform_id: platform_id, stop_id: stop_id, name: stop_name, lat: stop_lat, lon: stop_lon, routes: nil, toward: nil) }
}

// MARK: - Logica de business: îl prind?

/// Regulile (aceleași ca pe web, unde e cazul):
/// - mers pe jos: 80 m/min (≈ 4,8 km/h), distanța în linie dreaptă × 1,25 (străzile nu sunt drepte), minim 1 min;
/// - „acum” doar autobuz urmărit GPS la ≤ 150 m și ≤ 60 s; „în stație” la ≤ 30 m; altfel minute, minim 1;
/// - prinzi autobuzul dacă ajungi în stație înainte de el, cu o marjă după cât de sigură e ora (audit 8 dec):
///   GPS sub 5 min → 0; GPS mai departe → 0,5 min; orar / estimat / neconfirmat → 1 min; peste 20 min → +1 min
///   (testul ETA: eroare mediană 20 s la 0–5 min, 131 s peste 20 min);
/// - arătăm prima plecare pe care o poți prinde; „pleacă acum” la ≤ 1 min de rezervă, „pleacă în X min” altfel.
enum Catch {
    static func walkMinutes(_ meters: Int) -> Int { max(1, Int((Double(meters) * 1.25 / 80).rounded(.up))) }

    enum Status: Equatable { case missed, goNow, leaveIn(Int) }

    static func margin(_ d: Departure, eta: Double) -> Double {
        var m = d.source == "gps" ? (eta < 5 ? 0 : 0.5) : 1
        if eta > 20 { m += 1 }
        return m
    }

    static func status(_ d: Departure, walk: Int, now: Date = Date()) -> Status {
        let eta = d.arrival_at.timeIntervalSince(now) / 60
        let spare = eta - margin(d, eta: eta) - Double(walk)
        if spare < 0 { return .missed }
        if spare <= 1 { return .goNow }
        return .leaveIn(Int(spare.rounded(.down)))
    }

    /// Prima plecare pe care o prinzi (sau prima, dacă nu prinzi niciuna).
    static func best(_ line: NearbyLine, now: Date = Date()) -> (Departure, Status)? {
        let w = walkMinutes(line.walk_m)
        for d in line.departures {
            let s = status(d, walk: w, now: now)
            if s != .missed { return (d, s) }
        }
        return line.departures.first.map { ($0, .missed) }
    }

    static func etaText(_ d: Departure, now: Date = Date()) -> (big: String, small: String?) {
        ArrivalText.eta(arrival: d.arrival_at, source: d.source, busMeters: d.bus_m, now: now)
    }

    /// Pentru VoiceOver: „într-un minut”, „în 5 minute”, „în 25 de minute”, „la 14:35”, „acum”, „în stație”.
    static func spokenETA(_ t: (big: String, small: String?)) -> String {
        guard t.small != nil, let n = Int(t.big) else { return t.big.contains(":") ? "la \(t.big)" : t.big }
        return n == 1 ? "într-un minut" : n < 20 ? "în \(n) minute" : "în \(n) de minute"
    }
}

// MARK: - Stațiile din jur (grupate ca panoul din stație)

/// O stație din jur: numele, cât mergi pe jos și liniile care pleacă de acolo. Peroanele cu același nume, la cel
/// mult 300 m unul de altul (cele două sensuri, pe o parte și pe alta a străzii), sunt aceeași stație pentru tine.
///
/// Simplificare 13 dec: înainte fiecare rând repeta „din stația X · 250 m · 4 min”; acum stația și mersul pe jos
/// apar o dată, în antet, iar rândurile spun doar linia, direcția și minutele.
struct NearbyGroup: Identifiable, Equatable {
    let name: String
    let lines: [NearbyLine]
    let saved: Bool
    /// Numele + al câtelea grup cu numele ăsta (rar: două stații cu același nume, la peste 300 m).
    let id: String
    var walk_m: Int { lines.map(\.walk_m).min() ?? 0 }
    /// Peronul cel mai apropiat (pentru steaua de salvare).
    var platform: Platform { (lines.min { $0.walk_m < $1.walk_m } ?? lines[0]).platform }

    /// Aceeași stație ca una salvată: același nume și la cel mult 300 m (numele se mai repetă prin oraș).
    func matches(_ s: FavStop) -> Bool {
        s.name == name && lines.contains { Self.near($0.stop_lat, $0.stop_lon, s.lat, s.lon) }
    }

    private static func near(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Bool {
        CLLocation(latitude: lat1, longitude: lon1).distance(from: CLLocation(latitude: lat2, longitude: lon2)) <= 300
    }

    /// Grupează pe stație. Ordinea: stațiile salvate primele, apoi cea mai apropiată; în stație, ce poți prinde
    /// cel mai curând, iar ce nu mai prinzi la final.
    static func make(_ lines: [NearbyLine], saved: [FavStop], now: Date = Date()) -> [NearbyGroup] {
        var buckets: [(name: String, lines: [NearbyLine])] = []
        for l in lines.sorted(by: { $0.walk_m < $1.walk_m }) {
            let same = buckets.firstIndex { b in
                b.name == l.stop_name && b.lines.contains(where: { near($0.stop_lat, $0.stop_lon, l.stop_lat, l.stop_lon) })
            }
            if let same {
                buckets[same].lines.append(l)
            } else {
                buckets.append((name: l.stop_name, lines: [l]))
            }
        }
        func rank(_ l: NearbyLine) -> (Bool, Date) {
            guard let b = Catch.best(l, now: now) else { return (true, .distantFuture) }
            return (b.1 == .missed, b.0.arrival_at)
        }
        var seen: [String: Int] = [:]
        let groups: [NearbyGroup] = buckets.map { (b) -> NearbyGroup in
            let n = seen[b.name, default: 0]
            seen[b.name] = n + 1
            let sorted = b.lines.sorted { x, y in
                let rx = rank(x), ry = rank(y)
                if rx.0 != ry.0 { return !rx.0 }
                if rx.1 != ry.1 { return rx.1 < ry.1 }
                return (x.route_short_name ?? "").localizedStandardCompare(y.route_short_name ?? "") == .orderedAscending
            }
            let g = NearbyGroup(name: b.name, lines: sorted, saved: false, id: "\(b.name)#\(n)")
            return NearbyGroup(name: g.name, lines: g.lines, saved: saved.contains { g.matches($0) }, id: g.id)
        }
        return groups.sorted { a, b in
            if a.saved != b.saved { return a.saved }
            if a.walk_m != b.walk_m { return a.walk_m < b.walk_m }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

@Observable
final class NearbyStore {
    private(set) var lines: [NearbyLine] = []
    private(set) var loading = false
    private(set) var failed = false
    private(set) var updatedAt: Date?
    @ObservationIgnored private var lastCoord: CLLocation?

    /// Reîncarcă dacă te-ai mutat ≥ 75 m sau au trecut ≥ 20 s (sau la cerere). Ordinea o face `NearbyGroup.make`.
    @MainActor
    func refresh(at loc: CLLocation, force: Bool = false) async {
        if !force, let last = lastCoord, let t = updatedAt, loc.distance(from: last) < 75, Date().timeIntervalSince(t) < 20 { return }
        loading = true
        defer { loading = false }
        do {
            lines = try await TransitAPI.rpc("nearby_departures", ["p_lat": loc.coordinate.latitude, "p_lon": loc.coordinate.longitude,
                                                            "p_radius_m": 700, "p_per_line": 3])
            lastCoord = loc
            updatedAt = Date()
            failed = false
        } catch {
            failed = true
        }
    }
}

/// Un rând: linia și direcția, sub ele – doar când cere ceva – „Pleacă acum” și următoarea sosire; în dreapta
/// minutele (mari) și sursa lor (live / estimat / orar – mereu vizibilă, regula proiectului).
struct NearbyRow: View {
    let line: NearbyLine
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let best = Catch.best(line, now: ctx.date)
            let next = best.flatMap { b in line.departures.first { $0.arrival_at > b.0.arrival_at } }
            HStack(alignment: .center, spacing: 12) {
                RouteBadge(label: line.route_short_name ?? "–", color: line.route_color, text: line.route_text_color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(line.headsign.map { "spre \($0)" } ?? "—").font(.onest(.headline)).lineLimit(1)
                    secondLine(status: best?.1, next: next, now: ctx.date)
                }
                Spacer(minLength: 4)
                if let b = best { etaView(b.0, now: ctx.date, missed: b.1 == .missed) }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(best, next: next, now: ctx.date))
            .accessibilityHint(best?.0.source == "gps" ? "Urmărește autobuzul pe hartă" : "Arată stația pe hartă")
        }
    }

    /// Doar ce cere o acțiune: „Pleacă acum” (≤ 1 min de rezervă) sau „Nu mai ajungi” (minutele gri). „Pleacă în X min”
    /// nu mai apare (13 dec): minutele mari + mersul pe jos din antetul stației spun deja asta.
    static func statusText(_ s: Catch.Status) -> String? {
        switch s {
        case .goNow: return "Pleacă acum"
        case .missed: return "Nu mai ajungi"
        case .leaveIn: return nil
        }
    }

    @ViewBuilder private func secondLine(status: Catch.Status?, next: Departure?, now: Date) -> some View {
        let st = status.flatMap(Self.statusText)
        if st != nil || next != nil {
            HStack(spacing: 4) {
                if let st {
                    Text(st).font(.onest(.subheadline, .semibold)).foregroundStyle(status == .goNow ? Color.orange : Color.secondary)
                }
                if let n = next {
                    let t = Catch.etaText(n, now: now)
                    Text((st == nil ? "" : "· ") + "apoi \(t.big)\(t.small.map { " " + $0 } ?? "")")
                        .font(.onest(.subheadline)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        }
    }

    private func etaView(_ d: Departure, now: Date, missed: Bool) -> some View {
        let t = Catch.etaText(d, now: now)
        return VStack(alignment: .trailing, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(t.big).font(.onest(.title2, .bold)).monospacedDigit()
                if let s = t.small { Text(s).font(.onest(.caption, .semibold)) }
            }
            .foregroundStyle(missed ? Color.secondary : d.source == "gps" ? Color.green : Color.primary)
            SourceTag(source: d.source)
        }
    }

    private func spoken(_ best: (Departure, Catch.Status)?, next: Departure?, now: Date) -> String {
        var parts = ["Linia \(line.route_short_name ?? "")"]
        if let h = line.headsign { parts.append("spre \(h)") }
        if let b = best {
            parts.append(Catch.spokenETA(Catch.etaText(b.0, now: now)))
            parts.append(SourceTag.spoken(b.0.source))
            if let st = Self.statusText(b.1) { parts.append(st) }
        }
        if let n = next { parts.append("apoi " + Catch.spokenETA(Catch.etaText(n, now: now))) }
        return parts.joined(separator: ", ")
    }
}

/// Sursa sosirii, mereu vizibilă (regula proiectului): live (GPS), estimat (autobuzul e pe sensul opus), orar.
struct SourceTag: View {
    let source: String
    var body: some View {
        switch source {
        case "gps":
            Label("live", systemImage: "dot.radiowaves.up.forward").labelStyle(.titleAndIcon)
                .font(.onest(.caption2, .bold)).foregroundStyle(.green)
        case "estimat":
            Text("estimat").font(.onest(.caption2, .semibold)).foregroundStyle(.orange)
        case "neconfirmat":
            Text("neconfirmat").font(.onest(.caption2)).foregroundStyle(.secondary)
        default:
            Text("orar").font(.onest(.caption2)).foregroundStyle(.secondary)
        }
    }

    /// Cum o citește VoiceOver.
    static func spoken(_ source: String) -> String {
        switch source {
        case "gps": return "live"
        case "estimat": return "estimat"
        case "neconfirmat": return "neconfirmat"
        default: return "după orar"
        }
    }
}
