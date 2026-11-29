import SwiftUI
import WidgetKit

// Provisional widget (P0.2): an honest empty state with no data and no App Group access.
// Real widgets wait for the P0.7 cross-process write decision and App Group snapshots (§9).

struct PlaceholderEntry: TimelineEntry {
    let date: Date
}

struct PlaceholderProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlaceholderEntry {
        PlaceholderEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlaceholderEntry) -> Void) {
        completion(PlaceholderEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlaceholderEntry>) -> Void) {
        completion(Timeline(entries: [PlaceholderEntry(date: .now)], policy: .never))
    }
}

struct PlaceholderWidgetView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sanoe")
                .font(.headline)
            Text("No goals yet")
                .font(.subheadline)
            Text("Open Sanoe to add a tracker.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct PlaceholderWidget: Widget {
    let kind = "PlaceholderWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PlaceholderProvider()) { _ in
            PlaceholderWidgetView()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Sanoe")
        .description("Provisional widget. It shows no data yet.")
        .supportedFamilies([.systemSmall])
    }
}

#Preview(as: .systemSmall) {
    PlaceholderWidget()
} timeline: {
    PlaceholderEntry(date: .now)
}
