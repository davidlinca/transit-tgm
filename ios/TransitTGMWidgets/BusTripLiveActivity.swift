import ActivityKit
import SwiftUI
import WidgetKit

/// Autobuzul tău, până la stația ta – pe ecranul de blocare și în Dynamic Island (ca la Uber când vine mașina).
/// Minutele și bara de progres le desenează sistemul singur între actualizări (fără rețea, fără baterie în plus);
/// după ora estimată + 2 min, activitatea spune că estimarea e veche.
struct BusTripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BusTripAttributes.self) { context in
            TripLockScreenView(context: context)
                .activitySystemActionForegroundColor(Color(lineHex: context.attributes.lineColor))
                .widgetURL(TransitLinks.vehicle(context.attributes.vehicleID, stop: context.attributes.platformID))
        } dynamicIsland: { context in
            let a = context.attributes, s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        LineChip(label: a.line, color: a.lineColor, text: a.lineText, size: 15)
                        Text(a.headsign.isEmpty ? String(localized: "Linia \(a.line)") : String(localized: "spre \(a.headsign)"))
                            .font(.onest(size: 14, .semibold)).lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TripCountdown(state: s, stale: context.isStale, style: .expanded)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        TripProgress(attributes: a, state: s)
                        HStack {
                            Text(String(localized: "până la \(a.stopName)")).font(.onest(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 6)
                            TripSourceLine(state: s, stale: context.isStale)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                LineChip(label: a.line, color: a.lineColor, text: a.lineText, size: 12)
            } compactTrailing: {
                TripCountdown(state: s, stale: context.isStale, style: .compact)
            } minimal: {
                LineChip(label: a.line, color: a.lineColor, text: a.lineText, size: 10)
            }
            .widgetURL(TransitLinks.vehicle(a.vehicleID, stop: a.platformID))
            .keylineTint(Color(lineHex: a.lineColor))
        }
    }
}

struct TripLockScreenView: View {
    let context: ActivityViewContext<BusTripAttributes>

    var body: some View {
        let a = context.attributes, s = context.state
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                LineChip(label: a.line, color: a.lineColor, text: a.lineText, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.headsign.isEmpty ? String(localized: "Linia \(a.line)") : String(localized: "spre \(a.headsign)"))
                        .font(.onest(size: 15, .semibold)).lineLimit(1)
                    Text(String(localized: "până la \(a.stopName)")).font(.onest(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                TripCountdown(state: s, stale: context.isStale, style: .lockScreen)
            }
            TripProgress(attributes: a, state: s)
            TripSourceLine(state: s, stale: context.isStale)
        }
        .padding(16)
    }
}

/// Minutele: „peste 4 minute” (sistemul le scade singur, la minut) / „ajunge acum” / „în stație”.
struct TripCountdown: View {
    enum Style { case lockScreen, expanded, compact }
    let state: BusTripAttributes.ContentState
    let stale: Bool
    let style: Style

    var body: some View {
        switch state.phase {
        case .arriving: word(String(localized: "acum"), color: .tgmLive)
        case .atStop: word(String(localized: "în stație"), color: .tgmLive)
        case .passed: word(String(localized: "a trecut"), color: .secondary)
        case .coming:
            if style == .compact {
                // în Dynamic Island: numărătoare inversă (m:ss), lățime fixă
                Text(timerInterval: min(Date(), state.arrival)...state.arrival, countsDown: true, showsHours: false)
                    .font(.onest(size: 14, .bold)).monospacedDigit()
                    .foregroundStyle(state.source == "gps" ? Color.tgmLive : Color.primary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 46)
            } else {
                Text(.currentDate, format: .reference(to: state.arrival, allowedFields: [.hour, .minute]))
                    .font(.onest(size: style == .lockScreen ? 20 : 17, .bold)).monospacedDigit()
                    .foregroundStyle(stale ? Color.secondary : state.source == "gps" ? Color.tgmLive : Color.primary)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
        }
    }

    private func word(_ s: String, color: Color) -> some View {
        Text(s).font(.onest(size: style == .compact ? 13 : style == .lockScreen ? 20 : 17, .bold))
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// Bara de la pornire până la sosire, în culoarea liniei – o desenează sistemul (se umple singură).
struct TripProgress: View {
    let attributes: BusTripAttributes
    let state: BusTripAttributes.ContentState

    var body: some View {
        let color = Color(lineHex: attributes.lineColor)
        Group {
            if state.phase == .coming {
                ProgressView(timerInterval: min(attributes.startedAt, state.arrival)...state.arrival, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
            } else {
                ProgressView(value: 1)
            }
        }
        .progressViewStyle(.linear)
        .tint(color)
    }
}

/// „● live · sosire ~14:35” / „orar · sosire 14:35” / „estimare de la 14:31” (veche).
struct TripSourceLine: View {
    let state: BusTripAttributes.ContentState
    let stale: Bool

    var body: some View {
        HStack(spacing: 6) {
            SourceLabel(source: state.source, size: 12)
            if stale {
                Text(String(localized: "estimare de la \(state.updatedAt.formatted(date: .omitted, time: .shortened))"))
            } else if state.phase == .coming {
                Text(String(localized: "sosire ~\(state.arrival.formatted(date: .omitted, time: .shortened))"))
            }
        }
        .font(.onest(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
