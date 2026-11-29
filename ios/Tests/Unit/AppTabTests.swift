import Testing
@testable import Sanoe

struct AppTabTests {
    @Test func theFourPermanentTabsAreInDisplayOrder() {
        #expect(AppTab.allCases == [.today, .progress, .health, .profile])
    }

    @Test func rawValuesStayStableForSceneRestoration() {
        #expect(AppTab.allCases.map(\.rawValue) == ["today", "progress", "health", "profile"])
    }
}
