import SwiftUI
import CoreLocation

/// Panoul autobuzului selectat (ca în aplicația TfL din Londra + Uber): antet cu linia, direcția și o singură
/// informație (când ajunge la stația ta / când pleacă din capăt / „live”, iar vechimea poziției doar dacă e veche);
/// „N stații anterioare” restrânse; apoi stațiile următoare în ordine, cu minutele până la fiecare (din `line_eta`,
/// doar unde ACEST autobuz e primul care ajunge). Apăsarea unei stații = „urmărește-l până aici”.
/// Simplificare 13 dec: fără numărul mașinii și fără întârzierea față de orar – minutele o conțin deja.
struct VehiclePanelContent: View {
    let vehicleID: String
    let compact: Bool
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @State private var pattern: RoutePattern?
    @State private var busAlong: Double?
    @State private var etas: [String: LineETA] = [:]
    @State private var showPassed = false

    private var vehicle: Vehicle? { live.vehicles[vehicleID] }

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 10) {
            if let v = vehicle { header(v, following: $app.following) }
            if let p = pattern, let stops = p.stops, !stops.isEmpty, !compact {
                stopList(p, stops)
            } else if let p = pattern, let stops = p.stops, compact, let next = nextStops(stops).first {
                // poziția mică: doar următoarea stație (apăsare = urmărește până acolo)
                Button { follow(to: next, in: p) } label: {
                    TimelineView(.periodic(from: .now, by: 10)) { ctx in
                        HStack(spacing: 8) {
                            Text("Următoarea stație").font(.onest(.subheadline)).foregroundStyle(.secondary)
                            Text(next.name).font(.onest(.subheadline, .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            minutes(for: next, now: ctx.date)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            } else if vehicle?.route_id == nil {
                Text("Autobuz fără cursă acum (garaj sau tranzit).").font(.onest(.subheadline)).foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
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
    }

    // MARK: Antet
    private func header(_ v: Vehicle, following: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            RouteBadge(label: v.label, color: v.route_color, text: v.route_text_color, size: .large)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(v)).font(.onest(.headline)).lineLimit(1)
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    let sub = subtitle(v, now: ctx.date)
                    Text(sub.text).font(.onest(.subheadline))
                        .foregroundStyle(sub.live ? Color.green : Color.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button { following.wrappedValue.toggle() } label: {
                Image(systemName: following.wrappedValue ? "location.north.circle.fill" : "location.north.circle")
                    .font(.onest(.title2)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain).foregroundStyle(Color.mapAccent)
            .accessibilityLabel(following.wrappedValue ? "Nu mai urmări autobuzul" : "Urmărește autobuzul pe hartă")
            Button { app.clearVehicle() } label: {
                Image(systemName: "xmark").font(.onest(.subheadline, .bold)).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain).background(.thinMaterial, in: Circle()).accessibilityLabel("Închide")
        }
        .padding(.horizontal, 16)
    }

    private func title(_ v: Vehicle) -> String {
        if v.route_id == nil { return "Fără linie" }
        if v.departs_at != nil, let h = v.departs_headsign { return "spre \(h)" }
        return v.headsign.map { "spre \($0)" } ?? "Linia \(v.label)"
    }

    /// A doua linie – un singur lucru: când ajunge la stația ta (dacă urmărești până la o stație), când pleacă din
    /// capăt (dacă așteaptă acolo), altfel „live”; vechimea poziției doar când e veche (≥ 30 s).
    private func subtitle(_ v: Vehicle, now: Date) -> (text: String, live: Bool) {
        if let fs = app.followStop {
            guard let at = fs.arrival else { return ("spre stația \(fs.platform.name)", false) }
            let t = Catch.etaText(Departure(arrival_at: at, source: fs.source ?? "orar", vehicle_id: v.vehicle_id,
                                            trip_id: nil, bus_m: app.followRemaining, delay_s: nil), now: now)
            let gps = fs.source == "gps"
            switch t.big {
            case "în stație": return ("În stația \(fs.platform.name)", gps)
            case "acum": return ("Ajunge acum în \(fs.platform.name)", gps)
            default: return (t.small == nil ? "La \(fs.platform.name) la \(t.big)" : "La \(fs.platform.name) în \(t.big) \(t.small!)", gps)
            }
        }
        if let d = v.departs_at { return ("Pleacă din capăt la \(d.formatted(date: .omitted, time: .shortened))", false) }
        if let s = Self.staleText(age: now.timeIntervalSince(live.lastGPS[v.vehicle_id] ?? v.gps_ts)) { return ("live · " + s, false) }
        return ("live", true)
    }

    /// „actualizat acum 8 s” / „acum 2 min” – cât de veche e ultima poziție GPS.
    static func updatedText(age: TimeInterval) -> String {
        let s = age.isFinite ? max(0, Int(age)) : 0
        if s < 60 { return "actualizat acum \(s) s" }
        return "actualizat acum \(s / 60) min"
    }

    /// Poziția e „veche” de la 30 s (GPS-ul vine la 10–20 s): abia atunci o spunem. Proaspătă, nu e nimic de spus –
    /// un „acum 8 s” care se schimbă la fiecare secundă doar atrage privirea (13 dec). Vechime necunoscută: nimic.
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
        return ScrollView {
            TimelineView(.periodic(from: .now, by: 10)) { ctx in
                LazyVStack(alignment: .leading, spacing: 0) {
                    if passed > 0 {
                        Button { withAnimation { showPassed.toggle() } } label: {
                            HStack(spacing: 14) {
                                Image(systemName: showPassed ? "minus.circle" : "plus.circle").font(.onest(.title3))
                                    .frame(width: 22)
                                Text(passed == 1 ? "1 stație anterioară" : "\(passed) stații anterioare").font(.onest(.subheadline, .medium))
                                Spacer()
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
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
                        .accessibilityHint("Urmărește autobuzul până la această stație")
                    }
                }
                .padding(.horizontal, 16)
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
            let t = Catch.etaText(Departure(arrival_at: e.arrival_at, source: e.source, vehicle_id: vehicleID,
                                            trip_id: nil, bus_m: dist, delay_s: nil), now: now)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(t.big).font(.onest(.headline)).monospacedDigit()
                if let sm = t.small { Text(sm).font(.onest(.caption2, .semibold)) }
            }
            .foregroundStyle(e.source == "gps" ? Color.green : Color.primary)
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
        if let pid = s.platform_id, let pl = catalog.platforms.first(where: { $0.platform_id == pid }) { return pl }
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
}
