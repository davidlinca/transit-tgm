import SwiftUI
import WidgetKit

@main
struct TransitTGMWidgetBundle: WidgetBundle {
    var body: some Widget {
        SavedStopWidget()
        BusTripLiveActivity()
        StopControl()
    }
}

extension Color {
    /// Culoarea liniei din GTFS („#0F766E”); fără ea – verdele-albastru al aplicației.
    init(lineHex s: String?, fallback: Color = .tgmBrand) {
        if let c = s?.rgb { self.init(red: c.0, green: c.1, blue: c.2) } else { self = fallback }
    }
    static let tgmBrand = Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255)
    static let tgmLive = Color(red: 46 / 255, green: 160 / 255, blue: 67 / 255)
}

/// Insigna liniei (numărul pe culoarea liniei), ca în aplicație.
struct LineChip: View {
    let label: String
    let color: String?
    let text: String?
    var size: CGFloat = 13

    var body: some View {
        Text(label)
            .font(.onest(size: size, .heavy))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(Color(lineHex: text, fallback: .white))
            .padding(.horizontal, size * 0.3)
            .frame(minWidth: size * 2.3, minHeight: size * 1.75)
            .background(Color(lineHex: color), in: RoundedRectangle(cornerRadius: size * 0.42, style: .continuous))
            .accessibilityLabel(String(localized: "Linia \(label)"))
    }
}

/// Sursa sosirii – mereu vizibilă (regula proiectului): „● live” verde sau „orar” / „estimat” gri.
struct SourceLabel: View {
    let source: String
    var size: CGFloat = 11
    var body: some View {
        HStack(spacing: 3) {
            if source == "gps" { Circle().fill(Color.tgmLive).frame(width: size * 0.55, height: size * 0.55) }
            Text(ArrivalText.source(source)).font(.onest(size: size, .semibold))
        }
        .foregroundStyle(source == "gps" ? Color.tgmLive : Color.secondary)
    }
}
