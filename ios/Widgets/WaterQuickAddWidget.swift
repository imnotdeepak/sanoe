import AppIntents
import OSLog
import SwiftUI
import WidgetKit

// P0.7 spike widget (debug builds only): quick-add water from the Home Screen. A tap writes one
// command file to the App Group inbox and never opens the store; the app applies it next time it
// runs (WidgetInboxDrainer). Provisional UI, not the P1 widget design.

#if DEBUG
    private let log = Logger(subsystem: "com.lycheecorp.sanoe.widgets", category: "p07")

    struct LogWaterIntent: AppIntent {
        static let title: LocalizedStringResource = "Log water"
        static let isDiscoverable = false

        @Parameter(title: "Milliliters") var milliliters: Int

        init() {}

        init(milliliters: Int) {
            self.milliliters = milliliters
        }

        func perform() async throws -> some IntentResult {
            guard WidgetWriteSpike.quickAddMilliliters.contains(milliliters) else { return .result() }
            guard let root = SanoeAppGroup.widgetWritesRoot() else {
                log.error("App Group container unavailable; water tap not recorded")
                return .result()
            }
            let command = WidgetLogCommand(
                trackerID: WidgetWriteSpike.waterTrackerID, timestamp: .now, timeZone: .current,
                milliliters: Double(milliliters))
            try WidgetCommandInbox(root: root).enqueue(command)
            log.info(
                "Queued \(milliliters) ml operation \(command.operationID) in process \(command.createdBy, privacy: .public)"
            )
            return .result()
        }
    }

    struct WaterEntry: TimelineEntry {
        let date: Date
        let totalMilliliters: Double?
        let waiting: Int
    }

    struct WaterProvider: TimelineProvider {
        func placeholder(in context: Context) -> WaterEntry {
            WaterEntry(date: .now, totalMilliliters: 0, waiting: 0)
        }

        func getSnapshot(in context: Context, completion: @escaping (WaterEntry) -> Void) {
            completion(entry())
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<WaterEntry>) -> Void) {
            let now = Date.now
            let tomorrow = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 60)
            completion(Timeline(entries: [entry(now)], policy: .after(tomorrow)))
        }

        private func entry(_ now: Date = .now) -> WaterEntry {
            guard let root = SanoeAppGroup.widgetWritesRoot() else {
                return WaterEntry(date: now, totalMilliliters: nil, waiting: 0)
            }
            let inbox = WidgetCommandInbox(root: root)
            let pending = inbox.pending().commands
            let dayKey = WidgetDay.key(now, in: .current)
            let total = WidgetCommandInbox.displayTotal(
                snapshot: inbox.readSnapshot(), pending: pending, dayKey: dayKey)
            return WaterEntry(date: now, totalMilliliters: total, waiting: pending.count)
        }
    }

    struct WaterQuickAddView: View {
        let entry: WaterEntry

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Water")
                    .font(.headline)
                if let total = entry.totalMilliliters {
                    Text("\(Int(total)) ml today")
                        .font(.subheadline)
                        .contentTransition(.numericText())
                } else {
                    Text("Unavailable")
                        .font(.subheadline)
                }
                if entry.waiting > 0 {
                    // §9: never present a tap as saved before the app has applied it.
                    Text("\(entry.waiting) waiting for Sanoe")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    ForEach(WidgetWriteSpike.quickAddMilliliters, id: \.self) { amount in
                        Button(intent: LogWaterIntent(milliliters: amount)) {
                            Text("+\(amount)")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel("Add \(amount) milliliters")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    struct WaterQuickAddWidget: Widget {
        let kind = WidgetWriteSpike.waterWidgetKind

        var body: some WidgetConfiguration {
            StaticConfiguration(kind: kind, provider: WaterProvider()) { entry in
                WaterQuickAddView(entry: entry)
                    .containerBackground(.fill.tertiary, for: .widget)
            }
            .configurationDisplayName("Water test")
            .description("Debug spike for widget writes (P0.7).")
            .supportedFamilies([.systemSmall])
        }
    }
#endif
