import SwiftUI

/// Foaia de jos: un NavigationStack nativ. Rădăcina e „Aproape” (sau căutarea); peste ea se deschid stația, linia,
/// autobuzul, orarul, „Despre”. Harta urmează vârful foii (AppState).
struct SheetRoot: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            HomeView()
                .navigationDestination(for: AppState.Route.self) { r in
                    switch r {
                    case .stop(let p): StopView(platform: p)
                    case .line(let r): LineView(route: r)
                    case .vehicle(let id): VehicleView(vehicleID: id)
                    case .timetable(let r, let p): TimetableView(route: r, pattern: p)
                    case .about: AboutView()
                    }
                }
        }
        // unde e marginea de sus a foii (și în timp ce e trasă cu degetul): harta își lasă zona liberă deasupra
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
            if abs(y - app.sheetTop) > 0.5 { app.sheetTop = y }
        }
    }
}

/// Butonul de închidere din bara foii (nativ pe iOS 26: „x” în sticlă).
struct CloseToolbarItem: ToolbarContent {
    let action: () -> Void
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close, action: action)
                .accessibilityLabel(String(localized: "Închide"))
        }
    }
}
