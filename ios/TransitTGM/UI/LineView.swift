import SwiftUI
import CoreLocation

/// Linia (după Tranzy, plus ce au ei nu au): Tur / Retur, „Orar”, stațiile în ordine pe o linie verticală în
/// culoarea liniei, MINUTELE până la fiecare stație (primul autobuz care trece pe acolo – live sau orar) și
/// autobuzele live așezate între stații. Pe hartă, în același timp: traseul sensului ales, stațiile lui, autobuzele
/// lui și unda pe rută (AppState: linia din foaie = linia de pe hartă; sensul e același în ambele).
struct LineView: View {
    let route: RouteInfo
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @State private var buses: [LineBus] = []
    @State private var etas: [String: LineETA] = [:]
    @State private var now = Date()

    /// Sensurile vin din AppState (aceleași ca pe hartă).
    private var directions: [RoutePattern] { app.lineFilter?.route_id == route.route_id ? app.lineDirections : [] }
    private var pattern: RoutePattern? { directions.first { $0.direction_id == app.lineDirection } ?? directions.first }
    private var loaded: Bool { !directions.isEmpty }

    var body: some View {
        @Bindable var app = app
        List {
            Section {
                if directions.count > 1 {
                    Picker("Sens", selection: $app.lineDirection) {
                        ForEach(directions) { p in Text(p.direction_id == 0 ? "Tur" : "Retur").tag(p.direction_id) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .sensoryFeedback(.selection, trigger: app.lineDirection)
                }
                HStack(spacing: 10) {
                    if let p = pattern {
                        Text("spre \(Text(p.toward).font(.onest(.subheadline, .semibold)))").font(.onest(.subheadline)).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let p = pattern {
                        Button { app.open(.timetable(route, p)) } label: { Label("Orar", systemImage: "clock") }
                            .buttonStyle(.glass)
                            .font(.onest(.subheadline, .semibold))
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 4, trailing: 0))
            }

            if let p = pattern, let stops = p.stops, !stops.isEmpty {
                Section {
                    ForEach(Array(stops.enumerated()), id: \.offset) { i, s in
                        let here = busesAt(stopIndex: i, stops: stops)
                        Button { if let pl = platform(for: s, pattern: p) { app.open(.stop(pl)) } } label: {
                            StopTimelineRow(name: s.name, color: route.display_color, first: i == 0, last: i == stops.count - 1,
                                            busesAtStop: here.at, eta: s.stop_id.flatMap { etas[$0] }, now: now)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        ForEach(here.after) { b in
                            BusBetweenRow(bus: b, color: route.display_color)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                        }
                    }
                } header: {
                    Text("\(p.from_name ?? "") → \(p.toward)").font(.onest(.subheadline, .semibold)).textCase(nil)
                } footer: {
                    Text("Minutele = primul autobuz care ajunge în stație: verde = live (GPS), altfel după orar. Apasă o stație ca să vezi toate sosirile.")
                        .font(.onest(.footnote))
                }
            } else if loaded {
                ContentUnavailableView("Traseu indisponibil", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .listRowBackground(Color.clear)
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .animation(.smooth, value: app.lineDirection)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(app.path.count <= 1)
        .toolbar {
            ToolbarItem(placement: .principal) { title }
            if app.path.count <= 1 { CloseToolbarItem { app.closeTop() } }
        }
        .task(id: "\(route.route_id)|\(app.lineDirection)|\(directions.count)") {
            while !Task.isCancelled {
                await loadLive()
                try? await Task.sleep(for: .seconds(10 * EnergyStore.current.refreshScale))
            }
        }
    }

    private var title: some View {
        HStack(spacing: 8) {
            RouteBadge(label: route.short_name, color: route.display_color, text: route.display_text_color, size: .small)
            Text(route.terminals ?? String(localized: "Linia \(route.short_name)")).font(.onest(.subheadline, .semibold)).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Date live: autobuzele pe linie + minutele până la fiecare stație
    private func loadLive() async {
        guard let p = pattern else { return }
        async let rowsCall: [LiveRow]? = try? await TransitAPI.get("vehicles_live", ["select": "vehicle_id,lat,lon,direction_id,gps_ts,at_terminus",
                                                                             "route_id": "eq.\(route.route_id)"])
        async let etaCall: [LineETA]? = try? await TransitAPI.rpc("line_eta", ["p_route_id": route.route_id, "p_direction": p.direction_id])
        let (rows, list) = await (rowsCall ?? [], etaCall ?? [])
        now = Date()
        etas = Dictionary(list.map { ($0.stop_id, $0) }, uniquingKeysWith: { a, b in a.arrival_at <= b.arrival_at ? a : b })
        guard let coords = p.coords, coords.count > 1 else { return }
        let shape = RouteShape(lonLat: coords)
        buses = rows.filter { $0.direction_id == p.direction_id }.compactMap { r in
            guard let pr = shape.project(.init(latitude: r.lat, longitude: r.lon)), pr.dist < 80 else { return nil }
            return LineBus(id: r.vehicle_id, along: pr.along, stale: Date().timeIntervalSince(r.gps_ts) > 60,
                           atTerminus: r.at_terminus ?? false)
        }.sorted { $0.along < $1.along }
    }

    /// Autobuzele în stația i (≤ 40 m) și cele dintre stația i și următoarea.
    private func busesAt(stopIndex i: Int, stops: [RoutePattern.Stop]) -> (at: [LineBus], after: [LineBus]) {
        let a = stops[i].along_m ?? 0
        let next = i + 1 < stops.count ? (stops[i + 1].along_m ?? .infinity) : .infinity
        let at = buses.filter { abs($0.along - a) <= 40 }
        let after = buses.filter { $0.along > a + 40 && $0.along < next - 40 }
        return (at, after)
    }

    private func platform(for s: RoutePattern.Stop, pattern p: RoutePattern) -> Platform? {
        if let pid = s.platform_id, let pl = catalog.platform(pid) { return pl }
        guard let coords = p.coords, coords.count > 1, let a = s.along_m else { return nil }
        let c = RouteShape(lonLat: coords).point(at: a).0
        return Platform(platform_id: s.platform_id ?? "\(p.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                        lat: c.latitude, lon: c.longitude, routes: nil, toward: p.toward)
    }
}

/// Minutele până la o stație (din `line_eta`).
struct LineETA: Decodable, Hashable {
    let stop_id: String
    let arrival_at: Date
    let source: String
    let vehicle_id: String?
}

private struct LiveRow: Decodable {
    let vehicle_id: String; let lat: Double; let lon: Double; let direction_id: Int?; let gps_ts: Date; let at_terminus: Bool?
}

struct LineBus: Identifiable, Hashable {
    let id: String
    let along: Double
    let stale: Bool
    let atTerminus: Bool
    /// Ce scrie lângă autobuzul de pe linie: „live” sau, dacă așteaptă la capăt, „la capăt”.
    var statusText: String { atTerminus ? "la capăt" : "live" }
}

/// Un rând de stație: punct pe linia verticală (capetele mai mari), numele; autobuz chiar în stație → „în stație”.
private struct StopTimelineRow: View {
    let name: String
    let color: String?
    let first: Bool
    let last: Bool
    let busesAtStop: [LineBus]
    let eta: LineETA?
    let now: Date
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(first ? .clear : line).frame(width: 4)
                    Rectangle().fill(last ? .clear : line).frame(width: 4)
                }
                Circle().fill(Color(.systemBackground)).frame(width: first || last ? 16 : 12)
                    .overlay(Circle().stroke(line, lineWidth: first || last ? 4 : 3))
            }
            .frame(width: 22)
            Text(name).font(first || last ? .onest(.body, .semibold) : .onest(.body))
            Spacer(minLength: 4)
            if !busesAtStop.isEmpty {
                Text("în stație").font(.onest(.subheadline, .bold)).foregroundStyle(Color.live)
            } else if let e = eta, !last || e.source == "gps" {
                let t = Catch.etaText(Departure(arrival_at: e.arrival_at, source: e.source, vehicle_id: e.vehicle_id,
                                                trip_id: nil, bus_m: nil, delay_s: nil), now: now)
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(t.big).font(.onest(.headline)).monospacedDigit()
                        if let sm = t.small { Text(sm).font(.onest(.caption2, .semibold)) }
                    }
                    .foregroundStyle(e.source == "gps" ? Color.live : e.source == "neconfirmat" ? Color.secondary : Color.primary)
                    if e.source != "gps" { SourceTag(source: e.source) }
                }
            }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
    private var line: Color { Color(hex: color) ?? .brand }
}

/// Un autobuz între două stații: pe linia verticală, cu „live” (sau „la capăt”).
private struct BusBetweenRow: View {
    let bus: LineBus
    let color: String?
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Rectangle().fill(Color(hex: color) ?? .brand).frame(width: 4)
                Image(systemName: "bus.fill").font(.onest(.caption, .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color(hex: color) ?? .brand, in: Circle())
            }
            .frame(width: 22)
            BusChip(bus: bus)
            Spacer()
        }
        .frame(minHeight: 34)
        .opacity(bus.stale ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(bus.atTerminus ? "Autobuz la capăt" : "Autobuz live între stații")
    }
}

private struct BusChip: View {
    let bus: LineBus
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "dot.radiowaves.up.forward").font(.onest(.caption2, .bold)).foregroundStyle(Color.live)
            Text(bus.statusText).font(.onest(.caption, .semibold))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.thinMaterial, in: Capsule())
    }
}

// MARK: - Orar

/// Orarul liniei pe sens (L–V / Sâmbătă / Duminică): plecarea de la capăt și sosirea la celălalt capăt;
/// următoarea plecare de azi e evidențiată și lista pornește de la ea.
struct TimetableView: View {
    let route: RouteInfo
    let pattern: RoutePattern
    @State private var rows: [Row] = []
    @State private var day = TimetableView.today
    @State private var loaded = false

    struct Row: Decodable, Hashable { let day_type: String; let departs: String; let arrives: String; let trip_id: String }

    static var today: String {
        let wd = Calendar(identifier: .gregorian).component(.weekday, from: Date())   // 1 = duminică
        return wd == 1 ? "dum" : wd == 7 ? "sam" : "lv"
    }

    private var list: [Row] { rows.filter { $0.day_type == day } }
    private var nextIndex: Int? {
        guard day == Self.today else { return nil }
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = TimeZone(identifier: "Europe/Bucharest")
        let now = f.string(from: Date())
        return list.firstIndex { $0.departs >= now }
    }

    var body: some View {
            VStack(spacing: 0) {
                Picker("Zi", selection: $day) {
                    Text("Luni – Vineri").tag("lv")
                    Text("Sâmbătă").tag("sam")
                    Text("Duminică").tag("dum")
                }
                .pickerStyle(.segmented).padding()
                ScrollViewReader { proxy in
                    List {
                        Section {
                            ForEach(Array(list.enumerated()), id: \.element) { i, r in
                                HStack {
                                    Text(r.departs).frame(maxWidth: .infinity)
                                    Text(r.arrives).frame(maxWidth: .infinity).foregroundStyle(.secondary)
                                }
                                .font(.onest(.body, i == nextIndex ? .bold : .regular).monospacedDigit())
                                .foregroundStyle(nextIndex.map { i < $0 } ?? false ? .secondary : .primary)
                                .listRowBackground(i == nextIndex ? (Color(hex: route.display_color) ?? .brand).opacity(0.15) : nil)
                                .id(i)
                            }
                        } header: {
                            HStack {
                                Text(pattern.from_name ?? "Plecare").frame(maxWidth: .infinity)
                                Text(pattern.toward).frame(maxWidth: .infinity)
                            }
                            .font(.onest(.subheadline, .semibold)).textCase(nil)
                        } footer: {
                            Text("Orarul publicat de Transport Local (GTFS). Autobuzele pot întârzia – sosirile live le vezi în stații și pe hartă.")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .overlay { if loaded && list.isEmpty { ContentUnavailableView("Fără curse în această zi", systemImage: "calendar.badge.exclamationmark") } }
                    .onChange(of: list.count) { _, _ in if let n = nextIndex { proxy.scrollTo(max(0, n - 2), anchor: .top) } }
                }
            }
            .navigationTitle("Orar · linia \(route.short_name)")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                rows = (try? await TransitAPI.rpc("line_timetable", ["p_route_id": route.route_id, "p_direction": pattern.direction_id])) ?? []
                loaded = true
            }
    }
}
