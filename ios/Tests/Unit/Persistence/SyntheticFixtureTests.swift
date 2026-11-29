import Foundation
import Testing

@testable import Sanoe

struct SyntheticFixtureTests {
    private static let fiveYears = SyntheticFixtureGenerator.make(.fiveYears)
    private final class BundleToken {}

    @Test func theSameSpecAlwaysProducesTheSameFixture() {
        let first = SyntheticFixtureGenerator.make(.contract)
        let second = SyntheticFixtureGenerator.make(.contract)
        #expect(first.entries == second.entries)
        #expect(first.goalRevisions == second.goalRevisions)
        #expect(first.healthSamples == second.healthSamples)
        #expect(FixtureManifest(first) == FixtureManifest(second))
    }

    @Test func aDifferentSeedProducesDifferentData() {
        var spec = FixtureSpec.contract
        spec.seed += 1
        #expect(
            FixtureManifest(SyntheticFixtureGenerator.make(spec)).sha256
                != FixtureManifest(TestStores.contractFixture).sha256)
    }

    @Test(arguments: [FixtureSpec.oneDay, .thirtyDays, .oneYear, .contract])
    func everySizeHasExactlyTheRequestedRecords(_ spec: FixtureSpec) {
        let fixture = SyntheticFixtureGenerator.make(spec)
        #expect(fixture.entries.count == spec.entryCount)
        #expect(fixture.healthSamples.count == spec.healthSampleCount)
        #expect(Set(fixture.entries.map(\.entryID)).count == spec.entryCount)
        #expect(Set(fixture.entries.map(\.operationID)).count == spec.entryCount)
    }

    /// The committed manifest pins the 100k benchmark fixture: any change to the generator's output
    /// fails here. To regenerate it, run this test with TEST_RUNNER_SANOE_FIXTURE_MANIFEST_OUTPUT=<path>.
    @Test func theHundredThousandEntryFixtureMatchesTheCommittedManifest() throws {
        let manifest = FixtureManifest(Self.fiveYears)
        if let output = ProcessInfo.processInfo.environment["SANOE_FIXTURE_MANIFEST_OUTPUT"] {
            try manifest.encoded().write(to: URL(fileURLWithPath: output))
        }
        let url = try #require(
            Bundle(for: BundleToken.self).url(forResource: "five-years-100k.manifest", withExtension: "json"))
        let committed = try JSONDecoder().decode(FixtureManifest.self, from: Data(contentsOf: url))
        #expect(manifest == committed)
    }

    @Test func theBenchmarkFixtureIsRealisticallyShaped() {
        let fixture = Self.fiveYears
        let manifest = FixtureManifest(fixture)
        #expect(manifest.entries == 100_000)
        #expect(manifest.firstEntryDay == FixtureSpec.fiveYears.startDay)
        #expect(manifest.lastEntryDay == FixtureSpec.fiveYears.endDay)
        #expect(manifest.distinctEntryDays == FixtureSpec.fiveYears.dayCount)
        #expect(manifest.entriesPerTracker.count == 10)  // every manual tracker; steps only via HealthKit
        #expect(manifest.entriesPerTimeZone.count >= 4)  // home plus several trips
        #expect(manifest.entriesOnDSTTransitionDays > 0)
        #expect(manifest.entriesPerSource["widget", default: 0] > 0)
        #expect(
            Set(manifest.healthSamplesPerType.keys) == [
                SyntheticFixtureGenerator.stepsType, SyntheticFixtureGenerator.waterType,
            ])
        // Local day always agrees with the timestamp in the entry's own time zone.
        let inconsistent = fixture.entries.filter {
            LocalDay.containing($0.timestamp, in: TimeZone(identifier: $0.timeZoneID)!) != $0.localDay
        }
        #expect(inconsistent.isEmpty)
        #expect(fixture.entries.allSatisfy { $0.quantity.isFinite && $0.quantity > 0 })
    }
}
