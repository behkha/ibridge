import SwiftUI
import WidgetKit

// The widget extension (contract stage 4). It reads the snapshot the app writes to the shared container and nothing else:
// no Bluetooth, no calls. The app reloads it when the link, the battery or the feed changes.

struct StatusEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), snapshot: WidgetSnapshot(name: "Android", linked: true, battery: 78, charging: false, items: [], written: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: Date(), snapshot: WidgetSnapshot.read() ?? (context.isPreview ? placeholder(in: context).snapshot : nil)))
    }

    /// Now, once more when the snapshot turns 15 minutes old (its age shows without the app running), and at midnight.
    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let now = Date()
        let s = WidgetSnapshot.read()
        var entries = [StatusEntry(date: now, snapshot: s)]
        if let s {
            let staleAt = s.written.addingTimeInterval(WidgetSnapshot.staleAfter + 1)
            if staleAt > now { entries.append(StatusEntry(date: staleAt, snapshot: s)) }
            // Today's "14:08" turns into "Yesterday" at midnight.
            if let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
                entries.append(StatusEntry(date: midnight, snapshot: s))
            }
            entries.sort { $0.date < $1.date }
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "status", provider: StatusProvider()) { entry in
            StatusWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("iBridge" as String)
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct StatusWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: StatusEntry

    var body: some View {
        StatusWidgetView(snapshot: entry.snapshot, medium: family == .systemMedium, now: entry.date)
            .containerBackground(Palette.card, for: .widget)
            .widgetURL(URL(string: "ibridge://phone"))
    }
}

@main
struct IBridgeWidgets: WidgetBundle {
    var body: some Widget { StatusWidget() }
}
