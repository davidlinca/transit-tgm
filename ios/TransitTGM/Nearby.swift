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
        let eta = max(0, d.arrival_at.timeIntervalSince(now))
        if d.source == "gps", let m = d.bus_m {
            if m <= 30 { return ("în stație", nil) }
            if m <= 150 && eta <= 60 { return ("acum", nil) }
        }
        let min = max(1, Int((eta / 60).rounded()))
        if min > 45 { return (d.arrival_at.formatted(date: .omitted, time: .shortened), nil) }
        return ("\(min)", "min")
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
    func refresh(at loc: CLLocation, force: Bool = false) async {
        if !force, let last = lastCoord, let t = updatedAt, loc.distance(from: last) < 75, Date().timeIntervalSince(t) < 20 { return }
        loading = true
        defer { loading = false }
        do {
            lines = try await API.rpc("nearby_departures", ["p_lat": loc.coordinate.latitude, "p_lon": loc.coordinate.longitude,
                                                            "p_radius_m": 700, "p_per_line": 3])
            lastCoord = loc
            updatedAt = Date()
            failed = false
        } catch {
            failed = true
        }
    }
}

// MARK: - Ecranul „Aproape”

/// „Aproape” răspunde la o singură întrebare: ce prind de lângă mine și când plec? Sus stațiile salvate (cele care
/// nu sunt deja în jur), apoi stațiile din jur cu liniile lor. Un singur buton: căutarea. „Cum calculăm” și „Despre”
/// sunt la finalul listei (le caută doar cine e curios).
struct NearbyScreen: View {
    @Environment(LocationService.self) private var location
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @State private var store = NearbyStore()
    @State private var showSearch = false
    @State private var showAbout = false
    @State private var lineToShow: RouteInfo?

    private enum Phase { case denied, loading, failed, empty, ready }
    private var phase: Phase {
        if location.denied { return .denied }
        if !store.lines.isEmpty { return .ready }
        if location.location == nil || (store.updatedAt == nil && !store.failed) { return .loading }
        return store.failed ? .failed : .empty
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Aproape de tine")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                            .accessibilityLabel("Caută o stație sau o linie")
                    }
                }
                .sheet(isPresented: $showSearch) { SearchSheet() }
                .sheet(isPresented: $showAbout) { AboutSheet() }
                .sheet(item: $lineToShow) { r in
                    NavigationStack {
                        LinePage(route: r) { dir, stop in
                            app.select(line: r)
                            app.lineDirection = dir
                            if let stop { app.selectedStop = stop }
                            lineToShow = nil
                            app.tab = .map
                        }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Închide") { lineToShow = nil } } }
                    }
                }
        }
        .onAppear { location.start() }
        .onDisappear { if app.tab != .nearby { location.stop() } }
        .task(id: location.location.map { Int($0.coordinate.latitude * 2000) * 100_000 + Int($0.coordinate.longitude * 2000) }) {
            if let l = location.location { await store.refresh(at: l) }
        }
        .task {
            // la 20 s (40 s în Economie) cât timp ecranul e deschis; se oprește singur când pleci de pe ecran
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20 * EnergyStore.current.refreshScale))
                if let l = location.location { await store.refresh(at: l, force: true) }
            }
        }
    }

    /// Fără stații salvate: ecran întreg pentru „locație oprită / caut / nimic aproape”. Cu stații salvate: mereu
    /// lista – salvatele nu au nevoie de locație –, iar starea „din jur” e un rând în ea.
    @ViewBuilder private var content: some View {
        if favs.stops.isEmpty && phase != .ready {
            fullScreenState
        } else {
            list
        }
    }

    @ViewBuilder private var fullScreenState: some View {
        switch phase {
        case .denied:
            ContentUnavailableView {
                Label("Locația e oprită", systemImage: "location.slash")
            } description: {
                Text("Ca să vezi autobuzele care trec pe lângă tine, permite accesul la locație. Locația rămâne pe telefon.")
            } actions: {
                Button("Deschide Setările") { openSettings() }.buttonStyle(.borderedProminent)
                Button("Caută o stație") { showSearch = true }
            }
        case .loading, .ready:
            ProgressView("Caut stațiile de lângă tine…")
        case .failed:
            ContentUnavailableView {
                Label("Fără conexiune", systemImage: "wifi.slash")
            } description: {
                Text("Verifică internetul și încearcă din nou.")
            } actions: {
                Button("Încearcă din nou") { retry() }.buttonStyle(.borderedProminent)
            }
        case .empty:
            ContentUnavailableView {
                Label("Nicio stație aproape", systemImage: "mappin.slash")
            } description: {
                Text("Nu e nicio stație la mai puțin de 700 m. Caută una sau deschide harta.")
            } actions: {
                Button("Caută o stație") { showSearch = true }.buttonStyle(.borderedProminent)
            }
        }
    }

    private var list: some View {
        let groups = phase == .ready ? NearbyGroup.make(store.lines, saved: favs.stops) : []
        return List {
            SavedStopsSection(nearby: groups)
            if phase == .ready {
                ForEach(groups) { g in
                    Section {
                        ForEach(g.lines) { line in row(line) }
                    } header: {
                        header(g)
                    }
                }
            } else {
                Section { inlineState } header: { Text("Lângă tine").textCase(nil) }
            }
            Section {
                Button { showAbout = true } label: {
                    Label("Cum calculăm timpii · Despre", systemImage: "info.circle")
                        .font(.onest(.footnote))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { if let l = location.location { await store.refresh(at: l, force: true) } }
    }

    /// Antetul stației: steaua (salvează / scoate), numele, mersul pe jos.
    private func header(_ g: NearbyGroup) -> some View {
        let walk = Catch.walkMinutes(g.walk_m)
        return HStack(spacing: 4) {
            Button { favs.toggle(g.platform) } label: {
                Image(systemName: g.saved ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(g.saved ? Color.yellow : Color.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, -10)
            .accessibilityLabel(g.saved ? "Scoate \(g.name) din stațiile salvate" : "Salvează stația \(g.name)")
            Text(g.name).font(.onest(.subheadline, .semibold)).foregroundStyle(.primary).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Label("\(walk) min", systemImage: "figure.walk")
                .font(.onest(.subheadline)).foregroundStyle(.secondary)
                .accessibilityLabel(walk == 1 ? "un minut pe jos" : "\(walk) minute pe jos")
        }
        .textCase(nil)
    }

    private func row(_ line: NearbyLine) -> some View {
        Button { if let b = Catch.best(line) { app.show(departure: b.0, line: line) } } label: { NearbyRow(line: line) }
            .buttonStyle(.plain)
            .contextMenu {
                if let r = catalog.route(line.route_id) {
                    Button { lineToShow = r } label: {
                        Label("Linia \(r.short_name): traseu și orar", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                }
            }
    }

    /// Starea „din jur” ca rând (când ai stații salvate deasupra).
    @ViewBuilder private var inlineState: some View {
        switch phase {
        case .denied:
            VStack(alignment: .leading, spacing: 8) {
                Label("Locația e oprită – permite-o ca să vezi stațiile de lângă tine.", systemImage: "location.slash")
                    .font(.onest(.subheadline))
                Button("Deschide Setările") { openSettings() }.font(.onest(.subheadline, .semibold))
            }
        case .loading, .ready:
            HStack(spacing: 10) {
                ProgressView()
                Text("Caut stațiile de lângă tine…").font(.onest(.subheadline)).foregroundStyle(.secondary)
            }
        case .failed:
            VStack(alignment: .leading, spacing: 8) {
                Label("Fără conexiune.", systemImage: "wifi.slash").font(.onest(.subheadline))
                Button("Încearcă din nou") { retry() }.font(.onest(.subheadline, .semibold))
            }
        case .empty:
            Label("Nicio stație la mai puțin de 700 m.", systemImage: "mappin.slash")
                .font(.onest(.subheadline)).foregroundStyle(.secondary)
        }
    }

    private func openSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }

    private func retry() {
        Task { if let l = location.location { await store.refresh(at: l, force: true) } }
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
