import SwiftUI

/// Setări (butonul cu rotiță, lângă căutare): aspect, hartă, despre date.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = AppTheme.system.rawValue
    @AppStorage("mapStyle") private var mapStyle = MapStyleChoice.auto.rawValue
    @AppStorage("showStops") private var showStops = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Aspect") {
                    Picker("Temă", selection: $theme) {
                        ForEach(AppTheme.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                }
                Section("Hartă") {
                    Picker("Stil", selection: $mapStyle) {
                        ForEach(MapStyleChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Arată stațiile", isOn: $showStops)
                }
                Section {
                    LabeledContent("Date autobuze", value: "Transport Local SA (harta publică)")
                    LabeledContent("Hartă", value: "© OpenStreetMap, OpenFreeMap")
                    LabeledContent("Versiune", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                } header: {
                    Text("Despre")
                } footer: {
                    Text("Demo neoficial. Pozițiile vin de la GPS-ul autobuzelor, cu câteva secunde întârziere; sosirile fără GPS sunt după orar. Locația ta rămâne pe telefon.")
                }
            }
            .navigationTitle("Setări")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
        }
    }
}
