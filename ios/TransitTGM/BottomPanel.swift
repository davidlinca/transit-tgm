import SwiftUI

/// Panoul glisant de jos (ca la Apple Maps / Google Maps / Uber), NU o foaie modală: harta rămâne vizibilă și
/// apăsabilă deasupra lui, iar tab bar-ul rămâne la locul lui. Trei poziții: mic (rezumatul), mediu (jumătate de
/// ecran), mare (aproape tot ecranul); se trage de mâner sau de antet și se oprește la cea mai apropiată.
enum PanelDetent: CaseIterable { case small, medium, large }

struct BottomPanel<Content: View>: View {
    @Binding var detent: PanelDetent
    /// Înălțimea vizibilă (pentru padding-ul hărții).
    @Binding var visibleHeight: CGFloat
    let smallHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let heights: [PanelDetent: CGFloat] = [.small: smallHeight, .medium: g.size.height * 0.5, .large: g.size.height * 0.9]
            let base = heights[detent] ?? smallHeight
            let h = min(g.size.height * 0.95, max(smallHeight * 0.7, base - drag))
            VStack(spacing: 0) {
                Capsule().fill(.secondary.opacity(0.5)).frame(width: 38, height: 5).padding(.top, 7).padding(.bottom, 4)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .gesture(dragGesture(heights))
                    .accessibilityLabel("Mâner panou")
                    .accessibilityHint("Glisează în sus pentru mai multe detalii")
                    .accessibilityAction(named: "Mărește") { step(+1) }
                    .accessibilityAction(named: "Micșorează") { step(-1) }
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(height: h)
            .frame(maxWidth: .infinity)
            .background(.regularMaterial, in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 12, y: -2)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.spring(duration: 0.35, bounce: 0.15), value: detent)
            .onAppear { visibleHeight = base }
            .onChange(of: detent) { _, d in visibleHeight = min(heights[d] ?? smallHeight, g.size.height * 0.5) }
        }
        .sensoryFeedback(.selection, trigger: detent)
    }

    private func dragGesture(_ heights: [PanelDetent: CGFloat]) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($drag) { v, s, _ in s = v.translation.height }
            .onEnded { v in
                // ținta = înălțimea la care s-ar opri, cu inerția degetului; alegem poziția cea mai apropiată
                let current = (heights[detent] ?? smallHeight) - v.predictedEndTranslation.height
                detent = PanelDetent.allCases.min { abs((heights[$0] ?? 0) - current) < abs((heights[$1] ?? 0) - current) } ?? detent
            }
    }

    private func step(_ d: Int) {
        let all = PanelDetent.allCases
        if let i = all.firstIndex(of: detent) { detent = all[max(0, min(all.count - 1, i + d))] }
    }
}

// MARK: - Panoul stației

/// Conținutul panoului pentru o stație: antet (nume, stea, Acasă/Serviciu, închide), apoi sosirile din ambele
/// sensuri – 3 în poziția mică, toate (până la 12) când tragi panoul în sus. Reîncărcare la 15 s.
struct StopPanelContent: View {
    let platform: Platform
    let compact: Bool
    let onClose: () -> Void
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @Environment(FavoritesStore.self) private var favs
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill").font(.onest(.title2)).foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 1) {
                    Text(platform.name).font(.onest(.headline)).lineLimit(1)
                    Text("Ambele sensuri").font(.onest(.subheadline)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { favs.toggle(platform) } label: {
                    Image(systemName: favs.isFavorite(platform) ? "star.fill" : "star").font(.onest(.title3)).frame(width: 36, height: 36)
                }
                .buttonStyle(.plain).foregroundStyle(.yellow)
                .accessibilityLabel(favs.isFavorite(platform) ? "Scoate de la favorite" : "Adaugă la favorite")
                Menu {
                    Button { favs.setHome(platform) } label: { Label("Setează ca Acasă", systemImage: "house") }
                    Button { favs.setWork(platform) } label: { Label("Setează ca Serviciu", systemImage: "briefcase") }
                } label: { Image(systemName: "ellipsis.circle").font(.onest(.title3)).frame(width: 36, height: 36) }
                .accessibilityLabel("Mai multe")
                Button(action: onClose) { Image(systemName: "xmark").font(.onest(.subheadline, .bold)).frame(width: 32, height: 32) }
                    .buttonStyle(.plain).background(.thinMaterial, in: Circle()).accessibilityLabel("Închide")
            }
            .padding(.horizontal, 16)

            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 60)
            } else if arrivals.isEmpty {
                Text("Nicio sosire în următoarea oră și jumătate.").font(.onest(.subheadline)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        LazyVStack(spacing: 0) {
                            let shown = Array(arrivals.prefix(compact ? 3 : 12))
                            ForEach(shown) { a in
                                Button { open(a) } label: { row(a, now: ctx.date) }.buttonStyle(.plain)
                                if a.id != shown.last?.id { Divider().padding(.leading, 56) }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .scrollDisabled(compact)
            }
        }
        .task(id: platform.platform_id) {
            while !Task.isCancelled {
                arrivals = await StopArrivalsLoader.load(platform, catalog: catalog, limit: 8)
                loaded = true
                try? await Task.sleep(for: .seconds(15 * EnergyStore.current.refreshScale))
            }
        }
    }

    private func row(_ a: StopArrival, now: Date) -> some View {
        let t = Catch.etaText(a.asDeparture, now: now)
        let live = a.source == "gps"
        return HStack(spacing: 10) {
            RouteBadge(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: .small)
                .frame(width: 40, alignment: .leading)
            Text(a.headsign.map { "spre \($0)" } ?? "—").font(.onest(.subheadline, .medium)).lineLimit(1)
            Spacer(minLength: 4)
            SourceTag(source: a.source)
            Text(t.big + (t.small.map { " " + $0 } ?? "")).font(.onest(.subheadline, .bold)).monospacedDigit()
                .foregroundStyle(live ? Color.green : a.source == "neconfirmat" ? Color.secondary : Color.primary)
        }
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)                   // VoiceOver: un rând = o sosire
        .accessibilityHint(live ? "Urmărește autobuzul până la această stație" : "")
    }

    /// Sosire live → harta urmărește autobuzul până la stația asta (traseul rămas, minutele în dreptul stației).
    private func open(_ a: StopArrival) {
        guard a.source == "gps", let v = a.vehicle_id else { return }
        app.follow(vehicle: v, to: platform, arrival: a.arrival_at, source: a.source)
    }
}
