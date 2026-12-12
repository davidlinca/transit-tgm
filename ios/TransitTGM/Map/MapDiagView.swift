import SwiftUI

/// Modul diagnostic (Setări → Mod diagnostic): măsurătorile hărții, o dată pe secundă, ca orice decizie de
/// performanță să se poată verifica pe telefon (nu „pare mai lin”, ci ms și cadre).
struct MapDiagView: View {
    @Environment(LiveStore.self) private var live
    @Environment(EnergyStore.self) private var energy

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let d = MapDiagnostics.shared
            VStack(alignment: .leading, spacing: 2) {
                row("cadru", String(format: "%.2f ms (max %.1f)", d.frameMs, d.frameMaxMs), warn: d.frameMaxMs > 8)
                row("cadre/s", "\(d.framesPerSec) · actualizări/s \(d.updatesPerSec)")
                row("calcul 1 Hz", String(format: "%.2f ms", d.tickMs))
                row("autobuze", "\(d.buses) desenate · \(live.vehicles.count) live")
                row("ritm", String(format: "%.0f/s · cel mai rapid %.1f m/s", d.targetFPS, d.maxSpeed))
                row("ocolesc", "\(d.dodging) autobuze · imagini \(d.images)", warn: d.images > 150)
                row("push", age(live.lastPushAt, now: ctx.date) + (live.isPushLive ? " · conectat" : " · oprit"),
                    warn: live.isPushLive && (live.lastPushAt.map { ctx.date.timeIntervalSince($0) > 15 } ?? true))
                row("listă", age(live.lastRefreshAt, now: ctx.date)
                    + String(format: " · %.0f ms · %.1f KB", live.lastRefreshMs, Double(live.lastRefreshBytes) / 1024))
                row("mod", energy.mode.title)
                row("locația ta", d.userAccuracy.map { "±\(Int($0.rounded())) m" + (d.userCompass ? " · busolă" : "") } ?? "—",
                    warn: (d.userAccuracy ?? 0) > 50)
                row("aproape", d.nearestBus.map { b in
                    "\(b.label) la \(Int(b.meters.rounded())) m · GPS de \(Int((b.age ?? 0).rounded())) s · +\(Int((b.lead ?? 0).rounded())) m estimat"
                } ?? "—", warn: (d.nearestBus?.age ?? 0) > 45)
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.mapInk)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.mapSurface.opacity(0.92)).mapShadow())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Diagnostic hartă")
        }
    }

    private func row(_ k: String, _ v: String, warn: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(k).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
            Text(v).foregroundStyle(warn ? Color.orange : Color.mapInk)
        }
    }

    private func age(_ d: Date?, now: Date) -> String {
        guard let d else { return "—" }
        return "acum \(max(0, Int(now.timeIntervalSince(d)))) s"
    }
}
