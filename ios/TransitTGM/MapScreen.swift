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
    @State private var is3D = false
    @State private var locateTick = 0
    @State private var panelHeight: CGFloat = 60
    @State private var showSearch = false
    @State private var showSettings = false

    private var style: MapStyleChoice { MapStyleChoice(rawValue: styleRaw) ?? .auto }

    var body: some View {
        ZStack {
            TransitMapView(styleURL: style.url(dark: scheme == .dark), darkMap: style.isDark(scheme == .dark),
                           showStops: showStops, is3D: is3D, locateTick: locateTick, bottomInset: panelHeight)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                HStack { Spacer(); mapButtons }
                Spacer()
                bottomPanel
                    .background(GeometryReader { g in Color.clear.preference(key: PanelHeight.self, value: g.size.height) })
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(.spring(duration: 0.35), value: app.selectedVehicleID)
            .animation(.spring(duration: 0.35), value: app.selectedStop)
        }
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

            Button { showSearch = true } label: {
                HStack(spacing: 10) {
                    if let r = app.lineFilter {
                        RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color, size: .small)
                        Text("Linia \(r.short_name)").font(.body.weight(.semibold))
                        Spacer()
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            .onTapGesture { app.lineFilter = nil }
                    } else {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text("Caută stație sau linie").foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .padding(.horizontal, 16).frame(height: 46)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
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
            } else if let p = app.selectedStop {
                StopCard(platform: p) { app.selectedStop = nil }
                    .id(p.platform_id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack { StatusPill(count: liveCount, error: live.error, push: live.isPushLive); Spacer() }
        }
    }

    private var liveCount: Int {
        guard let r = app.lineFilter else { return live.vehicles.values.filter { $0.route_id != nil }.count }
        return live.vehicles.values.filter { $0.route_id == r.route_id }.count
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
        if map.styleURL != styleURL { map.styleURL = styleURL }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.locateMe() }
        c.setStops(showStops ? catalog.platforms : [])
        c.set3D(is3D)
        c.setLine(app.lineFilter, shapes: live.shapes)
        c.focusStop(app.selectedStop)
        c.cameraFollow(app.following ? app.selectedVehicleID : nil)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let live: LiveStore
        let app: AppState
        var lastLocateTick = 0
        var darkMap = false
        private weak var map: MLNMapView?
        private var source: MLNShapeSource?
        private var link: CADisplayLink?
        private var ticker: Timer?
        private var images = Set<String>()
        private var shownBearing: [String: Double] = [:]
        private var lastFrame: CFTimeInterval = 0
        private var redrawUntil: CFTimeInterval = 0
        private var stops: [Platform] = []
        private var stopsKey = ""
        private var threeD = false
        private var lineID: String?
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
            let label = MLNSymbolStyleLayer(identifier: "bus-label", source: src)
            label.text = NSExpression(forKeyPath: "label")
            label.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            label.textFontSize = zoom([11: 9, 14: 11, 17: 13])
            label.textColor = NSExpression(format: "CAST(textColor, 'UIColor')")
            label.textHaloColor = NSExpression(format: "CAST(color, 'UIColor')")
            label.textHaloWidth = NSExpression(forConstantValue: 2.5)
            label.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -2.2)))
            label.textOpacity = NSExpression(forKeyPath: "opacity")
            label.textAllowsOverlap = NSExpression(forConstantValue: true)
            label.textIgnoresPlacement = NSExpression(forConstantValue: true)
            label.minimumZoomLevel = 12.5        // de departe doar autobuzele, fără zeci de etichete
            style.addLayer(label)

            // după schimbarea stilului: refacem datele straturilor
            stopsKey = ""; setStops(stops)
            lineID = "#"; setLine(app.lineFilter, shapes: live.shapes)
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

        func setLine(_ r: RouteInfo?, shapes: ShapeStore) {
            guard r?.route_id != lineID, let src = map?.style?.source(withIdentifier: "route") as? MLNShapeSource else { return }
            lineID = r?.route_id
            guard let r else { src.shape = nil; return }
            let feats: [MLNPolylineFeature] = shapes.shapes(forRoute: r.route_id).map { s in
                var c = s.coords
                let f = MLNPolylineFeature(coordinates: &c, count: UInt(c.count))
                f.attributes = ["color": r.display_color ?? "#0F766E"]; return f
            }
            src.shape = MLNShapeCollectionFeature(shapes: feats)
            if feats.isEmpty { lineID = nil; return }     // traseele încă se încarcă → reîncercăm la următoarea actualizare
            // arată toată linia
            if let map, let first = feats.first {
                var b = first.overlayBounds
                for f in feats.dropFirst() {
                    let o = f.overlayBounds
                    b.sw.latitude = min(b.sw.latitude, o.sw.latitude); b.sw.longitude = min(b.sw.longitude, o.sw.longitude)
                    b.ne.latitude = max(b.ne.latitude, o.ne.latitude); b.ne.longitude = max(b.ne.longitude, o.ne.longitude)
                }
                camera = .user
                map.setVisibleCoordinateBounds(b, edgePadding: UIEdgeInsets(top: 140, left: 40, bottom: 40 + map.contentInset.bottom, right: 70), animated: true, completionHandler: nil)
            }
            redrawUntil = CACurrentMediaTime() + 1
        }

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
                link = l
                updateFrameRate()
            }
        }

        @objc private func appActive() { live.motion.resync(); tick(); link?.isPaused = false }
        @objc private func appInactive() {
            link?.isPaused = true
            map?.showsUserLocation = false          // GPS-ul telefonului oprit în fundal
            if camera == .myLocation { camera = .user }
        }

        /// 30 fps normal; 15 fps în Low Power Mode, când telefonul e cald sau harta e departe (zoom < 12).
        @objc private func updateFrameRate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let link = self.link else { return }
                let pi = ProcessInfo.processInfo
                let saving = pi.isLowPowerModeEnabled || pi.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                let far = (self.map?.zoomLevel ?? 14) < 12
                let fps: Float = saving || far ? 15 : 30
                link.preferredFrameRateRange = CAFrameRateRange(minimum: fps / 2, maximum: fps, preferred: fps)
            }
        }

        private func tick() {
            guard UIApplication.shared.applicationState == .active else { return }
            live.motion.tick()
            redrawUntil = CACurrentMediaTime() + 1.1
            if case .follow(let id) = camera, let map, let p = live.motion.pose(id, now: Date().timeIntervalSince1970 + 1) {
                // camera merge odată cu autobuzul, liniar, 1 s (harta se mișcă în jurul markerului, ca la Uber)
                let cam = map.camera
                cam.centerCoordinate = p.coordinate
                map.setCamera(cam, withDuration: 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
            }
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard let map, let source, let style = map.style else { return }
            let t = l.targetTimestamp
            guard t < redrawUntil || live.motion.anyMoving(now: Date().timeIntervalSince1970) else { return }
            let dt = lastFrame > 0 ? min(0.2, t - lastFrame) : 0.033
            lastFrame = t
            let now = Date().timeIntervalSince1970 + (t - CACurrentMediaTime())
            let sel = app.selectedVehicleID, only = app.lineFilter?.route_id
            let vb = map.visibleCoordinateBounds
            let padLat = (vb.ne.latitude - vb.sw.latitude) * 0.25, padLon = (vb.ne.longitude - vb.sw.longitude) * 0.25
            var features: [MLNPointFeature] = []
            for (id, v) in live.vehicles {
                if let only, v.route_id != only, id != sel { continue }      // doar linia aleasă
                guard let p = live.motion.pose(id, now: now) else { continue }
                let c = p.coordinate
                guard id == sel || (c.latitude > vb.sw.latitude - padLat && c.latitude < vb.ne.latitude + padLat
                      && c.longitude > vb.sw.longitude - padLon && c.longitude < vb.ne.longitude + padLon) else { continue }
                // direcția se rotește lin (≈ 0,25 s), nu dintr-odată la colțurile traseului
                var br = shownBearing[id] ?? p.bearing ?? 0
                if let target = p.bearing {
                    let d = ((target - br + 540).truncatingRemainder(dividingBy: 360)) - 180
                    br = (br + d * (1 - exp(-dt / 0.25)) + 360).truncatingRemainder(dividingBy: 360)
                }
                shownBearing[id] = br
                let hex = v.route_color ?? "#94A3B8"
                let name = BusSprite.name(hex)
                if !images.contains(name) {
                    style.setImage(BusSprite.image(color: UIColor(Color(hex: hex) ?? .gray)), forName: name)
                    images.insert(name)
                }
                let f = MLNPointFeature()
                f.coordinate = c
                let opacity: Double = v.route_id == nil ? 0.5 : live.gpsAge(id) > 60 ? 0.65 : 1.0
                f.attributes = ["id": id, "icon": name, "bearing": br, "label": v.label, "sel": id == sel,
                                "color": hex, "textColor": v.route_text_color ?? "#FFFFFF", "opacity": opacity]
                features.append(f)
            }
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
            if let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["bus-icon", "bus-label", "bus-sel"]).first,
               let id = hit.attribute(forKey: "id") as? String {
                app.selectedStop = nil
                app.selectedVehicleID = id
                if let pose = live.motion.pose(id, now: Date().timeIntervalSince1970) {
                    camera = .user
                    map.setCenter(pose.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
                }
            } else if let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["stop-dot", "stop-name"]).first,
                      let id = hit.attribute(forKey: "id") as? String, let stop = stops.first(where: { $0.platform_id == id }) {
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
