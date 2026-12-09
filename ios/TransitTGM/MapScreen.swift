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
    @Environment(\.colorScheme) private var scheme
    @AppStorage("mapStyle") private var styleRaw = MapStyleChoice.auto.rawValue
    @AppStorage("showStops") private var showStops = true
    @AppStorage("showIdle") private var showIdle = false
    @State private var is3D = false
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
                           showStops: showStops, showIdle: showIdle, is3D: is3D && energy.mode != .economy, locateTick: locateTick,
                           bottomInset: panelKind != nil ? panelVisible : 16, energy: energy.mode)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                HStack(spacing: 8) {
                    StatusPill(count: liveCount, error: live.error, push: live.isPushLive, economy: energy.mode == .economy)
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
                    .accessibilityLabel("Lista stațiilor din zona hărții")
                    Spacer()
                }
                    .padding(.top, 6)                    // 16 pt sub căutare, ca în design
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

            if let kind = panelKind {
                BottomPanel(detent: $detent, visibleHeight: $panelVisible,
                            smallHeight: kind.hasPrefix("stop:") ? 240 : kind.hasPrefix("bus:") ? 150 : 190) {
                    if let v = app.selectedVehicleID {
                        VehiclePanelContent(vehicleID: v, compact: detent == .small)
                            .id(v)
                    } else if let p = app.selectedStop {
                        StopPanelContent(platform: p, compact: detent == .small) { app.selectedStop = nil }
                            .id(p.platform_id)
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

    // 3D, straturi, locația mea – cercuri separate, jos-dreapta (ca în design).
    private var mapButtons: some View {
        VStack(spacing: 16) {
            if energy.mode != .economy {                  // Economie: fără 3D (butonul nu apare)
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

            Button { locateTick += 1 } label: {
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


private struct StatusPill: View {
    let count: Int
    let error: String?
    let push: Bool
    let economy: Bool
    var body: some View {
        HStack(spacing: 8) {
            if error != nil {
                Circle().fill(Color.orange).frame(width: 11, height: 11)
            } else {
                LiveDot()          // verde, pulsează – în orice mod de consum (design 9 dec)
            }
            Text(error ?? (count == 1 ? "1 autobuz live" : "\(count) autobuze live")).font(.onest(size: 12))
                .foregroundStyle(Color.mapInk)
        }
        .padding(.leading, 8).padding(.trailing, 8).frame(height: 27)
        .background(Capsule().fill(Color.mapSurface).mapShadow())   // umbra doar pe capsulă, nu pe text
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


// MARK: - Harta (MapLibre Native)
// Principii Uber/Bolt/Gojek (vezi claude/transit-tgm-ios-principii.md):
// - autobuzele fac parte din hartă (strat de simboluri) → se desenează în același cadru cu harta, nu sar la pan/zoom;
// - autobuzul văzut de sus, rotit după direcția de mers; eticheta liniei rămâne dreaptă;
// - calcul o dată pe secundă (MotionEngine.tick), la fiecare cadru doar interpolare, doar pentru autobuzele din ecran;
// - un singur „proprietar” al camerei (liber / urmărește autobuzul / locația mea) + padding de la panoul de jos;
// - energie: oprit în fundal, mai puține cadre la zoom mic / Low Power / căldură, nimic redesenat dacă nu se mișcă.

/// Autobuzul văzut de sus (botul în sus = nord), desenat o dată pe culoare.
enum BusSprite {
    static func name(_ hex: String) -> String { "bus-" + hex.replacingOccurrences(of: "#", with: "").uppercased() }
    static func badgeName(_ label: String, _ hex: String) -> String { "badge-\(label)-" + hex.replacingOccurrences(of: "#", with: "") }

    /// Insigna cu numărul liniei (culoarea liniei, contur alb), ca pe web și în listele aplicației.
    static func badge(_ label: String, color: UIColor, text: UIColor) -> UIImage {
        let font = UIFont.onest(12, .heavy)
        let w = max(22, (label as NSString).size(withAttributes: [.font: font]).width + 10)
        let size = CGSize(width: w + 3, height: 19)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let r = CGRect(x: 1.5, y: 1.5, width: w, height: 16)
            let p = UIBezierPath(roundedRect: r, cornerRadius: 5)
            color.setFill(); p.fill()
            UIColor.white.setStroke(); p.lineWidth = 1.5; p.stroke()
            let s = (label as NSString).size(withAttributes: [.font: font])
            (label as NSString).draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2),
                                     withAttributes: [.font: font, .foregroundColor: text])
        }
    }
    /// Macheta: autobuzul văzut de sus, cu lumină și umbră (pseudo-3D), botul în sus = nord. Caroseria în culoarea
    /// liniei (cu reflexie pe mijloc – acoperiș rotunjit), parbriz, oglinzi, aparatele de aer condiționat pe acoperiș,
    /// contur alb (se vede și pe traseul de aceeași culoare, și pe harta întunecată). Desenată o dată pe culoare,
    /// la rezoluția ecranului; pe hartă doar se rotește și se mută (8 dec, prototip verificat în imagini).
    static let spriteSize = CGSize(width: 30, height: 58)
    static func image(color c: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: spriteSize).image { ctx in
            let cg = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()
            let body = CGRect(x: 7, y: 4, width: 16, height: 50)
            let bodyPath = UIBezierPath(roundedRect: body, cornerRadius: 4.5)

            // umbra + conturul alb (silueta puțin mai mare), o singură umbră pentru tot
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1.3), blur: 4.5, color: UIColor.black.withAlphaComponent(0.42).cgColor)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: body.insetBy(dx: -1.2, dy: -1.2), cornerRadius: 5.7).fill()
            cg.restoreGState()

            // oglinzile (în față, ies din caroserie)
            for x in [4.4, 22.6] as [CGFloat] {
                let m = UIBezierPath(roundedRect: CGRect(x: x, y: 8.2, width: 3, height: 4.2), cornerRadius: 1.2)
                mix(c, .black, 0.4).setFill(); m.fill()
                UIColor.white.setStroke(); m.lineWidth = 0.8; m.stroke()
            }

            // caroseria: întunecată la margini, luminoasă pe mijloc
            cg.saveGState()
            bodyPath.addClip()
            let shade = [mix(c, .black, 0.28), c, mix(c, .white, 0.14), c, mix(c, .black, 0.28)].map(\.cgColor) as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: shade, locations: [0, 0.2, 0.5, 0.8, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: body.minX, y: 0), end: CGPoint(x: body.maxX, y: 0), options: [])
            }
            let glow = [UIColor.white.withAlphaComponent(0.25).cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: glow, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.minY + 8), options: [])
            }
            cg.restoreGState()

            // parbriz (sticlă închisă, cu o reflexie)
            let ws = CGRect(x: 8.7, y: 5.4, width: 12.6, height: 5.6)
            cg.saveGState()
            UIBezierPath(roundedRect: ws, cornerRadius: 2.4).addClip()
            let glass = [UIColor(hex: "#0B1118")!.cgColor, UIColor(hex: "#34404F")!.cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: glass, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: 0, y: ws.minY), end: CGPoint(x: 0, y: ws.maxY), options: [])
            }
            cg.restoreGState()
            let hl = UIBezierPath(); hl.move(to: CGPoint(x: 10.2, y: 7.0)); hl.addLine(to: CGPoint(x: 13.4, y: 6.2))
            UIColor.white.withAlphaComponent(0.45).setStroke(); hl.lineWidth = 0.6; hl.stroke()

            // aerul condiționat pe acoperiș (două aparate, cu grile)
            for (y, h) in [(17.0, 10.0), (33.0, 7.5)] as [(CGFloat, CGFloat)] {
                let r = CGRect(x: 10, y: y, width: 10, height: h)
                let unit = UIBezierPath(roundedRect: r, cornerRadius: 1.8)
                cg.saveGState()
                unit.addClip()
                let metal = [UIColor(hex: "#CDD4DB")!.cgColor, UIColor(hex: "#F3F5F7")!.cgColor, UIColor(hex: "#CDD4DB")!.cgColor] as CFArray
                if let g = CGGradient(colorsSpace: cs, colors: metal, locations: [0, 0.5, 1]) {
                    cg.drawLinearGradient(g, start: CGPoint(x: r.minX, y: 0), end: CGPoint(x: r.maxX, y: 0), options: [])
                }
                cg.restoreGState()
                UIColor.black.withAlphaComponent(0.18).setStroke(); unit.lineWidth = 0.5; unit.stroke()
                let grill = UIBezierPath()
                for i in 1...3 { let yy = y + h * CGFloat(i) / 4; grill.move(to: CGPoint(x: 11.5, y: yy)); grill.addLine(to: CGPoint(x: 18.5, y: yy)) }
                UIColor.black.withAlphaComponent(0.14).setStroke(); grill.lineWidth = 0.45; grill.stroke()
            }
            // trapa și luneta
            UIColor.black.withAlphaComponent(0.18).setFill()
            UIBezierPath(roundedRect: CGRect(x: 12.5, y: 44.5, width: 5, height: 3.4), cornerRadius: 1).fill()
            UIColor(hex: "#141A22")!.setFill()
            UIBezierPath(roundedRect: CGRect(x: 9.6, y: 50.4, width: 10.8, height: 2.3), cornerRadius: 1).fill()
        }
    }

    /// Bula cu minutele până la stația ta (ca la Uber): „3 min”, „acum”, „în stație”, „14:05”. Neagră pe harta
    /// deschisă, albă pe cea întunecată; punct verde = după GPS (sursa e mereu vizibilă).
    static func etaName(_ big: String, _ small: String?, live: Bool, dark: Bool) -> String {
        "eta-\(big)-\(small ?? "")-\(live ? 1 : 0)\(dark ? 1 : 0)"
    }
    static func eta(_ big: String, _ small: String?, live: Bool, dark: Bool) -> UIImage {
        let bg = dark ? UIColor.white : UIColor(hex: "#111827")!
        let fg = dark ? UIColor(hex: "#111827")! : UIColor.white
        let fBig = UIFont.onest(15, .heavy), fSmall = UIFont.onest(11, .semibold)
        let sBig = (big as NSString).size(withAttributes: [.font: fBig])
        let sSmall = small.map { ($0 as NSString).size(withAttributes: [.font: fSmall]) } ?? .zero
        let dot: CGFloat = live ? 11 : 0
        let w = ceil(12 + dot + sBig.width + (small == nil ? 0 : 3 + sSmall.width) + 12)
        let pill = CGRect(x: 4, y: 3, width: w, height: 28)
        return UIGraphicsImageRenderer(size: CGSize(width: w + 8, height: 41)).image { ctx in
            let cg = ctx.cgContext
            let shape = UIBezierPath(roundedRect: pill, cornerRadius: 14)
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: pill.midX - 6, y: pill.maxY - 1))
            tip.addLine(to: CGPoint(x: pill.midX, y: pill.maxY + 7))
            tip.addLine(to: CGPoint(x: pill.midX + 6, y: pill.maxY - 1))
            tip.close()
            shape.append(tip)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            bg.setFill(); shape.fill()
            cg.restoreGState()
            var x = pill.minX + 12
            if live {
                UIColor.systemGreen.setFill()
                UIBezierPath(ovalIn: CGRect(x: x, y: pill.midY - 3.5, width: 7, height: 7)).fill()
                x += dot
            }
            (big as NSString).draw(at: CGPoint(x: x, y: pill.midY - sBig.height / 2), withAttributes: [.font: fBig, .foregroundColor: fg])
            if let small {
                (small as NSString).draw(at: CGPoint(x: x + sBig.width + 3, y: pill.midY - sSmall.height / 2 + 1.5),
                                         withAttributes: [.font: fSmall, .foregroundColor: fg])
            }
        }
    }

    // MARK: Stațiile (ca în aplicația TfL din Londra): ținte mari, ușor de apăsat
    private static func busGlyph(_ size: CGFloat, _ color: UIColor) -> UIImage? {
        UIImage(systemName: "bus.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
    /// Stația pe hartă (10 dec, după „greu de văzut”): disc PLIN cu contrast mare – negru cu autobuz alb pe harta
    /// deschisă, alb cu autobuz negru pe cea întunecată –, inel alb/negru în jur și umbră; 36 pt la zoom mare.
    static func stopPin(dark: Bool) -> UIImage {
        let fill = dark ? UIColor.white : UIColor(hex: "#111111")!
        let ring = dark ? UIColor(hex: "#111111")! : UIColor.white
        return UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { ctx in
            let cg = ctx.cgContext
            let r = CGRect(x: 3, y: 3, width: 30, height: 30)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            ring.setFill(); UIBezierPath(ovalIn: r).fill()
            cg.restoreGState()
            fill.setFill(); UIBezierPath(ovalIn: r.insetBy(dx: 2.5, dy: 2.5)).fill()
            if let g = busGlyph(13, ring) { g.draw(in: CGRect(x: 18 - g.size.width / 2, y: 18 - g.size.height / 2, width: g.size.width, height: g.size.height)) }
        }
    }
    /// Stația aleasă: pin înalt (capsulă cu autobuzul sus și un punct jos), ancorat jos – ca în Londra; 44 × 64 pt.
    static func stopPinSelected(dark: Bool) -> UIImage {
        let ink = dark ? UIColor.white : UIColor(hex: "#111111")!
        let fill = dark ? UIColor(hex: "#26282B")! : UIColor.white
        return UIGraphicsImageRenderer(size: CGSize(width: 44, height: 64)).image { ctx in
            let cg = ctx.cgContext
            let cap = CGRect(x: 6, y: 3, width: 32, height: 54)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.4).cgColor)
            fill.setFill(); UIBezierPath(roundedRect: cap, cornerRadius: 16).fill()
            cg.restoreGState()
            ink.setStroke(); let o = UIBezierPath(roundedRect: cap.insetBy(dx: 1.25, dy: 1.25), cornerRadius: 15); o.lineWidth = 2.5; o.stroke()
            if let g = busGlyph(15, UIColor(Color.mapAccent)) { g.draw(in: CGRect(x: 22 - g.size.width / 2, y: 19 - g.size.height / 2, width: g.size.width, height: g.size.height)) }
            ink.setFill(); UIBezierPath(ovalIn: CGRect(x: 17, y: 37, width: 10, height: 10)).fill()
        }
    }
    /// Bula mică deasupra autobuzului ales: „actualizat acum 8 s” (cât de proaspătă e poziția).
    static func bubble(_ text: String, dark: Bool) -> UIImage {
        let bg = dark ? UIColor.white : UIColor(hex: "#111111")!
        let fg = dark ? UIColor(hex: "#111111")! : UIColor.white
        let f = UIFont.onest(12, .medium)
        let sz = (text as NSString).size(withAttributes: [.font: f])
        let pill = CGRect(x: 3, y: 2, width: ceil(sz.width) + 20, height: 24)
        return UIGraphicsImageRenderer(size: CGSize(width: pill.width + 6, height: 34)).image { ctx in
            let shape = UIBezierPath(roundedRect: pill, cornerRadius: 12)
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: pill.midX - 5, y: pill.maxY - 1)); tip.addLine(to: CGPoint(x: pill.midX, y: pill.maxY + 6))
            tip.addLine(to: CGPoint(x: pill.midX + 5, y: pill.maxY - 1)); tip.close()
            shape.append(tip)
            ctx.cgContext.saveGState()
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            bg.setFill(); shape.fill()
            ctx.cgContext.restoreGState()
            (text as NSString).draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - sz.height / 2), withAttributes: [.font: f, .foregroundColor: fg])
        }
    }

    // MARK: Macheta 3D (doar în modul 3D, de aproape): conturul autobuzului la poziția și direcția lui
    /// Un dreptunghi cu colțurile din față teșite, în metri (lungime × lățime), centrat la `offset` m în față.
    static func footprint(_ c: CLLocationCoordinate2D, bearing: Double, length: Double, width: Double,
                          chamfer: Double, offset: Double = 0) -> [CLLocationCoordinate2D] {
        let b = bearing * .pi / 180, cb = cos(b), sb = sin(b)
        let hl = length / 2, hw = width / 2
        let local: [(Double, Double)] = [(-hw, -hl), (hw, -hl), (hw, hl - chamfer), (hw - chamfer, hl),
                                         (-hw + chamfer, hl), (-hw, hl - chamfer), (-hw, -hl)]
        let mLat = 111_320.0, mLon = 111_320.0 * cos(c.latitude * .pi / 180)
        return local.map { x, y0 in
            let y = y0 + offset
            let east = x * cb + y * sb, north = -x * sb + y * cb
            return CLLocationCoordinate2D(latitude: c.latitude + north / mLat, longitude: c.longitude + east / mLon)
        }
    }

    private static func mix(_ a: UIColor, _ b: UIColor, _ k: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1); b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * k, green: g1 + (g2 - g1) * k, blue: b1 + (b2 - b1) * k, alpha: 1)
    }
}

struct TransitMapView: UIViewRepresentable {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    let styleURL: URL
    let fallbackURL: URL
    let darkMap: Bool
    let showStops: Bool
    let showIdle: Bool
    let is3D: Bool
    let locateTick: Int
    let bottomInset: CGFloat
    let energy: EnergyMode

    func makeCoordinator() -> Coordinator { Coordinator(live: live, app: app) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: styleURL)
        map.setCenter(CLLocationCoordinate2D(latitude: Config.center.lat, longitude: Config.center.lon), zoomLevel: 13, animated: false)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.attributionButtonPosition = .bottomLeft
        map.compassView.compassVisibility = .hidden   // fără busolă (David, 9 dec): „locația mea” readuce nordul
        map.showsUserLocation = false            // locația doar la cerere (buton) – economie de baterie
        map.preferredFramesPerSecond = energy == .fluid ? .maximum : .lowPower   // 30 fps (Fluid: cât poate ecranul)
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.darkMap = darkMap
        c.showIdle = showIdle
        c.fallbackURL = fallbackURL
        c.energy = energy
        c.setActive(app.tab == .map)
        let wanted = c.failedStyles.contains(styleURL) ? fallbackURL : styleURL
        if map.styleURL != wanted { map.styleURL = wanted }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.locateMe() }
        c.setStops(showStops && app.lineFilter == nil ? catalog.platforms : [])
        c.set3D(is3D)
        c.setLine(app.lineFilter, pattern: app.currentPattern, platforms: catalog.platforms, shapes: live.shapes)
        c.focusStop(app.selectedStop)
        c.showSelectedStop(app.selectedStop)
        c.cameraFollow(app.following ? app.selectedVehicleID : nil)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let live: LiveStore
        let app: AppState
        var lastLocateTick = 0
        var darkMap = false
        var showIdle = false
        var fallbackURL: URL?
        /// Stilurile care nu s-au încărcat (ex. stilul din aplicație) → folosim rezerva.
        var failedStyles = Set<URL>()
        var energy: EnergyMode = .normal {
            didSet {
                guard energy != oldValue else { return }
                updateFrameRate()
                map?.preferredFramesPerSecond = energy == .fluid ? .maximum : .lowPower
            }
        }
        private var active = false
        private var gpsOff: DispatchWorkItem?
        private weak var map: MLNMapView?
        private var source: MLNShapeSource?
        private var link: CADisplayLink?
        private var ticker: Timer?
        private var images = Set<String>()
        private var shownBearing: [String: Double] = [:]
        private var lastFrame: CFTimeInterval = 0
        private var lastCount = -1
        private var redrawUntil: CFTimeInterval = 0
        private var stops: [Platform] = []
        private var stopsKey = ""
        private var threeD = false
        private var lineKey: String?
        private var lineStops: [Platform] = []
        private var focusedStop: String?
        /// Cine controlează camera acum (un singur proprietar, ca la Uber).
        private enum CameraOwner: Equatable { case user, follow(String), myLocation }
        private var camera: CameraOwner = .user
        // Urmărirea până la stația ta: ce e desenat acum + când am încadrat ultima dată
        private var followDrawn: String?
        private var followStopAlong: (key: String, along: Double?)?
        private var followRouteKey: String?
        private var lastFit: CFTimeInterval = 0

        init(live: LiveStore, app: AppState) { self.live = live; self.app = app }
        deinit { link?.invalidate(); ticker?.invalidate(); NotificationCenter.default.removeObserver(self) }

        func attach(_ map: MLNMapView) {
            self.map = map
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)
            // Low Power Mode / căldura: le urmărește EnergyStore și coboară modul (vine aici prin `energy`)
        }

        /// Stilul nu s-a putut încărca (ex. fără internet la prima pornire sau stil invalid): trecem pe rezervă.
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            guard let url = mapView.styleURL, url != fallbackURL, let fb = fallbackURL else { return }
            failedStyles.insert(url)
            mapView.styleURL = fb
        }

        // MARK: Stil + straturi (refăcute la fiecare schimbare de stil)
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            for layer in style.layers where layer.identifier.contains("poi") { layer.isVisible = false }  // hartă liniștită
            images.removeAll()
            let zoom = { (stops: [Double: Double]) in
                NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", stops)
            }

            // Traseul liniei alese (sub tot)
            let routeSrc = MLNShapeSource(identifier: "route", shape: nil, options: nil)
            style.addSource(routeSrc)
            let casing = MLNLineStyleLayer(identifier: "route-casing", source: routeSrc)
            casing.lineColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            casing.lineWidth = zoom([11: 5, 16: 10])
            casing.lineJoin = NSExpression(forConstantValue: "round"); casing.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(casing)
            let line = MLNLineStyleLayer(identifier: "route-line", source: routeSrc)
            line.lineColor = NSExpression(format: "CAST(color, 'UIColor')")
            line.lineWidth = zoom([11: 3, 16: 6])
            line.lineJoin = NSExpression(forConstantValue: "round"); line.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(line)

            // Stațiile sensului ales: puncte pe traseu (capetele mai mari), cu nume
            let lsSrc = MLNShapeSource(identifier: "line-stops", shape: nil, options: nil)
            style.addSource(lsSrc)
            // (straturile stațiilor liniei vin deasupra autobuzelor, mai jos)

            // Stațiile (de aproape) – straturile lor vin DEASUPRA autobuzelor, mai jos
            let stopSrc = MLNShapeSource(identifier: "stops", shape: nil, options: nil)
            style.addSource(stopSrc)
            // Urmărirea până la stația ta (ca la Uber): tot traseul autobuzului, estompat; bucata rămasă până la
            // stația ta, plină, cu contur; stația ta ca punct mare. Bula cu minutele vine deasupra autobuzelor.
            let followRoute = MLNShapeSource(identifier: "follow-route", shape: nil, options: nil)
            style.addSource(followRoute)
            let fr = MLNLineStyleLayer(identifier: "follow-route", source: followRoute)
            fr.lineColor = NSExpression(format: "CAST(color, 'UIColor')")
            fr.lineOpacity = NSExpression(forConstantValue: 0.3)
            fr.lineWidth = zoom([11: 3, 16: 6])
            fr.lineJoin = NSExpression(forConstantValue: "round"); fr.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(fr)
            let aheadSrc = MLNShapeSource(identifier: "follow-ahead", shape: nil, options: nil)
            style.addSource(aheadSrc)
            let ac = MLNLineStyleLayer(identifier: "follow-ahead-casing", source: aheadSrc)
            ac.lineColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            ac.lineWidth = zoom([11: 7, 16: 13])
            ac.lineJoin = NSExpression(forConstantValue: "round"); ac.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(ac)
            let al = MLNLineStyleLayer(identifier: "follow-ahead", source: aheadSrc)
            al.lineColor = NSExpression(format: "CAST(color, 'UIColor')")
            al.lineWidth = zoom([11: 4, 16: 8])
            al.lineJoin = NSExpression(forConstantValue: "round"); al.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(al)
            let fStop = MLNShapeSource(identifier: "follow-stop", shape: nil, options: nil)
            style.addSource(fStop)
            let fd = MLNCircleStyleLayer(identifier: "follow-stop-dot", source: fStop)
            fd.circleRadius = zoom([11: 6, 16: 9])
            fd.circleColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.12, alpha: 1) : UIColor.white)
            fd.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
            fd.circleStrokeWidth = zoom([11: 3, 16: 4])
            fd.circlePitchAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(fd)

            // Macheta 3D a autobuzelor (doar în modul 3D, de aproape): caroseria în culoarea liniei, o bandă de
            // geamuri închise, acoperișul și aparatele de aer condiționat. Lumina hărții umbrește singură pereții.
            let b3 = MLNShapeSource(identifier: "bus3d", shape: nil, options: nil)
            style.addSource(b3)
            for part in ["body", "glass", "roof", "ac"] {
                let l = MLNFillExtrusionStyleLayer(identifier: "bus3d-" + part, source: b3)
                l.predicate = NSPredicate(format: "part == %@", part)
                switch part {
                case "glass": l.fillExtrusionColor = NSExpression(forConstantValue: darkMap ? UIColor(hex: "#0A0E13")! : UIColor(hex: "#1B232C")!)
                case "ac": l.fillExtrusionColor = NSExpression(forConstantValue: UIColor(hex: "#E6E9ED")!)
                default: l.fillExtrusionColor = NSExpression(format: "CAST(color, 'UIColor')")
                }
                l.fillExtrusionBase = NSExpression(forKeyPath: "base")
                l.fillExtrusionHeight = NSExpression(forKeyPath: "top")
                style.addLayer(l)
            }

            // Autobuzele
            let src = MLNShapeSource(identifier: "buses", shape: nil, options: nil)
            style.addSource(src)
            source = src
            let halo = MLNCircleStyleLayer(identifier: "bus-sel", source: src)
            halo.predicate = NSPredicate(format: "sel == YES")
            halo.circleColor = NSExpression(format: "CAST(color, 'UIColor')")
            halo.circleOpacity = NSExpression(forConstantValue: 0.22)
            halo.circleRadius = zoom([11: 14, 15: 22, 18: 30])
            halo.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
            halo.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
            halo.circlePitchAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(halo)
            let icon = MLNSymbolStyleLayer(identifier: "bus-icon", source: src)
            icon.iconImageName = NSExpression(forKeyPath: "icon")
            icon.iconRotation = NSExpression(forKeyPath: "bearing")
            icon.iconRotationAlignment = NSExpression(forConstantValue: "map")
            icon.iconPitchAlignment = NSExpression(forConstantValue: "map")
            icon.iconScale = zoom([11: 0.42, 14: 0.62, 16: 0.82, 18: 1.15])   // macheta are 30×58 pt
            icon.iconOpacity = NSExpression(forKeyPath: "opacity")
            icon.iconAllowsOverlap = NSExpression(forConstantValue: true)
            icon.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            style.addLayer(icon)
            // Stațiile DEASUPRA machetelor (10 dec): un autobuz oprit în stație nu mai acoperă stația, iar pinul se vede
            // și se apasă ușor. Pin plin cu contrast mare, vizibil de la zoom 13 (mic) până la 36 pt de aproape.
            style.setImage(BusSprite.stopPin(dark: darkMap), forName: "stop-pin")
            style.setImage(BusSprite.stopPinSelected(dark: darkMap), forName: "stop-pin-selected")
            let dot = MLNSymbolStyleLayer(identifier: "stop-pin", source: stopSrc)
            dot.iconImageName = NSExpression(forConstantValue: "stop-pin")
            dot.iconScale = zoom([13: 0.36, 14: 0.5, 15.5: 0.75, 17: 0.95, 19: 1.1])
            dot.iconAllowsOverlap = NSExpression(forConstantValue: true)
            dot.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            dot.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
            dot.minimumZoomLevel = 13
            style.addLayer(dot)
            let stopName = MLNSymbolStyleLayer(identifier: "stop-name", source: stopSrc)
            stopName.text = NSExpression(forKeyPath: "name")
            stopName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            stopName.textFontSize = zoom([15.5: 11.5, 18: 13.5])
            stopName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.6)))
            stopName.textAnchor = NSExpression(forConstantValue: "top")
            stopName.textColor = NSExpression(forConstantValue: darkMap ? UIColor.white : UIColor(hex: "#111111")!)
            stopName.textHaloColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            stopName.textHaloWidth = NSExpression(forConstantValue: 2)
            stopName.minimumZoomLevel = 15.5
            style.addLayer(stopName)
            // Stațiile liniei alese, tot deasupra autobuzelor
            for (id, end) in [("line-stop-dot", false), ("line-stop-end", true)] {    // capetele de linie: puncte mai mari
                let d = MLNCircleStyleLayer(identifier: id, source: lsSrc)
                d.predicate = NSPredicate(format: end ? "end == YES" : "end == NO")
                d.circleRadius = end ? zoom([11: 6, 16: 10]) : zoom([11: 4, 16: 7.5])     // mai mari: ușor de apăsat
                d.circleColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.12, alpha: 1) : UIColor.white)
                d.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
                d.circleStrokeWidth = zoom([11: 2, 16: 3])
                d.circlePitchAlignment = NSExpression(forConstantValue: "map")
                style.addLayer(d)
            }
            let lsName = MLNSymbolStyleLayer(identifier: "line-stop-name", source: lsSrc)
            lsName.text = NSExpression(forKeyPath: "name")
            lsName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            lsName.textFontSize = zoom([14: 11, 17: 13])
            lsName.textAnchor = NSExpression(forConstantValue: "left")
            lsName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0.9, dy: 0)))
            lsName.textColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.9, alpha: 1) : UIColor(white: 0.2, alpha: 1))
            lsName.textHaloColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            lsName.textHaloWidth = NSExpression(forConstantValue: 1.5)
            lsName.minimumZoomLevel = 14
            style.addLayer(lsName)
            // Numărul liniei: insignă desenată o dată ca imagine (nu text) – textul se re-așează la fiecare
            // mutare și costă mult procesor; o imagine doar se mută.
            let badge = MLNSymbolStyleLayer(identifier: "bus-badge", source: src)
            badge.iconImageName = NSExpression(forKeyPath: "badge")
            badge.iconAnchor = NSExpression(forConstantValue: "bottom")
            badge.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -16)))
            badge.iconScale = zoom([13: 0.8, 16: 1.0, 18: 1.15])
            badge.iconOpacity = NSExpression(forKeyPath: "opacity")
            badge.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
            badge.iconAllowsOverlap = NSExpression(forConstantValue: true)
            badge.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            badge.minimumZoomLevel = 13          // de departe doar autobuzele, fără zeci de insigne
            style.addLayer(badge)
            let upd = MLNSymbolStyleLayer(identifier: "bus-updated", source: src)
            upd.iconImageName = NSExpression(forKeyPath: "upd")
            upd.iconAnchor = NSExpression(forConstantValue: "bottom")
            upd.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -40)))
            upd.iconAllowsOverlap = NSExpression(forConstantValue: true)
            upd.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            upd.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
            upd.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
            style.addLayer(upd)
            let selSrc = MLNShapeSource(identifier: "sel-stop", shape: nil, options: nil)
            style.addSource(selSrc)
            let selPin = MLNSymbolStyleLayer(identifier: "sel-stop-pin", source: selSrc)
            selPin.iconImageName = NSExpression(forConstantValue: "stop-pin-selected")
            selPin.iconAnchor = NSExpression(forConstantValue: "bottom")
            selPin.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 4)))
            selPin.iconAllowsOverlap = NSExpression(forConstantValue: true)
            selPin.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            selPin.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
            style.addLayer(selPin)
            let eta = MLNSymbolStyleLayer(identifier: "follow-eta", source: fStop)
            eta.iconImageName = NSExpression(forKeyPath: "eta")
            eta.iconAnchor = NSExpression(forConstantValue: "bottom")
            eta.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -9)))
            eta.iconAllowsOverlap = NSExpression(forConstantValue: true)
            eta.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            eta.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
            eta.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
            style.addLayer(eta)

            // după schimbarea stilului: refacem datele straturilor
            stopsKey = ""; setStops(stops)
            lineKey = "#"; setLine(app.lineFilter, pattern: app.currentPattern, platforms: linePlatforms, shapes: live.shapes, refit: false)
            if threeD { threeD = false; set3D(true) }
            followDrawn = nil; followRouteKey = nil
            let shownStop = selStop; selStop = nil; showSelectedStop(shownStop)
            startLoops()
        }

        // MARK: Straturi la cerere
        func setStops(_ p: [Platform]) {
            stops = p
            let key = "\(p.count)"
            guard key != stopsKey, let src = map?.style?.source(withIdentifier: "stops") as? MLNShapeSource else { return }
            stopsKey = key
            src.shape = MLNShapeCollectionFeature(shapes: p.map { s in
                let f = MLNPointFeature(); f.coordinate = .init(latitude: s.lat, longitude: s.lon)
                f.attributes = ["id": s.platform_id, "name": s.name]; return f
            })
        }

        /// Linia aleasă: DOAR sensul ales – traseul (varianta aliniată la stradă, dacă o avem), stațiile ca puncte,
        /// harta încadrată pe traseu. Autobuzele se filtrează în `frame` după linie + sens.
        func setLine(_ r: RouteInfo?, pattern: RoutePattern?, platforms: [Platform], shapes: ShapeStore, refit: Bool = true) {
            linePlatforms = platforms
            let key = r.map { "\($0.route_id)|\(pattern?.shape_id ?? "-")|\(shapes.shapes.count)|\(platforms.count)" }
            guard key != lineKey, let style = map?.style,
                  let src = style.source(withIdentifier: "route") as? MLNShapeSource,
                  let stopSrc = style.source(withIdentifier: "line-stops") as? MLNShapeSource else { return }
            lineKey = key
            guard let r, let pattern else { src.shape = nil; stopSrc.shape = nil; lineStops = []; return }
            let color = r.display_color ?? "#0F766E"
            var coords: [CLLocationCoordinate2D] = shapes.shapes[pattern.shape_id]?.coords
                ?? (pattern.coords ?? []).compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
            guard coords.count > 1 else { src.shape = nil; stopSrc.shape = nil; return }
            let lineF = MLNPolylineFeature(coordinates: &coords, count: UInt(coords.count))
            lineF.attributes = ["color": color]
            src.shape = lineF

            // stațiile: coordonatele peronului (partea corectă a străzii); altfel punctul de pe traseu
            let byID = Dictionary(platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
            let shape = RouteShape(lonLat: coords.map { [$0.longitude, $0.latitude] })
            let list = pattern.stops ?? []
            lineStops = list.compactMap { s in
                if let pid = s.platform_id, let p = byID[pid] { return p }
                guard let a = s.along_m else { return nil }
                let c = shape.point(at: a).0
                return Platform(platform_id: s.platform_id ?? "\(pattern.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                                lat: c.latitude, lon: c.longitude, routes: nil, toward: pattern.toward)
            }
            stopSrc.shape = MLNShapeCollectionFeature(shapes: lineStops.enumerated().map { i, p in
                let f = MLNPointFeature(); f.coordinate = .init(latitude: p.lat, longitude: p.lon)
                f.attributes = ["id": p.platform_id, "name": p.name, "color": color, "end": i == 0 || i == lineStops.count - 1]
                return f
            })
            redrawUntil = CACurrentMediaTime() + 1
            // încadrăm traseul doar când se schimbă linia sau sensul (nu la fiecare reîncărcare de date)
            let fitKey = key?.split(separator: "|").prefix(2).joined(separator: "|")
            guard refit, let map, lineFitted != fitKey else { return }
            lineFitted = fitKey
            camera = .user
            map.setVisibleCoordinateBounds(lineF.overlayBounds,
                                           edgePadding: UIEdgeInsets(top: 190, left: 40, bottom: 40, right: 70),   // + contentInset (îl adaugă MapLibre)
                                           animated: true, completionHandler: nil)
        }
        private var lineFitted: String?
        private var linePlatforms: [Platform] = []

        /// 3D: hartă înclinată + clădiri ridicate (din datele OpenMapTiles).
        func set3D(_ on: Bool) {
            guard on != threeD, let map, let style = map.style else { return }
            threeD = on
            if on, style.layer(withIdentifier: "3d-buildings") == nil, let omt = style.source(withIdentifier: "openmaptiles") {
                let b = MLNFillExtrusionStyleLayer(identifier: "3d-buildings", source: omt)
                b.sourceLayerIdentifier = "building"
                b.fillExtrusionColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.2, alpha: 1) : UIColor(white: 0.88, alpha: 1))
                b.fillExtrusionHeight = NSExpression(forKeyPath: "render_height")
                b.fillExtrusionBase = NSExpression(forKeyPath: "render_min_height")
                b.fillExtrusionOpacity = NSExpression(forConstantValue: 0.75)
                b.minimumZoomLevel = 14
                if let below = style.layer(withIdentifier: "route-casing") { style.insertLayer(b, below: below) } else { style.addLayer(b) }
            }
            style.layer(withIdentifier: "3d-buildings")?.isVisible = on
            let cam = map.camera
            cam.pitch = on ? 55 : 0
            map.setCamera(cam, withDuration: 0.5, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
        }

        /// Pinul înalt pe stația aleasă (ca în Londra), ca să vezi clar ce ai apăsat.
        private var selStop: Platform?
        func showSelectedStop(_ p: Platform?) {
            guard p?.platform_id != selStop?.platform_id || (p == nil) != (selStop == nil) else { return }
            selStop = p
            guard let src = map?.style?.source(withIdentifier: "sel-stop") as? MLNShapeSource else { return }
            if let p {
                let f = MLNPointFeature(); f.coordinate = .init(latitude: p.lat, longitude: p.lon)
                f.attributes = ["id": p.platform_id]
                src.shape = f
            } else { src.shape = nil }
        }

        func focusStop(_ p: Platform?) {
            guard p?.platform_id != focusedStop else { return }
            focusedStop = p?.platform_id
            guard let p, let map else { return }
            camera = .user
            map.setCenter(.init(latitude: p.lat, longitude: p.lon), zoomLevel: max(map.zoomLevel, 16), animated: true)
        }

        // MARK: Bucle: 1 Hz calcul, display link pentru desen
        private func startLoops() {
            if ticker == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
                t.tolerance = 0.05
                RunLoop.main.add(t, forMode: .common)
                ticker = t
                tick()
            }
            if link == nil {
                let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
                l.add(to: .main, forMode: .common)
                l.isPaused = !active
                link = l
                updateFrameRate()
            }
        }

        /// Harta lucrează doar când e pe ecran: pe pagina „Aproape” calculul și desenarea se opresc (audit 8 dec).
        func setActive(_ on: Bool) {
            guard on != active else { return }
            active = on
            link?.isPaused = !on
            if on { live.motion.resync(); tick() }
            else { map?.showsUserLocation = false; if camera == .myLocation { camera = .user } }
        }

        @objc private func appActive() { guard active else { return }; live.motion.resync(); tick(); link?.isPaused = false }
        @objc private func appInactive() {
            link?.isPaused = true
            map?.showsUserLocation = false          // GPS-ul telefonului oprit în fundal
            if camera == .myLocation { camera = .user }
        }

        /// De câte ori pe secundă mutăm autobuzele (mișcarea camerei o desenează harta singură): după modul de
        /// consum și zoom (`EnergyMode.busFPS`). Un autobuz merge ~5 m/s; mutat de 10 ori pe secundă face pași sub
        /// 1 punct de ecran până la zoom ~17, deci în Normal arată la fel de lin ca la 30. Economie: 2–4/s; Fluid: până la 60.
        @objc private func updateFrameRate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let link = self.link else { return }
                let z = self.map?.zoomLevel ?? 14
                var fps = self.energy.busFPS(zoom: z)
                if self.threeD, z >= 15.5 { fps = min(fps, self.energy == .fluid ? 20 : 10) }   // macheta 3D costă mai mult
                link.preferredFrameRateRange = CAFrameRateRange(minimum: max(1, fps / 2), maximum: fps, preferred: fps)
            }
        }

        private func tick() {
            guard active, UIApplication.shared.applicationState == .active else { return }
            live.motion.tick()
            if shownBearing.count > live.vehicles.count + 20 {          // audit 9 dec: nu mai crește la nesfârșit
                shownBearing = shownBearing.filter { live.vehicles[$0.key] != nil }
            }
            let fit = updateFollow(now: Date().timeIntervalSince1970)
            guard case .follow(let id) = camera, let map else { return }
            if let fit {
                overview(fit, map: map)
            } else if let p = live.motion.pose(id, now: Date().timeIntervalSince1970 + 1) {
                // camera merge odată cu autobuzul, liniar, 1 s (harta se mișcă în jurul markerului, ca la Uber)
                let cam = map.camera
                cam.centerCoordinate = p.coordinate
                map.setCamera(cam, withDuration: 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
            }
        }

        // MARK: Urmărirea până la stația ta (ca la Uber / Bolt)
        /// O dată pe secundă: traseul rămas (autobuz → stația ta), tot traseul estompat, stația ta + bula cu minutele.
        /// Întoarce punctele de încadrat (traseul rămas, cu autobuzul și stația) sau nil dacă nu urmărim spre o stație.
        private func updateFollow(now: TimeInterval) -> [CLLocationCoordinate2D]? {
            guard let style = map?.style,
                  let routeSrc = style.source(withIdentifier: "follow-route") as? MLNShapeSource,
                  let aheadSrc = style.source(withIdentifier: "follow-ahead") as? MLNShapeSource,
                  let stopSrc = style.source(withIdentifier: "follow-stop") as? MLNShapeSource else { return nil }
            guard let id = app.selectedVehicleID, let v = live.vehicles[id],
                  let pose = live.motion.pose(id, now: now) else {
                if followDrawn != nil {
                    followDrawn = nil; followRouteKey = nil; followStopAlong = nil
                    routeSrc.shape = nil; aheadSrc.shape = nil; stopSrc.shape = nil
                    redrawUntil = CACurrentMediaTime() + 0.2
                }
                if app.followRemaining != nil { app.followRemaining = nil }
                return nil
            }
            followDrawn = id
            let hex = v.route_color ?? "#0F766E"
            // autobuz ales fără „stația ta” (ca în Londra): tot traseul estompat + drumul lui de aici până la capăt, plin
            guard let fs = app.followStop else {
                if let pos = live.motion.along(id, now: now), let shape = live.shapes.shapes[pos.shapeID] {
                    let rk = pos.shapeID + (app.lineFilter == nil ? "" : "#line")
                    if followRouteKey != rk {
                        followRouteKey = rk
                        if app.lineFilter == nil {
                            var all = shape.coords
                            let f = MLNPolylineFeature(coordinates: &all, count: UInt(all.count))
                            f.attributes = ["color": hex]
                            routeSrc.shape = f
                        } else { routeSrc.shape = nil }
                    }
                    var rest = shape.slice(from: pos.along, to: shape.length)
                    if rest.count > 1 {
                        let f = MLNPolylineFeature(coordinates: &rest, count: UInt(rest.count))
                        f.attributes = ["color": hex]
                        aheadSrc.shape = f
                    } else { aheadSrc.shape = nil }
                } else {
                    if followRouteKey != nil { followRouteKey = nil; routeSrc.shape = nil }
                    aheadSrc.shape = nil
                }
                if stopSrc.shape != nil { stopSrc.shape = nil }
                followStopAlong = nil
                if app.followRemaining != nil { app.followRemaining = nil }
                return nil
            }
            let stopC = CLLocationCoordinate2D(latitude: fs.platform.lat, longitude: fs.platform.lon)
            var ahead: [CLLocationCoordinate2D] = [pose.coordinate, stopC]
            var remaining: Double?

            if let pos = live.motion.along(id, now: now), let shape = live.shapes.shapes[pos.shapeID] {
                // tot traseul, estompat (doar când nu e deja desenată linia aleasă)
                let rk = pos.shapeID + (app.lineFilter == nil ? "" : "#line")
                if followRouteKey != rk {
                    followRouteKey = rk
                    if app.lineFilter == nil {
                        var all = shape.coords
                        let f = MLNPolylineFeature(coordinates: &all, count: UInt(all.count))
                        f.attributes = ["color": hex]
                        routeSrc.shape = f
                    } else { routeSrc.shape = nil }
                }
                // unde e stația ta pe traseu (prima trecere după autobuz) – o dată pe cursă
                let key = pos.shapeID + "|" + fs.platform.platform_id
                if followStopAlong?.key != key {
                    followStopAlong = (key, shape.projectAhead(stopC, from: max(0, pos.along - 50)))
                }
                if let sa = followStopAlong?.along {
                    let left = sa - pos.along
                    if left < -40 {
                        // autobuzul a trecut de stația ta: rămâne doar urmărirea autobuzului
                        DispatchQueue.main.async { [weak self] in self?.app.followStop = nil; self?.app.followRemaining = nil }
                        return nil
                    }
                    remaining = max(0, left)
                    ahead = shape.slice(from: pos.along, to: sa)
                }
            } else if followRouteKey != nil {
                followRouteKey = nil; routeSrc.shape = nil
            }

            // fără traseu (ocol, cursă nepotrivită): doar stația și bula, fără linia „rămasă”
            if remaining != nil, ahead.count > 1 {
                let f = MLNPolylineFeature(coordinates: &ahead, count: UInt(ahead.count))
                f.attributes = ["color": hex]
                aheadSrc.shape = f
            } else {
                aheadSrc.shape = nil
            }
            let m = remaining.map { Int(($0 / 10).rounded()) * 10 }
            if app.followRemaining != m { app.followRemaining = m }

            // bula: minutele de la server; „acum” / „în stație” după distanța GPS rămasă (aceleași reguli ca în liste)
            let sp = MLNPointFeature()
            sp.coordinate = stopC
            var attrs: [String: Any] = ["color": hex]
            if let at = fs.arrival {
                let t = Catch.etaText(Departure(arrival_at: at, source: fs.source ?? "orar", vehicle_id: id, trip_id: nil,
                                                bus_m: m, delay_s: nil), now: Date())
                let gps = fs.source == "gps"
                let name = BusSprite.etaName(t.big, t.small, live: gps, dark: darkMap)
                if !images.contains(name) {
                    style.setImage(BusSprite.eta(t.big, t.small, live: gps, dark: darkMap), forName: name)
                    images.insert(name)
                }
                attrs["eta"] = name
            }
            sp.attributes = attrs
            stopSrc.shape = sp

            // de încadrat: traseul rămas (rărit), plus autobuzul și stația
            let step = max(1, ahead.count / 24)
            var pts = stride(from: 0, to: ahead.count, by: step).map { ahead[$0] }
            pts.append(pose.coordinate)
            pts.append(stopC)
            return pts
        }

        /// Camera „de ansamblu” (ca la Uber când vine șoferul): autobuzul și stația ta în ecran, deasupra panoului.
        /// Nu mișcă harta la fiecare secundă: reîncadrează doar când unul iese din zona sigură sau, după câteva
        /// secunde, când s-au apropiat destul cât să merite un zoom mai mare.
        private func overview(_ pts: [CLLocationCoordinate2D], map: MLNMapView) {
            let safe = map.bounds.inset(by: UIEdgeInsets(top: 130, left: 24, bottom: map.contentInset.bottom + 24, right: 64))
            let screen = pts.map { map.convert($0, toPointTo: map) }
            let outside = screen.contains { !safe.contains($0) }
            let xs = screen.map(\.x), ys = screen.map(\.y)
            let w = (xs.max() ?? 0) - (xs.min() ?? 0), h = (ys.max() ?? 0) - (ys.min() ?? 0)
            let small = max(w / max(safe.width, 1), h / max(safe.height, 1)) < 0.4 && map.zoomLevel < 16.8
            let t = CACurrentMediaTime()
            guard lastFit == 0 || outside || (small && t - lastFit > 4) else { return }
            lastFit = t
            // cel puțin ~250 m în cadru (nu intrăm prea aproape când autobuzul e lângă stație)
            var coords = pts
            if let a = pts.first, let b = pts.last {
                let mid = CLLocationCoordinate2D(latitude: (a.latitude + b.latitude) / 2, longitude: (a.longitude + b.longitude) / 2)
                coords.append(.init(latitude: mid.latitude + 0.0011, longitude: mid.longitude + 0.0016))
                coords.append(.init(latitude: mid.latitude - 0.0011, longitude: mid.longitude - 0.0016))
            }
            map.setVisibleCoordinates(&coords, count: UInt(coords.count),
                                      edgePadding: UIEdgeInsets(top: 150, left: 44, bottom: 44, right: 80),   // + contentInset (MapLibre)
                                      direction: -1, duration: outside ? 0.8 : 1.2,
                                      animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut), completionHandler: nil)
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard active, let map, let source, let style = map.style else { return }
            let t = l.targetTimestamp
            let dt = lastFrame > 0 ? min(0.2, t - lastFrame) : 0.033
            let now = Date().timeIntervalSince1970 + (t - CACurrentMediaTime())
            // redesenăm doar dacă se mișcă (sau se rotește) un autobuz DIN ECRAN, ori harta tocmai s-a schimbat
            var changed = t < redrawUntil
            let sel = app.selectedVehicleID, only = app.lineFilter?.route_id
            let onlyDir = only == nil ? nil : app.currentPattern?.direction_id
            let vb = map.visibleCoordinateBounds
            let padLat = (vb.ne.latitude - vb.sw.latitude) * 0.25, padLon = (vb.ne.longitude - vb.sw.longitude) * 0.25
            // macheta 3D: doar în modul 3D și de aproape; mărită ca să se vadă (~44 pt), între 1× și 4× mărimea reală
            let use3D = threeD && map.zoomLevel >= 15.5
            if use3D != shown3D {
                shown3D = use3D; changed = true
                if !use3D { (style.source(withIdentifier: "bus3d") as? MLNShapeSource)?.shape = nil }
            }
            let scale3D = use3D ? max(1, min(4, 44 * map.metersPerPoint(atLatitude: map.centerCoordinate.latitude) / 12)) : 1
            var features: [MLNPointFeature] = []
            var solids: [MLNPolygonFeature] = []
            for (id, v) in live.vehicles {
                if let only, id != sel, v.route_id != only || (onlyDir != nil && v.direction_id != onlyDir) { continue }  // doar linia + sensul ales
                if v.route_id == nil, !showIdle, id != sel { continue }      // garaj / tranzit: ascunse implicit
                guard let p = live.motion.pose(id, now: now) else { continue }
                let c = p.coordinate
                guard id == sel || (c.latitude > vb.sw.latitude - padLat && c.latitude < vb.ne.latitude + padLat
                      && c.longitude > vb.sw.longitude - padLon && c.longitude < vb.ne.longitude + padLon) else { continue }
                // direcția se rotește lin (≈ 0,25 s), nu dintr-odată la colțurile traseului
                var br = shownBearing[id] ?? p.bearing ?? 0
                if let target = p.bearing {
                    let d = ((target - br + 540).truncatingRemainder(dividingBy: 360)) - 180
                    if abs(d) > 0.5 { changed = true }
                    br = (br + d * (1 - exp(-dt / 0.25)) + 360).truncatingRemainder(dividingBy: 360)
                }
                shownBearing[id] = br
                if !changed, live.motion.isMoving(id, now: now) { changed = true }
                let hex = v.route_color ?? "#94A3B8"
                let name = BusSprite.name(hex)
                if !images.contains(name) {
                    style.setImage(BusSprite.image(color: UIColor(hex: hex) ?? .systemGray), forName: name)
                    images.insert(name)
                }
                let badgeName = BusSprite.badgeName(v.label, hex)
                if !images.contains(badgeName) {
                    style.setImage(BusSprite.badge(v.label, color: UIColor(hex: hex) ?? .systemGray,
                                                   text: UIColor(hex: v.route_text_color) ?? .white), forName: badgeName)
                    images.insert(badgeName)
                }
                let f = MLNPointFeature()
                f.coordinate = c
                let opacity: Double = v.route_id == nil ? 0.5 : live.gpsAge(id) > 60 ? 0.65 : 1.0
                var attrs: [String: Any] = ["id": id, "badge": badgeName, "bearing": br, "sel": id == sel,
                                            "color": hex, "opacity": opacity]
                if use3D { solids += bus3D(c, bearing: br, hex: hex, id: id, scale: scale3D) } else { attrs["icon"] = name }
                f.attributes = attrs
                features.append(f)
                // autobuzul ales: bula „Actualizat acum 8 s” deasupra lui (sursa e mereu vizibilă)
                if id == sel {
                    let txt = VehiclePanelContent.updatedText(age: live.gpsAge(id))
                    if txt != lastUpd { lastUpd = txt; changed = true }
                    let un = "upd-\(txt)-\(darkMap ? 1 : 0)"
                    if !images.contains(un) {
                        style.setImage(BusSprite.bubble(txt.prefix(1).uppercased() + txt.dropFirst(), dark: darkMap), forName: un)
                        images.insert(un)
                    }
                    let u = MLNPointFeature(); u.coordinate = c; u.attributes = ["upd": un]
                    features.append(u)
                }
            }
            if features.count != lastCount { changed = true }
            guard changed else { return }
            lastCount = features.count
            lastFrame = t
            source.shape = MLNShapeCollectionFeature(shapes: features)
            if use3D { (style.source(withIdentifier: "bus3d") as? MLNShapeSource)?.shape = MLNShapeCollectionFeature(shapes: solids) }
        }
        private var shown3D = false
        private var lastUpd = ""

        /// Macheta 3D a unui autobuz (12 × 2,55 m, înmulțit cu `scale`): caroserie, bandă de geamuri, acoperiș și
        /// două aparate de aer condiționat. Fiecare bucată e un poligon ridicat între `base` și `top` metri.
        private func bus3D(_ c: CLLocationCoordinate2D, bearing: Double, hex: String, id: String, scale s: Double) -> [MLNPolygonFeature] {
            func part(_ name: String, _ len: Double, _ wid: Double, _ ch: Double, _ off: Double, _ base: Double, _ top: Double) -> MLNPolygonFeature {
                var pts = BusSprite.footprint(c, bearing: bearing, length: len * s, width: wid * s, chamfer: ch * s, offset: off * s)
                let f = MLNPolygonFeature(coordinates: &pts, count: UInt(pts.count))
                f.attributes = ["part": name, "color": hex, "base": base * s, "top": top * s, "id": id]
                return f
            }
            return [part("body", 12, 2.55, 0.7, 0, 0.2, 1.15),
                    part("glass", 12, 2.55, 0.7, 0, 1.15, 2.55),
                    part("roof", 12, 2.55, 0.7, 0, 2.55, 2.95),
                    part("ac", 2.6, 1.6, 0.2, 2.4, 2.95, 3.3),
                    part("ac", 1.8, 1.6, 0.2, -2.8, 2.95, 3.25)]
        }

        // MARK: Camera
        func cameraFollow(_ id: String?) {
            if let id {
                guard camera != .follow(id) else { return }
                camera = .follow(id)
                lastFit = 0
                // spre stația ta: încadrarea autobuz + stație o face `tick` imediat
                if app.followStop != nil { DispatchQueue.main.async { [weak self] in self?.tick() }; return }
                // altfel: apropiem harta de autobuz, apoi camera merge cu el
                if let map, let p = live.motion.pose(id, now: Date().timeIntervalSince1970) {
                    map.setCenter(p.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
                }
            }
            else if case .follow = camera { camera = .user }
        }

        func locateMe() {
            guard let map else { return }
            app.following = false
            camera = .myLocation
            map.showsUserLocation = true
            map.setUserTrackingMode(.follow, animated: true, completionHandler: nil)
            if map.direction != 0 { map.resetNorth() }       // fără busolă: „locația mea” readuce și nordul sus
            scheduleGPSOff()
        }

        /// GPS-ul nu rămâne pornit la nesfârșit: după 2 min se oprește, dacă nu mai urmărești locația ta.
        private func scheduleGPSOff() {
            gpsOff?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self, let map = self.map else { return }
                if self.camera == .myLocation, map.userTrackingMode != .none { self.scheduleGPSOff(); return }
                map.showsUserLocation = false
                if self.camera == .myLocation { self.camera = .user }
            }
            gpsOff = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (energy == .economy ? 30 : 120), execute: w)
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            // utilizatorul mișcă harta cu degetul → el devine proprietarul camerei
            let gesture: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom, .gestureTilt]
            if !reason.intersection(gesture).isEmpty, camera != .user {
                camera = .user
                if app.following { DispatchQueue.main.async { self.app.following = false } }
            }
            redrawUntil = CACurrentMediaTime() + 0.5
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) { redrawUntil = CACurrentMediaTime() + 0.3 }
        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            updateFrameRate()
            let c = mapView.centerCoordinate, b = mapView.visibleCoordinateBounds
            let r = CLLocation(latitude: c.latitude, longitude: c.longitude)
                .distance(from: CLLocation(latitude: b.ne.latitude, longitude: b.ne.longitude))
            app.mapCenter = (c.latitude, c.longitude, max(250, min(r, 1500)))
        }

        // MARK: Apăsare (audit 9 dec): câștigă elementul cel mai apropiat de deget, iar stațiile au prioritate –
        // înainte câștiga mereu autobuzul, deci o stație cu un autobuz în apropiere nu se putea deschide.
        private enum TapTarget { case bus(String, CLLocationCoordinate2D), stop(Platform), followStop }
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let p = g.location(in: map)
            let rect = CGRect(x: p.x - 32, y: p.y - 32, width: 64, height: 64)     // zonă de apăsare generoasă
            func dist(_ c: CLLocationCoordinate2D) -> CGFloat { let q = map.convert(c, toPointTo: map); return hypot(q.x - p.x, q.y - p.y) }
            let now = Date().timeIntervalSince1970

            // cea mai apropiată stație (stațiile orașului, ale liniei alese, pinul stației alese, stația ta)
            var nearStop: (d: CGFloat, target: TapTarget)?
            func offerStop(_ d: CGFloat, _ t: TapTarget) { if nearStop == nil || d < nearStop!.d { nearStop = (d, t) } }
            for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: ["stop-pin", "stop-name", "sel-stop-pin", "line-stop-dot", "line-stop-end", "line-stop-name"]) {
                guard let id = f.attribute(forKey: "id") as? String,
                      let pl = lineStops.first(where: { $0.platform_id == id }) ?? stops.first(where: { $0.platform_id == id })
                        ?? (selStop?.platform_id == id ? selStop : nil) else { continue }
                offerStop(dist(.init(latitude: pl.lat, longitude: pl.lon)), .stop(pl))
            }
            if let fs = app.followStop, !map.visibleFeatures(in: rect, styleLayerIdentifiers: ["follow-eta", "follow-stop-dot"]).isEmpty {
                offerStop(dist(.init(latitude: fs.platform.lat, longitude: fs.platform.lon)), .followStop)
            }
            // cel mai apropiat autobuz (macheta 2D/3D după centru; insigna e deasupra lui, deci -24 pt)
            var nearBus: (d: CGFloat, target: TapTarget)?
            func offerBus(_ d: CGFloat, _ t: TapTarget) { if nearBus == nil || d < nearBus!.d { nearBus = (d, t) } }
            for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: ["bus-icon", "bus3d-body", "bus3d-glass", "bus3d-roof"]) {
                guard let id = f.attribute(forKey: "id") as? String, let pose = live.motion.pose(id, now: now) else { continue }
                offerBus(dist(pose.coordinate), .bus(id, pose.coordinate))
            }
            for f in map.visibleFeatures(in: rect, styleLayerIdentifiers: ["bus-badge"]) {
                guard let id = f.attribute(forKey: "id") as? String, let pose = live.motion.pose(id, now: now) else { continue }
                offerBus(max(0, dist(pose.coordinate) - 24), .bus(id, pose.coordinate))
            }
            // regula (10 dec): o stație la ≤ 32 pt de deget câștigă, dacă nu ai apăsat chiar pe un autobuz (≤ 10 pt);
            // altfel, cel mai apropiat, cu 20 pt avantaj pentru stații (sunt fixe; autobuzele se mișcă sub deget)
            var best: (score: CGFloat, target: TapTarget)?
            if let st = nearStop, st.d <= 32, (nearBus?.d ?? .infinity) > 10 { best = (st.d, st.target) }
            else {
                if let st = nearStop { best = (st.d - 20, st.target) }
                if let b = nearBus, best == nil || b.d < best!.score { best = (b.d, b.target) }
            }

            switch best?.target {
            case .bus(let id, let c)?:
                app.selectedStop = nil
                if id != app.selectedVehicleID { app.followStop = nil; app.followRemaining = nil }
                app.selectedVehicleID = id
                camera = .user
                map.setCenter(c, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
            case .stop(let stop)?:
                app.clearVehicle()
                app.selectedStop = stop
            case .followStop?:
                if let fs = app.followStop { app.clearVehicle(); app.selectedStop = fs.platform }
            case nil:
                app.clearVehicle(); app.selectedStop = nil
            }
            redrawUntil = CACurrentMediaTime() + 0.5
        }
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
