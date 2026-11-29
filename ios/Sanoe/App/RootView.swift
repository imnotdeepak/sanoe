import SwiftUI

/// Provisional four-tab shell (P0.2). Each tab owns its navigation stack, so switching tabs keeps each tab's state.
struct RootView: View {
    @SceneStorage("selectedTab") private var selectedTab: AppTab = .today

    var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(AppTab.allCases) { tab in
                Tab(value: tab) {
                    NavigationStack {
                        TabPlaceholderView(tab: tab)
                    }
                } label: {
                    Label {
                        Text(tab.title)
                    } icon: {
                        Image(systemName: tab.systemImage)
                    }
                }
            }
        }
    }
}

#Preview {
    RootView()
}
