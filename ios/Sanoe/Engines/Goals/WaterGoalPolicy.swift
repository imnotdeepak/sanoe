import Foundation

/// Water goal and entry rules from ADR 0006 (P0.11). The limits are product guardrails pending
/// qualified review, not clinical thresholds; they live here as one versioned value so a reviewed
/// change ships as a new policy version instead of edits scattered through views or widgets.
nonisolated struct WaterGoalPolicy: Equatable, Sendable {
    let version: String
    /// Daily targets above this are accepted with an informational warning.
    let referenceRangeUpperBound: Volume
    /// Daily targets above this are accepted only as observation goals and never scored.
    let scoringLimit: Volume
    /// A single entry above this asks the user to confirm the amount (typo guard, not a health limit).
    let entryConfirmationLimit: Volume

    /// Provisional policy `water-1`. See ADR 0006 for sources and the review that must approve it.
    static let current = WaterGoalPolicy(
        version: "water-1",
        referenceRangeUpperBound: Volume(millilitres: 4000),
        scoringLimit: Volume(millilitres: 6000),
        entryConfirmationLimit: Volume(millilitres: 2000)
    )

    /// Validates a daily water target entered as `value` in `unit`.
    func validateDailyTarget(_ value: Double, unit: VolumeUnit?) -> GoalValidation {
        let target: Volume
        switch volume(value, unit: unit) {
        case .failure(let rejection): return result(.invalid, [rejection.reason])
        case .success(let volume): target = volume
        }
        if target > scoringLimit { return result(.nonScoreable, [.aboveScoringLimit]) }
        if target > referenceRangeUpperBound { return result(.warning, [.aboveReferenceRange]) }
        return result(.valid, [])
    }

    /// Validates one logged water entry. Large entries are never rejected for being undesirable (§4);
    /// they only ask for confirmation.
    func validateEntry(_ value: Double, unit: VolumeUnit?) -> GoalValidation {
        let entry: Volume
        switch volume(value, unit: unit) {
        case .failure(let rejection): return result(.invalid, [rejection.reason])
        case .success(let volume): entry = volume
        }
        if entry > entryConfirmationLimit { return result(.warning, [.unusuallyLargeEntry]) }
        return result(.valid, [])
    }

    /// Daily completion for a minimum-quantity goal: clamp(observed / target, 0, 1) (§4).
    /// Returns nil when the target is not scoreable, so the day records no contribution instead of a
    /// zero, and never credits intake above the target (§5).
    func completion(observed: Volume, target: Volume) -> Double? {
        guard validateDailyTarget(target.millilitres, unit: .millilitre).isScoreable,
            observed.millilitres.isFinite
        else { return nil }
        return min(max(observed.millilitres / target.millilitres, 0), 1)
    }

    private struct Rejection: Error {
        let reason: GoalValidation.Reason
    }

    /// Shared checks for targets and entries: a volume unit, a finite value and a positive amount.
    private func volume(_ value: Double, unit: VolumeUnit?) -> Result<Volume, Rejection> {
        guard let unit else { return .failure(Rejection(reason: .unsupportedUnit)) }
        guard value.isFinite else { return .failure(Rejection(reason: .notFinite)) }
        guard value > 0 else { return .failure(Rejection(reason: .notPositive)) }
        let volume = Volume(value, unit)
        // A finite but enormous value can overflow when converted to millilitres.
        guard volume.millilitres.isFinite else { return .failure(Rejection(reason: .notFinite)) }
        return .success(volume)
    }

    private func result(_ status: GoalValidation.Status, _ reasons: [GoalValidation.Reason]) -> GoalValidation {
        GoalValidation(status: status, reasons: reasons, policyVersion: version)
    }
}
