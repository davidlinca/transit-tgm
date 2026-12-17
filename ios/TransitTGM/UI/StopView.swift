import CoreLocation
import MapKit
import SwiftUI

/// O sosire într-o stație (din `stop_arrivals`) – același tip ca în widget.
typealias StopArrival = ArrivalRow

extension ArrivalRow {
    var asDeparture: Departure { Departure(arrival_at: arrival_at, source: source, vehicle_id: vehicle_id, trip_id: trip_id, bus_m: distance_m, delay_s: nil) }
}

/// Stația (în foaie): strada, liniile care opresc aici (ambele sensuri) și următoarele sosiri – fiecare cu linia,
/// destinația și sursa (live / estimat / după orar – mereu vizibilă), în dreapta minutele care se rotesc.
/// Apăsare pe o linie → linia; pe o sosire live → harta urmărește autobuzul până aici. Reîncărcare la 15 s.
struct StopView: View {
    let platform: Platform
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @Environment(LiveStore.self) private var live
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false
    @State private var street: String?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if let s = street ?? StreetNames.cached(platform) {
                        Label(s, systemImage: "mappin.and.ellipse").font(.onest(.subheadline)).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !lines.isEmpty {
                        FlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(lines) { r in
                                Button { app.open(line: r) } label: {
                                    RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color, size: .small)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(String(localized: "Arată linia"))
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 4, trailing: 20))
            }

            Section {
                if !loaded {
                    HStack { Spacer(); ProgressView(); Spacer() }.frame(minHeight: 56)
                } else if arrivals.isEmpty {
                    Text("Nicio sosire în următoarea oră și jumătate.").font(.onest(.subheadline)).foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in
                        ForEach(arrivals) { a in
                            Button { open(a) } label: { row(a, now: ctx.date) }
                                .buttonStyle(.plain)
                                .disabled(a.source != "gps")
                        }
                    }
                }
            } header: {
                Text("Sosiri").font(.onest(.subheadline, .semibold)).textCase(nil)
            } footer: {
                Text("Apasă o sosire live ca să urmărești autobuzul până aici.").font(.onest(.footnote))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle(platform.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(app.path.count <= 1)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SaveStarButton(saved: favs.isFavorite(platform), name: platform.name) { withAnimation { favs.toggle(platform) } }
            }
            if app.path.count <= 1 { CloseToolbarItem { app.closeTop() } }
        }
        .task(id: platform.platform_id) {
            if street == nil { street = await StreetNames.lookup(platform) }
        }
        .task(id: platform.platform_id) {
            while !Task.isCancelled {
                let a = await StopArrivalsLoader.load(platform, catalog: catalog, limit: 10)
                withAnimation(.smooth) { arrivals = a; loaded = true }
                try? await Task.sleep(for: .seconds(15 * EnergyStore.current.refreshScale))
            }
        }
    }

    /// Liniile care opresc aici (ambele sensuri: toate peroanele cu același nume, la ≤ 300 m).
    private var lines: [RouteInfo] {
        var names = Set(platform.routes ?? catalog.platform(platform.platform_id)?.routes ?? [])
        let here = CLLocation(latitude: platform.lat, longitude: platform.lon)
        for q in catalog.platforms where q.name == platform.name
            && CLLocation(latitude: q.lat, longitude: q.lon).distance(from: here) <= 300 {
            names.formUnion(q.routes ?? [])
        }
        return catalog.routes.filter { names.contains($0.short_name) }
    }

    private func row(_ a: StopArrival, now: Date) -> some View {
        let detail = Self.detail(a, vehicle: a.vehicle_id.flatMap { live.vehicles[$0] },
                                 lastGPS: a.vehicle_id.flatMap { live.lastGPS[$0] }, now: now)
        return HStack(spacing: 12) {
            RouteBadge(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color)
            VStack(alignment: .leading, spacing: 2) {
                Text("spre \(Text(a.headsign ?? "—").font(.onest(.callout, .semibold)))").font(.onest(.callout))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if a.source == "gps" {
                        Image(systemName: "dot.radiowaves.up.forward").font(.caption2.weight(.bold)).foregroundStyle(Color.live)
                            .symbolEffect(.variableColor.iterative, options: .repeat(.periodic(delay: 2)))
                    }
                    Text(detail).font(.onest(.caption, .medium)).foregroundStyle(a.source == "gps" ? Color.live : .secondary)
                }
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            EtaText(departure: a.asDeparture, now: now, big: .onest(.title3, .bold), small: .onest(.caption, .semibold))
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Linia \(a.route_short_name ?? "") spre \(a.headsign ?? "necunoscut"), \(Catch.spokenETA(Catch.etaText(a.asDeparture, now: now))). \(detail)"))
        .accessibilityHint(a.source == "gps" ? String(localized: "Urmărește autobuzul până la această stație") : "")
    }

    /// A doua linie a unei sosiri: de unde vine ora (sursa e mereu vizibilă) și, la live, vechimea poziției doar
    /// când e veche (≥ 30 s).
    static func detail(_ a: StopArrival, vehicle v: Vehicle?, lastGPS: Date?, now: Date) -> String {
        switch a.source {
        case "gps":
            guard let v, let stale = VehicleView.staleText(age: now.timeIntervalSince(lastGPS ?? v.gps_ts)) else { return String(localized: "live") }
            return String(localized: "live") + " · " + stale
        case "estimat": return String(localized: "estimat · autobuzul e pe sensul opus")
        case "neconfirmat": return String(localized: "neconfirmat")
        default: return String(localized: "după orar")
        }
    }

    /// Sosire live → harta urmărește autobuzul până la stația asta (traseul rămas, minutele în dreptul stației).
    private func open(_ a: StopArrival) {
        guard a.source == "gps", let v = a.vehicle_id else { return }
        app.follow(vehicle: v, to: platform, arrival: a.arrival_at, source: a.source)
    }
}

/// Strada stației, din geocodarea inversă Apple (MapKit, iOS 26) – trimitem doar coordonatele stației, nu ale tale.
/// O dată pe stație, apoi din memorie (și după repornire).
@MainActor
enum StreetNames {
    private static let key = "streetNames.v2"
    private static var cache: [String: String] = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]

    static func cached(_ p: Platform) -> String? { cache[p.platform_id] }

    static func lookup(_ p: Platform) async -> String? {
        if let s = cache[p.platform_id] { return s }
        guard let request = MKReverseGeocodingRequest(location: CLLocation(latitude: p.lat, longitude: p.lon)) else { return nil }
        request.preferredLocale = Locale(identifier: "ro_RO")
        guard let item = try? await request.mapItems.first,
              let street = item.address?.shortAddress ?? item.address?.fullAddress, !street.isEmpty else { return nil }
        let line = street.components(separatedBy: .newlines).first ?? street
        cache[p.platform_id] = line
        UserDefaults.standard.set(cache, forKey: key)
        return line
    }
}
