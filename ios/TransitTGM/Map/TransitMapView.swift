import SwiftUI
import UIKit
import MapLibre
import CoreLocation

/// Harta (MapLibre Native). Coordonatorul doar leagă componentele (ca la Uber):
/// - StopLayer: traseul liniei alese + stațiile;   - FollowLayer: urmărirea până la stația ta;
/// - BusLayer: autobuzele (macheta randată, 24 de direcții);   - CameraController: un singur proprietar al camerei;
/// - MapTap: cine câștigă o apăsare.
/// Harta nu se rotește (nordul mereu sus): macheta e randată cu lumina fixă, iar fără busolă o hartă rotită
/// nu mai are cum să fie îndreptată. Înclinarea e permisă doar în modul 3D.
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
        map.compassView.compassVisibility = .hidden   // fără busolă (David, 9 dec)
        map.isRotateEnabled = false                   // nordul mereu sus (machetele au lumina fixă) – vezi mai sus
        map.isPitchEnabled = false                    // înclinarea doar în modul 3D
        map.showsUserLocation = false                 // locația doar la cerere (buton) – economie de baterie
        map.preferredFramesPerSecond = energy == .fluid ? .maximum : .lowPower
        context.coordinator.env.darkMap = darkMap
        context.coordinator.env.energy = energy
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.env.darkMap = darkMap
        c.buses.showIdle = showIdle
        c.fallbackURL = fallbackURL
        c.energy = energy
        c.setActive(app.tab == .map)
        let wanted = c.failedStyles.contains(styleURL) ? fallbackURL : styleURL
        if map.styleURL != wanted { map.styleURL = wanted }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.camera.locateMe() }
        c.stops.setStops(showStops && app.lineFilter == nil ? catalog.platforms : [])
        c.want3D = is3D
        c.set3D(is3D)
        if let b = c.stops.setLine(app.lineFilter, pattern: app.currentPattern, platforms: catalog.platforms, shapes: live.shapes) {
            c.camera.fit(line: b)
        }
        c.camera.focus(stop: app.selectedStop)
        c.stops.showSelected(app.selectedStop)
        c.camera.follow(app.following ? app.selectedVehicleID : nil)
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        let env: MapEnv
        let buses: BusLayer
        let stops: StopLayer
        let follow: FollowLayer
        let camera: CameraController
        var lastLocateTick = 0
        var fallbackURL: URL?
        var want3D = false
        /// Stilurile care nu s-au încărcat (ex. fără internet la prima pornire) → folosim rezerva.
        var failedStyles = Set<URL>()
        var energy: EnergyMode = .normal {
            didSet {
                guard energy != oldValue else { return }
                env.energy = energy
                updateFrameRate()
                env.map?.preferredFramesPerSecond = energy == .fluid ? .maximum : .lowPower
            }
        }
        private var active = false
        private var link: CADisplayLink?
        private var ticker: Timer?
        private var map: MLNMapView? { env.map }

        init(live: LiveStore, app: AppState) {
            env = MapEnv(live: live, app: app)
            buses = BusLayer(env: env)
            stops = StopLayer(env: env)
            follow = FollowLayer(env: env)
            camera = CameraController(env: env)
            super.init()
            camera.requestTick = { [weak self] in self?.tick() }
        }
        deinit { link?.invalidate(); ticker?.invalidate(); NotificationCenter.default.removeObserver(self) }

        func attach(_ map: MLNMapView) {
            env.map = map
            let nc = NotificationCenter.default
            nc.addObserver(self, selector: #selector(appActive), name: UIApplication.didBecomeActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)
            nc.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        }

        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
            guard let url = mapView.styleURL, url != fallbackURL, let fb = fallbackURL else { return }
            failedStyles.insert(url)
            mapView.styleURL = fb
        }

        // MARK: Stil + straturi (refăcute la fiecare schimbare de stil). Ordinea, de jos în sus:
        // traseul liniei → urmărirea → autobuzele → pinii stațiilor → stațiile liniei → insignele → pinul ales → bula.
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            // hartă liniștită: fără POI-uri. Doar „poi” ca termen întreg (înainte `contains("poi")` ascundea și
            // „water_name_point_label”, adică numele râului Mureș – „point” conține „poi”)
            for layer in style.layers where Self.isPOI(layer.identifier) { layer.isVisible = false }
            env.styleChanged()
            stops.installRoute(style)
            follow.installLines(style)
            buses.installBody(style)
            stops.installPins(style)
            buses.installLabels(style)
            stops.installSelected(style)
            follow.installETA(style)

            // după schimbarea stilului: refacem datele straturilor
            if let b = stops.restore() { camera.fit(line: b) }
            env.threeD = false
            if want3D { set3D(true) }
            follow.reset()
            buses.reset()
            env.redrawUntil = CACurrentMediaTime() + 0.5
            startLoops()
        }

        static func isPOI(_ id: String) -> Bool { id.split(whereSeparator: { $0 == "_" || $0 == "-" }).contains("poi") }

        /// 3D: hartă înclinată + clădiri ridicate (din datele OpenMapTiles) + macheta ridicată de aproape.
        func set3D(_ on: Bool) {
            guard on != env.threeD, let map, let style = map.style else { return }
            env.threeD = on
            if on, style.layer(withIdentifier: "3d-buildings") == nil, let omt = style.source(withIdentifier: "openmaptiles") {
                let b = MLNFillExtrusionStyleLayer(identifier: "3d-buildings", source: omt)
                b.sourceLayerIdentifier = "building"
                b.fillExtrusionColor = NSExpression(forConstantValue: env.darkMap ? UIColor(white: 0.2, alpha: 1) : UIColor(white: 0.88, alpha: 1))
                b.fillExtrusionHeight = NSExpression(forKeyPath: "render_height")
                b.fillExtrusionBase = NSExpression(forKeyPath: "render_min_height")
                b.fillExtrusionOpacity = NSExpression(forConstantValue: 0.75)
                b.minimumZoomLevel = 14
                if let below = style.layer(withIdentifier: "route-casing") { style.insertLayer(b, below: below) } else { style.addLayer(b) }
            }
            style.layer(withIdentifier: "3d-buildings")?.isVisible = on
            map.isPitchEnabled = on
            camera.setPitch(on)
            env.redrawUntil = CACurrentMediaTime() + 0.6
            updateFrameRate()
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

        /// Harta lucrează doar când e pe ecran: pe celelalte pagini calculul și desenarea se opresc.
        func setActive(_ on: Bool) {
            guard on != active else { return }
            active = on
            link?.isPaused = !on
            if on { env.live.motion.resync(); tick() } else { camera.released() }
        }

        @objc private func appActive() { guard active else { return }; env.live.motion.resync(); tick(); link?.isPaused = false }
        @objc private func appInactive() { link?.isPaused = true; camera.released() }
        /// Memorie puțină: scoatem din stil machetele colorate care nu sunt pe ecran (se refac la nevoie).
        @objc private func memoryWarning() { if let style = map?.style { env.evictModels(in: style, keep: 0, idle: 2) } }

        /// O imagine lipsă din stil (ex. o machetă scoasă de bugetul de memorie, dar încă cerută de un autobuz
        /// desenat): o refacem pe loc, în loc să dispară autobuzul de pe hartă.
        func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? {
            guard let m = BusSprite.parseBus3DName(imageName),
                  let img = BusSprite.bus3D(color: UIColor(hex: m.hex) ?? .systemGray, index: m.index) else { return nil }
            env.images.insert(imageName)
            env.touchModel(imageName, at: CACurrentMediaTime())
            return img
        }

        /// De câte ori pe secundă mutăm autobuzele: după modul de consum și zoom (`EnergyMode.busFPS`).
        @objc private func updateFrameRate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let link = self.link else { return }
                let z = self.map?.zoomLevel ?? 14
                var fps = self.energy.busFPS(zoom: z)
                if self.env.threeD, z >= 15.5 { fps = min(fps, self.energy == .fluid ? 20 : 10) }   // macheta ridicată costă mai mult
                link.preferredFrameRateRange = CAFrameRateRange(minimum: max(1, fps / 2), maximum: fps, preferred: fps)
            }
        }

        private func tick() {
            guard active, UIApplication.shared.applicationState == .active else { return }
            let t0 = CACurrentMediaTime()
            env.live.motion.tick()
            buses.prune()
            if let style = map?.style { env.evictModels(in: style) }
            let now = Date().timeIntervalSince1970
            let fit = follow.update(now: now)
            camera.tick(fit: fit, now: now)
            MapDiagnostics.shared.tick(ms: (CACurrentMediaTime() - t0) * 1000)
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard active else { return }
            let t0 = CACurrentMediaTime()
            let now = Date().timeIntervalSince1970 + (l.targetTimestamp - t0)
            let updated = buses.render(l.targetTimestamp, now: now)
            MapDiagnostics.shared.frame(ms: (CACurrentMediaTime() - t0) * 1000, updated: updated,
                                        buses: buses.drawn, images: env.images.count, models: env.modelCount)
        }

        // MARK: Camera
        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            // utilizatorul mișcă harta cu degetul → el devine proprietarul camerei
            let gesture: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut,
                                                  .gestureOneFingerZoom, .gestureTilt]
            if !reason.intersection(gesture).isEmpty { camera.userTookOver() }
            env.redrawUntil = CACurrentMediaTime() + 0.5
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) { env.redrawUntil = CACurrentMediaTime() + 0.3 }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            updateFrameRate()
            let c = mapView.centerCoordinate, b = mapView.visibleCoordinateBounds
            let r = CLLocation(latitude: c.latitude, longitude: c.longitude)
                .distance(from: CLLocation(latitude: b.ne.latitude, longitude: b.ne.longitude))
            env.app.mapCenter = (c.latitude, c.longitude, max(250, min(r, 1500)))
        }

        // MARK: Apăsare
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map else { return }
            let app = env.app
            switch MapTap.resolve(at: g.location(in: map), map: map, env: env, stops: stops) {
            case .bus(let id, let c)?:
                app.selectedStop = nil
                if id != app.selectedVehicleID { app.followStop = nil; app.followRemaining = nil }
                app.selectedVehicleID = id
                camera.center(on: c)
            case .stop(let stop)?:
                app.clearVehicle()
                app.selectedStop = stop
            case .followStop?:
                if let fs = app.followStop { app.clearVehicle(); app.selectedStop = fs.platform }
            case nil:
                app.clearVehicle(); app.selectedStop = nil
            }
            env.redrawUntil = CACurrentMediaTime() + 0.5
        }
    }
}
