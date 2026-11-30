import SwiftUI

@main
struct SanoeApp: App {
    init() {
        #if DEBUG
            // P0.3 persistence benchmark: the cross-process UI test launches the app as a second store
            // writer through SANOE_P03_* environment variables. Does nothing without them.
            CrossProcessCheck.runAppSideIfRequested()
            // P0.6 HealthKit spike: background delivery only wakes the app for an observer started at
            // launch. Does nothing unless background delivery was turned on in the spike screen.
            HealthKitWaterSpikeObserver.startIfEnabled()
            WidgetWriteSpikeHarness.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
