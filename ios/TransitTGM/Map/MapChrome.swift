import SwiftUI

/// Ce stă peste hartă, în afara foii: pastila de stare (doar când e ceva de spus), diagnosticul (opțiune de testare)
/// și butonul „Locația mea” – în sticlă (Liquid Glass), chiar deasupra foii, ca să fie sub deget; urcă și coboară
/// odată cu foaia și dispare când foaia e sus (harta e acoperită).
struct MapChrome: View {
    @Environment(AppState.self) private var app
    @Environment(LiveStore.self) private var live
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("diag") private var diag = false
    @State private var showLocationOff = false

    var body: some View {
        let covered = app.detent == .large || app.searching
        // butonul urcă odată cu foaia până la ~60% din fereastră; mai sus foaia ar acoperi colțul oricum, așa că
        // dispare (ca în Apple Maps). Limita ține și conținutul de aici mai mic decât ecranul (fără să-l împingă).
        let limit = app.windowHeight * 0.6
        let hidden = covered || (limit > 0 && app.sheetHeight > limit)
        VStack(spacing: 8) {
            // la 5 s verificăm dacă sursa a înghețat (pozițiile nu mai vin de > 45 s): pastila apare doar atunci
            // (sau fără conexiune / niciun autobuz) – când totul merge, autobuzele care se mișcă spun destul
            TimelineView(.periodic(from: .now, by: 5)) { ctx in
                let msg = StatusPill.message(error: live.error,
                                             stale: live.feedAge(now: ctx.date).flatMap { $0 > 45 ? $0 : nil },
                                             inService: liveCount, loaded: live.lastRefreshAt != nil,
                                             lineFiltered: app.lineFilter != nil)
                ZStack {
                    if let msg, !covered {
                        StatusPill(text: msg.text, warning: msg.warning)
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.smooth(duration: 0.3), value: msg?.text)
            }
            if diag && !covered { MapDiagView().frame(maxWidth: .infinity, alignment: .leading) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                locateButton
            }
            .padding(.bottom, min(app.sheetHeight, limit) + 10)
            .opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .animation(.smooth(duration: 0.25), value: hidden)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .ignoresSafeArea(.container, edges: .bottom)     // foaia se măsoară de la marginea ferestrei
        .ignoresSafeArea(.keyboard)                      // tastatura (căutarea) e a foii; aici nu mută nimic
        .alert("Locația e oprită", isPresented: $showLocationOff) {
            Button("Deschide Setările") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            Button("Nu acum", role: .cancel) {}
        } message: {
            Text("Ca să te vedem pe hartă lângă autobuze și stații, permite accesul la locație. Locația rămâne pe telefon.")
        }
    }

    private var locateButton: some View {
        Button {
            if location.denied { showLocationOff = true; return }
            location.requestPreciseOnce()
            app.locateTick += 1
        } label: {
            Image(systemName: app.cameraOnMe ? "location.fill" : "location")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.mapAccent)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .sensoryFeedback(.impact(weight: .light), trigger: app.locateTick)
        .accessibilityLabel(String(localized: "Locația mea"))
        .accessibilityHint(String(localized: "Centrează harta pe locația ta"))
    }

    /// Autobuzele în cursă (pe linia și sensul ales, dacă e o linie pe hartă) – doar pentru „niciun autobuz”.
    private var liveCount: Int {
        guard let r = app.lineFilter else { return live.vehicles.values.filter { $0.route_id != nil }.count }
        let dir = app.currentPattern?.direction_id
        return live.vehicles.values.filter { $0.route_id == r.route_id && (dir == nil || $0.direction_id == dir) }.count
    }
}
