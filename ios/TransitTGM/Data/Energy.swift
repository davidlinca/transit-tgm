import Foundation
import Observation

/// Cât consumă harta. Automat (simplificare 13 dec – fără alegere pentru utilizator): Normal; Economie pornește singur
/// în Low Power Mode; telefonul încins coboară un pas. Alegerea manuală e doar în opțiunile de testare („Despre”).
///
/// | Mod      | Autobuzele se mută | Harta                      | Date                                | Locația ta                          |
/// |----------|--------------------|----------------------------|-------------------------------------|-------------------------------------|
/// | Economie | pași ≤ 2 pt, max 4/s | 2D, fără undă pe rută    | listă la 20 s, fără push; liste ×2  | hartă: GPS 30 s după „locația mea”; Aproape: la 100 m |
/// | Normal   | pași ≤ 1 pt, max 20/s (30/s cât trece unda pe rută) | 2D (3D în harta imersivă) | push (~10 s) + listă la 30 s | hartă: GPS cât e pe ecran; Aproape: la 50 m |
/// | Fluid    | pași ≤ 0,5 pt, max 60/s | ca la Normal, 120 Hz la mișcare | push                           | ca la Normal                        |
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
    // De câte ori pe secundă mutăm autobuzele: vezi `FrameRate` (Map/MapRules.swift) – după viteza reală pe ecran.
    /// Pauza dintre reîncărcările listelor (sosiri, linia): dublă în Economie.
    var refreshScale: Double { self == .economy ? 2 : 1 }
}

@Observable
final class EnergyStore {
    /// Baza: Normal; altceva doar din opțiunile de testare.
    private(set) var choice: EnergyMode = .normal
    /// Ce folosim acum (Low Power Mode / căldura pot coborî baza).
    private(set) var mode: EnergyMode = .normal
    /// Cheie nouă (13 dec): o alegere veche din Setări („energyMode”) nu mai rămâne activă pe ascuns.
    @ObservationIgnored private let key = "devEnergyMode"
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        choice = EnergyMode(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .normal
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
        UserDefaults.standard.set(m.rawValue, forKey: key)
        recompute()
    }

    private func recompute() {
        let pi = ProcessInfo.processInfo
        let lp = pi.isLowPowerModeEnabled
        let hot = pi.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        var m = choice
        if lp { m = .economy } else if hot { m = m == .fluid ? .normal : .economy }
        if mode != m { mode = m }
    }

    /// Pentru locurile fără acces la mediu (bucle, Task-uri): modul de acum.
    static var current: EnergyMode { shared?.mode ?? .normal }
    static weak var shared: EnergyStore?
}
