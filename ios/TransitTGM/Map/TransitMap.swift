import SwiftUI
import MapKit

/// Harta (MapKit, nativă – 17 dec): fundalul permanent al aplicației, cu foaia de jos peste ea (ca Apple Maps).
/// Coordonatorul doar leagă componentele (ca la Uber):
/// - BusController: autobuzele (now-casting, ocolire, direcție) – adnotări mutate din display link;
/// - StopController: stațiile pe niveluri, ale orașului sau ale liniei alese;
/// - RouteController: traseul liniei alese, urmărirea până la stația ta, bula cu minutele;
/// - PulseController: unda pe rută;   - CameraDirector: un singur proprietar al camerei.
/// Punctul albastru e al MapKit (nativ), harta e stilul standard „estompat” (fără puncte de interes): culorile
/// liniilor ies în față, iar tema și limba urmează telefonul.
struct TransitMap: UIViewRepresentable {
    @Environment(LiveStore.self) private var live
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(LocationService.self) private var location
    @Environment(EnergyStore.self) private var energy
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Opțiunile de testare („Despre” → apăsare lungă pe „Versiune”).
    @AppStorage("devShowIdle") private var showIdle = false
    @AppStorage("diag") private var diag = false

    func makeCoordinator() -> MapCoordinator { MapCoordinator(live: live, app: app, location: location) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        context.coordinator.attach(map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.energy = energy.mode
        c.buses.showIdle = showIdle
        c.diag = diag
        c.reduceMotion = reduceMotion
        c.routes.dark = scheme == .dark
        c.sync(catalog: catalog)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: MapCoordinator) { coordinator.detach() }
}

final class MapCoordinator: NSObject, MKMapViewDelegate {
    let live: LiveStore
    let app: AppState
    let location: LocationService
    let buses: BusController
    let stops = StopController()
    let routes: RouteController
    let pulse = PulseController()
    let camera: CameraDirector
    private(set) weak var map: MKMapView?

    var diag = false
    var reduceMotion = false { didSet { updatePulse(); routes.reduceMotion = reduceMotion } }
    var energy: EnergyMode = .normal {
        didSet {
            guard energy != oldValue else { return }
            live.motion.horizon = energy == .economy ? 45 : 30
            applyUserLocation()
            updateFrameRate()
        }
    }

    private var active = false
    private var link: CADisplayLink?
    private var ticker: Timer?
    private var cameraMoving = false
    private var covered = false
    private var lastFPS: Float = -1
    private var lastAnimating = false
    /// Sincronizarea selecției cu foaia: schimbările făcute de noi nu sunt tratate ca apăsări.
    private var programmatic = false
    private var lastSelection: String?
    private var lastFollowing: String?
    private var lastLocateTick = 0
    private var lastSheet: CGFloat = -1
    private var lastFitLine: String?
    private var lastSig = ""
    /// Economie: punctul albastru doar 30 s după „locația mea” (GPS-ul nu stă pornit).
    private var locateUntil: Date?
    private var observers: [NSObjectProtocol] = []

    init(live: LiveStore, app: AppState, location: LocationService) {
        self.live = live
        self.app = app
        self.location = location
        buses = BusController(live: live, app: app)
        routes = RouteController(live: live, app: app)
        camera = CameraDirector(app: app, live: live)
        super.init()
        camera.requestTick = { [weak self] in self?.tick() }
    }

    func attach(_ map: MKMapView) {
        self.map = map
        buses.map = map; stops.map = map; routes.map = map; camera.map = map
        pulse.carrier = { [weak routes] in routes?.pulseCarrier }
        map.delegate = self
        map.register(BusAnnotationView.self, forAnnotationViewWithReuseIdentifier: BusAnnotationView.reuseID)
        map.register(StopAnnotationView.self, forAnnotationViewWithReuseIdentifier: StopAnnotationView.reuseID)
        map.register(EtaBubbleView.self, forAnnotationViewWithReuseIdentifier: EtaBubbleView.reuseID)

        // harta standard, estompată, fără puncte de interes și fără trafic: liniile și autobuzele ies în față
        let cfg = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        cfg.pointOfInterestFilter = .excludingAll
        cfg.showsTraffic = false
        map.preferredConfiguration = cfg
        map.selectableMapFeatures = []
        map.showsCompass = true
        map.showsScale = false
        map.isRotateEnabled = true
        map.isPitchEnabled = true
        map.tintColor = UIColor(Color.mapAccent)
        map.accessibilityLabel = String(localized: "Harta autobuzelor")
        map.setRegion(MKCoordinateRegion(center: Config.center, latitudinalMeters: 5_000, longitudinalMeters: 5_000), animated: false)
        if let b = MKMapView.CameraBoundary(coordinateRegion: MKCoordinateRegion(center: Config.center, latitudinalMeters: 70_000, longitudinalMeters: 70_000)) {
            map.setCameraBoundary(b, animated: false)
        }
        if let z = MKMapView.CameraZoomRange(minCenterCoordinateDistance: 150, maxCenterCoordinateDistance: 150_000) {
            map.setCameraZoomRange(z, animated: false)
        }
        applyUserLocation()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.setActive(true) })
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.setActive(false) })
        startLoops()
        setActive(UIApplication.shared.applicationState == .active)
    }

    func detach() {
        link?.invalidate(); link = nil
        ticker?.invalidate(); ticker = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
    }

    // MARK: Sincronizarea cu foaia (rulează la fiecare schimbare observată de SwiftUI – doar ce s-a schimbat)
    func sync(catalog: CatalogStore) {
        guard let map else { return }
        let isCovered = app.detent == .large || app.searching
        // foaia: logo-ul și „Mențiuni legale” ale Apple (și busola) rămân deasupra ei; cu foaia sus nu le mutăm.
        // Marginile se schimbă o dată, după ce foaia s-a oprit (nu la fiecare cadru cât e trasă cu degetul).
        let sheet = app.sheetHeight
        if !isCovered, sheet > 0, abs(sheet - lastSheet) > 0.5 {
            lastSheet = sheet
            marginWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self, let map = self.map, !self.covered, abs(self.app.sheetHeight - sheet) < 1 else { return }
                let bottom = max(8, min(sheet, map.bounds.height * 0.7) - map.safeAreaInsets.bottom + 6)
                self.setMargins(UIEdgeInsets(top: 8, left: 10, bottom: bottom, right: 10))
            }
            marginWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
        }
        if isCovered != covered { covered = isCovered; updatePulse(); updateFrameRate(); coveredChanged() }

        // stațiile orașului (ascunse cât e aleasă o linie) și linia aleasă
        let line = app.lineFilter
        stops.setCity(line == nil ? catalog.platforms : [])
        let pattern = app.currentPattern
        let lineKey = line.map { "\($0.route_id)|\(pattern?.shape_id ?? "-")|\(live.shapesVersion)|\(catalog.platforms.count)" }
        if lineKey != routes.lineKey {
            var coords: [CLLocationCoordinate2D] = []
            var lineStops: [Platform] = []
            if let pattern {
                coords = live.shapes.shapes[pattern.shape_id]?.coords
                    ?? (pattern.coords ?? []).compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
                lineStops = Self.platforms(of: pattern, coords: coords, catalog: catalog)
            }
            let color = UIColor(hex: line?.display_color) ?? .systemTeal
            let rect = routes.setLine(key: pattern == nil ? nil : lineKey, coords: coords, color: color)
            if routes.drawing { updateFrameRate() }                  // desenarea traseului: cadre imediat, nu la secunda următoare
            stops.setLine(key: pattern == nil ? nil : lineKey, stops: lineStops, color: line?.display_color ?? "#0F766E")
            buses.sync(now: Date().timeIntervalSince1970)
            let fitKey = line.map { "\($0.route_id)|\(pattern?.direction_id ?? -1)" }
            if let rect, fitKey != lastFitLine { lastFitLine = fitKey; camera.fit(line: rect) }
            if line == nil { lastFitLine = nil }
        }

        applySelection()

        // urmărirea (din foaie: pornită / oprită)
        let followID = app.following ? app.selectedVehicleID : nil
        if followID != lastFollowing { lastFollowing = followID; camera.follow(followID) }
        camera.focus(stop: app.selectedVehicleID == nil ? app.selectedStop : nil)

        if app.locateTick != lastLocateTick {
            lastLocateTick = app.locateTick
            if energy == .economy { locateUntil = Date().addingTimeInterval(30); applyUserLocation() }
            camera.locateMe(user: userCoordinate)
        }
        // stația ta / autobuzul ales s-au schimbat → traseul rămas și bula imediat, nu la secunda următoare
        // (foaia trasă cu degetul schimbă doar înălțimea – atunci nu recalculăm nimic)
        let sig = "\(app.selectedVehicleID ?? "")|\(app.followStop?.platform.platform_id ?? "")|\(app.followStop?.arrival?.timeIntervalSince1970 ?? 0)|\(line?.route_id ?? "")|\(app.lineDirection)|\(live.shapesVersion)"
        if sig != lastSig { lastSig = sig; tick() }
    }

    /// MapKit își mută centrul camerei odată cu marginile: punem harta înapoi exact unde era (fără animație), ca foaia
    /// trasă cu degetul să nu tragă harta după ea.
    private func setMargins(_ m: UIEdgeInsets) {
        guard let map, map.layoutMargins != m else { return }
        let mid = CGPoint(x: map.bounds.midX, y: map.bounds.midY)
        let keep = map.convert(mid, toCoordinateFrom: map)
        map.layoutMargins = m
        map.layoutIfNeeded()
        guard map.bounds.width > 0, CLLocationCoordinate2DIsValid(keep) else { return }
        let now = map.convert(keep, toPointTo: map)
        let dx = now.x - mid.x, dy = now.y - mid.y
        guard dx.isFinite, dy.isFinite, hypot(dx, dy) > 0.5 else { return }
        let anchor = map.convert(map.centerCoordinate, toPointTo: map)
        let c = map.convert(CGPoint(x: anchor.x + dx, y: anchor.y + dy), toCoordinateFrom: map)
        guard CLLocationCoordinate2DIsValid(c) else { return }
        map.setCenter(c, animated: false)
    }

    /// Stațiile liniei, în ordine: peronul (partea corectă a străzii); altfel punctul de pe traseu.
    static func platforms(of p: RoutePattern, coords: [CLLocationCoordinate2D], catalog: CatalogStore) -> [Platform] {
        let byID = Dictionary(catalog.platforms.map { ($0.platform_id, $0) }, uniquingKeysWith: { a, _ in a })
        let shape = RouteShape(lonLat: coords.map { [$0.longitude, $0.latitude] })
        return (p.stops ?? []).compactMap { s in
            if let pid = s.platform_id, let pl = byID[pid] { return pl }
            guard let a = s.along_m, shape.coords.count > 1 else { return nil }
            let c = shape.point(at: a).0
            return Platform(platform_id: s.platform_id ?? "\(p.shape_id)#\(s.seq)", stop_id: s.stop_id, name: s.name,
                            lat: c.latitude, lon: c.longitude, routes: nil, toward: p.toward)
        }
    }

    /// Selecția de pe hartă urmează foaia (autobuzul / stația din vârful ei).
    private func applySelection() {
        guard let map else { return }
        let wanted: MKAnnotation? = {
            if let id = app.selectedVehicleID { return buses.annotation(id) }
            if let s = app.selectedStop { return stops.annotation(for: s) }
            return nil
        }()
        let key = app.selectedVehicleID.map { "bus:" + $0 } ?? app.selectedStop.map { "stop:" + $0.platform_id }
        let current = map.selectedAnnotations.first
        if key == lastSelection, (wanted == nil) == (current == nil), wanted === current { return }
        programmatic = true
        for a in map.selectedAnnotations where a !== wanted { map.deselectAnnotation(a, animated: true) }
        if let wanted, current !== wanted { map.selectAnnotation(wanted, animated: true) }
        programmatic = false
        if wanted != nil || key == nil { lastSelection = key }
    }

    // MARK: Bucle: 1 Hz calcul, display link pentru mișcare
    private func startLoops() {
        if ticker == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            t.tolerance = 0.05
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
            l.add(to: .main, forMode: .common)
            l.isPaused = true
            link = l
        }
    }

    private func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        link?.isPaused = !on
        if on { live.motion.resync(); tick() } else { camera.released() }
    }

    private func tick() {
        guard active, let map else { return }
        let t0 = CACurrentMediaTime()
        let now = Date().timeIntervalSince1970
        live.motion.tick()
        buses.sync(now: now)
        let fit = routes.updateFollow(now: now)
        camera.tick(fit: fit, user: userCoordinate, now: now)
        updatePulse()
        applySelection()
        if let u = locateUntil, u < Date() { locateUntil = nil; applyUserLocation() }
        if diag { reportField(now: now, map: map) }
        updateFrameRate()
        MapDiagnostics.shared.tick(ms: (CACurrentMediaTime() - t0) * 1000)
    }

    @objc private func frame(_ l: CADisplayLink) {
        guard active else { return }
        let t0 = CACurrentMediaTime()
        let now = Date().timeIntervalSince1970 + (l.targetTimestamp - t0)
        let moved = buses.render(l.targetTimestamp, now: now)
        let pulsed = pulse.render(l.targetTimestamp)
        let drew = routes.animateDraw(l.targetTimestamp)
        MapDiagnostics.shared.frame(ms: (CACurrentMediaTime() - t0) * 1000, updated: moved || pulsed || drew, buses: buses.drawn)
        let anim = buses.animating || pulse.wantsFrames || routes.drawing
        if anim != lastAnimating { lastAnimating = anim; updateFrameRate() }
    }

    /// De câte ori pe secundă mutăm autobuzele: după viteza reală a celui mai rapid autobuz din ecran (`FrameRate`),
    /// mai des cât timp se rotește / ocolește ceva sau se mișcă harta, cel mult 2/s cu harta acoperită de foaie.
    private func updateFrameRate() {
        guard let link, let map else { return }
        let mpp = MapMath.metersPerPoint(map)
        var fps = FrameRate.buses(maxSpeed: buses.maxVisibleSpeed, metersPerPoint: mpp, mode: energy,
                                  animating: buses.animating, cameraMoving: cameraMoving, covered: covered,
                                  scale: Double(map.traitCollection.displayScale))
        if Self.tour { fps = min(fps, 10) }                          // turul automat (vezi `tour`) – doar autobuzele
        if pulse.wantsFrames { fps = max(fps, 60) }                    // unda: lină (MapKit o desenează în linie)
        if routes.drawing { fps = max(fps, 60) }                     // traseul nou se desenează (0,7 s)
        MapDiagnostics.shared.target(fps: fps, speed: buses.maxVisibleSpeed, dodging: buses.dodging,
                                     zoom: MapMath.zoom(metersPerPoint: mpp, latitude: map.centerCoordinate.latitude))
        guard fps != lastFPS else { return }
        lastFPS = fps
        link.preferredFrameRateRange = CAFrameRateRange(minimum: max(1, fps / 2), maximum: fps, preferred: fps)
    }

    /// Turul automat din CI (UI test, argumentul `-TGMTour`): XCUITest așteaptă ca aplicația să stea între pași, iar cu
    /// autobuzele mutate de 24 de ori pe secundă nu mai stătea niciodată (18 dec: „Timed out while launching”) – acolo
    /// cel mult 10 cadre pe secundă. Pe telefon nu se schimbă nimic.
    static let tour = ProcessInfo.processInfo.arguments.contains("-TGMTour")

    /// Ce drum pulsează: întâi autobuzul urmărit spre stația ta, altfel linia aleasă (sensul ales).
    private func updatePulse() {
        pulse.enabled = !reduceMotion && !UIAccessibility.isReduceMotionEnabled && energy != .economy && !covered
        let shapes = live.shapes
        if let fr = routes.pulseRange {
            pulse.set(key: "f|" + fr.key, length: fr.to - fr.from)
        } else if let r = app.lineFilter, let p = app.currentPattern, let shape = shapes.shapes[p.shape_id] {
            pulse.set(key: "l|" + r.route_id + "|" + p.shape_id, length: shape.length)
        } else {
            pulse.set(key: nil, length: 0)
        }
    }

    // MARK: Locația ta (punctul albastru nativ)
    var userCoordinate: CLLocationCoordinate2D? {
        guard let map, map.showsUserLocation, let l = map.userLocation.location, l.horizontalAccuracy >= 0,
              l.horizontalAccuracy < 1_000, Date().timeIntervalSince(l.timestamp) < 60 else { return nil }
        return l.coordinate
    }

    /// Economie: punctul albastru (și GPS-ul) doar 30 s după „locația mea”; altfel cât e harta pe ecran. Cu harta
    /// acoperită de foaie mai mult de 20 s, GPS-ul hărții se oprește (revine imediat ce se vede harta).
    func applyUserLocation() {
        guard let map else { return }
        let on = location.authorized && !hiddenLong && (energy != .economy || (locateUntil.map { $0 > Date() } ?? false))
        if map.showsUserLocation != on { map.showsUserLocation = on }
    }

    private var marginWork: DispatchWorkItem?
    private var hiddenLong = false
    private var hideWork: DispatchWorkItem?
    private func coveredChanged() {
        hideWork?.cancel()
        if covered {
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.covered else { return }
                self.hiddenLong = true
                self.applyUserLocation()
            }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: w)
        } else if hiddenLong {
            hiddenLong = false
            applyUserLocation()
        }
    }

    func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
        if !camera.autoCentered { tick() }
    }

    /// Mod diagnostic: cât de departe e autobuzul cel mai apropiat de tine, cum e DESENAT (12 dec).
    private func reportField(now: TimeInterval, map: MKMapView) {
        let d = MapDiagnostics.shared
        d.userAccuracy = map.userLocation.location?.horizontalAccuracy
        guard let u = userCoordinate else { d.nearestBus = nil; return }
        var best: (id: String, m: Double)?
        for (id, c) in buses.displayed where live.vehicles[id] != nil {
            let m = MapMath.distance(u, c)
            if best == nil || m < best!.m { best = (id, m) }
        }
        d.nearestBus = best.map { b in
            (label: live.vehicles[b.id]?.label ?? b.id, meters: b.m, age: live.motion.dataAge(b.id, now: now), lead: live.motion.lead(b.id, now: now))
        }
    }

    // MARK: MKMapViewDelegate
    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        switch annotation {
        case let b as BusAnnotation:
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: BusAnnotationView.reuseID, for: b) as! BusAnnotationView
            buses.prepare(v, for: b)
            return v
        case let s as StopAnnotation:
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: StopAnnotationView.reuseID, for: s) as! StopAnnotationView
            stops.prepare(v, for: s)
            return v
        case let f as FollowStopAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: EtaBubbleView.reuseID, for: f)
        default:
            return nil                                    // punctul albastru: cel nativ
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let p = overlay as? RoutePolyline { return p.renderer(dark: routes.dark) }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
        guard !programmatic else { return }
        switch annotation {
        case let b as BusAnnotation:
            lastSelection = "bus:" + b.id
            app.showFromMap(.vehicle(b.id))
        case let s as StopAnnotation:
            lastSelection = "stop:" + s.platform.platform_id
            app.showFromMap(.stop(s.platform))
        case is FollowStopAnnotation:
            if let fs = app.followStop { app.showFromMap(.stop(fs.platform)) }
        default:
            programmatic = true
            mapView.deselectAnnotation(annotation, animated: false)
            programmatic = false
        }
    }

    func mapView(_ mapView: MKMapView, didDeselect annotation: MKAnnotation) {
        guard !programmatic else { return }
        // o apăsare pe altă adnotare deselectează întâi; închidem cardul doar dacă nu s-a ales nimic altceva
        DispatchQueue.main.async { [weak self] in
            guard let self, let map = self.map, map.selectedAnnotations.isEmpty else { return }
            self.lastSelection = nil
            self.app.mapDeselected()
        }
    }

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        if Self.isUserGesture(mapView) { camera.userTookOver() }
        if !cameraMoving { cameraMoving = true; updateFrameRate() }
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { cameraChanged(mapView) }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        cameraMoving = false
        cameraChanged(mapView)
        updateFrameRate()
    }

    private func cameraChanged(_ map: MKMapView) {
        let mpp = MapMath.metersPerPoint(map)
        let z = MapMath.zoom(metersPerPoint: mpp, latitude: map.centerCoordinate.latitude)
        buses.cameraChanged(zoom: z, metersPerPoint: mpp, heading: map.camera.heading)
        stops.cameraChanged(zoom: z)
    }

    /// Gestul utilizatorului (nu o mișcare cerută de noi): MapKit își ține recunoaștătoarele de gesturi pe un view
    /// intern; un gest început / în desfășurare = utilizatorul mută harta.
    static func isUserGesture(_ map: MKMapView) -> Bool {
        func active(_ v: UIView) -> Bool {
            (v.gestureRecognizers ?? []).contains { $0.state == .began || $0.state == .changed || $0.state == .ended }
        }
        if active(map) { return true }
        return map.subviews.contains { active($0) || $0.subviews.contains(where: active) }
    }
}
