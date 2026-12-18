import SwiftUI
import MapKit

@main
struct TransitTGMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate      // acțiunile de pe iconiță
    @State private var live = LiveStore()
    @State private var app = AppState()
    @State private var location = LocationService()
    @State private var catalog = CatalogStore()
    @State private var favs = FavoritesStore()
    @State private var energy = EnergyStore()
    @State private var activities = TripActivities()

    init() {
        Onest.applyAppearance()          // titluri și controale UIKit în Onest
        Metrics.shared.start()           // MetricKit: consumul și blocajele, măsurate pe telefon
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(live)
                .environment(app)
                .environment(location)
                .environment(catalog)
                .environment(favs)
                .environment(energy)
                .environment(activities)
                .font(.onest(.body))
        }
    }
}

/// O singură hartă, cu foaia de jos peste ea (17 dec, ca Apple Maps / Transit): în foaie „Aproape” (stațiile salvate
/// și cele din jur), căutarea, stația, linia, autobuzul; pe hartă – ce e deschis în foaie. Foaia e cea nativă iOS
/// (trasă cu degetul, trei înălțimi, Liquid Glass pe iOS 26); harta rămâne de folosit cât foaia e mică sau la jumătate.
struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(LiveStore.self) private var live
    @Environment(LocationService.self) private var location
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @Environment(EnergyStore.self) private var energy
    @Environment(TripActivities.self) private var activities
    @Environment(\.scenePhase) private var scenePhase
    @State private var stopLive: Task<Void, Never>?

    var body: some View {
        @Bindable var app = app
        ZStack {
            TransitMap()
                // înălțimea ferestrei, în care se măsoară foaia: din stratul hărții, care o acoperă mereu toată (bare,
                // tastatură). Nimic de deasupra nu o poate schimba – măsurată din ZStack (18 dec), butonul de deasupra
                // foii, împins de foaia sus, lungea ZStack-ul → „fereastra” → foaia → butonul… o buclă de layout fără
                // sfârșit, care îngheța aplicația când foaia ajungea sus.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if abs(h - app.windowHeight) > 0.5 { app.windowHeight = h }
                }
                .ignoresSafeArea()
            MapChrome()
        }
        .sheet(isPresented: .constant(true)) {
            SheetRoot()
                .presentationDetents(AppState.detents, selection: $app.detent)
                .presentationBackgroundInteraction(.enabled(upThrough: AppState.half))
                .presentationContentInteraction(.resizes)        // trasă pe listă, foaia urcă întâi (ca în Apple Maps)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
                .environment(live).environment(app).environment(location).environment(catalog)
                .environment(favs).environment(energy).environment(activities)
                .font(.onest(.body))
        }
        .task {
            await catalog.load()
            favs.refresh(from: catalog.platforms)
            FavoritesStore.publishPlatforms(catalog.platforms)
            favs.publish()
            // pornită dintr-un link (widget, Live Activity, iconiță) înainte să avem stațiile: îl tratăm acum
            if let u = QuickActions.pendingURL { QuickActions.pendingURL = nil; app.handle(u, catalog: catalog) }
        }
        .onOpenURL { url in open(url) }
        .onChange(of: app.incomingURL) { _, url in
            guard let url else { return }
            app.incomingURL = nil
            open(url)
        }
        // o atingere de confirmare când alegi ceva pe hartă (ca în Apple Maps)
        .sensoryFeedback(.selection, trigger: app.selectedVehicleID)
        .sensoryFeedback(.selection, trigger: app.selectedStop?.platform_id)
        // Datele live (push + listă) cât e harta pe ecran și aplicația activă; în fundal: fără date, fără GPS.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                location.start()
                Task { await catalog.load(); favs.refresh(from: catalog.platforms) }   // reîncearcă dacă prima pornire a fost fără internet
            } else if phase == .background {
                location.stopAll()
            }
            updateLive()
        }
        .onChange(of: app.detent) { _, _ in updateLive() }
        .onChange(of: app.searching) { _, _ in updateLive() }
        // Economie (Low Power Mode, telefon încins sau din opțiunile de testare): fără push, liste mai rare
        .onChange(of: energy.mode, initial: true) { _, m in
            live.economy = m == .economy
            location.economy = m == .economy
        }
        // Live Activity: minutele de pe ecranul de blocare urmează estimarea din aplicație
        .onChange(of: app.followStop) { _, fs in activities.update(follow: fs, vehicleID: app.selectedVehicleID, remaining: app.followRemaining) }
        .onChange(of: app.followRemaining) { _, m in activities.update(follow: app.followStop, vehicleID: app.selectedVehicleID, remaining: m) }
    }

    /// Un link al aplicației; dacă stațiile nu s-au încărcat încă (pornire la rece), așteaptă încărcarea.
    private func open(_ url: URL) {
        if catalog.platforms.isEmpty { QuickActions.pendingURL = url } else { app.handle(url, catalog: catalog) }
    }

    /// Foaia sus (harta acoperită) mai mult de 20 s → oprim pozițiile live (radio-ul și bateria); revin imediat ce
    /// harta se vede din nou.
    private func updateLive() {
        stopLive?.cancel()
        let mapVisible = scenePhase == .active && app.detent != .large && !app.searching
        if mapVisible { live.start(); return }
        if scenePhase != .active { live.stop(); return }
        stopLive = Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { live.stop() }
        }
    }
}

enum Config {
    static let center = CLLocationCoordinate2D(latitude: 46.5425, longitude: 24.5575)
}

/// Apeluri REST către Supabase (fără SDK) – vezi `TransitAPI` (comun cu widget-ul).
typealias API = TransitAPI
