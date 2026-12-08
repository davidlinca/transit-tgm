import SwiftUI

/// O sosire într-o stație (din `stop_arrivals`).
struct StopArrival: Decodable, Identifiable, Hashable {
    let route_id: String?
    let route_short_name: String?
    let route_color: String?
    let route_text_color: String?
    let headsign: String?
    let trip_id: String?
    let vehicle_id: String?
    let arrival_at: Date
    let source: String
    let distance_m: Int?
    var id: String { "\(trip_id ?? route_id ?? "?")|\(arrival_at.timeIntervalSince1970)" }
    var asDeparture: Departure { Departure(arrival_at: arrival_at, source: source, vehicle_id: vehicle_id, trip_id: trip_id, bus_m: distance_m, delay_s: nil) }
}

/// Cardul stației (jos pe hartă): numele, următoarele sosiri – minutele mari, „acum” / „în stație” doar după GPS,
/// sursa vizibilă; apăsare pe o sosire live → harta urmărește autobuzul. Se reîncarcă la 15 s cât e deschis.
struct StopCard: View {
    let platform: Platform
    let onClose: () -> Void
    @Environment(AppState.self) private var app
    @State private var arrivals: [StopArrival] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 1) {
                    Text(platform.name).font(.headline).lineLimit(1)
                    if let t = platform.toward { Text("spre \(t)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Button(action: onClose) { Image(systemName: "xmark").font(.subheadline.weight(.bold)).frame(width: 32, height: 32) }
                    .buttonStyle(.plain).background(.thinMaterial, in: Circle()).accessibilityLabel("Închide")
            }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 60)
            } else if arrivals.isEmpty {
                Text("Nicio sosire în următoarea oră.").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 50)
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { ctx in
                    VStack(spacing: 0) {
                        ForEach(arrivals.prefix(5)) { a in
                            Button { open(a) } label: { row(a, now: ctx.date) }.buttonStyle(.plain)
                            if a.id != arrivals.prefix(5).last?.id { Divider() }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task(id: platform.platform_id) {
            while !Task.isCancelled {
                if let r: [StopArrival] = try? await API.rpc("stop_arrivals", ["p_platform_id": platform.platform_id, "p_horizon_min": 60, "p_limit": 8]) {
                    arrivals = r.filter { $0.arrival_at > Date().addingTimeInterval(-30) }
                }
                loaded = true
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func row(_ a: StopArrival, now: Date) -> some View {
        let t = Catch.etaText(a.asDeparture, now: now)
        let live = a.source == "gps"
        return HStack(spacing: 10) {
            RouteBadge(label: a.route_short_name ?? "–", color: a.route_color, text: a.route_text_color, size: .small)
            Text(a.headsign.map { "spre \($0)" } ?? "—").font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 4)
            if live { Image(systemName: "dot.radiowaves.up.forward").font(.caption.weight(.bold)).foregroundStyle(.green) }
            Text(t.big + (t.small.map { " " + $0 } ?? "")).font(.subheadline.weight(.bold)).monospacedDigit()
                .foregroundStyle(live ? Color.green : a.source == "neconfirmat" ? Color.secondary : Color.primary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func open(_ a: StopArrival) {
        guard a.source == "gps", let v = a.vehicle_id else { return }
        app.selectedStop = nil
        app.selectedVehicleID = v
        app.following = true
    }
}
