import SwiftUI
import CoreLocation

/// Rădăcina foii – „Aproape”: răspunde la o singură întrebare – ce prind de lângă mine și când plec?
/// Sus căutarea (ca în Apple Maps), apoi stațiile salvate (cele care nu sunt deja în jur), apoi stațiile din jur,
/// grupate pe stație. La final, discret: „Cum calculăm timpii · Despre”.
struct HomeView: View {
    @Environment(AppState.self) private var app
    @Environment(LocationService.self) private var location
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @State private var store = NearbyStore()

    private enum Phase { case denied, loading, failed, empty, ready }

    /// Cea mai apropiată stație (din catalog) la ≤ 700 m: lista goală înseamnă atunci „niciun autobuz în curând”
    /// (noaptea, duminica devreme), nu „nicio stație”.
    private var nearestStop: Platform? {
        guard let l = location.location else { return nil }
        var best: (p: Platform, d: Double)?
        for p in catalog.platforms {
            let d = l.distance(from: CLLocation(latitude: p.lat, longitude: p.lon))
            if d <= 700, d < (best?.d ?? .infinity) { best = (p, d) }
        }
        return best?.p
    }
    private var phase: Phase {
        if location.denied { return .denied }
        if !store.lines.isEmpty { return .ready }
        if location.location == nil || (store.updatedAt == nil && !store.failed) { return .loading }
        return store.failed ? .failed : .empty
    }

    var body: some View {
        Group {
            if app.searching {
                SearchView()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                list
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: app.searching)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: location.location.map { Int($0.coordinate.latitude * 2000) * 100_000 + Int($0.coordinate.longitude * 2000) }) {
            if let l = location.location { await store.refresh(at: l) }
        }
        .task {
            // la 20 s (40 s în Economie) cât timp foaia e deschisă la „Aproape”; se oprește singur când pleci
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20 * EnergyStore.current.refreshScale))
                if let l = location.location { await store.refresh(at: l, force: true) }
            }
        }
    }

    private var list: some View {
        let groups = phase == .ready ? NearbyGroup.make(store.lines, saved: favs.stops) : []
        let savedRest = favs.stops.filter { s in !groups.contains { $0.matches(s) } }
        return List {
            if !savedRest.isEmpty {
                Section {
                    ForEach(savedRest) { s in
                        Button { app.open(.stop(s.platform)) } label: { SavedStopRow(stop: s) }
                            .buttonStyle(.plain)
                            .swipeActions { Button(role: .destructive) { withAnimation { favs.remove(s) } } label: { Label("Scoate", systemImage: "star.slash") } }
                            .contextMenu { Button(role: .destructive) { withAnimation { favs.remove(s) } } label: { Label("Scoate din salvate", systemImage: "star.slash") } }
                    }
                } header: {
                    Text("Stații salvate").font(.onest(.subheadline, .semibold)).textCase(nil)
                }
            }

            if phase == .ready {
                ForEach(groups) { g in
                    Section {
                        ForEach(g.lines) { line in row(line) }
                    } header: {
                        header(g)
                    }
                }
            } else if favs.stops.isEmpty {
                Section { fullState }
                    .listRowBackground(Color.clear)
            } else {
                Section { inlineState } header: { Text("Lângă tine").font(.onest(.subheadline, .semibold)).textCase(nil) }
            }

            Section {
                Button { app.open(.about) } label: {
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
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 4, for: .scrollContent)
        .refreshable { if let l = location.location { await store.refresh(at: l, force: true) } }
        .animation(.smooth, value: groups.map(\.id))
        // căutarea stă mereu sus în foaie (ca în Apple Maps): lista trece pe sub ea, cu estomparea sistemului;
        // trasă de aici, foaia urcă / coboară
        .safeAreaBar(edge: .top) {
            SearchField { app.searching = true }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
        }
    }

    /// Antetul stației: steaua (salvează / scoate), numele, mersul pe jos.
    private func header(_ g: NearbyGroup) -> some View {
        let walk = Catch.walkMinutes(g.walk_m)
        return HStack(spacing: 6) {
            SaveStarButton(saved: g.saved, name: g.name) { withAnimation { favs.toggle(g.platform) } }
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30)
                .padding(.leading, -6)
                .buttonStyle(.plain)
            Button { app.open(.stop(g.platform)) } label: {
                Text(g.name).font(.onest(.subheadline, .semibold)).foregroundStyle(.primary).lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(String(localized: "Arată stația și toate sosirile"))
            Spacer(minLength: 8)
            Label("\(walk) min", systemImage: "figure.walk")
                .font(.onest(.subheadline)).foregroundStyle(.secondary)
                .accessibilityLabel(walk == 1 ? String(localized: "un minut pe jos") : String(localized: "\(walk) minute pe jos"))
        }
        .textCase(nil)
    }

    private func row(_ line: NearbyLine) -> some View {
        Button { if let b = Catch.best(line) { app.show(departure: b.0, line: line) } } label: { NearbyRow(line: line) }
            .buttonStyle(.plain)
            .contextMenu {
                if let r = catalog.route(line.route_id) {
                    Button { app.open(line: r) } label: {
                        Label("Linia \(r.short_name): traseu și orar", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                }
                Button { app.open(.stop(line.platform)) } label: { Label("Stația \(line.stop_name)", systemImage: "mappin.and.ellipse") }
            }
    }

    /// Fără stații salvate: starea „din jur” mare, în foaie.
    @ViewBuilder private var fullState: some View {
        switch phase {
        case .denied:
            ContentUnavailableView {
                Label("Locația e oprită", systemImage: "location.slash")
            } description: {
                Text("Ca să vezi autobuzele care trec pe lângă tine, permite accesul la locație. Locația rămâne pe telefon.")
            } actions: {
                Button("Deschide Setările") { openSettings() }.buttonStyle(.glassProminent)
                Button("Caută o stație") { app.searching = true }
            }
        case .loading, .ready:
            HStack(spacing: 10) {
                ProgressView()
                Text("Caut stațiile de lângă tine…").font(.onest(.subheadline)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
        case .failed:
            ContentUnavailableView {
                Label("Fără conexiune", systemImage: "wifi.slash")
            } description: {
                Text("Verifică internetul și încearcă din nou.")
            } actions: {
                Button("Încearcă din nou") { retry() }.buttonStyle(.glassProminent)
            }
        case .empty:
            if let near = nearestStop {
                ContentUnavailableView {
                    Label("Niciun autobuz în curând", systemImage: "moon.zzz")
                } description: {
                    Text("La stațiile din jurul tău nu vine niciun autobuz în următoarea oră și jumătate.")
                } actions: {
                    Button(String(localized: "Vezi stația \(near.name)")) { app.open(.stop(near)) }.buttonStyle(.glassProminent)
                    Button("Caută o linie") { app.searching = true }
                }
            } else {
                ContentUnavailableView {
                    Label("Nicio stație aproape", systemImage: "mappin.slash")
                } description: {
                    Text("Nu e nicio stație la mai puțin de 700 m. Caută una sau mută harta.")
                } actions: {
                    Button("Caută o stație") { app.searching = true }.buttonStyle(.glassProminent)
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
            if nearestStop != nil {
                Label("Niciun autobuz în următoarea oră și jumătate la stațiile din jur.", systemImage: "moon.zzz")
                    .font(.onest(.subheadline)).foregroundStyle(.secondary)
            } else {
                Label("Nicio stație la mai puțin de 700 m.", systemImage: "mappin.slash")
                    .font(.onest(.subheadline)).foregroundStyle(.secondary)
            }
        }
    }

    private func openSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }

    private func retry() {
        Task { if let l = location.location { await store.refresh(at: l, force: true) } }
    }
}

/// Câmpul de căutare din capul foii (ca în Apple Maps): o apăsare deschide căutarea, cu tastatura.
struct SearchField: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                Text("Caută o linie sau o stație").font(.onest(.body)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Caută o linie sau o stație"))
        .accessibilityAddTraits(.isSearchField)
    }
}

/// Un rând de stație salvată: steaua, numele și primele 3 sosiri (insignă + minute; verde = live).
struct SavedStopRow: View {
    let stop: FavStop
    @Environment(CatalogStore.self) private var catalog
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "star.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Color.brand, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(stop.name).font(.onest(.body, .semibold)).lineLimit(1)
                if !loaded {
                    Text("Caut sosirile…").font(.onest(.subheadline)).foregroundStyle(.secondary)
                } else if arrivals.isEmpty {
                    Text("Nicio sosire în următoarea oră").font(.onest(.subheadline)).foregroundStyle(.secondary)
                } else {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        HStack(spacing: 10) {
                            ForEach(arrivals.prefix(3)) { a in
                                HStack(spacing: 4) {
                                    RouteBadge(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: .small)
                                    EtaText(departure: a.asDeparture, now: ctx.date, big: .onest(.subheadline, .semibold), small: .onest(.caption2, .semibold))
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(String(localized: "Deschide stația, cu toate sosirile"))
        .task(id: stop.platform_id) {
            while !Task.isCancelled {
                arrivals = await StopArrivalsLoader.load(stop.platform, catalog: catalog, limit: 6)
                loaded = true
                try? await Task.sleep(for: .seconds(30 * EnergyStore.current.refreshScale))
            }
        }
    }
}
