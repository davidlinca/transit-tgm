import SwiftUI

// Piesele comune ale interfeței (17 dec, aplicația nativă): insigna liniei, minutele, sursa, pastila de stare.

extension Color {
    /// Culoarea Transit TGM (teal, ca pe web).
    static let brand = Color(red: 15 / 255, green: 118 / 255, blue: 110 / 255)
    /// „Locația mea” și selecția pe hartă (#007DC9 – design 9 dec).
    static let mapAccent = Color(red: 0, green: 125 / 255, blue: 201 / 255)
    /// „live” (verdele din design, citibil și pe fundal închis).
    static let live = Color(red: 46 / 255, green: 160 / 255, blue: 67 / 255)

    init?(hex: String?) {
        guard let (r, g, b) = hex?.rgb else { return nil }
        self.init(red: r, green: g, blue: b)
    }
}

/// Insigna liniei (culoarea liniei, numărul cu alb/negru) – folosită peste tot, ca la Tranzy.
struct RouteBadge: View {
    enum Size { case small, regular, large }
    let label: String
    let color: String?
    let text: String?
    var size: Size = .regular

    @ScaledMetric(relativeTo: .headline) private var scale: CGFloat = 1

    var body: some View {
        let (font, w, h, r) = metrics
        Text(label)
            .font(font).monospacedDigit()
            .foregroundStyle(Color(hex: text) ?? .white)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 4)
            .frame(minWidth: w * scale, minHeight: h * scale)
            .background(Color(hex: color) ?? .gray, in: RoundedRectangle(cornerRadius: r, style: .continuous))
            .accessibilityLabel(String(localized: "Linia \(label)"))
    }

    private var metrics: (Font, CGFloat, CGFloat, CGFloat) {
        switch size {
        case .small: return (.onest(.caption, .heavy), 30, 22, 6)
        case .regular: return (.onest(.headline, .heavy), 44, 34, 10)
        case .large: return (.onest(.title3, .heavy), 56, 44, 13)
        }
    }
}

/// Minutele până sosește autobuzul: cifrele se rotesc la schimbare (ca în aplicațiile Apple), verde = live.
struct EtaText: View {
    let departure: Departure
    let now: Date
    var missed = false
    var big: Font = .onest(.title2, .bold)
    var small: Font = .onest(.caption, .semibold)

    var body: some View {
        let t = Catch.etaText(departure, now: now)
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(t.big).font(big).monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
            if let s = t.small { Text(s).font(small) }
        }
        .foregroundStyle(missed ? Color.secondary : departure.source == "gps" ? Color.live : Color.primary)
        .animation(.snappy, value: t.big)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Catch.spokenETA(t))
    }
}

/// Pastila de pe hartă – doar când e ceva de spus (13 dec): punct portocaliu = problemă cu datele, gri = informație.
struct StatusPill: View {
    let text: String
    let warning: Bool
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(warning ? Color.orange : Color.secondary.opacity(0.6)).frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(text).font(.onest(.footnote, .medium))
        }
        .padding(.horizontal, 14).frame(minHeight: 34)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
    }

    /// Ce spune pastila, în ordinea importanței; nil = totul merge (nu arătăm nimic).
    /// - fără conexiune / serverul nu răspunde;
    /// - pozițiile au înghețat (> 45 s; măsurat 9 dec: ~17 înghețări pe zi, pe la :20 și :50);
    /// - niciun autobuz în cursă (noaptea, sau pe sensul liniei alese) – altfel o hartă goală pare stricată.
    static func message(error: String?, stale: TimeInterval?, inService: Int, loaded: Bool,
                        lineFiltered: Bool) -> (text: String, warning: Bool)? {
        if let error { return (error, true) }
        if let stale { return (staleText(stale), true) }
        if loaded && inService == 0 {
            return (lineFiltered ? String(localized: "Niciun autobuz live pe acest sens acum") : String(localized: "Niciun autobuz în circulație acum"), false)
        }
        return nil
    }

    /// „Poziții întârziate · 70 s” / „· 2 min”.
    static func staleText(_ age: TimeInterval) -> String {
        let s = Int(age.rounded())
        return String(localized: "Poziții întârziate") + " · " + (s < 120 ? "\(s) s" : "\(s / 60) min")
    }
}

/// Rânduri care se umplu de la stânga la dreapta și trec pe rândul următor (insignele liniilor).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { x = 0; y += lineH + lineSpacing; lineH = 0 }
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
            w = max(w, x - spacing)
        }
        return CGSize(width: proposal.width ?? w, height: subviews.isEmpty ? 0 : y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += lineH + lineSpacing; lineH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            lineH = max(lineH, sz.height)
        }
    }
}

/// Steaua „salvează stația”: se umple cu un mic salt și o vibrație (ca în aplicațiile Apple).
struct SaveStarButton: View {
    let saved: Bool
    let name: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: saved ? "star.fill" : "star")
                .foregroundStyle(saved ? Color.yellow : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: saved)
        }
        .sensoryFeedback(saved ? .success : .selection, trigger: saved)
        .accessibilityLabel(saved ? String(localized: "Scoate \(name) din stațiile salvate") : String(localized: "Salvează stația \(name)"))
    }
}
