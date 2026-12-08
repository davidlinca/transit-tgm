import SwiftUI

@main
struct TransitTGMApp: App {
    @State private var live = LiveStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MapScreen()
                .environment(live)
                .onAppear { live.start() }
                .onChange(of: scenePhase) { _, phase in
                    // În fundal nu mai cerem date; la revenire, autobuzele sar direct la locul lor (fără „alergat”).
                    if phase == .active { live.start() } else { live.stop() }
                }
        }
    }
}

enum Config {
    static let supabaseURL = URL(string: "https://bsnolotunngmugfkmjzr.supabase.co")!
    /// Cheie publică (doar citire, protejată de RLS) – aceeași ca pe web.
    static let supabaseKey = "sb_publishable_acvyzE58MMrcjtctZiXpgQ_0goCTuOt"
    /// Stil de hartă: OpenFreeMap (OpenMapTiles / OpenStreetMap). Fără date Google.
    static let styleLight = URL(string: "https://tiles.openfreemap.org/styles/positron")!
    static let styleDark = URL(string: "https://tiles.openfreemap.org/styles/dark")!
    static let center = (lat: 46.5425, lon: 24.5575)
    /// Cât de des cerem pozițiile (serverul le primește de la operator la ~10 s).
    static let pollSeconds: Double = 5
}
