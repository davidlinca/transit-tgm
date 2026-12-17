import AppIntents
import SwiftUI
import WidgetKit

/// Widget-ul „Stația mea”: următoarele autobuze la o stație salvată (ambele sensuri), cu sursa fiecărei ore.
/// O singură cerere la ~15 min; între timp minutele scad singure (o intrare pe minut, calculată dinainte).
struct SavedStopWidget: Widget {
    let kind = "SavedStop"
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: SelectStopIntent.self, provider: StopProvider()) { entry in
            StopWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Stația mea")
        .description("Următoarele autobuze la o stație salvată, cu sursa orei: live sau orar.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

struct StopEntry: TimelineEntry {
    enum State: Equatable { case ok, noSaved, failed }
    let date: Date
    let stop: StopEntity?
    let arrivals: [ArrivalRow]
    let state: State
    let fetchedAt: Date

    /// Sosirile încă de venit la ora intrării.
    var upcoming: [ArrivalRow] { arrivals.filter { $0.arrival_at > date.addingTimeInterval(-20) } }

    /// Minutele la ora intrării; distanța autobuzului („în stație”) contează doar în prima intrare (e de la cerere).
    func eta(_ a: ArrivalRow) -> (big: String, small: String?) {
        ArrivalText.eta(arrival: a.arrival_at, source: a.source,
                        busMeters: date.timeIntervalSince(fetchedAt) < 45 ? a.distance_m : nil, now: date)
    }

    static var sample: StopEntry {
        let now = Date()
        func row(_ l: String, _ c: String, _ h: String, _ m: Double, _ s: String) -> ArrivalRow {
            ArrivalRow(route_id: l, route_short_name: l, route_color: c, route_text_color: "#FFFFFF", headsign: h,
                       trip_id: l + h, vehicle_id: nil, arrival_at: now.addingTimeInterval(m * 60), source: s, distance_m: nil)
        }
        return StopEntry(date: now, stop: StopEntity(id: "sample", name: "Piața Trandafirilor"),
                         arrivals: [row("20", "#D62828", "Tudor", 3, "gps"), row("44", "#1D4ED8", "Combinat", 7, "orar"),
                                    row("3", "#7C3AED", "Unirii", 12, "gps"), row("26", "#0F766E", "Cora", 18, "orar")],
                         state: .ok, fetchedAt: now)
    }
}

struct StopProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> StopEntry { .sample }

    func snapshot(for configuration: SelectStopIntent, in context: Context) async -> StopEntry {
        if context.isPreview && SharedStore.savedStops().isEmpty { return .sample }
        return await fetch(configuration, now: Date())
    }

    func timeline(for configuration: SelectStopIntent, in context: Context) async -> Timeline<StopEntry> {
        let now = Date()
        let e = await fetch(configuration, now: now)
        guard e.state == .ok else {
            // fără stații salvate / fără rețea: reîncercăm mai rar (sau când aplicația salvează o stație)
            return Timeline(entries: [e], policy: .after(now.addingTimeInterval(e.state == .failed ? 10 * 60 : 60 * 60)))
        }
        // o intrare la fiecare minut, aliniată la minut, cât să acopere și o reîncărcare amânată de sistem
        let start = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
        let entries = (0..<30).map { i in
            StopEntry(date: i == 0 ? now : start.addingTimeInterval(Double(i) * 60), stop: e.stop, arrivals: e.arrivals,
                      state: .ok, fetchedAt: now)
        }
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60)))
    }

    private func fetch(_ c: SelectStopIntent, now: Date) async -> StopEntry {
        // stația aleasă (cu stop_id-urile de acum din App Group) sau prima salvată
        let saved = SharedStore.savedStops()
        let stop = c.stop.map { s in saved.first { $0.platformID == s.id }.map(StopEntity.init) ?? s } ?? saved.first.map(StopEntity.init)
        guard let stop else { return StopEntry(date: now, stop: nil, arrivals: [], state: .noSaved, fetchedAt: now) }
        do {
            let rows = try await TransitAPI.arrivals(platformID: stop.id, stopIDs: stop.stopIDs, limit: 8)
            return StopEntry(date: now, stop: stop, arrivals: rows, state: .ok, fetchedAt: now)
        } catch {
            return StopEntry(date: now, stop: stop, arrivals: [], state: .failed, fetchedAt: now)
        }
    }
}

struct StopWidgetView: View {
    let entry: StopEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline: inline
            case .accessoryRectangular: rectangular
            case .systemMedium: medium
            default: small
            }
        }
        .widgetURL(entry.stop?.url ?? TransitLinks.home)
    }

    // MARK: Ecranul principal
    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            header(lines: 2)
            if let msg = message { Spacer(minLength: 0); msg; Spacer(minLength: 0) } else {
                ForEach(entry.upcoming.prefix(3)) { a in
                    HStack(spacing: 6) {
                        LineChip(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: 12)
                        Spacer(minLength: 2)
                        eta(a, size: 15)
                    }
                }
                Spacer(minLength: 0)
                footer
            }
        }
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                header(lines: 1)
                Spacer(minLength: 6)
                reloadButton
            }
            if let msg = message { Spacer(minLength: 0); msg; Spacer(minLength: 0) } else {
                ForEach(entry.upcoming.prefix(4)) { a in
                    HStack(spacing: 8) {
                        LineChip(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: 12)
                        Text(a.headsign.map { String(localized: "spre \($0)") } ?? "")
                            .font(.onest(size: 13)).lineLimit(1).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        SourceLabel(source: a.source, size: 10)
                        eta(a, size: 15).frame(minWidth: 52, alignment: .trailing)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func header(lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "star.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.yellow)
            Text(entry.stop?.name ?? String(localized: "Stația mea"))
                .font(.onest(size: 14, .bold)).lineLimit(lines).minimumScaleFactor(0.85)
                .widgetAccentable()
        }
    }

    private func eta(_ a: ArrivalRow, size: CGFloat) -> some View {
        let t = entry.eta(a)
        return HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(t.big).font(.onest(size: size, .bold)).monospacedDigit()
            if let s = t.small { Text(s).font(.onest(size: size * 0.7, .semibold)) }
        }
        .foregroundStyle(a.source == "gps" ? Color.tgmLive : Color.primary)
        .contentTransition(.numericText(countsDown: true))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if let first = entry.upcoming.first { SourceLabel(source: first.source, size: 10) }
            Spacer(minLength: 2)
            Text(entry.fetchedAt, style: .time).font(.onest(size: 10)).foregroundStyle(.tertiary)
            reloadButton
        }
    }

    private var reloadButton: some View {
        Button(intent: ReloadArrivalsIntent()) {
            Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.fill.tertiary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Reîncarcă sosirile"))
    }

    /// Stările fără sosiri: fără stații salvate, fără rețea, nimic în următoarea oră și jumătate.
    private var message: AnyView? {
        switch entry.state {
        case .noSaved:
            return AnyView(Text("Salvează o stație cu ★ în Transit TGM ca s-o vezi aici.")
                .font(.onest(size: 13)).foregroundStyle(.secondary))
        case .failed:
            return AnyView(HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                Text("Fără conexiune").font(.onest(size: 13, .medium))
                Spacer(minLength: 0)
                reloadButton
            }.foregroundStyle(.secondary))
        case .ok where entry.upcoming.isEmpty:
            return AnyView(Text("Nicio sosire în următoarea oră și jumătate.")
                .font(.onest(size: 13)).foregroundStyle(.secondary))
        default:
            return nil
        }
    }

    // MARK: Ecranul de blocare
    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.stop?.name ?? String(localized: "Stația mea")).font(.onest(size: 13, .bold)).lineLimit(1)
                .widgetAccentable()
            if entry.state != .ok || entry.upcoming.isEmpty {
                Text(entry.state == .noSaved ? String(localized: "Salvează o stație în aplicație") :
                        entry.state == .failed ? String(localized: "Fără conexiune") : String(localized: "Nicio sosire curând"))
                    .font(.onest(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(entry.upcoming.prefix(2)) { a in
                    let t = entry.eta(a)
                    HStack(spacing: 4) {
                        Text(a.route_short_name ?? "–").font(.onest(size: 13, .heavy)).frame(minWidth: 22, alignment: .leading)
                        Text(t.small.map { "\(t.big) \($0)" } ?? t.big).font(.onest(size: 13, .semibold)).monospacedDigit()
                        Text("· " + ArrivalText.source(a.source)).font(.onest(size: 11)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var inline: some View {
        if let a = entry.upcoming.first {
            let t = entry.eta(a)
            return Text("\(a.route_short_name ?? "") · \(t.small.map { "\(t.big) \($0)" } ?? t.big) · \(ArrivalText.source(a.source))")
        }
        return Text(entry.stop?.name ?? String(localized: "Transit TGM"))
    }
}
