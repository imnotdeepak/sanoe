import Foundation

/// The four permanent bottom tabs (§2), in display order.
///
/// Raw values are persisted for scene restoration, so do not rename them.
nonisolated enum AppTab: String, CaseIterable, Identifiable {
    case today
    case progress
    case health
    case profile

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .today: "Today"
        case .progress: "Progress"
        case .health: "Health"
        case .profile: "Profile"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "checklist"
        case .progress: "calendar"
        case .health: "heart.text.square"
        case .profile: "person.crop.circle"
        }
    }
}
