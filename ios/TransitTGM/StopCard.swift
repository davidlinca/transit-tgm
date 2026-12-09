import CoreLocation
import SwiftUI

/// O sosire într-o stație (din `stop_arrivals`).
struct StopArrival: Decodable, Identifiable, Hashable {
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
    var asDeparture: Departure { Departure(arrival_at: arrival_at, source: source, vehicle_id: vehicle_id, trip_id: trip_id, bus_m: distance_m, delay_s: nil) }
}

/// Cardul stației (David, Figma „BANK-RUPT”, 9 dec seara): o carte albă care urcă de deasupra barei de taburi, cu
/// numele stației, strada, liniile care opresc aici (ambele sensuri) și următoarele sosiri – fiecare cu linia,
/// destinația, întârzierea și cât de nouă e poziția (sursa e mereu vizibilă), în dreapta minutele.
/// Apăsare pe o linie → linia pe hartă; pe o sosire live → harta urmărește autobuzul până aici. Se închide trăgând
/// cardul în jos sau apăsând pe hartă. Reîncărcare la 15 s (30 s în Economie).
struct StopCard: View {
    let platform: Platform
    let onClose: () -> Void
    /// Cât din ecran ocupă cardul (cu distanța până la bara de taburi) – harta își mută centrul deasupra lui.
    @Binding var visibleHeight: CGFloat
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @Environment(LiveStore.self) private var live
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false
    @State private var street: String?
    @State private var drag: CGFloat = 0

    // mărimile din design (361 × 426 pt), care cresc cu Dynamic Type
    @ScaledMetric(relativeTo: .body) private var chip: CGFloat = 32
    @ScaledMetric(relativeTo: .title3) private var badgeW: CGFloat = 62
    @ScaledMetric(relativeTo: .title3) private var badgeH: CGFloat = 44
    @ScaledMetric(relativeTo: .title3) private var icon: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var rowH: CGFloat = 56

    static let rowFill = Color(red: 245 / 255, green: 245 / 255, blue: 245 / 255)   // #F5F5F5
    static let gapAboveTabBar: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Text("Linii disponibile").font(.onest(size: 16, .medium, relativeTo: .callout)).foregroundStyle(Color.mapInk)
                    .padding(.top, 12)
                FlowLayout(spacing: 4, lineSpacing: 6) {
                    ForEach(lines) { r in chipButton(r) }
                }
                .padding(.top, 6)
                Text("Sosiri în stație").font(.onest(size: 16, .medium, relativeTo: .callout)).foregroundStyle(Color.mapInk)
                    .padding(.top, 18)
            }
            .contentShape(Rectangle())
            // tras în jos de partea de sus → se închide (ca o foaie); lista de sosiri își păstrează derularea
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { drag = $0.translation.height }
                .onEnded { v in
                    if v.translation.height > 80 || v.predictedEndTranslation.height > 220 { onClose() }
                    withAnimation(.spring(duration: 0.3)) { drag = 0 }
                })
            arrivalsList.padding(.top, 6)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mapSurface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .mapShadow()
        .offset(y: max(0, drag))
        .background(GeometryReader { g in
            Color.clear
                .onAppear { visibleHeight = g.size.height + Self.gapAboveTabBar }
                .onChange(of: g.size.height) { _, h in visibleHeight = h + Self.gapAboveTabBar }
        })
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { onClose() }
        .task(id: platform.platform_id) {
            if street == nil { street = await StreetNames.lookup(platform) }
        }
        .task(id: platform.platform_id) {
            while !Task.isCancelled {
                arrivals = await StopArrivalsLoader.load(platform, catalog: catalog, limit: 8)
                loaded = true
                try? await Task.sleep(for: .seconds(15 * EnergyStore.current.refreshScale))
            }
        }
    }

    // MARK: Antet: numele (mare, cu majuscule), strada; steaua pentru favorite
    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(platform.name.uppercased(with: Locale(identifier: "ro_RO")))
                    .font(.onest(size: 32, .semibold, relativeTo: .largeTitle)).foregroundStyle(Color.mapInk)
                    .lineLimit(2).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(platform.name)
                Text(street ?? StreetNames.cached(platform) ?? "Ambele sensuri")
                    .font(.onest(size: 10, .medium, relativeTo: .caption2)).foregroundStyle(Color.mapPlaceholder)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { favs.toggle(platform) } label: {
                Image(systemName: favs.isFavorite(platform) ? "star.fill" : "star")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(favs.isFavorite(platform) ? Color.yellow : Color.mapInk)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favs.isFavorite(platform) ? "Scoate de la favorite" : "Adaugă la favorite")
            .contextMenu {
                Button { favs.setHome(platform) } label: { Label("Setează ca Acasă", systemImage: "house") }
                Button { favs.setWork(platform) } label: { Label("Setează ca Serviciu", systemImage: "briefcase") }
            }
            .padding(.top, 2).padding(.trailing, -8)
        }
    }

    // MARK: Liniile care opresc aici (ambele sensuri: toate peroanele cu același nume, la ≤ 300 m)
    private var lines: [RouteInfo] {
        var names = Set(platform.routes ?? catalog.platforms.first { $0.platform_id == platform.platform_id }?.routes ?? [])
        let here = CLLocation(latitude: platform.lat, longitude: platform.lon)
        for q in catalog.platforms where q.name == platform.name
            && CLLocation(latitude: q.lat, longitude: q.lon).distance(from: here) <= 300 {
            names.formUnion(q.routes ?? [])
        }
        return catalog.routes.filter { names.contains($0.short_name) }
    }

    private func chipButton(_ r: RouteInfo) -> some View {
        Button { app.select(line: r) } label: {
            Text(r.short_name)
                .font(.onest(size: 16, .semibold, relativeTo: .callout))
                .foregroundStyle(Color(hex: r.display_text_color) ?? .white)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
                .frame(width: chip, height: chip)
                .background(Circle().fill(Color(hex: r.display_color) ?? .gray))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Linia \(r.short_name)")
        .accessibilityHint("Arată linia pe hartă")
    }

    // MARK: Sosirile
    @ViewBuilder private var arrivalsList: some View {
        if !loaded {
            ProgressView().frame(maxWidth: .infinity, minHeight: rowH)
        } else if arrivals.isEmpty {
            Text("Nicio sosire în următoarea oră și jumătate.")
                .font(.onest(size: 14, .medium, relativeTo: .subheadline)).foregroundStyle(Color.mapPlaceholder)
                .frame(maxWidth: .infinity, minHeight: rowH)
                .background(Self.rowFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            // „actualizat acum N s” se schimbă singur: reafișăm la 5 s
            TimelineView(.periodic(from: .now, by: 5)) { ctx in
                let rows = VStack(spacing: 6) {
                    ForEach(arrivals) { a in
                        Button { open(a) } label: { row(a, now: ctx.date) }.buttonStyle(.plain)
                    }
                }
                if arrivals.count > 3 {
                    // trei la vedere (ca în design), restul la derulare
                    ScrollView { rows }.frame(height: 3 * rowH + 12).scrollIndicators(.hidden)
                } else {
                    rows
                }
            }
        }
    }

    private func row(_ a: StopArrival, now: Date) -> some View {
        let t = Catch.etaText(a.asDeparture, now: now)
        let eta = t.small.map { "\(t.big) \($0)" } ?? t.big
        let detail = Self.detail(a, vehicle: a.vehicle_id.flatMap { live.vehicles[$0] },
                                 lastGPS: a.vehicle_id.flatMap { live.lastGPS[$0] }, now: now)
        return HStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "bus").font(.system(size: icon, weight: .medium))
                Text(a.route_short_name ?? "–").font(.onest(size: 20, .semibold, relativeTo: .title3))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(Color(hex: a.route_text_color) ?? .white)
            .padding(.horizontal, 5)
            .frame(minWidth: badgeW, minHeight: badgeH)
            .background(Color(hex: a.route_color) ?? .gray, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                (Text("spre ").font(.onest(size: 16, .medium, relativeTo: .callout))
                 + Text(a.headsign ?? "—").font(.onest(size: 16, .bold, relativeTo: .callout)))
                    .foregroundStyle(Color.mapInk).lineLimit(1)
                Text(detail).font(.onest(size: 10, .medium, relativeTo: .caption2)).foregroundStyle(Color.mapPlaceholder)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(eta).font(.onest(size: 16, .bold, relativeTo: .callout)).foregroundStyle(Color.mapInk)
                .monospacedDigit().lineLimit(1)
        }
        .padding(.leading, 6).padding(.trailing, 17).padding(.vertical, 6)
        .frame(minHeight: rowH)
        .background(Self.rowFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Linia \(a.route_short_name ?? "") spre \(a.headsign ?? "necunoscut"), \(eta). \(detail)")
        .accessibilityHint(a.source == "gps" ? "Urmărește autobuzul până la această stație" : "")
    }

    /// A doua linie a unei sosiri: întârzierea și cât de nouă e poziția (live), altfel de unde vine ora.
    static func detail(_ a: StopArrival, vehicle v: Vehicle?, lastGPS: Date?, now: Date) -> String {
        switch a.source {
        case "gps":
            guard let v else { return "live" }
            var parts: [String] = []
            if let s = v.delay_s {
                let m = Int((Double(s) / 60).rounded())
                parts.append(m >= 1 ? "+\(m) min întârziere" : m <= -1 ? "\(-m) min mai devreme" : "la timp")
            }
            parts.append(VehiclePanelContent.updatedText(age: now.timeIntervalSince(lastGPS ?? v.gps_ts)))
            return parts.joined(separator: " · ")
        case "estimat": return "estimat · autobuzul e pe sensul opus"
        case "neconfirmat": return "neconfirmat"
        default: return "după orar · fără GPS"
        }
    }

    /// Sosire live → harta urmărește autobuzul până la stația asta (traseul rămas, minutele în dreptul stației).
    private func open(_ a: StopArrival) {
        guard a.source == "gps", let v = a.vehicle_id else { return }
        app.follow(vehicle: v, to: platform, arrival: a.arrival_at, source: a.source)
    }
}

/// Rânduri care se umplu de la stânga la dreapta și trec pe rândul următor (insignele liniilor).
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { x = 0; y += lineH + lineSpacing; lineH = 0 }
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
            w = max(w, x - spacing)
        }
        return CGSize(width: proposal.width ?? w, height: subviews.isEmpty ? 0 : y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += lineH + lineSpacing; lineH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
    }
}

/// Strada stației (cardul: „Bulevardul 1 Decembrie 1918”), din geocodarea inversă Apple – trimitem doar coordonatele
/// stației, nu ale tale. O dată pe stație, apoi din memorie (și după repornire).
@MainActor
enum StreetNames {
    private static let key = "streetNames"
    private static var cache: [String: String] = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]

    static func cached(_ p: Platform) -> String? { cache[p.platform_id] }

    static func lookup(_ p: Platform) async -> String? {
        if let s = cache[p.platform_id] { return s }
        let loc = CLLocation(latitude: p.lat, longitude: p.lon)
        guard let pm = try? await CLGeocoder().reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "ro_RO")).first,
              let street = pm.thoroughfare, !street.isEmpty else { return nil }
        cache[p.platform_id] = street
        UserDefaults.standard.set(cache, forKey: key)
        return street
    }
}
