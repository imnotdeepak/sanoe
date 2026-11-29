import SwiftUI

@main
struct SanoeApp: App {
    init() {
        #if DEBUG
            // P0.3 persistence benchmark: the cross-process UI test launches the app as a second store
            // writer through SANOE_P03_* environment variables. Does nothing without them.
            CrossProcessCheck.runAppSideIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
