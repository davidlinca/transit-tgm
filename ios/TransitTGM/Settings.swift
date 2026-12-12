import SwiftUI

/// Setări (butonul cu rotiță, lângă căutare): aspect, hartă, despre date.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = AppTheme.system.rawValue
    @AppStorage("mapStyle") private var mapStyle = MapStyleChoice.auto.rawValue
    @AppStorage("showStops") private var showStops = true
    @AppStorage("diag") private var diag = false
    @AppStorage("immersiveMap") private var immersive = false
    @Environment(EnergyStore.self) private var energy

    var body: some View {
        NavigationStack {
            Form {
                Section("Aspect") {
                    Picker("Temă", selection: $theme) {
                        ForEach(AppTheme.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                }
                Section {
                    Picker("Consum", selection: Binding(get: { energy.choice }, set: { energy.set($0) })) {
                        ForEach(EnergyMode.allCases) { m in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(m.title, systemImage: m.icon)
                                Text(m.detail).font(.onest(.caption)).foregroundStyle(.secondary)
                            }
                            .tag(m)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Baterie")
                } footer: {
                    if energy.lowPower {
                        Text("Low Power Mode e pornit: folosim Economie până îl oprești.")
                    } else if energy.mode != energy.choice {
                        Text("Telefonul e cald: folosim temporar \(energy.mode.title).")
                    } else {
                        Text("Economie pornește singur când activezi Low Power Mode.")
                    }
                }
                Section {
                    Picker("Stil", selection: $mapStyle) {
                        ForEach(MapStyleChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Arată stațiile", isOn: $showStops)
                    Toggle("Hartă imersivă (experimental)", isOn: $immersive)
                } header: {
                    Text("Hartă")
                } footer: {
                    Text("Harta imersivă arată autobuzele ca machete 3D și clădirile ridicate (butonul 3D). E o idee separată, încă în lucru; harta obișnuită e mai ușor de citit și consumă mai puțin.")
                }
                Section {
                    Toggle("Mod diagnostic", isOn: $diag)
                } header: {
                    Text("Pentru testare")
                } footer: {
                    Text("Arată pe hartă cât costă desenarea (ms pe cadru, actualizări pe secundă), câte autobuze sunt desenate, cât de proaspete sunt datele și, pe teren, cât de departe e de tine autobuzul cel mai apropiat (cum e desenat) și cât de veche e poziția lui GPS.")
                }
                Section {
                    LabeledContent("Date autobuze", value: "Transport Local SA (harta publică)")
                    LabeledContent("Hartă", value: "© OpenStreetMap, OpenMapTiles, OpenFreeMap")
                    LabeledContent("Font", value: "Onest (SIL Open Font License)")
                    LabeledContent("Versiune", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                } header: {
                    Text("Despre")
                } footer: {
                    Text("Demo neoficial. Pozițiile vin de la GPS-ul autobuzelor la 10–20 s; între ele, harta estimează unde e autobuzul acum, pe traseul lui, fără să-l arate trecut de o stație înainte s-o confirme GPS-ul. Sosirile fără GPS sunt după orar. Locația ta rămâne pe telefon.")
                }
            }
            .navigationTitle("Setări")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
        }
    }
}
