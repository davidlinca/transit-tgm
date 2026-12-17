import AppIntents
import Foundation

/// „Când vine autobuzul?” fără să deschizi aplicația: răspunsul vine în Comenzi rapide / Spotlight / pe butonul
/// Action – ex. „Piața Trandafirilor: 20 spre Tudor în 4 min (live); 44 în 7 min (orar)”. Sursa e mereu spusă.
struct NextArrivalsIntent: AppIntent {
    static var title: LocalizedStringResource { "Următoarele autobuze" }
    static var description: IntentDescription {
        IntentDescription("Spune când vin următoarele autobuze la una dintre stațiile tale salvate (ambele sensuri).")
    }

    @Parameter(title: "Stația") var stop: StopEntity?

    init() {}
    init(stop: StopEntity?) { self.stop = stop }

    static var parameterSummary: some ParameterSummary { Summary("Următoarele autobuze la \(\.$stop)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let target = stop ?? SharedStore.savedStops().first.map(StopEntity.init) else {
            let msg = String(localized: "Nu ai nicio stație salvată. Deschide Transit TGM și apasă steaua de lângă o stație.")
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }
        let rows = try await TransitAPI.arrivals(platformID: target.id, stopIDs: target.stopIDs, limit: 6)
        let text = "\(target.name): " + ArrivalText.summary(rows)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

/// Comenzile rapide ale aplicației: apar singure în Comenzi rapide și în Spotlight (fără configurare).
struct TransitShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .teal }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextArrivalsIntent(), phrases: [
            "Când vine autobuzul în \(.applicationName)",
            "Următoarele autobuze în \(.applicationName)",
            "Sosiri la \(\.$stop) în \(.applicationName)",
        ], shortTitle: "Următoarele autobuze", systemImageName: "bus.fill")
        AppShortcut(intent: OpenStopIntent(), phrases: [
            "Deschide \(\.$stop) în \(.applicationName)",
            "Deschide stația în \(.applicationName)",
        ], shortTitle: "Deschide stația", systemImageName: "mappin.and.ellipse")
    }
}
