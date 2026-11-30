import SwiftUI
import WidgetKit

@main
struct SanoeWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PlaceholderWidget()
        #if DEBUG
            WaterQuickAddWidget()
        #endif
    }
}
