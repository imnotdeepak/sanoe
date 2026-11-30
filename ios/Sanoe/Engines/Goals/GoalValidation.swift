import Foundation

/// Outcome of a central goal or record validation (§4). Every result carries the policy version that
/// produced it, so stored goal revisions can say which rules they were checked against.
nonisolated struct GoalValidation: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        /// Accepted and scoreable.
        case valid
        /// Accepted and scoreable; show the reasons to the user. Not a way around a block.
        case warning
        /// Accepted only as an observation or logging goal: it never earns score, Energy or streaks.
        case nonScoreable
        /// Rejected: the value cannot be stored.
        case invalid
    }

    enum Reason: String, Equatable, Sendable {
        case notFinite
        case notPositive
        case unsupportedUnit
        case aboveReferenceRange
        case aboveScoringLimit
        case unusuallyLargeEntry
    }

    let status: Status
    let reasons: [Reason]
    let policyVersion: String

    /// True when a goal with this result may count toward score, Energy and streaks as a primary goal.
    var isScoreable: Bool { status == .valid || status == .warning }
}
