import SwiftUI
import CoreLocation

// MARK: - Alerte
/// Tab-ul „Alerte”. Încă nu avem sursa de date: operatorul nu publică devieri / întreruperi într-un feed, iar
/// alertele personale („anunță-mă când vine 18”) vin odată cu notificările. Până atunci: o stare goală cinstită,
/// care spune ce va apărea aici – fără alerte inventate.
struct AlertsScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Nicio alertă acum", systemImage: "bell.badge")
            } description: {
                Text("Aici vor apărea devierile și întreruperile pe liniile tale, plus alertele pe care le setezi, de exemplu „Anunță-mă când 18 e la 5 minute de Teatru”.")
            }
            .navigationTitle("Alerte")
        }
    }
}

// MARK: - Favorite (și, mai târziu, planificare)
/// Tab-ul „Favorite”: Acasă, Serviciu, stațiile cu stea (cu următoarele sosiri) și liniile favorite.
/// Aici va veni și planificarea unei călătorii (de la A la B).
struct SavedScreen: View {
    @Environment(AppState.self) private var app
    @Environment(FavoritesStore.self) private var favs
    @State private var picking: PickTarget?
    @State private var lineToShow: RouteInfo?
    @State private var showSearch = false

    enum PickTarget: String, Identifiable { case home, work; var id: String { rawValue } }

    var body: some View {
        NavigationStack {
            List {
                FavoritesSection(pickStop: { home in picking = home ? .home : .work }, openLine: { lineToShow = $0 })
                if favs.stops.isEmpty && favs.lines.isEmpty {
                    Section {
                        Text("Apasă steaua de pe o stație sau de pe o linie ca s-o găsești aici, cu sosirile la zi.")
                            .font(.onest(.subheadline)).foregroundStyle(.secondary)
                        Button { showSearch = true } label: { Label("Caută o stație sau o linie", systemImage: "magnifyingglass") }
                    }
                }
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Planifică o călătorie").font(.onest(.body, .semibold))
                            Text("În curând: de la A la B, cu ce autobuz și când să pleci.").font(.onest(.subheadline)).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(Color.brand)
                    }
                }
            }
            .navigationTitle("Favorite")
            .sheet(isPresented: $showSearch) { SearchSheet() }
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
    }
}

// MARK: - Stațiile din zona hărții (accesibilitate)
/// Lista stațiilor din zona hărții, cea mai apropiată de centru prima: pentru VoiceOver (pinii de pe hartă nu sunt
/// elemente accesibile), pentru cine apasă greu pe hartă și pentru zonele cu multe stații înghesuite. Fiecare stație
/// apare cu sensul ei („spre …”) și liniile care opresc acolo; apăsarea o deschide pe hartă, cu sosirile.
struct StopListSheet: View {
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(LiveStore.self) private var live
    @Environment(\.dismiss) private var dismiss
    /// Accesibilitate (9 dec seara): pe hartă nu se pot atinge autobuzele cu VoiceOver → aceeași listă are și
    /// „Autobuze”: cele din zona hărții, cu linia, direcția și cât de proaspătă e poziția; atingere = urmărește-l.
    @State private var showBuses = false

    private struct Item: Identifiable { let p: Platform; let d: Double; var id: String { p.platform_id } }
    private struct BusItem: Identifiable { let v: Vehicle; let d: Double; var id: String { v.vehicle_id } }

    private var items: [Item] {
        guard let c = app.mapCenter else { return [] }
        let here = CLLocation(latitude: c.lat, longitude: c.lon)
        return catalog.platforms
            .map { Item(p: $0, d: here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon))) }
            .filter { $0.d <= c.radius }
            .sorted { $0.d < $1.d }
            .prefix(40).map { $0 }
    }

    private var busItems: [BusItem] {
        guard let c = app.mapCenter else { return [] }
        let here = CLLocation(latitude: c.lat, longitude: c.lon)
        return live.vehicles.values
            .filter { $0.route_id != nil }                      // în serviciu (fără garaj / tranzit)
            .map { BusItem(v: $0, d: here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon))) }
            .filter { $0.d <= c.radius * 1.5 }
            .sorted { $0.d < $1.d }
            .prefix(40).map { $0 }
    }

    var body: some View {
        NavigationStack {
            Group {
                if showBuses {
                    if busItems.isEmpty {
                        ContentUnavailableView("Niciun autobuz în zona hărții", systemImage: "bus",
                                               description: Text("Mută harta sau depărtează-te ca să vezi mai multe."))
                    } else {
                        List(busItems) { it in busRow(it) }
                    }
                } else if items.isEmpty {
                    ContentUnavailableView("Nicio stație în zona hărții", systemImage: "mappin.slash",
                                           description: Text("Mută harta sau apropie-te de o zonă cu stații."))
                } else {
                    List(items) { it in
                        Button {
                            app.clearVehicle()
                            app.selectedStop = it.p
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "bus.fill").font(.onest(.subheadline)).foregroundStyle(.white)
                                    .frame(width: 32, height: 32).background(Color.mapInk, in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(it.p.name).font(.onest(.body, .semibold)).lineLimit(1)
                                    Text(subtitle(it)).font(.onest(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.onest(.footnote, .semibold)).foregroundStyle(.tertiary)
                            }
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Deschide stația pe hartă, cu sosirile")
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("Arată", selection: $showBuses) {
                    Text("Stații").tag(false)
                    Text("Autobuze").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
            .navigationTitle(showBuses ? "Autobuze pe hartă" : "Stații pe hartă")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func busRow(_ it: BusItem) -> some View {
        let v = it.v
        let color = Color(hex: v.route_color) ?? .gray
        let toward = (v.headsign?.isEmpty == false) ? "spre \(v.headsign!)" : "fără direcție anunțată"
        let fresh = VehiclePanelContent.updatedText(age: live.gpsAge(v.vehicle_id))
        return Button {
            app.follow(vehicle: v.vehicle_id, to: nil, arrival: nil, source: nil)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(v.label)
                    .font(.onest(size: 14, .heavy))
                    .foregroundStyle(Color(hex: v.route_text_color) ?? .white)
                    .minimumScaleFactor(0.6).lineLimit(1)
                    .frame(width: 40, height: 32)
                    .background(color, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(toward).font(.onest(.body, .semibold)).lineLimit(1)
                    Text("\(Int(it.d.rounded())) m de centrul hărții · \(fresh)")
                        .font(.onest(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.onest(.footnote, .semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Linia \(v.label), \(toward), la \(Int(it.d.rounded())) metri, \(fresh)")
        .accessibilityHint("Urmărește autobuzul pe hartă")
    }

    private func subtitle(_ it: Item) -> String {
        var parts = ["\(Int(it.d.rounded())) m de centrul hărții"]
        if let t = it.p.toward, !t.isEmpty { parts.append("spre \(t)") }
        if let r = it.p.routes, !r.isEmpty {
            let names = r.map { catalog.route($0)?.short_name ?? $0 }
            parts.append("liniile " + names.prefix(6).joined(separator: ", ") + (names.count > 6 ? "…" : ""))
        }
        return parts.joined(separator: " · ")
    }
}
