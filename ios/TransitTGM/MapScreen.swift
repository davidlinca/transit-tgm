import SwiftUI
import MapLibre

/// Ecranul principal: o singură hartă + un panou jos (direcția Uber/Bolt/Google Maps).
/// Etapa 1: autobuzele live, mișcare nativă la 60 fps, apăsare pe autobuz → card.
struct MapScreen: View {
    @Environment(LiveStore.self) private var live
    @Environment(\.colorScheme) private var scheme
    @State private var selectedID: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            TransitMapView(selectedID: $selectedID, dark: scheme == .dark)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                if let id = selectedID, let v = live.vehicles[id] {
                    VehicleCard(vehicle: v) { selectedID = nil }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                StatusPill(count: live.vehicles.count, error: live.error)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .animation(.spring(duration: 0.35), value: selectedID)
        }
        .sensoryFeedback(.selection, trigger: selectedID)
    }
}

private struct StatusPill: View {
    let count: Int
    let error: String?
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(error == nil ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(error ?? "\(count) autobuze live").font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct VehicleCard: View {
    let vehicle: Vehicle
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

struct TransitMapView: UIViewRepresentable {
    @Environment(LiveStore.self) private var live
    @Binding var selectedID: String?
    let dark: Bool

    func makeCoordinator() -> Coordinator { Coordinator(live: live, selectedID: $selectedID) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: dark ? Config.styleDark : Config.styleLight)
        map.setCenter(CLLocationCoordinate2D(latitude: Config.center.lat, longitude: Config.center.lon), zoomLevel: 13, animated: false)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.compassViewPosition = .topRight
        map.showsUserLocation = true
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.map = map
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let url = dark ? Config.styleDark : Config.styleLight
        if map.styleURL != url { map.styleURL = url }
        context.coordinator.selectedID = $selectedID
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let live: LiveStore
        var selectedID: Binding<String?>
        weak var map: MLNMapView?
        private var source: MLNShapeSource?
        private var models: MLNShapeSource?
        private var link: CADisplayLink?
        private var offsets: [String: (Double, Double)] = [:]   // decalaj anti-suprapunere, netezit (metri)

        init(live: LiveStore, selectedID: Binding<String?>) { self.live = live; self.selectedID = selectedID }
        deinit { link?.invalidate() }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            hidePOIs(style)
            let src = MLNShapeSource(identifier: "vehicles", shape: nil, options: nil)
            style.addSource(src)
            source = src

            // De aproape: macheta 3D (umbră + caroserie în culoarea liniei, geamuri, acoperiș)
            let mdl = MLNShapeSource(identifier: "models", shape: nil, options: nil)
            style.addSource(mdl)
            models = mdl
            let shadow = MLNFillStyleLayer(identifier: "veh-shadow", source: mdl)
            shadow.predicate = NSPredicate(format: "kind == 'shadow'")
            shadow.fillColor = NSExpression(forConstantValue: UIColor.black)
            shadow.fillOpacity = NSExpression(forConstantValue: 0.18)
            shadow.minimumZoomLevel = Float(BusModel.minZoom)
            style.addLayer(shadow)
            let body = MLNFillExtrusionStyleLayer(identifier: "veh-model", source: mdl)
            body.predicate = NSPredicate(format: "kind == 'body'")
            body.fillExtrusionColor = NSExpression(format: "CAST(color, 'UIColor')")
            body.fillExtrusionBase = NSExpression(forKeyPath: "base")
            body.fillExtrusionHeight = NSExpression(forKeyPath: "height")
            body.fillExtrusionOpacity = NSExpression(forConstantValue: 0.96)
            body.fillExtrusionHasVerticalGradient = NSExpression(forConstantValue: true)
            body.minimumZoomLevel = Float(BusModel.minZoom)
            style.addLayer(body)

            // De departe: cerc cu numărul liniei
            let dot = MLNCircleStyleLayer(identifier: "veh-dot", source: src)
            dot.maximumZoomLevel = Float(BusModel.minZoom)
            dot.circleColor = NSExpression(format: "CAST(color, 'UIColor')")
            dot.circleRadius = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                                            [11: 8, 15: 13, 18: 18])
            dot.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
            dot.circleStrokeWidth = NSExpression(forConstantValue: 2.5)
            dot.circleOpacity = NSExpression(forKeyPath: "opacity")
            dot.circlePitchAlignment = NSExpression(forConstantValue: "map")
            style.addLayer(dot)

            // Eticheta cu numărul liniei: de departe în cerc, de aproape deasupra machetei (cu contur în culoarea liniei).
            // Două straturi cu valori constante – MapLibre iOS nu acceptă offset (CGVector) variabil după zoom.
            func makeLabel(_ id: String, above: Bool) -> MLNSymbolStyleLayer {
                let l = MLNSymbolStyleLayer(identifier: id, source: src)
                l.text = NSExpression(forKeyPath: "label")
                l.textFontNames = NSExpression(forConstantValue: ["Noto Sans Bold"])
                l.textFontSize = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                                              [11: 10, 15: 12, 18: 15])
                l.textColor = NSExpression(format: "CAST(textColor, 'UIColor')")
                l.textAllowsOverlap = NSExpression(forConstantValue: true)
                l.textIgnoresPlacement = NSExpression(forConstantValue: true)
                if above {
                    l.minimumZoomLevel = Float(BusModel.minZoom)
                    l.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -2.6)))
                    l.textHaloColor = NSExpression(format: "CAST(color, 'UIColor')")
                    l.textHaloWidth = NSExpression(forConstantValue: 3)
                } else {
                    l.maximumZoomLevel = Float(BusModel.minZoom)
                }
                return l
            }
            style.addLayer(makeLabel("veh-label", above: false))
            style.addLayer(makeLabel("veh-label-3d", above: true))

            if link == nil {
                let l = CADisplayLink(target: self, selector: #selector(frame))
                // 30 fps: la ~5 m/s un autobuz se mută sub un pixel între cadre – arată la fel de lin, cu jumătate din baterie
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                l.add(to: .main, forMode: .common)
                link = l
            }
        }

        /// Harta de bază mai liniștită: fără magazine/restaurante (ca la Uber/Bolt), autobuzele ies în evidență.
        private func hidePOIs(_ style: MLNStyle) {
            for layer in style.layers where layer.identifier.contains("poi") { layer.isVisible = false }
        }

        @objc private func frame() {
            guard let source, let map else { return }
            let poses = live.motion.frame()
            var features: [MLNPointFeature] = []
            features.reserveCapacity(poses.count)
            let sel = selectedID.wrappedValue
            let zoom = map.zoomLevel, showModels = zoom >= BusModel.minZoom - 0.3, k = BusModel.scale(zoom: zoom)

            // Anti-suprapunere doar pentru machetele din ecran (+ margine); decalajul se schimbă lin (~0,5 s)
            var shift: [String: CLLocationCoordinate2D] = [:]
            var bodies: [MLNShape & MLNFeature] = []
            if showModels {
                let bb = map.visibleCoordinateBounds, c0 = map.centerCoordinate
                let padLat = (bb.ne.latitude - bb.sw.latitude) * 0.2, padLon = (bb.ne.longitude - bb.sw.longitude) * 0.2
                let mLon = 111_320 * cos(c0.latitude * .pi / 180)
                var items: [BusModel.Item] = []
                for (id, p) in poses where live.vehicles[id] != nil {
                    let c = p.coordinate
                    guard c.latitude > bb.sw.latitude - padLat, c.latitude < bb.ne.latitude + padLat,
                          c.longitude > bb.sw.longitude - padLon, c.longitude < bb.ne.longitude + padLon else { continue }
                    let b = p.bearing * .pi / 180
                    items.append(.init(id: id, x: (c.longitude - c0.longitude) * mLon, y: (c.latitude - c0.latitude) * 111_320, fx: sin(b), fy: cos(b)))
                }
                var seen = Set<String>()
                for it in BusModel.declutter(items, scale: k) {
                    var cur = offsets[it.id] ?? (it.ox, it.oy)
                    cur.0 += (it.ox - cur.0) * 0.12; cur.1 += (it.oy - cur.1) * 0.12
                    offsets[it.id] = cur; seen.insert(it.id)
                    guard let p = poses[it.id], let v = live.vehicles[it.id] else { continue }
                    let c = CLLocationCoordinate2D(latitude: p.coordinate.latitude + cur.1 / 111_320, longitude: p.coordinate.longitude + cur.0 / mLon)
                    shift[it.id] = c
                    let color = v.route_color ?? "#94A3B8"
                    var ring = BusModel.place(BusModel.shadow, at: c, bearing: p.bearing, scale: k)
                    let sh = MLNPolygonFeature(coordinates: &ring, count: UInt(ring.count))
                    sh.attributes = ["kind": "shadow"]
                    bodies.append(sh)
                    for part in BusModel.parts {
                        var r = BusModel.place(part.shape, at: c, bearing: p.bearing, scale: k)
                        let f = MLNPolygonFeature(coordinates: &r, count: UInt(r.count))
                        f.attributes = ["kind": "body", "id": it.id, "color": part.color ?? color, "base": part.base * k, "height": part.top * k]
                        bodies.append(f)
                    }
                }
                offsets = offsets.filter { seen.contains($0.key) }
            } else if !offsets.isEmpty { offsets.removeAll() }
            models?.shape = MLNShapeCollectionFeature(shapes: bodies)

            // Doar autobuzele din ecran (+ jumătate de ecran margine) – restul nu se desenează oricum
            let vb = map.visibleCoordinateBounds
            let mLat = (vb.ne.latitude - vb.sw.latitude) * 0.5, mLon2 = (vb.ne.longitude - vb.sw.longitude) * 0.5
            for (id, pose) in poses {
                guard let v = live.vehicles[id] else { continue }
                let c = pose.coordinate
                guard id == sel || (c.latitude > vb.sw.latitude - mLat && c.latitude < vb.ne.latitude + mLat
                      && c.longitude > vb.sw.longitude - mLon2 && c.longitude < vb.ne.longitude + mLon2) else { continue }
                let f = MLNPointFeature()
                f.coordinate = shift[id] ?? pose.coordinate
                let stale = Date().timeIntervalSince(v.gps_ts) > 60
                f.attributes = [
                    "id": id,
                    "label": v.label,
                    "color": v.route_color ?? "#94A3B8",
                    "textColor": v.route_text_color ?? "#FFFFFF",
                    "opacity": (v.route_id == nil ? 0.45 : 1.0) * (stale ? 0.6 : 1.0) * (sel == nil || sel == id ? 1 : 0.75),
                    "bearing": pose.bearing,
                ]
                features.append(f)
            }
            source.shape = MLNShapeCollectionFeature(shapes: features)
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let p = g.location(in: map)
            let rect = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)   // țintă de 44 pt (Apple HIG)
            let hit = map.visibleFeatures(in: rect, styleLayerIdentifiers: ["veh-dot", "veh-label", "veh-label-3d", "veh-model"]).first
            selectedID.wrappedValue = hit?.attribute(forKey: "id") as? String
            if let id = selectedID.wrappedValue, let pose = live.motion.frame()[id] {
                map.setCenter(pose.coordinate, zoomLevel: max(map.zoomLevel, 15.5), animated: true)
            }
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
