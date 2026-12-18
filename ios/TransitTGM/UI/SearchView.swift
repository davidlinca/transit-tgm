import SwiftUI

/// Căutarea (în foaie, ca în Apple Maps): linii și stații, fără diacritice obligatorii („piata” găsește „Piața”).
/// Fără text: toate liniile, ca să le poți răsfoi.
struct SearchView: View {
    @Environment(AppState.self) private var app
    @Environment(CatalogStore.self) private var catalog
    @State private var query = ""
    @FocusState private var focused: Bool

    static func norm(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ro_RO")) }

    /// Liniile: după număr (începutul) sau, de la 3 litere, după capete.
    static func lines(_ routes: [RouteInfo], query: String) -> [RouteInfo] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        return q.isEmpty ? routes : routes.filter {
            norm($0.short_name).hasPrefix(q) || (q.count >= 3 && norm($0.terminals ?? "").contains(q))
        }
    }

    /// Stațiile cu același nume (două sensuri) apar o dată; alegem peronul cu cele mai multe linii.
    static func stops(_ platforms: [Platform], query: String) -> [Platform] {
        let q = norm(query.trimmingCharacters(in: .whitespaces))
        guard q.count >= 2 else { return [] }
        var seen = Set<String>(), out: [Platform] = []
        for p in platforms.filter({ norm($0.name).contains(q) })
            .sorted(by: { ($0.routes?.count ?? 0) > ($1.routes?.count ?? 0) }) where !seen.contains(p.name) {
            seen.insert(p.name); out.append(p)
        }
        return out.sorted { a, b in
            let pa = norm(a.name).hasPrefix(q), pb = norm(b.name).hasPrefix(q)
            if pa != pb { return pa }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        let lines = Self.lines(catalog.routes, query: query)
        let stops = Self.stops(catalog.platforms, query: query)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Stație sau linie", text: $query)
                        .font(.onest(.body))
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Șterge textul"))
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .background(.fill.tertiary, in: Capsule())
                Button("Anulează") { focused = false; app.searching = false }
                    .font(.onest(.body))
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)

            List {
                if !stops.isEmpty {
                    Section {
                        ForEach(stops) { p in
                            Button { app.open(.stop(p)) } label: { stopRow(p) }.buttonStyle(.plain)
                        }
                    } header: { Text("Stații").font(.onest(.subheadline, .semibold)).textCase(nil) }
                }
                if !lines.isEmpty {
                    Section {
                        ForEach(lines) { r in
                            Button { app.open(line: r) } label: { lineRow(r) }.buttonStyle(.plain)
                        }
                    } header: { Text("Linii").font(.onest(.subheadline, .semibold)).textCase(nil) }
                }
                if lines.isEmpty && stops.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .animation(.smooth(duration: 0.2), value: query)
        }
        .onAppear { focused = true }
    }

    private func lineRow(_ r: RouteInfo) -> some View {
        HStack(spacing: 12) {
            RouteBadge(label: r.short_name, color: r.display_color, text: r.display_text_color)
            Text(r.terminals ?? String(localized: "Linia \(r.short_name)")).font(.onest(.subheadline)).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        // VoiceOver: „Linia 20, Dispecerat Livezeni – Spitalul Județean” (nu doar „20”)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([String(localized: "Linia \(r.short_name)"), r.terminals].compactMap { $0 }.joined(separator: ", "))
    }

    private func stopRow(_ p: Platform) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "bus.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color(uiColor: .systemBackground))
                .frame(width: 34, height: 34).background(Color(uiColor: .label), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.onest(.body, .semibold))
                if let r = p.routes, !r.isEmpty {
                    Text(String(localized: "Linii: ") + r.joined(separator: ", ")).font(.onest(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([String(localized: "Stația \(p.name)"),
                             p.routes.flatMap { $0.isEmpty ? nil : String(localized: "linii: ") + $0.joined(separator: ", ") }]
                                .compactMap { $0 }.joined(separator: ", "))
    }
}
