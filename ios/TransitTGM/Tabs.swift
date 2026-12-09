import SwiftUI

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
