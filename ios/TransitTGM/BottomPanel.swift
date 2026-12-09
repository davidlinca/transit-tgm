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
