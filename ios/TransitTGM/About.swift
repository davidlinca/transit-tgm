import SwiftUI

/// „Despre” (simplificare 13 dec – înlocuiește Setările și „Cum calculăm timpii”). Aplicația alege singură tema și
/// stilul hărții (după telefon), arată mereu stațiile și își reglează consumul (Economie în Low Power Mode), deci
/// nu mai e nimic de setat. Aici rămân: de unde vin minutele și ce înseamnă etichetele (încrederea vine din
/// transparență), datele și versiunea. Se deschide din finalul listei „Aproape”.
///
/// Opțiunile de testare (diagnostic, harta imersivă, autobuzele fără linie, stilul hărții, consumul) apar după o
/// apăsare lungă pe „Versiune” – rămân la îndemână pentru teste, fără să încarce ecranul pentru utilizatori.
struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(EnergyStore.self) private var energy
    @AppStorage("devOptions") private var devOptions = false
    @AppStorage("diag") private var diag = false
    @AppStorage("immersiveMap") private var immersive = false
    @AppStorage("devShowIdle") private var showIdle = false
    @AppStorage("devMapStyle") private var mapStyle = MapStyleChoice.auto.rawValue

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return b.map { "\(v) (\($0))" } ?? v
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Minutele până sosește autobuzul") {
                    Label { Text("**live** – după GPS-ul autobuzului (poziție nouă la ~12 s): ora din orar + întârzierea lui de acum, corectată cu cât crește de obicei întârzierea la ora asta.") } icon: { SourceTag(source: "gps") }
                    Label { Text("**estimat** – autobuzul liniei e încă pe sensul opus; plecarea = când ajunge la capăt + 2 min.") } icon: { SourceTag(source: "estimat") }
                    Label { Text("**orar** – nu avem încă un autobuz pe cursa asta; e ora din orarul publicat.") } icon: { SourceTag(source: "orar") }
                }
                Section("„acum” și „în stație”") {
                    Text("„în stație” = autobuzul (GPS) e la cel mult 30 m de stație. „acum” = la cel mult 150 m și sosește în cel mult un minut. Altfel arătăm minutele, minim 1.")
                }
                Section("Îl prind?") {
                    Text("Mersul pe jos: distanța până la stație × 1,25 (străzile nu sunt drepte), la 80 m pe minut. Prinzi autobuzul dacă ajungi înainte de el, cu o marjă de 0–1 min după cât de sigură e ora. „Pleacă acum” = mai ai cel mult un minut de rezervă; minutele gri = nu mai ajungi la timp.")
                }
                Section("Cât de exact e?") {
                    Text("În teste pe date reale, eroarea tipică e de ~20 s pentru autobuzele care vin în 5 minute și de ~2 min pentru cele de peste 20 de minute. Pozițiile vin de la Transport Local SA, cu câteva secunde întârziere; când întârzie mai mult, harta îți spune.")
                }
                Section {
                    LabeledContent("Date autobuze", value: "Transport Local SA (harta publică)")
                    LabeledContent("Hartă", value: "© OpenStreetMap, OpenMapTiles, OpenFreeMap")
                    LabeledContent("Font", value: "Onest (SIL Open Font License)")
                    LabeledContent("Versiune", value: version)
                        .contentShape(Rectangle())
                        .onLongPressGesture { devOptions.toggle() }
                        .accessibilityAction(named: devOptions ? "Ascunde opțiunile de testare" : "Arată opțiunile de testare") { devOptions.toggle() }
                } header: {
                    Text("Despre")
                } footer: {
                    Text("Demo neoficial. Între pozițiile GPS (la 10–20 s), harta estimează unde e autobuzul acum, pe traseul lui, fără să-l arate trecut de o stație înainte s-o confirme GPS-ul. Locația ta rămâne pe telefon. Tema și harta urmează telefonul; în Low Power Mode aplicația consumă mai puțin.")
                }
                // vizibile și când o opțiune e încă pornită (ex. diagnosticul din teste), ca s-o poți opri
                if devOptions || devActive { devSection }
            }
            .navigationTitle("Despre")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Gata") { dismiss() } } }
            .sensoryFeedback(.success, trigger: devOptions)
        }
    }

    /// O opțiune de testare e încă activă (altfel decât implicit).
    private var devActive: Bool {
        diag || immersive || showIdle || mapStyle != MapStyleChoice.auto.rawValue || energy.choice != .normal
    }

    private var devSection: some View {
        Section {
            Toggle("Mod diagnostic", isOn: $diag)
            Toggle("Hartă imersivă (3D)", isOn: $immersive)
            Toggle("Autobuze fără linie", isOn: $showIdle)
            Picker("Stil hartă", selection: $mapStyle) {
                ForEach(MapStyleChoice.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Consum", selection: Binding(get: { energy.choice }, set: { energy.set($0) })) {
                ForEach(EnergyMode.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Pentru testare")
        } footer: {
            Text("Ascunse pentru utilizatori (apăsare lungă pe „Versiune”). Diagnostic: costul desenării, cât de proaspete sunt datele și, pe teren, autobuzul cel mai apropiat de tine. Imersivă: autobuze 3D, clădiri ridicate și butonul 3D. Consum: baza – Low Power Mode și căldura o coboară oricum; acum: \(energy.mode.title).")
        }
    }
}
