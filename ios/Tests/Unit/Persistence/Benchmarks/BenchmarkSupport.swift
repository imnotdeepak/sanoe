import Darwin
import Foundation
import SQLite3
import Testing

@testable import Sanoe

/// Benchmarks run only when SANOE_BENCHMARK=1 (set by the SanoeBenchmarks test plan or by
/// ios/scripts/benchmark.sh), so the default CI test run skips them.
enum BenchmarkEnvironment {
    static var isEnabled: Bool { ProcessInfo.processInfo.environment["SANOE_BENCHMARK"] == "1" }

    static var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["SANOE_BENCHMARK_OUTPUT_DIR"].map { URL(fileURLWithPath: $0) }
    }
}

struct MetricResult: Codable, Sendable {
    var name: String
    var unit = "ms"
    var samples: Int
    var min: Double
    var p50: Double
    var p95: Double
    var max: Double
    var mean: Double
    var footprintAfterMB: Double
    var note: String?
    var raw: [Double]

    init(name: String, milliseconds: [Double], footprintAfterMB: Double, note: String?) {
        let sorted = milliseconds.sorted()
        func percentile(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let rank = Int((fraction * Double(sorted.count)).rounded(.up))
            return sorted[Swift.max(0, Swift.min(sorted.count - 1, rank - 1))]
        }
        self.name = name
        samples = sorted.count
        min = sorted.first ?? 0
        p50 = percentile(0.5)
        p95 = percentile(0.95)
        max = sorted.last ?? 0
        mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        self.footprintAfterMB = footprintAfterMB
        self.note = note
        raw = milliseconds
    }
}

struct MemorySample: Codable, Sendable {
    var phase: String
    var footprintMB: Double
    var peakFootprintMB: Double
}

struct BenchmarkEnvironmentInfo: Codable, Sendable {
    var deviceModel: String
    var deviceName: String
    var isSimulator: Bool
    var osVersion: String
    var buildConfiguration: String
    var processorCount: Int
    var physicalMemoryGB: Double
    var thermalState: String
    var lowPowerMode: Bool

    static func current() -> BenchmarkEnvironmentInfo {
        let environment = ProcessInfo.processInfo.environment
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #if DEBUG
            let configuration = "Debug"
        #else
            let configuration = "Release"
        #endif
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        return BenchmarkEnvironmentInfo(
            deviceModel: environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machine,
            deviceName: environment["SIMULATOR_DEVICE_NAME"] ?? "physical device",
            isSimulator: environment["SIMULATOR_UDID"] != nil,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, buildConfiguration: configuration,
            processorCount: ProcessInfo.processInfo.activeProcessorCount,
            physicalMemoryGB: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824, thermalState: thermal,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

struct BenchmarkReport: Codable, Sendable {
    var schemaVersion = 1
    var suite: String
    var framework: PersistenceFramework
    var startedAt = Date()
    var finishedAt: Date?
    var environment = BenchmarkEnvironmentInfo.current()
    var fixture: FixtureManifest?
    var metrics: [MetricResult] = []
    var memory: [MemorySample] = []
    var counts: [String: Int] = [:]
    var checks: [String: Bool] = [:]
    var storeFileBytes: [String: Int] = [:]
    var sqliteIndexes: [String] = []
    var notes: [String] = []
}

enum MemoryProbe {
    /// Physical footprint (what iOS uses for memory limits) and its peak for this process, in MB.
    static func footprint() -> (current: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }
}

/// Collects timings and memory for one benchmark test. Used from a single task only.
final class BenchmarkRecorder {
    private(set) var report: BenchmarkReport

    init(suite: String, framework: PersistenceFramework) {
        report = BenchmarkReport(suite: suite, framework: framework)
    }

    func milliseconds(_ duration: Duration) -> Double { CrossProcessCheck.milliseconds(duration) }

    /// Runs `body` `iterations` times and records each duration.
    func measure(_ name: String, iterations: Int, note: String? = nil, _ body: (Int) async throws -> Void)
        async rethrows
    {
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        var footprint = 0.0
        for iteration in 0..<iterations {
            let start = ContinuousClock.now
            try await body(iteration)
            samples.append(milliseconds(start.duration(to: .now)))
            footprint = Swift.max(footprint, MemoryProbe.footprint().current)
        }
        add(MetricResult(name: name, milliseconds: samples, footprintAfterMB: footprint, note: note))
    }

    /// Records one timed run of `body` and returns its result.
    func once<T>(_ name: String, note: String? = nil, _ body: () async throws -> T) async rethrows -> T {
        let start = ContinuousClock.now
        let value = try await body()
        add(
            MetricResult(
                name: name, milliseconds: [milliseconds(start.duration(to: .now))],
                footprintAfterMB: MemoryProbe.footprint().current, note: note))
        return value
    }

    func add(_ metric: MetricResult) {
        report.metrics.append(metric)
        print(
            String(
                format: "[benchmark] %@ %@: n=%d p50=%.3f ms p95=%.3f ms max=%.3f ms footprint=%.1f MB",
                report.framework.rawValue, metric.name, metric.samples, metric.p50, metric.p95, metric.max,
                metric.footprintAfterMB))
    }

    func memory(_ phase: String) {
        let sample = MemoryProbe.footprint()
        report.memory.append(MemorySample(phase: phase, footprintMB: sample.current, peakFootprintMB: sample.peak))
        print(String(format: "[benchmark] memory %@: %.1f MB (peak %.1f MB)", phase, sample.current, sample.peak))
    }

    func check(_ name: String, _ passed: Bool) {
        report.checks[name] = passed
        #expect(passed, "\(name)")
    }

    func count(_ name: String, _ value: Int) { report.counts[name] = value }
    func note(_ text: String) { report.notes.append(text) }
    func setFixture(_ manifest: FixtureManifest) { report.fixture = manifest }

    func recordStoreFiles(_ label: String, _ storeURL: URL) {
        for file in PrototypeStores.storeFiles(storeURL) {
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            report.storeFileBytes["\(label)/\(file.lastPathComponent)"] = size
        }
    }

    func recordIndexes(_ storeURL: URL) {
        report.sqliteIndexes = SQLiteInspector.indexes(storeURL)
    }

    /// Writes the report as JSON: a test attachment (survives device runs in the .xcresult), a file
    /// in SANOE_BENCHMARK_OUTPUT_DIR when set (simulator runs), and one line on standard output.
    func publish() throws {
        report.finishedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        let name = "p03-\(report.suite)-\(report.framework.rawValue).json"
        Attachment.record(Array(data), named: name)
        if let directory = BenchmarkEnvironment.outputDirectory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: name))
        }
        print("[benchmark] report \(name): \(data.count) bytes")
    }
}

enum SQLiteInspector {
    /// Index definitions in a store, read straight from SQLite (evidence that indexes match queries).
    static func indexes(_ storeURL: URL) -> [String] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(storeURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        let query =
            "SELECT tbl_name, name, coalesce(sql, '(automatic)') FROM sqlite_master WHERE type = 'index' ORDER BY 1, 2"
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let columns = (0..<3).map { String(cString: sqlite3_column_text(statement, $0)) }
            rows.append("\(columns[0]).\(columns[1]): \(columns[2])")
        }
        return rows
    }
}
