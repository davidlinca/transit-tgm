import Foundation
import Observation

/// Cât consumă harta. Alegerea e în Setări și în butonul de straturi; „Economie” pornește singur în Low Power Mode.
///
/// | Mod      | Autobuzele se mută | Harta                      | Date                                | Locația ta                          |
/// |----------|--------------------|----------------------------|-------------------------------------|-------------------------------------|
/// | Economie | 2–4 ori pe secundă | doar 2D, fără clădiri      | listă la 20 s, fără push; liste ×2  | hartă: oprită după 30 s; Aproape: la 100 m |
/// | Normal   | 5–20/s după zoom   | 2D / 3D                    | push (~10 s) + listă la 30 s        | hartă: oprită după 2 min; Aproape: la 50 m |
/// | Fluid    | 15–60/s după zoom  | 2D / 3D, 120 Hz la mișcare | push                                | ca la Normal                        |
///
/// Telefonul încins (thermal „serious”) coboară un pas: Fluid → Normal, Normal → Economie.
enum EnergyMode: String, CaseIterable, Identifiable {
    case economy, normal, fluid
    var id: String { rawValue }
    var title: String {
        switch self {
        case .economy: return "Economie"
        case .normal: return "Normal"
        case .fluid: return "Fluid"
        }
    }
    var icon: String {
        switch self {
        case .economy: return "leaf.fill"
        case .normal: return "circle.lefthalf.filled"
        case .fluid: return "hare.fill"
        }
    }
    var detail: String {
        switch self {
        case .economy: return "Cel mai mic consum: autobuzele se mută în pași mici, hartă 2D, date la 20 s."
        case .normal: return "Echilibrat: mișcare lină, date live prin push."
        case .fluid: return "Cea mai lină mișcare (până la 60 de cadre pe secundă). Consumă mai mult."
        }
    }
    /// De câte ori pe secundă mutăm autobuzele, după zoom (un autobuz merge ~5 m/s).
    func busFPS(zoom: Double) -> Float {
        switch self {
        case .economy: return zoom < 16 ? 2 : 4
        case .normal: return zoom < 14 ? 5 : zoom < 16.5 ? 10 : 20
        case .fluid: return zoom < 14 ? 15 : zoom < 16 ? 30 : 60
        }
    }
    /// Pauza dintre reîncărcările listelor (sosiri, linia): dublă în Economie.
    var refreshScale: Double { self == .economy ? 2 : 1 }
}

@Observable
final class EnergyStore {
    /// Ce a ales utilizatorul.
    private(set) var choice: EnergyMode = .normal
    /// Ce folosim acum (Low Power Mode / căldura pot coborî alegerea).
    private(set) var mode: EnergyMode = .normal
    private(set) var lowPower = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        choice = EnergyMode(rawValue: UserDefaults.standard.string(forKey: "energyMode") ?? "") ?? .normal
        recompute()
        Self.shared = self
        let nc = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.recompute() })
        }
    }
    deinit { for o in observers { NotificationCenter.default.removeObserver(o) } }

    func set(_ m: EnergyMode) {
        choice = m
        UserDefaults.standard.set(m.rawValue, forKey: "energyMode")
        recompute()
    }

    private func recompute() {
        let pi = ProcessInfo.processInfo
        let lp = pi.isLowPowerModeEnabled
        let hot = pi.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        var m = choice
        if lp { m = .economy } else if hot { m = m == .fluid ? .normal : .economy }
        if lowPower != lp { lowPower = lp }
        if mode != m { mode = m }
    }

    /// Pentru locurile fără acces la mediu (bucle, Task-uri): modul de acum.
    static var current: EnergyMode { shared?.mode ?? .normal }
    static weak var shared: EnergyStore?
}
