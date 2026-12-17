import AppIntents
import SwiftUI
import WidgetKit

/// Butonul din Control Center / ecranul de blocare / butonul Action: „Stația mea” – deschide aplicația direct la
/// stația aleasă (fără stație: la „Aproape”).
struct StopControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "ro.transittgm.app.stop-control", intent: SelectStopControlIntent.self) { config in
            ControlWidgetButton(action: OpenStopIntent(stop: config.stop)) {
                Label(config.stop?.name ?? String(localized: "Aproape"), systemImage: "bus.fill")
            }
        }
        .displayName("Stația mea")
        .description("Deschide Transit TGM la o stație salvată.")
    }
}

struct SelectStopControlIntent: ControlConfigurationIntent {
    static var title: LocalizedStringResource { "Stația" }
    static var description: IntentDescription { IntentDescription("Stația pe care o deschide butonul.") }

    @Parameter(title: "Stația") var stop: StopEntity?

    init() {}
}
