import Foundation

// P0.7 spike: how a widget tap reaches the store (§9, ADR 0003). The widget never opens the store.
// It writes one durable command file per tap into the App Group inbox and reads a snapshot the app
// publishes. Only the app writes the store: it drains the inbox through the idempotent `log` path,
// publishes a new snapshot, then deletes the drained files. This file is compiled into the app, the
// widget extension and the UI-test runner, so it must not depend on the persistence prototype.

nonisolated enum SanoeAppGroup {
    static let identifier = "group.com.lycheecorp.sanoe"

    /// The shared container, or nil when the App Group entitlement is missing.
    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// Root of the widget-write files inside the container.
    static func widgetWritesRoot() -> URL? {
        containerURL()?.appending(path: "WidgetWrites", directoryHint: .isDirectory)
    }
}

/// The spike's water tracker. P1 replaces this with the user's real water tracker ID.
nonisolated enum WidgetWriteSpike {
    static let waterTrackerID = UUID(uuidString: "5A10E000-0007-4000-8000-000000000001")!
    static let quickAddMilliliters: [Int] = [150, 250, 500]
    static let waterWidgetKind = "WaterQuickAddWidget"
}

/// One widget tap. Both IDs are created once, at the tap, so a retried or replayed command is the
/// same operation (§9, §12). Times are stored with the time zone so the app files the entry under
/// the local day it was logged on, even if the app drains it after midnight or after travel.
nonisolated struct WidgetLogCommand: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var operationID: UUID
    var entryID: UUID
    var trackerID: UUID
    var timestamp: Date
    var timeZoneID: String
    var milliliters: Double
    /// Name of the process that created the command (evidence of where the App Intent ran).
    var createdBy: String

    init(
        operationID: UUID = UUID(), entryID: UUID = UUID(), trackerID: UUID, timestamp: Date,
        timeZone: TimeZone, milliliters: Double, createdBy: String = ProcessInfo.processInfo.processName
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.operationID = operationID
        self.entryID = entryID
        self.trackerID = trackerID
        self.timestamp = timestamp
        timeZoneID = timeZone.identifier
        self.milliliters = milliliters
        self.createdBy = createdBy
    }

    /// The command's local day as `yyyymmdd`, the same key the store uses.
    var localDayKey: Int32 {
        WidgetDay.key(timestamp, in: TimeZone(identifier: timeZoneID) ?? .current)
    }
}

nonisolated enum WidgetDay {
    static func key(_ instant: Date, in timeZone: TimeZone) -> Int32 {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return Int32((parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0))
    }
}

/// What the app last published for the widget: the stored total for one local day, and the IDs of
/// the drained widget commands for that day. If the app stops after publishing but before deleting
/// the files, the widget sees those commands both here and in the inbox, and must count them once.
nonisolated struct WidgetSnapshot: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var localDayKey: Int32
    var totalMilliliters: Double
    var includedOperationIDs: Set<UUID>
    var publishedAt: Date
}

/// The durable command inbox: one JSON file per operation, `<operationID>.json`. Writing the same
/// operation again replaces its file, so a repeated tap delivery cannot create a second command.
nonisolated struct WidgetCommandInbox: Sendable {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    var inboxDirectory: URL { root.appending(path: "Inbox", directoryHint: .isDirectory) }
    var quarantineDirectory: URL { root.appending(path: "Unreadable", directoryHint: .isDirectory) }
    var snapshotURL: URL { root.appending(path: "snapshot.json") }

    /// Files must be writable while the phone is locked after its first unlock (widget taps on the
    /// Lock Screen), so they use "until first unlock" protection. iOS enforces this only on a device.
    static let protection = FileProtectionType.completeUntilFirstUserAuthentication

    func prepare() throws {
        let attributes: [FileAttributeKey: Any] = [.protectionKey: Self.protection]
        try FileManager.default.createDirectory(
            at: inboxDirectory, withIntermediateDirectories: true, attributes: attributes)
    }

    func fileURL(for operationID: UUID) -> URL {
        inboxDirectory.appending(path: "\(operationID.uuidString).json")
    }

    /// Durably records one command. Atomic: a reader sees the whole file or none of it.
    func enqueue(_ command: WidgetLogCommand) throws {
        try prepare()
        let data = try Self.encoder.encode(command)
        try data.write(
            to: fileURL(for: command.operationID),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Commands waiting in the inbox, oldest first, plus files that could not be decoded.
    func pending() -> (commands: [WidgetLogCommand], unreadable: [URL]) {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: inboxDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var commands: [WidgetLogCommand] = []
        var unreadable: [URL] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                let command = try? Self.decoder.decode(WidgetLogCommand.self, from: data),
                command.schemaVersion == WidgetLogCommand.currentSchemaVersion,
                file.deletingPathExtension().lastPathComponent == command.operationID.uuidString
            else {
                unreadable.append(file)
                continue
            }
            commands.append(command)
        }
        commands.sort { ($0.timestamp, $0.operationID.uuidString) < ($1.timestamp, $1.operationID.uuidString) }
        return (commands, unreadable)
    }

    /// Removes drained commands. A file that is already gone is not an error.
    func remove(_ operationIDs: some Sequence<UUID>) {
        for id in operationIDs { try? FileManager.default.removeItem(at: fileURL(for: id)) }
    }

    /// Moves a file the app cannot read out of the inbox without deleting it, so a newer app version
    /// or a support export can still recover it.
    func quarantine(_ file: URL) throws {
        try FileManager.default.createDirectory(at: quarantineDirectory, withIntermediateDirectories: true)
        let destination = quarantineDirectory.appending(path: file.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
    }

    /// The published snapshot, or nil if there is none or it has a schema this build cannot read.
    func readSnapshot() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL),
            let snapshot = try? Self.decoder.decode(WidgetSnapshot.self, from: data),
            snapshot.schemaVersion == WidgetSnapshot.currentSchemaVersion
        else { return nil }
        return snapshot
    }

    func writeSnapshot(_ snapshot: WidgetSnapshot) throws {
        try prepare()
        try Self.encoder.encode(snapshot).write(
            to: snapshotURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The total the widget shows for `dayKey`: the published total if it is for that day, plus
    /// waiting commands for that day that the snapshot does not already include.
    static func displayTotal(snapshot: WidgetSnapshot?, pending: [WidgetLogCommand], dayKey: Int32) -> Double {
        let current = snapshot?.localDayKey == dayKey ? snapshot : nil
        let included = current?.includedOperationIDs ?? []
        let waiting = pending.filter { $0.localDayKey == dayKey && !included.contains($0.operationID) }
        return (current?.totalMilliliters ?? 0) + waiting.reduce(0) { $0 + $1.milliliters }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}
