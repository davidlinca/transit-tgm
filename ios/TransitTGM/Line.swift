import SwiftUI
import CoreLocation

/// Pagina liniei (după Tranzy, plus ce au ei nu au: autobuzele live între stații).
/// Sus: linia și destinația, Tur / Retur, „Orar”, „Pe hartă”. Jos: stațiile sensului în ordine, pe o linie
/// verticală în culoarea liniei, cu autobuzele așezate între stații (numărul mașinii + întârzierea).
struct LinePage: View {
    let route: RouteInfo
    /// Deschide harta: linia + sensul (și, opțional, o stație).
    let onShowMap: (Int, Platform?) -> Void

    @Environment(CatalogStore.self) private var catalog
    @State private var patterns: [RoutePattern] = []
    @State private var direction = 0
    @State private var buses: [LineBus] = []
    @State private var showTimetable = false
    @State private var loaded = false

    private var directions: [RoutePattern] {
        Dictionary(grouping: patterns, by: \.direction_id).values
            .compactMap { ps in ps.max { (($0.is_main ?? false) ? 1 : 0, $0.trips ?? 0) < (($1.is_main ?? false) ? 1 : 0, $1.trips ?? 0) } }
            .sorted { $0.direction_id < $1.direction_id }
    }
    private var pattern: RoutePattern? { directions.first { $0.direction_id == direction } ?? directions.first }

    var body: some View {
        List {
            Section {
                if directions.count > 1 {
                    Picker("Sens", selection: $direction) {
                        ForEach(directions) { p in Text(p.direction_id == 0 ? "Tur" : "Retur").tag(p.direction_id) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                HStack(spacing: 12) {
                    Button { showTimetable = true } label: { Label("Orar", systemImage: "calendar") }
                        .buttonStyle(.bordered)
                    Button { onShowMap(direction, nil) } label: { Label("Pe hartă", systemImage: "map") }
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    if !buses.isEmpty {
                        Label("\(buses.count) live", systemImage: "dot.radiowaves.up.forward")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 4, trailing: 0))
            }

            if let p = pattern, let stops = p.stops, !stops.isEmpty {
                Section {
                    ForEach(Array(stops.enumerated()), id: \.offset) { i, s in
                        let here = busesAt(stopIndex: i, stops: stops)
                        Button { onShowMap(direction, platform(for: s, pattern: p)) } label: {
                            StopTimelineRow(name: s.name, color: route.display_color, first: i == 0, last: i == stops.count - 1,
                                            busesAtStop: here.at)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        ForEach(here.after) { b in
                            BusBetweenRow(bus: b, color: route.display_color)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        }
                    }
                } header: {
                    Text("\(p.from_name ?? "") → \(p.toward)").textCase(nil)
                } footer: {
                    Text("Autobuzele apar între stații după GPS (actualizat la 10 s). Apasă o stație ca s-o vezi pe hartă cu sosirile.")
                }
            } else if loaded {
                ContentUnavailableView("Traseu indisponibil", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Linia \(route.short_name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    RouteBadge(label: route.short_name, color: route.display_color, text: route.display_text_color, size: .small)
                    Text(pattern.map { "spre \($0.toward)" } ?? "Linia \(route.short_name)").font(.headline).lineLimit(1)
                }
            }
        }
        .sheet(isPresented: $showTimetable) {
            if let p = pattern { TimetableView(route: route, pattern: p) }
        }
        .task {
            if let p: [RoutePattern] = try? await API.rpc("route_patterns", ["p_route_id": route.route_id]) { patterns = p }
            loaded = true
        }
        .task(id: direction) {
            while !Task.isCancelled {
                await loadBuses()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    // MARK: Autobuzele pe linie
    private func loadBuses() async {
        guard let p = pattern, let coords = p.coords, coords.count > 1 else { return }
        let rows: [LiveRow] = (try? await API.get("vehicles_live", ["select": "vehicle_id,lat,lon,direction_id,delay_s,gps_ts,at_terminus",
                                                                    "route_id": "eq.\(route.route_id)"])) ?? []
        let shape = RouteShape(lonLat: coords)
        buses = rows.filter { $0.direction_id == p.direction_id }.compactMap { r in
            guard let pr = shape.project(.init(latitude: r.lat, longitude: r.lon)), pr.dist < 80 else { return nil }
            return LineBus(id: r.vehicle_id, along: pr.along, delay: r.delay_s, stale: Date().timeIntervalSince(r.gps_ts) > 60,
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
        if let pid = s.platform_id, let pl = catalog.platforms.first(where: { $0.platform_id == pid }) { return pl }
        guard let coords = p.coords, coords.count > 1, let a = s.along_m else { return nil }
        let c = RouteShape(lonLat: coords).point(at: a).0
        return Platform(platform_id: s.platform_id ?? "\(p.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                        lat: c.latitude, lon: c.longitude, routes: nil, toward: p.toward)
    }
}

private struct LiveRow: Decodable {
    let vehicle_id: String; let lat: Double; let lon: Double; let direction_id: Int?; let delay_s: Int?; let gps_ts: Date; let at_terminus: Bool?
}

struct LineBus: Identifiable, Hashable {
    let id: String
    let along: Double
    let delay: Int?
    let stale: Bool
    let atTerminus: Bool
    var delayText: String {
        if atTerminus { return "la capăt" }
        guard let d = delay else { return "" }
        let m = Int((Double(d) / 60).rounded())
        return m >= 1 ? "+\(m) min" : m <= -1 ? "\(-m) min devreme" : "la timp"
    }
}

/// Un rând de stație: punct pe linia verticală (capetele mai mari), numele; dacă e un autobuz chiar în stație, apare lângă.
private struct StopTimelineRow: View {
    let name: String
    let color: String?
    let first: Bool
    let last: Bool
    let busesAtStop: [LineBus]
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
            Text(name).font(first || last ? .body.weight(.semibold) : .body)
            Spacer(minLength: 4)
            ForEach(busesAtStop) { b in BusChip(bus: b, color: color, text: "în stație") }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
    private var line: Color { Color(hex: color) ?? .brand }
}

/// Un autobuz între două stații: pe linia verticală, cu numărul mașinii și întârzierea.
private struct BusBetweenRow: View {
    let bus: LineBus
    let color: String?
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Rectangle().fill(Color(hex: color) ?? .brand).frame(width: 4)
                Image(systemName: "bus.fill").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color(hex: color) ?? .brand, in: Circle())
            }
            .frame(width: 22)
            BusChip(bus: bus, color: color, text: nil)
            Spacer()
        }
        .frame(minHeight: 34)
        .opacity(bus.stale ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Autobuz \(bus.id) între stații, \(bus.delayText)")
    }
}

private struct BusChip: View {
    let bus: LineBus
    let color: String?
    let text: String?
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "dot.radiowaves.up.forward").font(.caption2.weight(.bold)).foregroundStyle(.green)
            Text(bus.id).font(.caption.weight(.semibold)).monospacedDigit()
            Text([text, bus.delayText.isEmpty ? nil : bus.delayText].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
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
    @Environment(\.dismiss) private var dismiss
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
        NavigationStack {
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
                                .font(.body.monospacedDigit().weight(i == nextIndex ? .bold : .regular))
                                .foregroundStyle(nextIndex.map { i < $0 } ?? false ? .secondary : .primary)
                                .listRowBackground(i == nextIndex ? (Color(hex: route.display_color) ?? .brand).opacity(0.15) : nil)
                                .id(i)
                            }
                        } header: {
                            HStack {
                                Text(pattern.from_name ?? "Plecare").frame(maxWidth: .infinity)
                                Text(pattern.toward).frame(maxWidth: .infinity)
                            }
                            .font(.subheadline.weight(.semibold)).textCase(nil)
                        } footer: {
                            Text("Orarul publicat de Transport Local (GTFS). Autobuzele pot întârzia – sosirile live le vezi în stații și pe hartă.")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .overlay { if loaded && list.isEmpty { ContentUnavailableView("Fără curse în această zi", systemImage: "calendar.badge.exclamationmark") } }
                    .onChange(of: list.count) { _, _ in if let n = nextIndex { proxy.scrollTo(max(0, n - 2), anchor: .top) } }
                }
            }
            .navigationTitle("Orar · linia \(route.short_name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
            .task {
                rows = (try? await API.rpc("line_timetable", ["p_route_id": route.route_id, "p_direction": pattern.direction_id])) ?? []
                loaded = true
            }
        }
    }
}
