import Foundation
import MetricKit

/// MetricKit: o dată pe zi iOS dă aplicației măsurătorile reale de pe telefon (procesor, placă grafică, GPS, date
/// mobile, blocaje). Păstrăm rezumatul ultimei zile, vizibil în modul diagnostic – „consumă puțin” se verifică pe
/// telefonul tău, nu se presupune. Nimic nu pleacă de pe telefon.
final class Metrics: NSObject, MXMetricManagerSubscriber {
    static let shared = Metrics()
    private let key = "metrics.lastDay"

    func start() { MXMetricManager.shared.add(self) }

    /// Rezumatul ultimei zile (sau nil dacă iOS nu a trimis încă nimic – de obicei după prima zi de folosire).
    var lastDay: String? { UserDefaults.standard.string(forKey: key) }

    func didReceive(_ payloads: [MXMetricPayload]) {
        guard let p = payloads.last else { return }
        func sec(_ m: Measurement<UnitDuration>?) -> String { m.map { String(format: "%.0f s", $0.converted(to: .seconds).value) } ?? "—" }
        func mb(_ m: Measurement<UnitInformationStorage>?) -> String { m.map { String(format: "%.1f MB", $0.converted(to: .megabytes).value) } ?? "—" }
        let parts = [
            "în față \(sec(p.applicationTimeMetrics?.cumulativeForegroundTime))",
            "procesor \(sec(p.cpuMetrics?.cumulativeCPUTime))",
            "grafică \(sec(p.gpuMetrics?.cumulativeGPUTime))",
            "GPS precis \(sec(p.locationActivityMetrics?.cumulativeBestAccuracyTime))",
            "date mobile \(mb(p.networkTransferMetrics?.cumulativeCellularDownload))",
        ]
        UserDefaults.standard.set(parts.joined(separator: " · "), forKey: key)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let hangs = payloads.reduce(0) { $0 + ($1.hangDiagnostics?.count ?? 0) }
        let crashes = payloads.reduce(0) { $0 + ($1.crashDiagnostics?.count ?? 0) }
        guard hangs + crashes > 0 else { return }
        let old = lastDay ?? ""
        UserDefaults.standard.set(old + " · blocaje \(hangs) · căderi \(crashes)", forKey: key)
    }
}
