import SwiftUI
import UIKit
import MapLibre
import CoreLocation

/// Harta (MapLibre Native). Coordonatorul doar leagă componentele (ca la Uber):
/// - StopLayer: traseul liniei alese + stațiile;   - FollowLayer: urmărirea până la stația ta;
/// - RoutePulse: ruta care pulsează (linia aleasă / drumul autobuzului spre stația ta);
/// - BusLayer: autobuzele (plate; 3D doar în harta imersivă);   - UserLayer: punctul albastru (al nostru, filtrat);
/// - CameraController: un singur proprietar al camerei;   - MapTap: cine câștigă o apăsare.
/// Harta nu se rotește (nordul mereu sus): macheta e randată cu lumina fixă, iar fără busolă o hartă rotită
/// nu mai are cum să fie îndreptată. Înclinarea e permisă doar în modul 3D.
struct TransitMapView: UIViewRepresentable {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(LocationService.self) private var location
    let styleURL: URL
    let fallbackURL: URL
    let darkMap: Bool
    /// Autobuzele fără cursă (garaj / tranzit): ascunse; vizibile doar din opțiunile de testare.
    let showIdle: Bool
    let is3D: Bool
    let locateTick: Int
    let bottomInset: CGFloat
    let energy: EnergyMode
    /// Harta imersivă (3D, experimental): macheta autobuzelor; altfel autobuzele plate. Schimbarea refă harta.
    var immersive = false
    /// Harta e acoperită (panoul tras sus, căutare, setări, liste) → autobuzele se desenează cel mult de 2 ori pe secundă.
    var covered = false

    func makeCoordinator() -> Coordinator { Coordinator(live: live, app: app, location: location, immersive: immersive) }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: styleURL)
        map.setCenter(CLLocationCoordinate2D(latitude: Config.center.lat, longitude: Config.center.lon), zoomLevel: 13, animated: false)
        map.delegate = context.coordinator
        map.logoView.isHidden = true
        map.attributionButtonPosition = .bottomLeft
        map.compassView.compassVisibility = .hidden   // fără busolă (David, 9 dec)
        map.isRotateEnabled = false                   // nordul mereu sus (machetele au lumina fixă) – vezi mai sus
        map.isPitchEnabled = false                    // înclinarea doar în modul 3D
        map.showsUserLocation = false                 // punctul albastru e al nostru (UserLayer), nu al MapLibre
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
        c.covered = covered
        c.setActive(app.tab == .map)
        let wanted = c.failedStyles.contains(styleURL) ? fallbackURL : styleURL
        if map.styleURL != wanted { map.styleURL = wanted }
        if map.contentInset.bottom != bottomInset {
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0), animated: true, completionHandler: nil)
        }
        if locateTick != c.lastLocateTick { c.lastLocateTick = locateTick; c.camera.locateMe() }
        c.stops.setStops(app.lineFilter == nil ? catalog.platforms : [])     // stațiile mereu (13 dec: fără comutator)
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
        let user: UserLayer
        let pulse: RoutePulse
        let location: LocationService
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

        init(live: LiveStore, app: AppState, location: LocationService, immersive: Bool) {
            env = MapEnv(live: live, app: app)
            buses = BusLayer(env: env, immersive: immersive)
            stops = StopLayer(env: env)
            follow = FollowLayer(env: env)
            camera = CameraController(env: env)
            user = UserLayer(env: env, puck: location.puck)
            pulse = RoutePulse(env: env)
            self.location = location
            super.init()
            camera.requestTick = { [weak self] in self?.tick() }
            camera.userCoordinate = { [weak self] in self?.user.coordinate }
            camera.onLocate = { [weak self] in self?.location.locate() }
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
        // traseul liniei → urmărirea → unda rutei → cercul de precizie → stațiile → autobuzele → numerele liniilor →
        // pinul ales → bula cu minutele → punctul albastru. (Harta imersivă: stațiile peste machete, ca înainte.)
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            // hartă liniștită: fără POI-uri. Doar „poi” ca termen întreg (înainte `contains("poi")` ascundea și
            // „water_name_point_label”, adică numele râului Mureș – „point” conține „poi”)
            for layer in style.layers where Self.isPOI(layer.identifier) { layer.isVisible = false }
            env.styleChanged()
            stops.installRoute(style)
            follow.installLines(style)
            pulse.install(style)
            user.installHalo(style)
            // autobuzele plate stau PESTE stații (ca în Transit / Citymapper): un autobuz oprit în stație nu e acoperit de
            // punctul stației; machetele 3D (harta imersivă) stau sub pini, ca înainte
            if buses.immersive { buses.installBody(style); stops.installPins(style) } else { stops.installPins(style); buses.installBody(style) }
            buses.installLabels(style)
            stops.installSelected(style)
            follow.installETA(style)
            user.installPuck(style)

            // după schimbarea stilului: refacem datele straturilor
            if let b = stops.restore() { camera.fit(line: b) }
            env.threeD = false
            if want3D { set3D(true) }
            follow.reset()
            buses.reset()
            user.reset()
            pulse.reset()
            env.redrawUntil = CACurrentMediaTime() + 0.5
            startLoops()
        }

        static func isPOI(_ id: String) -> Bool { id.split(whereSeparator: { $0 == "_" || $0 == "-" }).contains("poi") }

        /// 3D: hartă înclinată + clădiri ridicate (din datele OpenMapTiles); autobuzele trec singure pe cadrele văzute din
        /// unghiul hărții înclinate (BusLayer).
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
            location.setMap(visible: on)               // GPS precis doar cât timp harta e pe ecran
            if on { env.live.motion.resync(); tick() } else { camera.released() }
        }

        @objc private func appActive() {
            guard active else { return }
            location.setMap(visible: true)
            env.live.motion.resync(); tick(); link?.isPaused = false
        }
        @objc private func appInactive() { link?.isPaused = true; location.setMap(visible: false); camera.released() }
        /// Memorie puțină: scoatem imaginile care se schimbă des (bulele) și nu mai sunt pe ecran.
        @objc private func memoryWarning() { if let style = map?.style { env.pruneTransient(in: style) } }

        /// De câte ori pe secundă mutăm autobuzele: după viteza reală a celui mai rapid autobuz din ecran (`FrameRate`),
        /// mai des cât timp se rotește / ocolește ceva sau se mișcă harta, cel mult 2/s când harta e acoperită.
        private var lastFPS: Float = -1
        private var lastAnimating = false
        private var cameraMoving = false
        var covered = false { didSet { if covered != oldValue { updateFrameRate() } } }
        private func updateFrameRate() {
            guard let link, let map else { return }
            var fps = FrameRate.buses(maxSpeed: buses.maxVisibleSpeed, metersPerPoint: map.metersPerPoint(atLatitude: map.centerCoordinate.latitude),
                                      mode: energy, animating: buses.animating || user.animating(CACurrentMediaTime()),
                                      cameraMoving: cameraMoving, covered: covered)
            // unda rutei: lină doar la 30+ cadre/s, dar numai cât durează unda (în pauză ritmul revine)
            if pulse.wantsFrames { fps = max(fps, energy == .fluid ? 60 : 30) }
            MapDiagnostics.shared.target(fps: fps, speed: buses.maxVisibleSpeed, dodging: buses.dodging)
            guard fps != lastFPS else { return }
            lastFPS = fps
            link.preferredFrameRateRange = CAFrameRateRange(minimum: max(1, fps / 2), maximum: fps, preferred: fps)
        }

        private func tick() {
            guard active, UIApplication.shared.applicationState == .active else { return }
            let t0 = CACurrentMediaTime()
            env.live.motion.tick()
            buses.prune()
            if let style = map?.style { env.pruneTransient(in: style) }
            let now = Date().timeIntervalSince1970
            let fit = follow.update(now: now)
            camera.tick(fit: fit, now: now)
            updatePulse()
            if UserDefaults.standard.bool(forKey: "diag") { reportField(now: now) }
            updateFrameRate()
            MapDiagnostics.shared.tick(ms: (CACurrentMediaTime() - t0) * 1000)
        }

        @objc private func frame(_ l: CADisplayLink) {
            guard active else { return }
            let t0 = CACurrentMediaTime()
            let now = Date().timeIntervalSince1970 + (l.targetTimestamp - t0)
            let updated = buses.render(l.targetTimestamp, now: now)
            let userUpdated = user.render(l.targetTimestamp)
            let pulseUpdated = pulse.render(l.targetTimestamp)
            MapDiagnostics.shared.frame(ms: (CACurrentMediaTime() - t0) * 1000, updated: updated || userUpdated || pulseUpdated,
                                        buses: buses.drawn, images: env.images.count)
            // o rotire / ocolire / undă / mers al punctului albastru a început sau s-a terminat → ritmul se schimbă imediat
            let anim = buses.animating || user.animating(l.targetTimestamp) || pulse.wantsFrames
            if anim != lastAnimating { lastAnimating = anim; updateFrameRate() }
        }

        /// Ce drum pulsează: întâi autobuzul urmărit spre stația ta, altfel linia aleasă (sensul ales).
        /// Fără animație cu Reduce Motion, în Economie sau cât e harta acoperită.
        private func updatePulse() {
            let app = env.app, shapes = env.live.shapes
            pulse.enabled = !UIAccessibility.isReduceMotionEnabled && energy != .economy && !covered
            if let fr = follow.pulseRange, let shape = shapes.shapes[fr.shapeID] {
                pulse.set(path: shape, key: "f|" + fr.key, from: fr.from, to: fr.to)
            } else if let r = app.lineFilter, let p = app.currentPattern, let shape = shapes.shapes[p.shape_id] {
                pulse.set(path: shape, key: "l|" + r.route_id + "|" + p.shape_id)
            } else {
                pulse.set(path: nil, key: nil)
            }
        }

        /// Mod diagnostic: verificarea pe teren a estimării – cât de departe e autobuzul cel mai apropiat de tine, cum e
        /// DESENAT, cât de veche e poziția lui GPS și cât l-am dus înainte (12 dec, după testul din oraș al lui David).
        private func reportField(now: TimeInterval) {
            let d = MapDiagnostics.shared
            d.userAccuracy = user.accuracy
            d.userCompass = user.headingFromCompass
            guard let u = user.coordinate else { d.nearestBus = nil; return }
            let mLon = 111_320 * cos(u.latitude * .pi / 180)
            var best: (id: String, m: Double)?
            for (id, c) in buses.displayed where env.live.vehicles[id] != nil {
                let m = hypot((c.latitude - u.latitude) * 111_320, (c.longitude - u.longitude) * mLon)
                if best == nil || m < best!.m { best = (id, m) }
            }
            d.nearestBus = best.map { b in
                (label: env.live.vehicles[b.id]?.label ?? b.id, meters: b.m,
                 age: env.live.motion.dataAge(b.id, now: now), lead: env.live.motion.lead(b.id, now: now))
            }
        }

        // MARK: Camera
        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            // utilizatorul mișcă harta cu degetul → el devine proprietarul camerei
            let gesture: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut,
                                                  .gestureOneFingerZoom, .gestureTilt]
            if !reason.intersection(gesture).isEmpty { camera.userTookOver() }
            env.redrawUntil = CACurrentMediaTime() + 0.5
            if !cameraMoving { cameraMoving = true; updateFrameRate() }
        }

        func mapViewRegionIsChanging(_ mapView: MLNMapView) { env.redrawUntil = CACurrentMediaTime() + 0.3 }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            cameraMoving = false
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
            switch MapTap.resolve(at: g.location(in: map), map: map, env: env, stops: stops, buses: buses) {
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
