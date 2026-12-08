import SwiftUI
import MapLibre

/// Stilul hărții ales din butonul de straturi.
enum MapStyleChoice: String, CaseIterable {
    case auto, simple, detailed, dark
    var title: String {
        switch self {
        case .auto: return "Automat"
        case .simple: return "Simplu"
        case .detailed: return "Detaliat"
        case .dark: return "Întunecat"
        }
    }
    func url(dark: Bool) -> URL {
        switch self {
        case .auto: return dark ? Config.styleDark : Config.styleLight
        case .simple: return Config.styleLight
        case .detailed: return Config.styleDetailed
        case .dark: return Config.styleDark
        }
    }
    func isDark(_ systemDark: Bool) -> Bool { self == .dark || (self == .auto && systemDark) }
}

/// Pagina „Hartă”: harta e fundalul permanent (ca la Uber); deasupra: setări + căutare, butoanele hărții
/// (straturi, 2D/3D, locația mea), jos cardul (autobuz / stație) și pastila cu autobuzele live.
struct MapScreen: View {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.colorScheme) private var scheme
    @AppStorage("mapStyle") private var styleRaw = MapStyleChoice.auto.rawValue
    @AppStorage("showStops") private var showStops = true
    @AppStorage("showIdle") private var showIdle = false
    @State private var is3D = false
    @State private var locateTick = 0
    @State private var panelHeight: CGFloat = 60
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var detent: PanelDetent = .small
    @State private var panelVisible: CGFloat = 0

    private var style: MapStyleChoice { MapStyleChoice(rawValue: styleRaw) ?? .auto }

    /// Ce arată panoul glisant: stația aleasă, altfel linia aleasă; autobuzul selectat are cardul lui (fără panou).
    private var panelKind: String? {
        if app.selectedVehicleID != nil { return nil }
        if let s = app.selectedStop { return "stop:" + s.platform_id }
        if let r = app.lineFilter { return "line:" + r.route_id }
        return nil
    }

    var body: some View {
        @Bindable var app = app
        ZStack {
            TransitMapView(styleURL: style.url(dark: scheme == .dark), darkMap: style.isDark(scheme == .dark),
                           showStops: showStops, showIdle: showIdle, is3D: is3D, locateTick: locateTick,
                           bottomInset: panelKind != nil ? panelVisible : panelHeight)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                HStack { Spacer(); mapButtons }
                Spacer()
                if panelKind == nil {
                    bottomPanel
                        .background(GeometryReader { g in Color.clear.preference(key: PanelHeight.self, value: g.size.height) })
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(.spring(duration: 0.35), value: app.selectedVehicleID)

            if let kind = panelKind {
                BottomPanel(detent: $detent, visibleHeight: $panelVisible,
                            smallHeight: kind.hasPrefix("stop:") ? 240 : 190) {
                    if let p = app.selectedStop {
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
        .onPreferenceChange(PanelHeight.self) { panelHeight = $0 + 16 }
        .sensoryFeedback(.selection, trigger: app.selectedVehicleID)
        .sensoryFeedback(.selection, trigger: app.selectedStop)
        .sheet(isPresented: $showSearch) { SearchSheet() }
        .sheet(isPresented: $showSettings) { SettingsSheet() }
    }

    // Setări + căutare (sus). Când e aleasă o linie, bara arată linia și un „x”.
    private var topBar: some View {
        HStack(spacing: 10) {
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.body.weight(.semibold)).frame(width: 46, height: 46)
            }
            .buttonStyle(.plain).background(.regularMaterial, in: Circle()).accessibilityLabel("Setări")

            HStack(spacing: 10) {
                Button { if app.lineFilter != nil { app.selectedStop = nil; detent = .medium } else { showSearch = true } } label: {
                    HStack(spacing: 10) {
                        if let r = app.lineFilter {
                            RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color, size: .small)
                            Text("Linia \(r.short_name)").font(.body.weight(.semibold))
                        } else {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            Text("Caută stație sau linie").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if app.lineFilter != nil {
                    Button { app.select(line: nil) } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary).frame(width: 36, height: 46)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Toate liniile")
                }
            }
            .padding(.leading, 16).padding(.trailing, app.lineFilter == nil ? 16 : 4)
            .background(.regularMaterial, in: Capsule())
        }
    }

    // Straturi, 2D/3D, locația mea (dreapta, sub căutare) – ca la Google Maps.
    private var mapButtons: some View {
        VStack(spacing: 0) {
            Menu {
                Picker("Stil hartă", selection: $styleRaw) {
                    ForEach(MapStyleChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Stații", isOn: $showStops)
                Toggle("Autobuze fără linie", isOn: $showIdle)
            } label: {
                Image(systemName: "square.3.layers.3d").frame(width: 46, height: 46)
            }
            .accessibilityLabel("Straturi hartă")
            Divider().frame(width: 30)
            Button { is3D.toggle() } label: {
                Text(is3D ? "2D" : "3D").font(.subheadline.weight(.bold)).frame(width: 46, height: 46)
            }
            .accessibilityLabel(is3D ? "Hartă 2D" : "Hartă 3D")
            Divider().frame(width: 30)
            Button { locateTick += 1 } label: {
                Image(systemName: "location.fill").frame(width: 46, height: 46)
            }
            .accessibilityLabel("Locația mea")
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.plain)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var bottomPanel: some View {
        @Bindable var app = app
        return VStack(spacing: 10) {
            if let id = app.selectedVehicleID, let v = live.vehicles[id] {
                VehicleCard(vehicle: v, following: $app.following) { app.selectedVehicleID = nil; app.following = false }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack { StatusPill(count: liveCount, error: live.error, push: live.isPushLive); Spacer() }
        }
    }

    private var liveCount: Int {
        guard let r = app.lineFilter else { return live.vehicles.values.filter { $0.route_id != nil }.count }
        let dir = app.currentPattern?.direction_id
        return live.vehicles.values.filter { $0.route_id == r.route_id && (dir == nil || $0.direction_id == dir) }.count
    }
}

private struct PanelHeight: PreferenceKey {
    static let defaultValue: CGFloat = 60
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct StatusPill: View {
    let count: Int
    let error: String?
    let push: Bool
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(error != nil ? Color.orange : push ? Color.green : Color.yellow).frame(width: 8, height: 8)
            Text(error ?? (count == 1 ? "1 autobuz live" : "\(count) autobuze live")).font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct VehicleCard: View {
    let vehicle: Vehicle
    @Binding var following: Bool
    let onClose: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            RouteBadge(label: vehicle.label, color: vehicle.route_color, text: vehicle.route_text_color, size: .large)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { following.toggle() } label: {
                Image(systemName: following ? "location.north.circle.fill" : "location.north.circle")
                    .font(.title2).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain).foregroundStyle(Color.brand)
            .accessibilityLabel(following ? "Nu mai urmări" : "Urmărește autobuzul")
            Button(action: onClose) { Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 32, height: 32) }
                .buttonStyle(.plain).background(.thinMaterial, in: Circle()).accessibilityLabel("Închide")
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
    private var title: String {
        if vehicle.route_id == nil { return "Fără linie (garaj sau tranzit)" }
        if vehicle.departs_at != nil, let h = vehicle.departs_headsign { return "spre \(h)" }
        return vehicle.headsign.map { "spre \($0)" } ?? vehicle.vehicle_id
    }
    private var subtitle: String {
        if let d = vehicle.departs_at { return "La capăt · pleacă la \(d.formatted(date: .omitted, time: .shortened))" }
        if vehicle.at_terminus == true { return "La capăt de linie" }
        guard let s = vehicle.delay_s else { return vehicle.vehicle_id }
        let m = Int((Double(s) / 60).rounded())
        return m >= 1 ? "+\(m) min întârziere" : m <= -1 ? "\(-m) min mai devreme" : "la timp"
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
        let font = UIFont.systemFont(ofSize: 12, weight: .heavy)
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
    static func image(color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 44)).image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            let body = UIBezierPath(roundedRect: CGRect(x: 4, y: 4, width: 16, height: 34), cornerRadius: 5.5)
            color.setFill(); body.fill()
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            UIColor.white.setStroke(); body.lineWidth = 1.5; body.stroke()
            UIColor(white: 0.08, alpha: 0.85).setFill()
            UIBezierPath(roundedRect: CGRect(x: 6, y: 6.5, width: 12, height: 5.5), cornerRadius: 2).fill()    // parbriz (față)
            UIBezierPath(roundedRect: CGRect(x: 7, y: 33, width: 10, height: 2.5), cornerRadius: 1).fill()     // lunetă
            UIColor.white.withAlphaComponent(0.88).setFill()
            UIBezierPath(roundedRect: CGRect(x: 7.5, y: 14.5, width: 9, height: 15), cornerRadius: 2).fill()   // acoperiș
        }
    }
}

struct TransitMapView: UIViewRepresentable {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    let styleURL: URL
    let darkMap: Bool
    let showStops: Bool
    let showIdle: Bool
    let is3D: Bool
    let locateTick: Int
    let bottomInset: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(live: live, app: app) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: styleURL)
        map.setCenter(CLLocationCoordinate2D(latitude: Config.center.lat, longitude: Config.center.lon), zoomLevel: 13, animated: false)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.attributionButtonPosition = .bottomLeft
        map.compassViewPosition = .bottomRight
        map.showsUserLocation = false            // locația doar la cerere (buton) – economie de baterie
        map.preferredFramesPerSecond = .lowPower // 30 fps
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.darkMap = darkMap
        c.showIdle = showIdle
        c.setActive(app.tab == .map)
        if map.styleURL != styleURL { map.styleURL = styleURL }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.locateMe() }
        c.setStops(showStops && app.lineFilter == nil ? catalog.platforms : [])
        c.set3D(is3D)
        c.setLine(app.lineFilter, pattern: app.currentPattern, platforms: catalog.platforms, shapes: live.shapes)
        c.focusStop(app.selectedStop)
        c.cameraFollow(app.following ? app.selectedVehicleID : nil)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let live: LiveStore
        let app: AppState
        var lastLocateTick = 0
        var darkMap = false
        var showIdle = false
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

        init(live: LiveStore, app: AppState) { self.live = live; self.app = app }
        deinit { link?.invalidate(); ticker?.invalidate(); NotificationCenter.default.removeObserver(self) }

        func attach(_ map: MLNMapView) {
            self.map = map
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(updateFrameRate), name: .NSProcessInfoPowerStateDidChange, object: nil)
            nc.addObserver(self, selector: #selector(updateFrameRate), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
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
            for (id, end) in [("line-stop-dot", false), ("line-stop-end", true)] {    // capetele de linie: puncte mai mari
                let d = MLNCircleStyleLayer(identifier: id, source: lsSrc)
                d.predicate = NSPredicate(format: end ? "end == YES" : "end == NO")
                d.circleRadius = end ? zoom([11: 5, 16: 8]) : zoom([11: 3, 16: 5.5])
                d.circleColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.12, alpha: 1) : UIColor.white)
                d.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
                d.circleStrokeWidth = zoom([11: 2, 16: 3])
                d.circlePitchAlignment = NSExpression(forConstantValue: "map")
                style.addLayer(d)
            }
            let lsName = MLNSymbolStyleLayer(identifier: "line-stop-name", source: lsSrc)
            lsName.text = NSExpression(forKeyPath: "name")
            lsName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            lsName.textFontSize = zoom([13: 10, 16: 12])
            lsName.textAnchor = NSExpression(forConstantValue: "left")
            lsName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0.9, dy: 0)))
            lsName.textColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.9, alpha: 1) : UIColor(white: 0.2, alpha: 1))
            lsName.textHaloColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            lsName.textHaloWidth = NSExpression(forConstantValue: 1.5)
            lsName.minimumZoomLevel = 13.5
            style.addLayer(lsName)

            // Stațiile (de aproape)
            let stopSrc = MLNShapeSource(identifier: "stops", shape: nil, options: nil)
            style.addSource(stopSrc)
            let dot = MLNCircleStyleLayer(identifier: "stop-dot", source: stopSrc)
            dot.circleRadius = zoom([14: 3.5, 17: 6])
            dot.circleColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.15, alpha: 1) : UIColor.white)
            dot.circleStrokeColor = NSExpression(forConstantValue: UIColor(Color.brand))
            dot.circleStrokeWidth = zoom([14: 1.5, 17: 2.5])
            dot.minimumZoomLevel = 14
            style.addLayer(dot)
            let stopName = MLNSymbolStyleLayer(identifier: "stop-name", source: stopSrc)
            stopName.text = NSExpression(forKeyPath: "name")
            stopName.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            stopName.textFontSize = NSExpression(forConstantValue: 11)
            stopName.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.2)))
            stopName.textAnchor = NSExpression(forConstantValue: "top")
            stopName.textColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.85, alpha: 1) : UIColor(white: 0.25, alpha: 1))
            stopName.textHaloColor = NSExpression(forConstantValue: darkMap ? UIColor.black : UIColor.white)
            stopName.textHaloWidth = NSExpression(forConstantValue: 1.5)
            stopName.minimumZoomLevel = 16
            style.addLayer(stopName)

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
            icon.iconScale = zoom([11: 0.5, 14: 0.75, 16: 1.0, 18: 1.4])
            icon.iconOpacity = NSExpression(forKeyPath: "opacity")
            icon.iconAllowsOverlap = NSExpression(forConstantValue: true)
            icon.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            style.addLayer(icon)
            // Numărul liniei: insignă desenată o dată ca imagine (nu text) – textul se re-așează la fiecare
            // mutare și costă mult procesor; o imagine doar se mută.
            let badge = MLNSymbolStyleLayer(identifier: "bus-badge", source: src)
            badge.iconImageName = NSExpression(forKeyPath: "badge")
            badge.iconAnchor = NSExpression(forConstantValue: "bottom")
            badge.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -14)))
            badge.iconScale = zoom([13: 0.8, 16: 1.0, 18: 1.15])
            badge.iconOpacity = NSExpression(forKeyPath: "opacity")
            badge.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
            badge.iconAllowsOverlap = NSExpression(forConstantValue: true)
            badge.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            badge.minimumZoomLevel = 13          // de departe doar autobuzele, fără zeci de insigne
            style.addLayer(badge)

            // după schimbarea stilului: refacem datele straturilor
            stopsKey = ""; setStops(stops)
            lineKey = "#"; setLine(app.lineFilter, pattern: app.currentPattern, platforms: linePlatforms, shapes: live.shapes, refit: false)
            if threeD { threeD = false; set3D(true) }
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
                                           edgePadding: UIEdgeInsets(top: 190, left: 40, bottom: 40 + map.contentInset.bottom, right: 70),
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
                b.fillExtrusionColor = NSExpression(forConstantValue: darkMap ? UIColor(white: 0.22, alpha: 1) : UIColor(white: 0.86, alpha: 1))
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

        /// De câte ori pe secundă mutăm autobuzele (mișcarea camerei o desenează harta singură, la 30 fps):
        /// un autobuz merge ~5 m/s; mutat de 10 ori pe secundă face pași sub 1 punct de ecran până la zoom ~17,
        /// deci arată la fel de lin ca la 30. Zoom < 14 → 5/s; 14–16,5 → 10/s; peste → 20/s.
        /// Low Power Mode sau telefon cald → jumătate. (8 dec, după măsurarea de 27% CPU.)
        @objc private func updateFrameRate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let link = self.link else { return }
                let pi = ProcessInfo.processInfo
                let saving = pi.isLowPowerModeEnabled || pi.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                let z = self.map?.zoomLevel ?? 14
                var fps: Float = z < 14 ? 5 : z < 16.5 ? 10 : 20
                if saving { fps /= 2 }
                link.preferredFrameRateRange = CAFrameRateRange(minimum: max(2, fps / 2), maximum: fps, preferred: fps)
            }
        }

        private func tick() {
            guard active, UIApplication.shared.applicationState == .active else { return }
            live.motion.tick()
            if case .follow(let id) = camera, let map, let p = live.motion.pose(id, now: Date().timeIntervalSince1970 + 1) {
                // camera merge odată cu autobuzul, liniar, 1 s (harta se mișcă în jurul markerului, ca la Uber)
                let cam = map.camera
                cam.centerCoordinate = p.coordinate
                map.setCamera(cam, withDuration: 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
            }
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
            var features: [MLNPointFeature] = []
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
                    style.setImage(BusSprite.image(color: UIColor(Color(hex: hex) ?? .gray)), forName: name)
                    images.insert(name)
                }
                let badgeName = BusSprite.badgeName(v.label, hex)
                if !images.contains(badgeName) {
                    style.setImage(BusSprite.badge(v.label, color: UIColor(Color(hex: hex) ?? .gray),
                                                   text: UIColor(Color(hex: v.route_text_color) ?? .white)), forName: badgeName)
                    images.insert(badgeName)
                }
                let f = MLNPointFeature()
                f.coordinate = c
                let opacity: Double = v.route_id == nil ? 0.5 : live.gpsAge(id) > 60 ? 0.65 : 1.0
                f.attributes = ["id": id, "icon": name, "badge": badgeName, "bearing": br, "sel": id == sel,
                                "color": hex, "opacity": opacity]
                features.append(f)
            }
            if features.count != lastCount { changed = true }
            guard changed else { return }
            lastCount = features.count
            lastFrame = t
            source.shape = MLNShapeCollectionFeature(shapes: features)
        }

        // MARK: Camera
        func cameraFollow(_ id: String?) {
            if let id {
                guard camera != .follow(id) else { return }
                camera = .follow(id)
                // începutul urmăririi: apropiem harta de autobuz, apoi camera merge cu el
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: w)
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
        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) { updateFrameRate() }

        // MARK: Apăsare: autobuz → card autobuz; stație → card stație; gol → închide
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let p = g.location(in: map)
            let rect = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)   // țintă 44 pt (Apple HIG)
            if let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["bus-icon", "bus-badge", "bus-sel"]).first,
               let id = hit.attribute(forKey: "id") as? String {
                app.selectedStop = nil
                app.selectedVehicleID = id
                if let pose = live.motion.pose(id, now: Date().timeIntervalSince1970) {
                    camera = .user
                    map.setCenter(pose.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
                }
            } else if let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["line-stop-dot", "line-stop-end", "line-stop-name", "stop-dot", "stop-name"]).first,
                      let id = hit.attribute(forKey: "id") as? String,
                      let stop = lineStops.first(where: { $0.platform_id == id }) ?? stops.first(where: { $0.platform_id == id }) {
                app.selectedVehicleID = nil; app.following = false
                app.selectedStop = stop
            } else {
                app.selectedVehicleID = nil; app.following = false; app.selectedStop = nil
            }
            redrawUntil = CACurrentMediaTime() + 0.5
        }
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
