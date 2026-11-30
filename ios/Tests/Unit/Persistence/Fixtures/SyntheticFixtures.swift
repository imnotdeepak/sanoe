import CryptoKit
import Foundation

@testable import Sanoe

/// SplitMix64 with its own range reduction. The standard library's random APIs may change their
/// algorithms between Swift releases, so fixtures use only this fixed generator.
struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// Uniform integer in `0..<bound` (multiply-shift on the top 32 bits).
    mutating func int(below bound: Int) -> Int {
        Int(((next() >> 32) &* UInt64(bound)) >> 32)
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + int(below: range.count)
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(below: items.count)]
    }

    /// Random (version 4) UUID drawn from this generator.
    mutating func uuid() -> UUID {
        let high = next()
        let low = next()
        var bytes = (0..<8).map { UInt8(truncatingIfNeeded: high >> (8 * $0)) }
        bytes += (0..<8).map { UInt8(truncatingIfNeeded: low >> (8 * $0)) }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
                bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}

/// A named, seeded fixture size. Same spec, same output, on any machine.
struct FixtureSpec: Codable, Hashable, Sendable {
    var name: String
    var seed: UInt64
    var startDay: LocalDay
    var dayCount: Int
    var entryCount: Int
    var healthSampleCount: Int

    var endDay: LocalDay { startDay.adding(days: dayCount - 1) }

    /// The ≥100k-entry, five-year benchmark dataset (§15, §18).
    static let fiveYears = FixtureSpec(
        name: "five-years-100k", seed: 20_261_129, startDay: LocalDay(year: 2021, month: 1, day: 1), dayCount: 1_826,
        entryCount: 100_000, healthSampleCount: 20_000)
    static let oneYear = FixtureSpec(
        name: "one-year", seed: 20_261_129, startDay: LocalDay(year: 2025, month: 1, day: 1), dayCount: 365,
        entryCount: 20_000, healthSampleCount: 4_000)
    static let thirtyDays = FixtureSpec(
        name: "thirty-days", seed: 20_261_129, startDay: LocalDay(year: 2025, month: 3, day: 1), dayCount: 30,
        entryCount: 1_650, healthSampleCount: 330)
    static let oneDay = FixtureSpec(
        name: "one-day", seed: 20_261_129, startDay: LocalDay(year: 2025, month: 3, day: 9), dayCount: 1,
        entryCount: 55, healthSampleCount: 11)
    /// Small fixture for the default test run; spans the March 2025 DST change in Toronto.
    static let contract = FixtureSpec(
        name: "contract-60-days", seed: 7, startDay: LocalDay(year: 2025, month: 2, day: 1), dayCount: 60,
        entryCount: 2_000, healthSampleCount: 300)
}

struct TrackerProfile: Sendable {
    var typeID: String
    var name: String
    var unit: CanonicalUnit
    /// Share of manual entries, per 1,000.
    var weight: Int
    var quantities: [Double]
    var hours: [Int]
    var widgetPercent: Int
    var targets: [Double]

    private static func values(_ range: ClosedRange<Int>, by step: Int = 1) -> [Double] {
        Array(stride(from: range.lowerBound, through: range.upperBound, by: step)).map(Double.init)
    }

    /// Additive trackers from §3 with plausible, illustrative synthetic values (not health advice).
    static let all: [TrackerProfile] = [
        TrackerProfile(
            typeID: "water", name: "Water", unit: .milliliter, weight: 300, quantities: [150, 250, 330, 500, 750],
            hours: Array(7...22), widgetPercent: 25, targets: [2_000, 2_500, 3_000]),
        TrackerProfile(
            typeID: "push-ups", name: "Push-ups", unit: .count, weight: 120, quantities: values(5...40),
            hours: Array(6...21), widgetPercent: 15, targets: [50, 100]),
        TrackerProfile(
            typeID: "pull-ups", name: "Pull-ups", unit: .count, weight: 80, quantities: values(1...15),
            hours: Array(6...21), widgetPercent: 10, targets: [20, 30]),
        TrackerProfile(
            typeID: "meditation", name: "Meditation", unit: .second, weight: 80,
            quantities: [300, 600, 900, 1_200, 1_800], hours: [5, 6, 7, 8, 20, 21, 22, 23], widgetPercent: 0,
            targets: [600, 1_200]),
        TrackerProfile(
            typeID: "reading", name: "Reading", unit: .count, weight: 100, quantities: values(5...60),
            hours: [19, 20, 21, 22, 23, 0, 1, 2], widgetPercent: 0, targets: [20, 30]),
        TrackerProfile(
            typeID: "mobility", name: "Mobility", unit: .second, weight: 60, quantities: values(300...1_800, by: 60),
            hours: Array(6...20), widgetPercent: 0, targets: [600, 900]),
        TrackerProfile(
            typeID: "sunlight", name: "Sunlight", unit: .second, weight: 80, quantities: values(600...3_600, by: 300),
            hours: Array(8...18), widgetPercent: 0, targets: [1_800]),
        TrackerProfile(
            typeID: "cold-shower", name: "Cold showers", unit: .count, weight: 40, quantities: [1],
            hours: [6, 7, 8, 9], widgetPercent: 0, targets: [1]),
        TrackerProfile(
            typeID: "breathwork", name: "Breathwork", unit: .second, weight: 60, quantities: values(120...900, by: 60),
            hours: Array(6...22), widgetPercent: 0, targets: [300, 600]),
        TrackerProfile(
            typeID: "custom-stretch-breaks", name: "Stretch breaks", unit: .count, weight: 80,
            quantities: values(1...5), hours: Array(9...18), widgetPercent: 0, targets: [4, 6]),
        TrackerProfile(
            typeID: "steps", name: "Steps", unit: .count, weight: 0, quantities: [], hours: [], widgetPercent: 0,
            targets: [8_000]),
    ]
}

struct SyntheticFixture: Sendable {
    var spec: FixtureSpec
    var trackers: [TrackerValue]
    var goalRevisions: [GoalRevisionValue]
    var entries: [EntryValue]
    var healthSamples: [HealthSampleValue]

    func tracker(_ typeID: String) -> TrackerValue? { trackers.first { $0.typeID == typeID } }
}

enum SyntheticFixtureGenerator {
    static let generatorVersion = 1
    static let homeTimeZone = "America/Toronto"
    static let travelTimeZones = [
        "Europe/London", "America/Vancouver", "Asia/Tokyo", "Australia/Lord_Howe", "Asia/Kolkata",
    ]
    static let stepsType = "HKQuantityTypeIdentifierStepCount"
    static let waterType = "HKQuantityTypeIdentifierDietaryWater"

    static func make(_ spec: FixtureSpec) -> SyntheticFixture {
        var random = SeededGenerator(seed: spec.seed)
        let days = (0..<spec.dayCount).map { spec.startDay.adding(days: $0) }
        let zones = timeZoneSchedule(dayCount: spec.dayCount, &random)
        var calendars: [String: Calendar] = [:]
        func calendar(_ zoneID: String) -> Calendar {
            if let cached = calendars[zoneID] { return cached }
            let made = Calendar.gregorian(in: TimeZone(identifier: zoneID) ?? .gmt)
            calendars[zoneID] = made
            return made
        }
        func instant(_ day: LocalDay, hour: Int, minute: Int, second: Int, zone: String) -> Date {
            let parts = DateComponents(
                year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: second)
            return calendar(zone).date(from: parts) ?? Date(timeIntervalSince1970: 0)
        }

        let created = instant(spec.startDay, hour: 9, minute: 0, second: 0, zone: homeTimeZone)
        let trackers = TrackerProfile.all.map { profile in
            TrackerValue(
                trackerID: random.uuid(), typeID: profile.typeID, name: profile.name, canonicalUnit: profile.unit,
                isArchived: false, createdAt: created, updatedAt: created)
        }

        var goalRevisions: [GoalRevisionValue] = []
        for (profile, tracker) in zip(TrackerProfile.all, trackers) {
            let goalID = random.uuid()
            let revisionCount = 1 + random.int(below: 3)
            var offsets = [0] + (1..<revisionCount).map { _ in random.int(below: max(1, spec.dayCount)) }
            offsets.sort()
            for (index, offset) in offsets.enumerated() {
                let day = days[offset]
                let role: GoalRole =
                    ["water", "push-ups"].contains(profile.typeID)
                    ? .primary : random.pick([GoalRole.primary, .supporting, .observation])
                goalRevisions.append(
                    GoalRevisionValue(
                        revisionID: random.uuid(), goalID: goalID, trackerID: tracker.trackerID, revision: index + 1,
                        goalType: "minimumQuantity", role: role, target: random.pick(profile.targets),
                        unit: profile.unit, effectiveDay: day, safetyPolicyVersion: 1, operationID: random.uuid(),
                        createdAt: instant(day, hour: 12, minute: 0, second: 0, zone: homeTimeZone)))
            }
        }

        let manualProfiles = Array(zip(TrackerProfile.all, trackers)).filter { $0.0.weight > 0 }
        var entries: [EntryValue] = []
        entries.reserveCapacity(spec.entryCount)
        for index in 0..<spec.entryCount {
            let dayIndex = index * spec.dayCount / spec.entryCount
            var roll = random.int(below: 1_000)
            var chosen = manualProfiles[manualProfiles.count - 1]
            for candidate in manualProfiles {
                if roll < candidate.0.weight {
                    chosen = candidate
                    break
                }
                roll -= candidate.0.weight
            }
            let (profile, tracker) = chosen
            let zone = zones[dayIndex]
            let timestamp = instant(
                days[dayIndex], hour: random.pick(profile.hours), minute: random.int(below: 60),
                second: random.int(below: 60), zone: zone)
            let quantity = random.pick(profile.quantities)
            let source: EntrySource = random.int(below: 100) < profile.widgetPercent ? .widget : .manual
            let loggedAt = timestamp.addingTimeInterval(Double(random.int(below: 120)))
            entries.append(
                EntryValue(
                    entryID: random.uuid(), trackerID: tracker.trackerID, operationID: random.uuid(),
                    timestamp: timestamp, localDay: LocalDay.containing(timestamp, calendar: calendar(zone)),
                    timeZoneID: zone, quantity: quantity, unit: profile.unit, source: source, note: nil, revision: 1,
                    createdAt: loggedAt, updatedAt: loggedAt, deletedAt: nil))
        }

        let stepsTracker = trackers[TrackerProfile.all.firstIndex { $0.typeID == "steps" } ?? 0]
        let waterTracker = trackers[0]
        var samples: [HealthSampleValue] = []
        samples.reserveCapacity(spec.healthSampleCount)
        for index in 0..<spec.healthSampleCount {
            let dayIndex = index * spec.dayCount / max(1, spec.healthSampleCount)
            let zone = zones[dayIndex]
            let isSteps = random.int(below: 100) < 85
            let start = instant(
                days[dayIndex], hour: random.int(in: 7...21), minute: random.int(below: 60), second: 0, zone: zone)
            let minutes = isSteps ? random.int(in: 10...60) : 0
            samples.append(
                HealthSampleValue(
                    sampleID: random.uuid(), typeID: isSteps ? stepsType : waterType,
                    trackerID: isSteps ? stepsTracker.trackerID : waterTracker.trackerID, startDate: start,
                    endDate: start.addingTimeInterval(Double(minutes * 60)),
                    localDay: LocalDay.containing(start, calendar: calendar(zone)), timeZoneID: zone,
                    quantity: isSteps ? Double(random.int(in: 50...2_500)) : random.pick([200, 250, 300, 500]),
                    unit: isSteps ? .count : .milliliter,
                    sourceBundleID: isSteps
                        ? random.pick(["com.example.phone", "com.example.watch"]) : "com.example.otherwaterapp"))
        }

        return SyntheticFixture(
            spec: spec, trackers: trackers, goalRevisions: goalRevisions, entries: entries, healthSamples: samples)
    }

    /// Home time zone with deterministic trips abroad every two to five months.
    private static func timeZoneSchedule(dayCount: Int, _ random: inout SeededGenerator) -> [String] {
        var zones = Array(repeating: homeTimeZone, count: dayCount)
        var day = random.int(in: 20...60)
        while day < dayCount {
            let length = random.int(in: 3...12)
            let destination = random.pick(travelTimeZones)
            for travelDay in day..<min(dayCount, day + length) { zones[travelDay] = destination }
            day += length + random.int(in: 60...150)
        }
        return zones
    }
}

/// Summary of a fixture, committed next to the generator so any change in its output is caught.
struct FixtureManifest: Codable, Equatable, Sendable {
    var generatorVersion: Int
    var spec: FixtureSpec
    var trackers: Int
    var goalRevisions: Int
    var entries: Int
    var healthSamples: Int
    var firstEntryDay: LocalDay
    var lastEntryDay: LocalDay
    var distinctEntryDays: Int
    /// Distinct tracker-days, which is the number of DailySummary rows the fixture produces.
    var trackerDays: Int
    var entriesPerTracker: [String: Int]
    var quantityPerTracker: [String: Double]
    var entriesPerSource: [String: Int]
    var entriesPerTimeZone: [String: Int]
    var entriesOnDSTTransitionDays: Int
    var healthSamplesPerType: [String: Int]
    /// SHA-256 over a canonical binary encoding of every record.
    var sha256: String

    init(_ fixture: SyntheticFixture) {
        let typeByTracker = Dictionary(uniqueKeysWithValues: fixture.trackers.map { ($0.trackerID, $0.typeID) })
        generatorVersion = SyntheticFixtureGenerator.generatorVersion
        spec = fixture.spec
        trackers = fixture.trackers.count
        goalRevisions = fixture.goalRevisions.count
        entries = fixture.entries.count
        healthSamples = fixture.healthSamples.count
        let days = fixture.entries.map(\.localDay)
        firstEntryDay = days.min() ?? fixture.spec.startDay
        lastEntryDay = days.max() ?? fixture.spec.startDay
        distinctEntryDays = Set(days).count
        trackerDays = Set(fixture.entries.map(\.summaryKey)).count
        var perTracker: [String: Int] = [:]
        var quantities: [String: Double] = [:]
        var perSource: [String: Int] = [:]
        var perZone: [String: Int] = [:]
        var transitionDays: [String: Bool] = [:]
        var onTransitionDays = 0
        for entry in fixture.entries {
            let type = typeByTracker[entry.trackerID] ?? "?"
            perTracker[type, default: 0] += 1
            quantities[type, default: 0] += entry.quantity
            perSource[entry.source.rawValue, default: 0] += 1
            perZone[entry.timeZoneID, default: 0] += 1
            let dayKey = "\(entry.timeZoneID)|\(entry.localDay.key)"
            let isTransition =
                transitionDays[dayKey]
                ?? {
                    let calendar = Calendar.gregorian(in: TimeZone(identifier: entry.timeZoneID) ?? .gmt)
                    let start = calendar.startOfDay(for: entry.timestamp)
                    let next = calendar.date(byAdding: .day, value: 1, to: start) ?? start
                    return next.timeIntervalSince(start) != 86_400
                }()
            transitionDays[dayKey] = isTransition
            if isTransition { onTransitionDays += 1 }
        }
        entriesPerTracker = perTracker
        quantityPerTracker = quantities
        entriesPerSource = perSource
        entriesPerTimeZone = perZone
        entriesOnDSTTransitionDays = onTransitionDays
        var perType: [String: Int] = [:]
        for sample in fixture.healthSamples { perType[sample.typeID, default: 0] += 1 }
        healthSamplesPerType = perType
        sha256 = Self.digest(fixture)
    }

    private static func digest(_ fixture: SyntheticFixture) -> String {
        var hasher = CanonicalHasher()
        for tracker in fixture.trackers {
            hasher.put(tracker.trackerID)
            hasher.put(tracker.typeID)
            hasher.put(tracker.canonicalUnit.rawValue)
            hasher.put(tracker.createdAt)
        }
        for goal in fixture.goalRevisions {
            hasher.put(goal.revisionID)
            hasher.put(goal.goalID)
            hasher.put(goal.trackerID)
            hasher.put(Int64(goal.revision))
            hasher.put(goal.role.rawValue)
            hasher.put(goal.target)
            hasher.put(Int64(goal.effectiveDay.key))
            hasher.put(goal.operationID)
        }
        for entry in fixture.entries {
            hasher.put(entry.entryID)
            hasher.put(entry.trackerID)
            hasher.put(entry.operationID)
            hasher.put(entry.timestamp)
            hasher.put(Int64(entry.localDay.key))
            hasher.put(entry.timeZoneID)
            hasher.put(entry.quantity)
            hasher.put(entry.unit.rawValue)
            hasher.put(entry.source.rawValue)
            hasher.put(entry.createdAt)
        }
        for sample in fixture.healthSamples {
            hasher.put(sample.sampleID)
            hasher.put(sample.typeID)
            hasher.put(sample.startDate)
            hasher.put(sample.endDate)
            hasher.put(Int64(sample.localDay.key))
            hasher.put(sample.quantity)
            hasher.put(sample.sourceBundleID)
        }
        return hasher.hexDigest()
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

private struct CanonicalHasher {
    private var hash = SHA256()

    mutating func put(_ uuid: UUID) {
        withUnsafeBytes(of: uuid.uuid) { hash.update(bufferPointer: $0) }
    }

    mutating func put(_ value: Int64) {
        withUnsafeBytes(of: value.littleEndian) { hash.update(bufferPointer: $0) }
    }

    mutating func put(_ value: Double) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { hash.update(bufferPointer: $0) }
    }

    mutating func put(_ date: Date) { put(date.timeIntervalSince1970) }

    mutating func put(_ string: String) {
        hash.update(data: Data(string.utf8))
        hash.update(data: Data([0]))
    }

    func hexDigest() -> String { hash.finalize().map { String(format: "%02x", $0) }.joined() }
}
