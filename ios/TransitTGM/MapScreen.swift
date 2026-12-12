import SwiftUI
import MapLibre
import CoreLocation

/// Stilul hărții ales din butonul de straturi.
/// Implicit: stilul propriu Transit TGM (luminos / întunecat după telefon), din aplicație; „Detaliat” = Liberty
/// (OpenFreeMap), cu clădiri și locuri. Toate pe OpenStreetMap / OpenMapTiles, fără date Google.
enum MapStyleChoice: String, CaseIterable {
    case auto, simple, dark, detailed
    var title: String {
        switch self {
        case .auto: return "Automat"
        case .simple: return "Luminos"
        case .dark: return "Întunecat"
        case .detailed: return "Detaliat"
        }
    }
    func url(dark: Bool) -> URL {
        switch self {
        case .auto: return dark ? Config.styleTGMDark : Config.styleTGMLight
        case .simple: return Config.styleTGMLight
        case .dark: return Config.styleTGMDark
        case .detailed: return Config.styleDetailed
        }
    }
    /// Dacă stilul din aplicație nu se încarcă: Positron / Dark de pe rețea.
    func fallback(dark: Bool) -> URL { isDark(dark) ? Config.styleDark : Config.styleLight }
    func isDark(_ systemDark: Bool) -> Bool { self == .dark || (self == .auto && systemDark) }
}

/// Pagina „Hartă”: harta e fundalul permanent (ca la Uber); deasupra: setări + căutare, butoanele hărții
/// (straturi, 2D/3D, locația mea), jos cardul (autobuz / stație) și pastila cu autobuzele live.
struct MapScreen: View {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(EnergyStore.self) private var energy
    @Environment(LocationService.self) private var location
    @Environment(\.colorScheme) private var scheme
    @AppStorage("mapStyle") private var styleRaw = MapStyleChoice.auto.rawValue
    @AppStorage("showStops") private var showStops = true
    @AppStorage("showIdle") private var showIdle = false
    @AppStorage("diag") private var diag = false
    /// Harta imersivă (3D, experimental – Setări): idee separată de harta de zi cu zi (David, 12 dec).
    @AppStorage("immersiveMap") private var immersive = false
    @State private var is3D = false
    @State private var showLocationOff = false
    @State private var locateTick = 0
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var showStopList = false
    @State private var detent: PanelDetent = .small
    @State private var panelVisible: CGFloat = 0

    private var style: MapStyleChoice { MapStyleChoice(rawValue: styleRaw) ?? .auto }

    /// Ce arată panoul glisant: autobuzul selectat (stațiile lui următoare), altfel stația aleasă, altfel linia aleasă.
    private var panelKind: String? {
        if let v = app.selectedVehicleID { return "bus:" + v }
        if let s = app.selectedStop { return "stop:" + s.platform_id }
        if let r = app.lineFilter { return "line:" + r.route_id }
        return nil
    }

    var body: some View {
        @Bindable var app = app
        ZStack {
            TransitMapView(styleURL: style.url(dark: scheme == .dark), fallbackURL: style.fallback(dark: scheme == .dark),
                           darkMap: style.isDark(scheme == .dark),
                           showStops: showStops, showIdle: showIdle, is3D: immersive && is3D && energy.mode != .economy, locateTick: locateTick,
                           bottomInset: panelKind != nil ? panelVisible : 16, energy: energy.mode, immersive: immersive,
                           covered: (panelKind != nil && detent == .large) || showSearch || showSettings || showStopList)
                .id(immersive)                     // harta imersivă are alte straturi → harta se reface la schimbare
                .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                HStack(spacing: 8) {
                    // la 5 s verificăm dacă sursa a înghețat (pozițiile nu mai vin de > 45 s) – sursa datelor e mereu vizibilă
                    TimelineView(.periodic(from: .now, by: 5)) { ctx in
                        StatusPill(count: liveCount, error: live.error, stale: live.feedAge(now: ctx.date).flatMap { $0 > 45 ? $0 : nil },
                                   push: live.isPushLive, economy: energy.mode == .economy)
                    }
                    // accesibilitate (10 dec): stațiile din zona hărții ca listă – merge cu VoiceOver și când pinii sunt înghesuiți
                    Button { showStopList = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mappin.and.ellipse").font(.system(size: 12, weight: .semibold))
                            Text("Stații pe hartă").font(.onest(size: 12, .medium))
                        }
                        .foregroundStyle(Color.mapInk)
                        .padding(.horizontal, 10).frame(height: 27)
                        .background(Capsule().fill(Color.mapSurface).mapShadow())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Lista stațiilor și a autobuzelor din zona hărții")
                    Spacer()
                }
                    .padding(.top, 6)                    // 16 pt sub căutare, ca în design
                if diag { MapDiagView().frame(maxWidth: .infinity, alignment: .leading) }
                Spacer()
                // butoanele hărții: jos-dreapta, deasupra panoului (ascunse când panoul e tras sus)
                if !(panelKind != nil && detent == .large) {
                    HStack { Spacer(); mapButtons }
                        .padding(.bottom, panelKind != nil ? panelVisible + 2 : 6)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .animation(.spring(duration: 0.35), value: app.selectedVehicleID)

            // Stația (design 9 dec seara): o carte care urcă de deasupra barei de taburi – nu foaia glisantă.
            // Tăiată la marginea de jos a zonei hărții, deci apare de după bară, nu peste ea.
            ZStack(alignment: .bottom) {
                if app.selectedVehicleID == nil, let p = app.selectedStop {
                    StopCard(platform: p, onClose: { app.selectedStop = nil }, visibleHeight: $panelVisible)
                        .id(p.platform_id)
                        .padding(.horizontal, 16)
                        .padding(.bottom, StopCard.gapAboveTabBar)
                        .transition(.move(edge: .bottom))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .clipped()

            if let kind = panelKind, !kind.hasPrefix("stop:") {
                BottomPanel(detent: $detent, visibleHeight: $panelVisible,
                            smallHeight: kind.hasPrefix("bus:") ? 150 : 190) {
                    if let v = app.selectedVehicleID {
                        VehiclePanelContent(vehicleID: v, compact: detent == .small)
                            .id(v)
                    } else if let r = app.lineFilter {
                        LineView(route: r, direction: $app.lineDirection, embedded: true,
                                 onStop: { p in if let p { app.selectedStop = p } },
                                 onShowMap: nil, onClose: { app.select(line: nil) })
                            .id(r.route_id)
                    }
                }
                .transition(.move(edge: .bottom))
                .id(kind)
            }
        }
        .animation(.spring(duration: 0.35), value: panelKind)
        .onChange(of: panelKind) { _, _ in detent = .small }
        .sensoryFeedback(.selection, trigger: app.selectedVehicleID)
        .sensoryFeedback(.selection, trigger: app.selectedStop)
        .sheet(isPresented: $showSearch) { SearchSheet() }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .sheet(isPresented: $showStopList) { StopListSheet() }
        .alert("Locația e oprită", isPresented: $showLocationOff) {
            Button("Deschide Setările") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            Button("Nu acum", role: .cancel) {}
        } message: {
            Text("Ca să te vedem pe hartă lângă autobuze și stații, permite accesul la locație. Locația rămâne pe telefon.")
        }
        // minutele până la stația ta (autobuzul urmărit): reîncărcate la 12 s (24 s în Economie)
        .task(id: followKey) { await refreshFollowETA() }
    }

    private var followKey: String? {
        guard let fs = app.followStop, let v = app.selectedVehicleID else { return nil }
        return v + "|" + fs.platform.platform_id
    }

    private func refreshFollowETA() async {
        guard let fs = app.followStop, let v = app.selectedVehicleID else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(12 * energy.mode.refreshScale))
            if Task.isCancelled { break }
            let list = await StopArrivalsLoader.load(fs.platform, catalog: catalog, limit: 10)
            if let a = list.first(where: { $0.vehicle_id == v }), app.followStop?.platform == fs.platform {
                app.followStop?.arrival = a.arrival_at
                app.followStop?.source = a.source
            }
        }
    }

    // Setări + căutare (sus). Când e aleasă o linie, bara arată linia și un „x”.
    // Design (David, Figma 9 dec): sus meniul (cerc) + căutarea (capsulă), sub ele pastila „N autobuze live”;
    // jos-dreapta trei butoane rotunde: 3D, straturi, locația mea (plin, accent).
    private var topBar: some View {
        HStack(spacing: 16) {
            Button { showSettings = true } label: {
                Image(systemName: "line.3.horizontal").font(.onest(size: 20, .medium))
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(MapCircleStyle(size: 48))
            .accessibilityLabel("Meniu și setări")

            HStack(spacing: 8) {
                Button { if app.lineFilter != nil { app.selectedStop = nil; detent = .medium } else { showSearch = true } } label: {
                    HStack(spacing: 8) {
                        if let r = app.lineFilter {
                            RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color, size: .small)
                            Text("Linia \(r.short_name)").font(.onest(.body, .semibold)).foregroundStyle(Color.mapInk)
                        } else {
                            Image(systemName: "magnifyingglass").font(.onest(size: 16, .medium)).foregroundStyle(Color.mapPlaceholder)
                            Text("Caută o linie sau stație").font(.onest(size: 16)).foregroundStyle(Color.mapPlaceholder)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if app.lineFilter != nil {
                    Button { app.select(line: nil) } label: {
                        Image(systemName: "xmark.circle.fill").font(.onest(.title3)).foregroundStyle(Color.mapPlaceholder).frame(width: 36, height: 48)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Toate liniile")
                }
            }
            .padding(.leading, 14).padding(.trailing, app.lineFilter == nil ? 14 : 4)
            .background(Capsule().fill(Color.mapSurface).mapShadow())   // umbra doar pe capsulă, nu pe text
        }
    }

    // 3D (doar în harta imersivă), straturi, locația mea – cercuri separate, jos-dreapta (ca în design).
    private var mapButtons: some View {
        VStack(spacing: 16) {
            if immersive && energy.mode != .economy {     // 3D doar în harta imersivă; Economie: fără 3D
                Button { is3D.toggle() } label: {
                    Text(is3D ? "2D" : "3D").font(.onest(size: 17, .bold))
                        .frame(width: 54, height: 54)
                }
                .buttonStyle(MapCircleStyle(size: 54))
                .accessibilityLabel(is3D ? "Hartă 2D" : "Hartă 3D")
                .transition(.scale.combined(with: .opacity))
            }

            Menu {
                Picker("Stil hartă", selection: $styleRaw) {
                    ForEach(MapStyleChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Stații", isOn: $showStops)
                Toggle("Autobuze fără linie", isOn: $showIdle)
                Section(energy.lowPower ? "Consum (Low Power Mode: Economie)" : "Consum") {
                    Picker("Consum", selection: Binding(get: { energy.choice }, set: { energy.set($0) })) {
                        ForEach(EnergyMode.allCases) { m in Label(m.title, systemImage: m.icon).tag(m) }
                    }
                }
            } label: {
                Image(systemName: "square.3.layers.3d").font(.onest(size: 20, .medium))
                    .frame(width: 54, height: 54)
                    .foregroundStyle(Color.mapInk)
                    .background(Circle().fill(Color.mapSurface).mapShadow())
            }
            .accessibilityLabel("Straturi hartă")

            Button { if location.denied { showLocationOff = true } else { locateTick += 1 } } label: {
                Image(systemName: "scope").font(.onest(size: 22, .medium))
                    .frame(width: 54, height: 54)
            }
            .buttonStyle(MapCircleStyle(size: 54, fill: .mapAccent, ink: .white))
            .accessibilityLabel("Locația mea")
        }
    }


    private var liveCount: Int {
        guard let r = app.lineFilter else { return live.vehicles.values.filter { $0.route_id != nil }.count }
        let dir = app.currentPattern?.direction_id
        return live.vehicles.values.filter { $0.route_id == r.route_id && (dir == nil || $0.direction_id == dir) }.count
    }
}


struct StatusPill: View {
    let count: Int
    let error: String?
    /// Sursa nu a mai trimis poziții de atâtea secunde (nil = merge normal).
    let stale: TimeInterval?
    let push: Bool
    let economy: Bool
    var body: some View {
        HStack(spacing: 8) {
            if error != nil || stale != nil {
                Circle().fill(Color.orange).frame(width: 11, height: 11)
            } else {
                LiveDot()          // verde, pulsează – în orice mod de consum (design 9 dec)
            }
            Text(error ?? stale.map { Self.staleText($0) } ?? (count == 1 ? "1 autobuz live" : "\(count) autobuze live")).font(.onest(size: 12))
                .foregroundStyle(Color.mapInk)
        }
        .padding(.leading, 8).padding(.trailing, 8).frame(height: 27)
        .background(Capsule().fill(Color.mapSurface).mapShadow())   // umbra doar pe capsulă, nu pe text
    }

    /// „Poziții întârziate · 70 s” / „· 2 min”.
    static func staleText(_ age: TimeInterval) -> String {
        let s = Int(age.rounded())
        return "Poziții întârziate · " + (s < 120 ? "\(s) s" : "\(s / 60) min")
    }
}

/// Punctul „live”: #99C800, cu un inel care se extinde și dispare la 1,6 s. Animația o face Core Animation
/// (fără redesenarea hărții), deci costul e neglijabil și în Economie. Reduce Motion → punct fix.
private struct LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle().fill(Color.liveDot)
                    .scaleEffect(pulse ? 2.2 : 1)
                    .opacity(pulse ? 0 : 0.5)
            }
            Circle().fill(Color.liveDot)
        }
        .frame(width: 11, height: 11)
        .onAppear {
            // audit 9 dec: la revenirea pe hartă animația repornește (înainte rămânea oprită)
            pulse = false
            guard !reduceMotion else { return }
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true }
            }
        }
        .accessibilityHidden(true)
    }
}


/// Butonul rotund al hărții (design 9 dec): cerc alb (negru în dark mode), umbră discretă; apăsat → puțin mai mic.
struct MapCircleStyle: ButtonStyle {
    var size: CGFloat
    var fill: Color = .mapSurface
    var ink: Color = .mapInk
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .background(Circle().fill(fill).mapShadow())      // umbra doar pe cerc, nu pe iconiță / text
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Culorile exacte din designul Figma al hărții (David, 9 dec, nodul „iPhone 16 - 6”).
extension Color {
    static let mapAccent = Color(red: 0, green: 125 / 255, blue: 201 / 255)            // #007DC9 – „locația mea”
    static let liveDot = Color(red: 153 / 255, green: 200 / 255, blue: 0)              // #99C800 – punctul live
    static let mapInk = Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)          // #111111 – text, iconițe
    static let mapPlaceholder = Color(red: 76 / 255, green: 76 / 255, blue: 76 / 255)  // #4C4C4C – „Caută…”
    static let mapSurface = Color.white                                                 // #FFFFFF – cercuri, căutare, pastilă
}

extension View {
    /// Umbra din design: 0 0 4px rgba(0,0,0,0.25).
    func mapShadow() -> some View { shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 0) }
}

extension UIColor {
    convenience init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((n >> 16) & 0xFF) / 255, green: CGFloat((n >> 8) & 0xFF) / 255, blue: CGFloat(n & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((n >> 16) & 0xFF) / 255, green: Double((n >> 8) & 0xFF) / 255, blue: Double(n & 0xFF) / 255)
    }
}
