import SwiftUI
import WidgetKit

struct TimetableEntry: TimelineEntry {
    let date: Date
    let schedule: Schedule

    var nowNext: NowNext { ScheduleEngine.nowNext(schedule: schedule, date: date) }
    var today: [Occurrence] { ScheduleEngine.occurrences(on: date, in: schedule) }
    /// Titles of today's ticked-off planner tasks, so matching blocks show as done.
    var doneTitles: Set<String> {
        let key = PlannerDay.key(date)
        return Set(schedule.tasks.filter { $0.day == key && $0.done }.map { $0.title.lowercased() })
    }
}

struct Provider: TimelineProvider {
    private let repository = ScheduleRepository()

    func placeholder(in context: Context) -> TimetableEntry {
        TimetableEntry(date: Date(), schedule: SeedData.schedule())
    }

    func getSnapshot(in context: Context, completion: @escaping (TimetableEntry) -> Void) {
        completion(TimetableEntry(date: Date(), schedule: repository.loadForReading()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TimetableEntry>) -> Void) {
        let schedule = repository.loadForReading()
        let now = Date()
        let cal = TimeZoneConfig.calendar
        let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let entries = ScheduleEngine.timelineDates(schedule: schedule, from: now, until: midnight)
            .map { TimetableEntry(date: $0, schedule: schedule) }
        completion(Timeline(entries: entries, policy: .after(midnight)))
    }
}

struct TimetableWidgetView: View {
    let entry: TimetableEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .systemSmall: small
        case .systemMedium: list(limit: 4)
        default: large
        }
    }

    private var small: some View {
        let nn = entry.nowNext
        return VStack(alignment: .leading, spacing: 6) {
            Text("NOW").font(.buddyBold(11)).foregroundStyle(.secondary)
            if let cur = nn.primary {
                NowView(occurrence: cur, date: entry.date)
            } else {
                Text("Free").font(.buddy(15))
            }
            Spacer(minLength: 0)
            if let next = nn.next {
                Text("NEXT").font(.buddyBold(11)).foregroundStyle(.secondary)
                Text(next.block.title).font(.buddy(12)).lineLimit(2)
                Text(TimeFormat.clock(next.block.start)).font(.buddy(11).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func list(limit: Int) -> some View {
        let nn = entry.nowNext
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("NOW").font(.buddyBold(11)).foregroundStyle(.secondary)
                if let cur = nn.primary { NowView(occurrence: cur, date: entry.date) } else { Text("Free").font(.buddy(15)) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text("NEXT").font(.buddyBold(11)).foregroundStyle(.secondary)
                ForEach(nn.upcoming.prefix(limit)) { o in Row(occurrence: o, dim: false, highlight: false, done: entry.doneTitles.contains(o.block.title.lowercased()), day: entry.date) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var large: some View {
        let nn = entry.nowNext
        return VStack(alignment: .leading, spacing: 3) {
            Text(entry.date, format: .dateTime.weekday(.wide).day().month())
                .font(.buddy(15))
            ForEach(entry.today) { o in
                Row(occurrence: o, dim: o.end <= entry.date, highlight: nn.current.contains(o), done: entry.doneTitles.contains(o.block.title.lowercased()), day: entry.date)
            }
            if entry.today.isEmpty { Text("Nothing scheduled").foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NowView: View {
    let occurrence: Occurrence
    let date: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(occurrence.block.title, systemImage: occurrence.block.category.symbol)
                .font(.buddy(15)).lineLimit(2)
                .foregroundStyle(occurrence.block.category.color)
            Text("\(TimeFormat.remaining(occurrence.end.timeIntervalSince(date))) left")
                .font(.buddy(12)).foregroundStyle(.secondary)
            ProgressView(value: date.timeIntervalSince(occurrence.start), total: occurrence.end.timeIntervalSince(occurrence.start))
                .tint(occurrence.block.category.color)
        }
    }
}

private struct Row: View {
    let occurrence: Occurrence
    let dim: Bool
    let highlight: Bool
    var done = false
    var day = Date()
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(occurrence.block.category.color).frame(width: 3, height: 14)
            Text(TimeFormat.clock(occurrence.block.start)).font(.buddy(11).monospacedDigit()).foregroundStyle(.secondary)
            Text(occurrence.block.title).font(.buddy(12)).lineLimit(1).strikethrough(done)
        }
        .padding(.horizontal, 3)
        .background(highlight ? occurrence.block.category.color.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .opacity(dim ? 0.4 : 1)
    }
}

@main
struct TimetableWidgets: WidgetBundle {
    var body: some Widget {
        TimetableWidget()
        PlannerWidget()
        MemoryWidget()
    }
}

struct TimetableWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TimetableWidget", provider: Provider()) { entry in
            TimetableWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Buddy")
        .description("What you should be doing now, and what's next.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
