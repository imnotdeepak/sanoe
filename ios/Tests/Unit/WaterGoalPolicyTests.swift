import Foundation
import Testing

@testable import Sanoe

/// P0.11 water rules (ADR 0006), including the §4 cases: excessive hydration target,
/// zero/negative/non-finite targets and unit conversions.
struct WaterGoalPolicyTests {
    private let policy = WaterGoalPolicy.current

    // MARK: Unit conversions

    @Test func unitsConvertToCanonicalMillilitres() {
        #expect(Volume(1, .litre).millilitres == 1000)
        #expect(Volume(250, .millilitre).millilitres == 250)
        #expect(Volume(1, .usFluidOunce).millilitres == 29.573_529_562_5)
        #expect(abs(Volume(128, .usFluidOunce).millilitres - 3785.411_784) < 1e-9, "128 US fl oz is one US gallon")
    }

    @Test(arguments: VolumeUnit.allCases, [0.5, 8, 250, 2000])
    func conversionsRoundTrip(unit: VolumeUnit, value: Double) {
        let volume = Volume(value, unit)
        #expect(abs(volume.value(in: unit) - value) < 1e-9)
        #expect(abs(Volume(volume.value(in: .litre), .litre).millilitres - volume.millilitres) < 1e-9)
    }

    @Test func theSameTargetGetsTheSameResultInAnyUnit() {
        #expect(policy.validateDailyTarget(2, unit: .litre) == policy.validateDailyTarget(2000, unit: .millilitre))
        // 135 US fl oz ≈ 3,992 ml is inside the reference range; 136 ≈ 4,022 ml is just above it.
        #expect(policy.validateDailyTarget(135, unit: .usFluidOunce).status == .valid)
        #expect(policy.validateDailyTarget(136, unit: .usFluidOunce).status == .warning)
    }

    // MARK: Invalid targets

    @Test(arguments: [0, -1, -2000])
    func zeroAndNegativeTargetsAreInvalid(value: Double) {
        let result = policy.validateDailyTarget(value, unit: .millilitre)
        #expect(result.status == .invalid)
        #expect(result.reasons == [.notPositive])
        #expect(!result.isScoreable)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteTargetsAreInvalid(value: Double) {
        #expect(policy.validateDailyTarget(value, unit: .litre).reasons == [.notFinite])
    }

    @Test func aHugeFiniteValueThatOverflowsIsInvalid() {
        #expect(policy.validateDailyTarget(.greatestFiniteMagnitude, unit: .litre).reasons == [.notFinite])
    }

    @Test func aTargetWithoutAVolumeUnitIsInvalid() {
        #expect(policy.validateDailyTarget(2000, unit: nil).reasons == [.unsupportedUnit])
    }

    // MARK: Excessive targets

    @Test func ordinaryTargetsAreValid() {
        for millilitres in [250.0, 1500, 2000, 2700, 4000] {
            let result = policy.validateDailyTarget(millilitres, unit: .millilitre)
            #expect(result.status == .valid, "\(millilitres) ml")
            #expect(result.reasons.isEmpty)
        }
    }

    @Test func aTargetAboveTheReferenceRangeWarnsButStillScores() {
        let result = policy.validateDailyTarget(5, unit: .litre)
        #expect(result.status == .warning)
        #expect(result.reasons == [.aboveReferenceRange])
        #expect(result.isScoreable)
    }

    @Test func anExcessiveHydrationTargetIsNeverScored() {
        for litres in [6.001, 8, 10, 20] {
            let result = policy.validateDailyTarget(litres, unit: .litre)
            #expect(result.status == .nonScoreable, "\(litres) L")
            #expect(result.reasons == [.aboveScoringLimit])
            #expect(!result.isScoreable)
        }
        #expect(policy.validateDailyTarget(6, unit: .litre).status == .warning, "The limit itself is still scoreable")
    }

    @Test func everyResultCarriesThePolicyVersion() {
        #expect(policy.validateDailyTarget(2, unit: .litre).policyVersion == "water-1")
        #expect(policy.validateDailyTarget(-1, unit: .litre).policyVersion == "water-1")
        #expect(policy.validateEntry(250, unit: .millilitre).policyVersion == "water-1")
    }

    // MARK: Entries

    @Test func ordinaryEntriesAreValid() {
        #expect(policy.validateEntry(250, unit: .millilitre).status == .valid)
        #expect(policy.validateEntry(16, unit: .usFluidOunce).status == .valid)
    }

    @Test func aLargeEntryAsksForConfirmationButIsNeverRejected() {
        for litres in [2.5, 5, 50] {
            let result = policy.validateEntry(litres, unit: .litre)
            #expect(result.status == .warning, "\(litres) L")
            #expect(result.reasons == [.unusuallyLargeEntry])
        }
    }

    @Test(arguments: [0, -250, Double.nan, .infinity])
    func impossibleEntriesAreInvalid(value: Double) {
        #expect(policy.validateEntry(value, unit: .millilitre).status == .invalid)
    }

    // MARK: Completion

    @Test func completionIsPartialUpToTheTarget() throws {
        let target = Volume(2000, .millilitre)
        #expect(try #require(policy.completion(observed: Volume(millilitres: 0), target: target)) == 0)
        #expect(try #require(policy.completion(observed: Volume(1000, .millilitre), target: target)) == 0.5)
        #expect(try #require(policy.completion(observed: Volume(2, .litre), target: target)) == 1)
    }

    @Test func intakeAboveTheTargetEarnsNoExtraCredit() throws {
        let completion = try #require(policy.completion(observed: Volume(6, .litre), target: Volume(2, .litre)))
        #expect(completion == 1)
    }

    @Test func anExcessiveTargetHasNoCompletionEvenWhenMet() {
        #expect(policy.completion(observed: Volume(8, .litre), target: Volume(8, .litre)) == nil)
    }

    @Test func anInvalidTargetHasNoCompletion() {
        #expect(policy.completion(observed: Volume(1, .litre), target: Volume(millilitres: 0)) == nil)
        #expect(policy.completion(observed: Volume(millilitres: .nan), target: Volume(2, .litre)) == nil)
    }
}
