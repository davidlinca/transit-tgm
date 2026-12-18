import SwiftUI
import CoreLocation

/// Autobuzul ales (ca în aplicația TfL din Londra + Uber): antetul cu linia, direcția și o singură informație – când
/// ajunge la stația ta / când pleacă din capăt / „live” (vechimea poziției doar dacă e veche); butoanele „Urmărește”
/// și „Pe ecranul de blocare” (Live Activity); apoi stațiile următoare, cu minutele până la fiecare (din `line_eta`,
/// doar unde ACEST autobuz e primul care ajunge). Apăsarea unei stații = „urmărește-l până aici”.
/// Foaia stă mică (harta în prim-plan); trasă în sus arată toate stațiile.
struct VehicleView: View {
    let vehicleID: String
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(TripActivities.self) private var activities
    @State private var pattern: RoutePattern?
    @State private var busAlong: Double?
    @State private var etas: [String: LineETA] = [:]
    @State private var showPassed = false

    private var vehicle: Vehicle? { live.vehicles[vehicleID] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let v = vehicle {
                    header(v)
                    actions(v)
                } else {
                    Text("Autobuzul nu mai trimite poziția.").font(.onest(.subheadline)).foregroundStyle(.secondary)
                }
                if let p = pattern, let stops = p.stops, !stops.isEmpty {
                    stopList(p, stops)
                } else if vehicle?.route_id == nil {
                    Text("Autobuz fără cursă acum (garaj sau tranzit).").font(.onest(.subheadline)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(vehicle.map { String(localized: "Linia \($0.label)") } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: vehicle?.route_id ?? "-") { await loadPattern() }
        .task(id: "\(vehicleID)|\(pattern?.shape_id ?? "-")") {
            while !Task.isCancelled {
                await loadETAs()
                try? await Task.sleep(for: .seconds(15 * EnergyStore.current.refreshScale))
            }
        }
        .task(id: "\(vehicleID)|pos|\(pattern?.shape_id ?? "-")") {
            while !Task.isCancelled {
                updateAlong()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        // minutele până la stația ta: reîncărcate la 12 s (24 s în Economie)
        .task(id: followKey) { await refreshFollowETA() }
    }

    // MARK: Antet
    private func header(_ v: Vehicle) -> some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 12) {
                RouteBadge(label: v.label, color: v.route_color, text: v.route_text_color, size: .large)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(v)).font(.onest(.headline)).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in
                        let sub = subtitle(v, now: ctx.date)
                        Text(sub.text).font(.onest(.subheadline, .medium))
                            .foregroundStyle(sub.live ? Color.live : Color.secondary).lineLimit(1)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(.snappy, value: sub.text)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if app.path.count <= 1 {
                // cu etichetă proprie: în afara barei de sus, `role: .close` singur se desena ca text („Închideți”)
                Button(role: .close) { app.closeTop() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel(String(localized: "Închide"))
            } else {
                Button { app.closeTop() } label: { Image(systemName: "chevron.down").font(.body.weight(.semibold)).frame(width: 30, height: 30) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel(String(localized: "Înapoi"))
            }
        }
        .padding(.top, 16)
    }

    private func title(_ v: Vehicle) -> String {
        if v.route_id == nil { return String(localized: "Fără linie") }
        if v.departs_at != nil, let h = v.departs_headsign { return String(localized: "spre \(h)") }
        return v.headsign.map { String(localized: "spre \($0)") } ?? String(localized: "Linia \(v.label)")
    }

    /// A doua linie – un singur lucru: când ajunge la stația ta, când pleacă din capăt, altfel „live”; vechimea
    /// poziției doar când e veche (≥ 30 s).
    private func subtitle(_ v: Vehicle, now: Date) -> (text: String, live: Bool) {
        if let fs = app.followStop {
            guard let at = fs.arrival else { return (String(localized: "spre stația \(fs.platform.name)"), false) }
            let t = Catch.etaText(Departure(arrival_at: at, source: fs.source ?? "orar", vehicle_id: v.vehicle_id,
                                            trip_id: nil, bus_m: app.followRemaining, delay_s: nil), now: now)
            let gps = fs.source == "gps"
            if t.small == nil, Int(t.big) == nil, !t.big.contains(":") {
                return (t.big == String(localized: "în stație") ? String(localized: "În stația \(fs.platform.name)") : String(localized: "Ajunge acum în \(fs.platform.name)"), gps)
            }
            return (t.small == nil ? String(localized: "La \(fs.platform.name) la \(t.big)") : String(localized: "La \(fs.platform.name) în \(t.big) \(t.small!)"), gps)
        }
        if let d = v.departs_at { return (String(localized: "Pleacă din capăt la \(d.formatted(date: .omitted, time: .shortened))"), false) }
        if let s = Self.staleText(age: now.timeIntervalSince(live.lastGPS[v.vehicle_id] ?? v.gps_ts)) { return (String(localized: "live") + " · " + s, false) }
        return (String(localized: "live"), true)
    }

    // MARK: Butoane
    private func actions(_ v: Vehicle) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    app.following.toggle()
                    // „nu mai urmăresc autobuzul” (apăsat de tine, nu harta mutată cu degetul) → nici pe ecranul de blocare
                    if !app.following, activities.isRunning(for: v.vehicle_id) { activities.end(immediately: true) }
                } label: {
                    Label(app.following ? String(localized: "Urmărit") : String(localized: "Urmărește"),
                          systemImage: app.following ? "location.fill" : "location")
                        .font(.onest(.subheadline, .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.glass)
                .tint(app.following ? Color.mapAccent : nil)
                .sensoryFeedback(.selection, trigger: app.following)
                .accessibilityLabel(app.following ? String(localized: "Nu mai urmări autobuzul pe hartă") : String(localized: "Urmărește autobuzul pe hartă"))

                if let fs = app.followStop, let at = fs.arrival, activities.available {
                    let on = activities.isRunning(for: v.vehicle_id)
                    Button {
                        if on { activities.end() } else {
                            activities.start(vehicle: v, stop: fs.platform, arrival: at, source: fs.source ?? "orar", remaining: app.followRemaining)
                        }
                    } label: {
                        Label(on ? String(localized: "Pe ecranul de blocare") : String(localized: "Ecran de blocare"),
                              systemImage: on ? "bell.badge.fill" : "bell")
                            .font(.onest(.subheadline, .semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.glass)
                    .tint(on ? Color.brand : nil)
                    .sensoryFeedback(.success, trigger: on)
                    .accessibilityHint(String(localized: "Minutele până ajunge autobuzul, pe ecranul de blocare și în Dynamic Island"))
                }
            }
        }
    }

    /// „actualizat acum 8 s” / „acum 2 min” – cât de veche e ultima poziție GPS.
    static func updatedText(age: TimeInterval) -> String {
        let s = age.isFinite ? max(0, Int(age)) : 0
        if s < 60 { return String(localized: "actualizat acum \(s) s") }
        return String(localized: "actualizat acum \(s / 60) min")
    }

    /// Poziția e „veche” de la 30 s (GPS-ul vine la 10–20 s): abia atunci o spunem.
    static let staleAfter: TimeInterval = 30
    static func staleText(age: TimeInterval) -> String? {
        guard age.isFinite, age >= staleAfter else { return nil }
        return updatedText(age: age)
    }

    // MARK: Stațiile
    private func stopList(_ p: RoutePattern, _ stops: [RoutePattern.Stop]) -> some View {
        let next = nextStops(stops)
        let passed = stops.count - next.count
        let color = Color(hex: vehicle?.route_color) ?? .brand
        return TimelineView(.periodic(from: .now, by: 10)) { ctx in
            LazyVStack(alignment: .leading, spacing: 0) {
                if passed > 0 {
                    Button { withAnimation(.smooth) { showPassed.toggle() } } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "chevron.down").font(.footnote.weight(.bold))
                                .rotationEffect(.degrees(showPassed ? 0 : -90))
                                .frame(width: 22)
                            Text(passed == 1 ? String(localized: "1 stație anterioară") : String(localized: "\(passed) stații anterioare"))
                                .font(.onest(.subheadline, .medium)).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(minHeight: 40).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showPassed {
                        ForEach(Array(stops.prefix(passed).enumerated()), id: \.offset) { _, s in
                            row(s, color: color, passed: true, first: false, last: false, now: ctx.date)
                        }
                    }
                }
                ForEach(Array(next.enumerated()), id: \.offset) { i, s in
                    Button { follow(to: s, in: p) } label: {
                        row(s, color: color, passed: false, first: i == 0, last: i == next.count - 1, now: ctx.date)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(String(localized: "Urmărește autobuzul până la această stație"))
                }
            }
        }
    }

    private func row(_ s: RoutePattern.Stop, color: Color, passed: Bool, first: Bool, last: Bool, now: Date) -> some View {
        let mine = app.followStop.map { fs in s.platform_id == fs.platform.platform_id } ?? false
        return HStack(spacing: 14) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(first ? .clear : color.opacity(passed ? 0.35 : 1)).frame(width: 4)
                    Rectangle().fill(last ? .clear : color.opacity(passed ? 0.35 : 1)).frame(width: 4)
                }
                Circle().fill(Color(.systemBackground)).frame(width: mine ? 18 : 12)
                    .overlay(Circle().stroke(color.opacity(passed ? 0.35 : 1), lineWidth: mine ? 5 : 3))
            }
            .frame(width: 22)
            Text(s.name).font(mine ? .onest(.body, .bold) : first ? .onest(.body, .semibold) : .onest(.body))
                .foregroundStyle(passed ? Color.secondary : Color.primary).lineLimit(1)
            Spacer(minLength: 4)
            if !passed { minutes(for: s, now: now) }
        }
        .frame(minHeight: 46)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func minutes(for s: RoutePattern.Stop, now: Date) -> some View {
        if let sid = s.stop_id, let e = etas[sid] {
            let dist = busAlong.flatMap { b in s.along_m.map { Int(max(0, $0 - b)) } }
            EtaText(departure: Departure(arrival_at: e.arrival_at, source: e.source, vehicle_id: vehicleID, trip_id: nil, bus_m: dist, delay_s: nil),
                    now: now, big: .onest(.headline), small: .onest(.caption2, .semibold))
        }
    }

    /// Stațiile încă neatinse (după poziția autobuzului pe traseul sensului).
    private func nextStops(_ stops: [RoutePattern.Stop]) -> [RoutePattern.Stop] {
        guard let b = busAlong else { return stops }
        return stops.filter { ($0.along_m ?? .infinity) >= b - 25 }
    }

    private func follow(to s: RoutePattern.Stop, in p: RoutePattern) {
        guard let pl = platform(for: s, pattern: p) else { return }
        let e = s.stop_id.flatMap { etas[$0] }
        app.followStop = AppState.FollowStop(platform: pl, arrival: e?.arrival_at, source: e?.source)
        app.followRemaining = nil
        app.following = true
    }

    private func platform(for s: RoutePattern.Stop, pattern p: RoutePattern) -> Platform? {
        if let pid = s.platform_id, let pl = catalog.platform(pid) { return pl }
        guard let coords = p.coords, coords.count > 1, let a = s.along_m else { return nil }
        let c = RouteShape(lonLat: coords).point(at: a).0
        return Platform(platform_id: s.platform_id ?? "\(p.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                        lat: c.latitude, lon: c.longitude, routes: nil, toward: p.toward)
    }

    // MARK: Date
    private func loadPattern() async {
        guard let v = vehicle, let rid = v.route_id else { pattern = nil; return }
        guard let ps: [RoutePattern] = try? await API.rpc("route_patterns", ["p_route_id": rid]) else { return }
        pattern = ps.first { $0.shape_id == v.shape_id }
            ?? ps.filter { $0.direction_id == v.direction_id }.max { ($0.trips ?? 0) < ($1.trips ?? 0) }
        updateAlong()
    }

    private func loadETAs() async {
        guard let v = vehicle, let rid = v.route_id, let p = pattern else { return }
        guard let list: [LineETA] = try? await API.rpc("line_eta", ["p_route_id": rid, "p_direction": p.direction_id]) else { return }
        // doar stațiile unde ACEST autobuz ajunge primul (până la autobuzul din fața lui)
        etas = Dictionary(list.filter { $0.vehicle_id == v.vehicle_id }.map { ($0.stop_id, $0) },
                          uniquingKeysWith: { a, b in a.arrival_at <= b.arrival_at ? a : b })
    }

    /// Poziția autobuzului pe traseul sensului (în același sistem ca `along_m` al stațiilor).
    private func updateAlong() {
        guard let p = pattern, let coords = p.coords, coords.count > 1,
              let pose = live.motion.pose(vehicleID, now: Date().timeIntervalSince1970) else { return }
        let shape = RouteShape(lonLat: coords)
        if let pr = shape.project(pose.coordinate, near: busAlong) ?? shape.project(pose.coordinate), pr.dist < 120 {
            busAlong = pr.along
        }
    }

    private var followKey: String? {
        guard let fs = app.followStop else { return nil }
        return vehicleID + "|" + fs.platform.platform_id
    }

    private func refreshFollowETA() async {
        guard let fs = app.followStop else { return }
        var first = fs.arrival == nil          // deschis din Live Activity / link: încă nu știm ora → o cerem imediat
        while !Task.isCancelled {
            if !first { try? await Task.sleep(for: .seconds(12 * EnergyStore.current.refreshScale)) }
            first = false
            if Task.isCancelled { break }
            let list = await StopArrivalsLoader.load(fs.platform, catalog: catalog, limit: 10)
            if let a = list.first(where: { $0.vehicle_id == vehicleID }), app.followStop?.platform == fs.platform {
                app.followStop?.arrival = a.arrival_at
                app.followStop?.source = a.source
            }
        }
    }
}
