import SwiftUI
import MapLibre
import CoreLocation

/// Stilul hărții. Pentru utilizatori: mereu „Automat” – stilul propriu Transit TGM, luminos / întunecat după telefon
/// (13 dec: fără buton de straturi). Celelalte doar din opțiunile de testare: „Detaliat” = Liberty (OpenFreeMap), cu
/// clădiri și locuri. Toate pe OpenStreetMap / OpenMapTiles, fără date Google.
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

/// Pagina „Hartă”: harta e fundalul permanent (ca la Uber); deasupra doar căutarea, jos-dreapta „locația mea”, jos
/// cardul (autobuz / stație / linie). Simplificare 13 dec: fără meniu, fără buton de straturi, fără pastila
/// „N autobuze live” – pastila apare doar când e ceva de spus (poziții întârziate, fără conexiune, niciun autobuz).
struct MapScreen: View {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(EnergyStore.self) private var energy
    @Environment(LocationService.self) private var location
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    // opțiunile de testare („Despre” → apăsare lungă pe „Versiune”); chei noi, ca alegerile vechi să nu rămână active
    @AppStorage("devMapStyle") private var styleRaw = MapStyleChoice.auto.rawValue
    @AppStorage("devShowIdle") private var showIdle = false
    @AppStorage("diag") private var diag = false
    /// Harta imersivă (3D, experimental – opțiunile de testare): idee separată de harta de zi cu zi (David, 12 dec).
    @AppStorage("immersiveMap") private var immersive = false
    @State private var is3D = false
    @State private var showLocationOff = false
    @State private var locateTick = 0
    @State private var showSearch = false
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
                           showIdle: showIdle, is3D: immersive && is3D && energy.mode != .economy, locateTick: locateTick,
                           bottomInset: panelKind != nil ? panelVisible : 16, energy: energy.mode, immersive: immersive,
                           covered: (panelKind != nil && detent == .large) || showSearch || showStopList)
                .id(immersive)                     // harta imersivă are alte straturi → harta se reface la schimbare
                .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                // la 5 s verificăm dacă sursa a înghețat (pozițiile nu mai vin de > 45 s): pastila apare doar atunci
                // (sau fără conexiune / niciun autobuz) – când totul merge, autobuzele care se mișcă spun destul
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    let msg = StatusPill.message(error: live.error,
                                                 stale: live.feedAge(now: ctx.date).flatMap { $0 > 45 ? $0 : nil },
                                                 inService: liveCount, loaded: live.lastRefreshAt != nil,
                                                 lineFiltered: app.lineFilter != nil)
                    if msg != nil || assistive {
                        HStack(spacing: 8) {
                            if let msg { StatusPill(text: msg.text, warning: msg.warning) }
                            if assistive { stopListButton }
                            Spacer(minLength: 0)
                        }
                        .padding(.top, 6)                // 16 pt sub căutare, ca în design
                    }
                }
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

    /// VoiceOver / Switch Control: pinii și autobuzele de pe hartă nu sunt elemente accesibile → lista lor
    /// („Stații pe hartă”). Pentru restul, butonul ar fi doar încă un lucru pe hartă (13 dec).
    private var assistive: Bool { voiceOver || switchControl }

    // accesibilitate (10 dec): stațiile și autobuzele din zona hărții ca listă
    private var stopListButton: some View {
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
    }

    // Căutarea (sus, pe toată lățimea). Când e aleasă o linie, bara arată linia și un „x”.
    // Design (David, Figma 9 dec) simplificat 13 dec: fără meniul din stânga (setările au devenit „Despre”, pe
    // „Aproape”) și fără butonul de straturi; jos-dreapta rămâne „locația mea” (plin, accent).
    private var topBar: some View {
        HStack(spacing: 16) {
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

    // 3D (doar în harta imersivă, din opțiunile de testare) și locația mea – cercuri, jos-dreapta (ca în design).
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

            Button { if location.denied { showLocationOff = true } else { locateTick += 1 } } label: {
                Image(systemName: "scope").font(.onest(size: 22, .medium))
                    .frame(width: 54, height: 54)
            }
            .buttonStyle(MapCircleStyle(size: 54, fill: .mapAccent, ink: .white))
            .accessibilityLabel("Locația mea")
        }
    }


    /// Autobuzele în cursă (pe linia și sensul ales, dacă e o linie pe hartă) – doar pentru „niciun autobuz”.
    private var liveCount: Int {
        guard let r = app.lineFilter else { return live.vehicles.values.filter { $0.route_id != nil }.count }
        let dir = app.currentPattern?.direction_id
        return live.vehicles.values.filter { $0.route_id == r.route_id && (dir == nil || $0.direction_id == dir) }.count
    }
}


/// Pastila de sub căutare – doar când e ceva de spus (13 dec): punct portocaliu = problemă cu datele, gri = informație.
struct StatusPill: View {
    let text: String
    let warning: Bool
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(warning ? Color.orange : Color.mapPlaceholder.opacity(0.5)).frame(width: 11, height: 11)
                .accessibilityHidden(true)
            Text(text).font(.onest(size: 12))
                .foregroundStyle(Color.mapInk)
        }
        .padding(.leading, 8).padding(.trailing, 8).frame(height: 27)
        .background(Capsule().fill(Color.mapSurface).mapShadow())   // umbra doar pe capsulă, nu pe text
        .accessibilityElement(children: .combine)
    }

    /// Ce spune pastila, în ordinea importanței; nil = totul merge (nu arătăm nimic).
    /// - fără conexiune / serverul nu răspunde;
    /// - pozițiile au înghețat (> 45 s; măsurat 9 dec: ~17 înghețări pe zi, pe la :20 și :50);
    /// - niciun autobuz în cursă (noaptea, sau pe sensul liniei alese) – altfel o hartă goală pare stricată.
    static func message(error: String?, stale: TimeInterval?, inService: Int, loaded: Bool,
                        lineFiltered: Bool) -> (text: String, warning: Bool)? {
        if let error { return (error, true) }
        if let stale { return (staleText(stale), true) }
        if loaded && inService == 0 {
            return (lineFiltered ? "Niciun autobuz live pe acest sens acum" : "Niciun autobuz în circulație acum", false)
        }
        return nil
    }

    /// „Poziții întârziate · 70 s” / „· 2 min”.
    static func staleText(_ age: TimeInterval) -> String {
        let s = Int(age.rounded())
        return "Poziții întârziate · " + (s < 120 ? "\(s) s" : "\(s / 60) min")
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
    static let liveDot = Color(red: 153 / 255, green: 200 / 255, blue: 0)              // #99C800 – punctul live (design 9 dec; pastila „live” a ieșit 13 dec)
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
