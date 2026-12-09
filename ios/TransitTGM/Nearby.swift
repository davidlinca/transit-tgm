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
}

@Observable
final class NearbyStore {
    private(set) var lines: [NearbyLine] = []
    private(set) var loading = false
    private(set) var failed = false
    private(set) var updatedAt: Date?
    @ObservationIgnored private var lastCoord: CLLocation?

    /// Reîncarcă dacă te-ai mutat ≥ 75 m sau au trecut ≥ 20 s (sau la cerere).
    func refresh(at loc: CLLocation, force: Bool = false) async {
        if !force, let last = lastCoord, let t = updatedAt, loc.distance(from: last) < 75, Date().timeIntervalSince(t) < 20 { return }
        loading = true
        defer { loading = false }
        do {
            let r: [NearbyLine] = try await API.rpc("nearby_departures", ["p_lat": loc.coordinate.latitude, "p_lon": loc.coordinate.longitude,
                                                                          "p_radius_m": 700, "p_per_line": 3])
            let now = Date()
            // ordinea: ce poți prinde cel mai curând; cele pierdute la final
            lines = r.sorted { a, b in
                let ba = Catch.best(a, now: now), bb = Catch.best(b, now: now)
                let ma = ba?.1 == .missed, mb = bb?.1 == .missed
                if ma != mb { return !ma }
                return (ba?.0.arrival_at ?? .distantFuture) < (bb?.0.arrival_at ?? .distantFuture)
            }
            lastCoord = loc
            updatedAt = now
            failed = false
        } catch {
            failed = true
        }
    }
}

// MARK: - Ecranul „Aproape”

struct NearbyScreen: View {
    @Environment(LocationService.self) private var location
    @Environment(AppState.self) private var app
    @State private var store = NearbyStore()
    @Environment(CatalogStore.self) private var catalog
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var showHow = false
    @State private var lineToShow: RouteInfo?
    @State private var address: String?
    @State private var addressAt: CLLocation?
    @State private var picking: PickTarget?
    @Environment(FavoritesStore.self) private var favs

    enum PickTarget: String, Identifiable { case home, work; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            Group {
                if location.denied {
                    ContentUnavailableView {
                        Label("Locația e oprită", systemImage: "location.slash")
                    } description: {
                        Text("Ca să vezi autobuzele care trec pe lângă tine, permite accesul la locație. Locația rămâne pe telefon.")
                    } actions: {
                        Button("Deschide Setările") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                            .buttonStyle(.borderedProminent)
                        Button("Caută o stație") { showSearch = true }
                    }
                } else if store.lines.isEmpty {
                    if location.location == nil || (store.loading && store.updatedAt == nil) {
                        ProgressView("Caut stațiile de lângă tine…")
                    } else {
                        ContentUnavailableView {
                            Label(store.failed ? "Fără conexiune" : "Nicio stație aproape", systemImage: store.failed ? "wifi.slash" : "mappin.slash")
                        } description: {
                            Text(store.failed ? "Verifică internetul și încearcă din nou." : "Nu e nicio stație la mai puțin de 700 m. Caută una sau deschide harta.")
                        } actions: {
                            Button("Caută o stație") { showSearch = true }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Aproape de tine")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Setări")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showHow = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("Cum calculăm timpii")
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Caută")
                }
            }
            .sheet(isPresented: $showSearch) { SearchSheet() }
            .sheet(isPresented: $showSettings) { SettingsSheet() }
            .sheet(isPresented: $showHow) { HowWeCalculate() }
            .sheet(item: $picking) { t in
                SearchSheet(pickTitle: t == .home ? "Stația de acasă" : "Stația de la serviciu") { p in
                    if t == .home { favs.setHome(p) } else { favs.setWork(p) }
                }
            }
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
            guard let l = location.location else { return }
            await store.refresh(at: l)
            // „unde sunt”: adresa aproximativă (geocodare Apple, pe telefon), refăcută după 150 m
            if addressAt.map({ l.distance(from: $0) > 150 }) ?? true,
               let p = try? await CLGeocoder().reverseGeocodeLocation(l).first {
                address = [p.thoroughfare, p.subLocality ?? p.locality].compactMap { $0 }.joined(separator: ", ")
                addressAt = l
            }
        }
        .task {
            // la 20 s (40 s în Economie) cât timp ecranul e deschis; se oprește singur când pleci de pe ecran
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20 * EnergyStore.current.refreshScale))
                if let l = location.location { await store.refresh(at: l, force: true) }
            }
        }
    }

    private var list: some View {
        List {
            FavoritesSection(pickStop: { home in picking = home ? .home : .work }, openLine: { lineToShow = $0 })
            Section {
                ForEach(store.lines) { line in
                    Button { if let b = Catch.best(line) { app.show(departure: b.0, line: line) } } label: { NearbyRow(line: line) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if let r = catalog.route(line.route_id) {
                                Button { lineToShow = r } label: { Label("Vezi linia \(r.short_name)", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if let r = catalog.route(line.route_id) {
                                Button { lineToShow = r } label: { Label("Linia", systemImage: "list.bullet") }.tint(.brand)
                            }
                        }
                }
            } header: {
                if let a = address, !a.isEmpty {
                    Label("Lângă \(a)", systemImage: "location.fill").textCase(nil).font(.onest(.subheadline))
                } else {
                    Text("Lângă tine").textCase(nil)
                }
            } footer: {
                Text("„live” = după GPS-ul autobuzului; „estimat” = autobuzul e încă pe sensul opus; „orar” = după orarul publicat. Timpul de mers pe jos e estimat.")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { if let l = location.location { await store.refresh(at: l, force: true) } }
    }
}

/// Un rând: linia, destinația, stația + mersul pe jos, „pleacă în X min”, iar în dreapta minutele (mari) și următoarea.
struct NearbyRow: View {
    let line: NearbyLine
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let walk = Catch.walkMinutes(line.walk_m)
            let best = Catch.best(line, now: ctx.date)
            HStack(alignment: .center, spacing: 12) {
                RouteBadge(label: line.route_short_name ?? "–", color: line.route_color, text: line.route_text_color)
                VStack(alignment: .leading, spacing: 3) {
                    Text(line.headsign.map { "spre \($0)" } ?? "—").font(.onest(.headline)).lineLimit(1)
                    Label("din stația \(line.stop_name) · \(line.walk_m) m · \(walk) min", systemImage: "figure.walk")
                        .font(.onest(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    if let v = best?.0, v.source == "gps", let nr = v.vehicle_id {
                        Text("Nr. \(nr)").font(.onest(.caption, .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                    }
                    if let s = best?.1 { statusText(s).font(.onest(.subheadline, .semibold)) }
                }
                Spacer(minLength: 4)
                if let d = best?.0 { etaView(d, now: ctx.date, missed: best?.1 == .missed) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func statusText(_ s: Catch.Status) -> some View {
        switch s {
        case .missed: Text("Nu mai ajungi la timp").foregroundStyle(.secondary)
        case .goNow: Text("Pleacă acum spre stație").foregroundStyle(.orange)
        case .leaveIn(let m): Text("Pleacă spre stație în \(m) min").foregroundStyle(Color.brand)
        }
    }

    private func etaView(_ d: Departure, now: Date, missed: Bool) -> some View {
        let t = Catch.etaText(d, now: now)
        let next = line.departures.first { $0.arrival_at > d.arrival_at }
        return VStack(alignment: .trailing, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(t.big).font(.onest(.title2, .bold)).monospacedDigit()
                if let s = t.small { Text(s).font(.onest(.caption, .semibold)) }
            }
            .foregroundStyle(missed ? Color.secondary : d.source == "gps" ? Color.green : Color.primary)
            SourceTag(source: d.source)
            if let n = next {
                let nt = Catch.etaText(n, now: now)
                Text("apoi \(nt.big)\(nt.small.map { " " + $0 } ?? "")").font(.onest(.caption)).foregroundStyle(.secondary)
            }
        }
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
}

/// „Cum calculăm timpii?” (ca la Tranzy): de unde vin minutele și ce înseamnă etichetele – încrederea vine din transparență.
struct HowWeCalculate: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Minutele până sosește autobuzul") {
                    Label { Text("**live** – după GPS-ul autobuzului (poziție nouă la ~12 s): ora din orar + întârzierea lui de acum, corectată cu cât crește de obicei întârzierea la ora asta.") } icon: { SourceTag(source: "gps") }
                    Label { Text("**estimat** – autobuzul liniei e încă pe sensul opus; plecarea = când ajunge la capăt + 2 min.") } icon: { SourceTag(source: "estimat") }
                    Label { Text("**orar** – nu avem încă un autobuz pe cursa asta; e ora din orarul publicat.") } icon: { SourceTag(source: "orar") }
                }
                Section("„acum” și „în stație”") {
                    Text("„în stație” = autobuzul (GPS) e la cel mult 30 m de stație. „acum” = la cel mult 150 m și sosește în cel mult un minut. Altfel arătăm minutele, minim 1.")
                }
                Section("Îl prind?") {
                    Text("Mersul pe jos: distanța până la stație × 1,25 (străzile nu sunt drepte), la 80 m pe minut. Prinzi autobuzul dacă ajungi înainte de el, cu o marjă: 0–1 min după cât de sigură e ora (mai mare pentru orar și pentru plecările de peste 20 de minute).")
                }
                Section("Cât de exact e?") {
                    Text("În teste pe date reale, eroarea tipică e de ~20 s pentru autobuzele care vin în 5 minute și de ~2 min pentru cele de peste 20 de minute. Pozițiile vin de la Transport Local SA, cu câteva secunde întârziere.")
                }
            }
            .navigationTitle("Cum calculăm timpii")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
        }
    }
}
