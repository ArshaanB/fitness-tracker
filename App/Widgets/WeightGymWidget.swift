import FitnessKit
import SwiftUI
import WidgetKit

// Placeholder. The finished design comes from ArshaanB/widgets and replaces
// this file.

@main
struct FitnessTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        WeightGymWidget()
    }
}

struct WeightGymWidget: Widget {
    private static var families: [WidgetFamily] {
        // The full-page size exists on iPhone only in the iOS 27 SDK, so builds
        // from an older Xcode leave it out.
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            return [.systemLarge, .systemExtraLargePortrait]
        }
        #endif
        return [.systemLarge]
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.widgetKind, provider: WeightGymProvider()) { entry in
            WeightGymView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Weight and Gym")
        .description("Your current weight and this week's workouts.")
        .supportedFamilies(Self.families)
    }
}

struct WeightGymEntry: TimelineEntry {
    let date: Date
    /// Nil until the app has written the file.
    let snapshot: WidgetSnapshot?
    /// The file is there but couldn't be read, so "no data" would be wrong.
    var isUnreadable = false
}

struct WeightGymProvider: TimelineProvider {
    func placeholder(in context: Context) -> WeightGymEntry {
        WeightGymEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (WeightGymEntry) -> Void) {
        do {
            completion(WeightGymEntry(date: Date(), snapshot: try Self.readSnapshot()))
        } catch {
            completion(WeightGymEntry(date: Date(), snapshot: nil, isUnreadable: true))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WeightGymEntry>) -> Void) {
        let now = Date()
        do {
            let snapshot = try Self.readSnapshot()
            var entries = [WeightGymEntry(date: now, snapshot: snapshot)]
            // The view counts the week of its entry's date, so a new week
            // starts at midnight even while the app stays closed.
            let calendar = Calendar.current
            if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
                entries.append(WeightGymEntry(date: midnight, snapshot: snapshot))
            }
            completion(Timeline(entries: entries, policy: .atEnd))
        } catch {
            // The file can't be read between a restart and the first unlock.
            completion(Timeline(entries: [WeightGymEntry(date: now, snapshot: nil, isUnreadable: true)],
                                policy: .after(now.addingTimeInterval(15 * 60))))
        }
    }

    /// Nil when there's no file yet; throws when it's there but unreadable.
    private static func readSnapshot() throws -> WidgetSnapshot? {
        guard let url = WidgetSnapshot.sharedFileURL else { return nil }
        do {
            return try WidgetSnapshot(json: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }
}

struct WeightGymView: View {
    let entry: WeightGymEntry

    var body: some View {
        VStack(spacing: 0) {
            section("Weight", value: weight?.value, detail: weight?.unit,
                    empty: "Log your weight in the app")
            Divider()
            section("Gym this week", value: gym?.value, detail: gym?.goal,
                    empty: "Finish a workout to see it here")
        }
    }

    private var weight: (value: String, unit: String)? {
        guard let snapshot = entry.snapshot, let latest = snapshot.bodyWeights.last else { return nil }
        return (snapshot.unit.weightText(latest.pounds), snapshot.unit.label)
    }

    private var gym: (value: String, goal: String)? {
        guard let snapshot = entry.snapshot, !snapshot.workoutDates.isEmpty else { return nil }
        let count = WeeklyStats.count(snapshot.workoutDates, inWeekOf: entry.date)
        return (String(count), "of \(snapshot.weeklyGoal) workouts")
    }

    private func section(_ title: String, value: String?, detail: String?, empty: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if let value, let detail {
                Text(value)
                    .font(.system(size: 56, weight: .semibold, design: .rounded))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(entry.isUnreadable ? "Open the app to update" : empty)
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
