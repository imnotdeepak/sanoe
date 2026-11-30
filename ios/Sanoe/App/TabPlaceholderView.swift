import SwiftUI

/// Empty state for a tab until its real screens exist (P3). Never shows sample health data (§2).
struct TabPlaceholderView: View {
    let tab: AppTab

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(heading)
            } icon: {
                Image(systemName: tab.systemImage)
            }
        } description: {
            Text(message)
        } actions: {
            #if DEBUG
                if tab == .profile {
                    // P0.6 spike, debug builds only.
                    NavigationLink("HealthKit water test") { HealthKitWaterSpikeView() }
                    // P0.7 spike, debug builds only.
                    NavigationLink("Widget write test") { WidgetWriteSpikeView() }
                }
            #endif
        }
        .navigationTitle(Text(tab.title))
    }

    private var heading: LocalizedStringResource {
        switch tab {
        case .today: "No trackers yet"
        case .progress: "No history yet"
        case .health: "No recorded data"
        case .profile: "Nothing to set up yet"
        }
    }

    private var message: LocalizedStringResource {
        switch tab {
        case .today: "Daily tasks for the trackers you add will appear here."
        case .progress: "Your consistency history will appear here once you start tracking."
        case .health: "Recorded metrics will appear here once you log data."
        case .profile: "Trackers, goals and privacy settings will appear here."
        }
    }
}

#Preview {
    NavigationStack {
        TabPlaceholderView(tab: .today)
    }
}
