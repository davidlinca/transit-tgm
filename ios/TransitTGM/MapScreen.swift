import SwiftUI
import MapLibre

/// Ecranul principal: o singură hartă (fundal permanent, ca la Uber) + panou jos.
struct MapScreen: View {
    @Environment(LiveStore.self) private var live
    @Environment(\.colorScheme) private var scheme
    @State private var selectedID: String?
    @State private var following = false
    @State private var locateTick = 0
    @State private var panelHeight: CGFloat = 60

    var body: some View {
        ZStack(alignment: .bottom) {
            TransitMapView(selectedID: $selectedID, following: $following, locateTick: locateTick,
                           bottomInset: panelHeight, dark: scheme == .dark)
                .ignoresSafeArea()
            VStack(alignment: .trailing, spacing: 10) {
                Button { locateTick += 1 } label: {
                    Image(systemName: "location.fill").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).background(.regularMaterial, in: Circle())
                .accessibilityLabel("Locația mea")
                VStack(spacing: 10) {
                    if let id = selectedID, let v = live.vehicles[id] {
                        VehicleCard(vehicle: v, following: $following) { selectedID = nil; following = false }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    StatusPill(count: live.vehicles.count, error: live.error, push: live.isPushLive)
                }
                .background(GeometryReader { g in Color.clear.preference(key: PanelHeight.self, value: g.size.height) })
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .animation(.spring(duration: 0.35), value: selectedID)
        }
        .onPreferenceChange(PanelHeight.self) { panelHeight = $0 + 16 }
        .sensoryFeedback(.selection, trigger: selectedID)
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
            Text(error ?? "\(count) autobuze live").font(.subheadline.weight(.semibold))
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
            Text(vehicle.label)
                .font(.title3.weight(.heavy))
                .foregroundStyle(Color(hex: vehicle.route_text_color) ?? .white)
                .frame(minWidth: 48, minHeight: 44)
                .background(Color(hex: vehicle.route_color) ?? .gray, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { following.toggle() } label: {
                Image(systemName: following ? "location.north.circle.fill" : "location.north.circle")
                    .font(.title2).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain).accessibilityLabel(following ? "Nu mai urmări" : "Urmărește autobuzul")
            Button(action: onClose) { Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 32, height: 32) }
                .buttonStyle(.plain).background(.thinMaterial, in: Circle())
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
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
// - autobuzele fac parte din hartă (strat de simboluri), nu sunt view-uri puse deasupra → harta și autobuzele se
//   desenează în același cadru, nimic nu mai „sare” când muți harta;
// - autobuzul e văzut de sus, rotit după direcția de mers; eticheta cu linia rămâne dreaptă;
// - calcul o dată pe secundă (MotionEngine.tick), la fiecare cadru doar interpolare, doar pentru autobuzele din ecran;
// - un singur „proprietar” al camerei (liber / urmărește autobuzul / locația mea) + padding de la panoul de jos;
// - energie: oprit în fundal, mai puține cadre când harta e departe, în Low Power Mode sau când telefonul e cald.

/// Autobuzul văzut de sus (botul în sus = nord), desenat o dată pe culoare.
enum BusSprite {
    static func name(_ hex: String) -> String { "bus-" + hex.replacingOccurrences(of: "#", with: "").uppercased() }
    static func image(color: UIColor) -> UIImage {
        let size = CGSize(width: 24, height: 44)
        return UIGraphicsImageRenderer(size: size).image { ctx in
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
    @Binding var selectedID: String?
    @Binding var following: Bool
    let locateTick: Int
    let bottomInset: CGFloat
    let dark: Bool

    func makeCoordinator() -> Coordinator { Coordinator(live: live) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: dark ? Config.styleDark : Config.styleLight)
        map.setCenter(CLLocationCoordinate2D(latitude: Config.center.lat, longitude: Config.center.lon), zoomLevel: 13, animated: false)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.compassViewPosition = .topRight
        map.showsUserLocation = false            // locația doar la cerere (buton) – economie de baterie
        map.preferredFramesPerSecond = .lowPower // 30 fps
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.selectedID = $selectedID
        c.following = $following
        let url = dark ? Config.styleDark : Config.styleLight
        if map.styleURL != url { map.styleURL = url }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.locateMe() }
        c.cameraFollow(following ? selectedID : nil)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let live: LiveStore
        var selectedID: Binding<String?> = .constant(nil)
        var following: Binding<Bool> = .constant(false)
        var lastLocateTick = 0
        private weak var map: MLNMapView?
        private var source: MLNShapeSource?
        private var link: CADisplayLink?
        private var ticker: Timer?
        private var images = Set<String>()
        private var shownBearing: [String: Double] = [:]
        private var lastFrame: CFTimeInterval = 0
        private var redrawUntil: CFTimeInterval = 0
        /// Cine controlează camera acum (un singur proprietar, ca la Uber).
        private enum CameraOwner: Equatable { case user, follow(String), myLocation }
        private var camera: CameraOwner = .user

        init(live: LiveStore) { self.live = live }
        deinit { link?.invalidate(); ticker?.invalidate(); NotificationCenter.default.removeObserver(self) }

        func attach(_ map: MLNMapView) {
            self.map = map
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(updateFrameRate), name: .NSProcessInfoPowerStateDidChange, object: nil)
            nc.addObserver(self, selector: #selector(updateFrameRate), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        }

        // MARK: Stil
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            for layer in style.layers where layer.identifier.contains("poi") { layer.isVisible = false }  // hartă liniștită
            images.removeAll()
            let src = MLNShapeSource(identifier: "buses", shape: nil, options: nil)
            style.addSource(src)
            source = src

            let zoomScale = { (stops: [Double: Double]) in
                NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)", stops)
            }
            // Autobuzul selectat: un halo discret în culoarea liniei, sub el
            let halo = MLNCircleStyleLayer(identifier: "bus-sel", source: src)
            halo.predicate = NSPredicate(format: "sel == YES")
            halo.circleColor = NSExpression(format: "CAST(color, 'UIColor')")
            halo.circleOpacity = NSExpression(forConstantValue: 0.22)
            halo.circleRadius = zoomScale([11: 14, 15: 22, 18: 30])
            halo.circleStrokeColor = NSExpression(format: "CAST(color, 'UIColor')")
            halo.circleStrokeWidth = NSExpression(forConstantValue: 1.5)
            halo.circlePitchAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(halo)

            let icon = MLNSymbolStyleLayer(identifier: "bus-icon", source: src)
            icon.iconImageName = NSExpression(forKeyPath: "icon")
            icon.iconRotation = NSExpression(forKeyPath: "bearing")
            icon.iconRotationAlignment = NSExpression(forConstantValue: "map")
            icon.iconPitchAlignment = NSExpression(forConstantValue: "map")
            icon.iconScale = zoomScale([11: 0.5, 14: 0.75, 16: 1.0, 18: 1.4])
            icon.iconOpacity = NSExpression(forKeyPath: "opacity")
            icon.iconAllowsOverlap = NSExpression(forConstantValue: true)
            icon.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            style.addLayer(icon)

            let label = MLNSymbolStyleLayer(identifier: "bus-label", source: src)
            label.text = NSExpression(forKeyPath: "label")
            label.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
            label.textFontSize = zoomScale([11: 9, 14: 11, 17: 13])
            label.textColor = NSExpression(format: "CAST(textColor, 'UIColor')")
            label.textHaloColor = NSExpression(format: "CAST(color, 'UIColor')")
            label.textHaloWidth = NSExpression(forConstantValue: 2.5)
            label.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -2.2)))
            label.textOpacity = NSExpression(forKeyPath: "opacity")
            label.textAllowsOverlap = NSExpression(forConstantValue: true)
            label.textIgnoresPlacement = NSExpression(forConstantValue: true)
            label.minimumZoomLevel = 12.5        // de departe doar autobuzele, fără zeci de etichete
            style.addLayer(label)

            startLoops()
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

        @objc private func appActive() { live.motion.resync(); tick(); link?.isPaused = false; ticker?.fireDate = Date() }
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
                // camera merge odată cu autobuzul, liniar, 1 s (ca la Uber: harta se mișcă în jurul markerului)
                let cam = map.camera
                cam.centerCoordinate = p.coordinate
                map.setCamera(cam, withDuration: 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
            }
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard let map, let source else { return }
            let t = l.targetTimestamp
            // nimic nu se mișcă și harta stă → nu redesenăm (economie)
            guard t < redrawUntil || live.motion.anyMoving(now: Date().timeIntervalSince1970) else { return }
            let dt = lastFrame > 0 ? min(0.2, t - lastFrame) : 0.033
            lastFrame = t
            let now = Date().timeIntervalSince1970 + (t - CACurrentMediaTime())
            let sel = selectedID.wrappedValue
            let vb = map.visibleCoordinateBounds
            let padLat = (vb.ne.latitude - vb.sw.latitude) * 0.25, padLon = (vb.ne.longitude - vb.sw.longitude) * 0.25
            guard let style = map.style else { return }
            var features: [MLNPointFeature] = []
            for (id, v) in live.vehicles {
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
                let stale = live.gpsAge(id) > 60
                f.attributes = [
                    "id": id, "icon": name, "bearing": br, "label": v.label, "sel": id == sel,
                    "color": hex, "textColor": v.route_text_color ?? "#FFFFFF",
                    "opacity": v.route_id == nil ? 0.5 : stale ? 0.65 : 1.0,
                ]
                features.append(f)
            }
            source.shape = MLNShapeCollectionFeature(shapes: features)
        }

        // MARK: Camera
        func cameraFollow(_ id: String?) {
            if let id { if camera != .follow(id) { camera = .follow(id); tick() } }
            else if case .follow = camera { camera = .user }
        }

        func locateMe() {
            guard let map else { return }
            following.wrappedValue = false
            camera = .myLocation
            map.showsUserLocation = true
            map.setUserTrackingMode(.follow, animated: true, completionHandler: nil)
        }

        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            // utilizatorul mișcă harta cu degetul → el devine proprietarul camerei
            let gesture: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom, .gestureTilt]
            if !reason.intersection(gesture).isEmpty, camera != .user {
                camera = .user
                if following.wrappedValue { DispatchQueue.main.async { self.following.wrappedValue = false } }
            }
            redrawUntil = CACurrentMediaTime() + 0.5
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) { redrawUntil = CACurrentMediaTime() + 0.3 }
        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) { updateFrameRate() }

        // MARK: Apăsare
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let p = g.location(in: map)
            let rect = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)   // țintă 44 pt (Apple HIG)
            let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["bus-icon", "bus-label", "bus-sel"]).first
            let id = hit?.attribute(forKey: "id") as? String
            selectedID.wrappedValue = id
            if id == nil { following.wrappedValue = false }
            if let id, let pose = live.motion.pose(id, now: Date().timeIntervalSince1970) {
                camera = .user
                map.setCenter(pose.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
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
