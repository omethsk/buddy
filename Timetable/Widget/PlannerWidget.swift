import AppIntents
import SwiftUI
import WidgetKit

struct PlannerEntry: TimelineEntry {
    let date: Date
    let schedule: Schedule

    var week: [Date] { PlannerDay.weekDays(containing: date) }
    func tasks(on day: Date) -> [PlannerTask] {
        let key = PlannerDay.key(day)
        return schedule.tasks.filter { $0.day == key }.sorted { $0.order < $1.order }
    }
    var today: [PlannerTask] { tasks(on: date) }
}

struct PlannerProvider: TimelineProvider {
    private let repository = ScheduleRepository()

    func placeholder(in context: Context) -> PlannerEntry { PlannerEntry(date: Date(), schedule: SeedData.schedule()) }

    func getSnapshot(in context: Context, completion: @escaping (PlannerEntry) -> Void) {
        Theme.current = Theme.load()
        completion(PlannerEntry(date: Date(), schedule: repository.loadForReading()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlannerEntry>) -> Void) {
        Theme.current = Theme.load()
        let cal = TimeZoneConfig.calendar
        let midnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))!
        // Content only changes on edits (which reload timelines) and at midnight.
        completion(Timeline(entries: [PlannerEntry(date: Date(), schedule: repository.loadForReading())], policy: .after(midnight)))
    }
}

struct PlannerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PlannerWidget", provider: PlannerProvider()) { entry in
            PlannerWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(hex: "#1C1B2E"), Color(hex: "#24233A")], startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("Planner")
        .description("This week's progress and today's tasks. Tick them off right here.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

private var accent: [Color] {
    let c = Theme.current.backdrop.colors
    return c.count >= 2 ? Array(c.prefix(2)) : [Color(hex: "#5B8CFF"), Color(hex: "#2BD4C4")]
}

struct PlannerWidgetView: View {
    let entry: PlannerEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .systemSmall: small
            case .systemMedium: medium
            case .systemExtraLarge: extraLarge
            default: large
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var todayProgress: Double { PlannerDay.progress(entry.today) ?? 0 }
    private var left: Int { entry.today.filter { !$0.done }.count }

    private var small: some View {
        VStack(spacing: 8) {
            Ring(progress: todayProgress, lineWidth: 9).frame(width: 78, height: 78)
            Text(entry.today.isEmpty ? "No tasks today" : left == 0 ? "All done 🎉" : "\(left) left today")
                .font(.buddy(14))
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                Ring(progress: todayProgress, lineWidth: 7).frame(width: 64, height: 64)
                Text("Today").font(.buddyBold(12))
                Text("\(entry.today.filter(\.done).count)/\(entry.today.count)").font(.buddy(11).monospacedDigit()).opacity(0.7)
            }
            TaskList(tasks: entry.today, limit: 4)
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            WeekBars(entry: entry, height: 54)
            Divider().overlay(.white.opacity(0.15))
            TaskList(tasks: entry.today, limit: 7)
            Spacer(minLength: 0)
        }
    }

    /// Full week: bars plus a column of tasks per day, like the planner window.
    private var extraLarge: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            WeekBars(entry: entry, height: 40)
            HStack(alignment: .top, spacing: 8) {
                ForEach(entry.week, id: \.self) { d in
                    DayColumn(day: d, tasks: entry.tasks(on: d), isToday: PlannerDay.key(d) == PlannerDay.key(entry.date))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var header: some View {
        let all = entry.week.flatMap { entry.tasks(on: $0) }
        return HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("This week").font(.buddy(20))
                Text("\(all.filter(\.done).count) / \(all.count) done").font(.buddy(12).monospacedDigit()).opacity(0.65)
            }
            Spacer()
            Ring(progress: PlannerDay.progress(all) ?? 0, lineWidth: 5).frame(width: 42, height: 42)
        }
    }
}

private struct Ring: View {
    let progress: Double
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: lineWidth)
            Circle().trim(from: 0, to: progress)
                .stroke(AngularGradient(colors: accent + [accent[0]], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int((progress * 100).rounded()))%")
                .font(.buddy(lineWidth * 2.1).monospacedDigit())
                .minimumScaleFactor(0.5)
        }
    }
}

private struct WeekBars: View {
    let entry: PlannerEntry
    let height: CGFloat

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(entry.week, id: \.self) { d in
                let tasks = entry.tasks(on: d)
                let p = PlannerDay.progress(tasks) ?? 0
                let isToday = PlannerDay.key(d) == PlannerDay.key(entry.date)
                VStack(spacing: 3) {
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LinearGradient(colors: accent, startPoint: .bottom, endPoint: .top))
                            .frame(height: tasks.isEmpty ? 0 : max(3, height * p))
                    }
                    .frame(height: height)
                    Text(d.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.narrow)))
                        .font(.buddy(11).weight(isToday ? .heavy : .medium))
                        .opacity(isToday ? 1 : 0.6)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct TaskList: View {
    let tasks: [PlannerTask]
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if tasks.isEmpty {
                Text("Nothing planned today.\nAdd tasks in the Planner.").font(.buddy(12)).opacity(0.6)
            }
            // Unfinished first so what's left stays visible.
            let ordered = tasks.filter { !$0.done } + tasks.filter(\.done)
            ForEach(ordered.prefix(limit)) { t in TaskRow(task: t, font: .system(.subheadline, design: .default)) }
            if ordered.count > limit {
                Text("+\(ordered.count - limit) more").font(.buddy(11)).opacity(0.55)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TaskRow: View {
    let task: PlannerTask
    let font: Font

    var body: some View {
        Button(intent: ToggleTaskIntent(taskID: task.id)) {
            HStack(spacing: 7) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(task.done ? (task.category?.color ?? .green) : .white.opacity(0.45))
                Text(task.title).font(font.weight(.medium))
                    .strikethrough(task.done)
                    .opacity(task.done ? 0.5 : 1)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let m = task.remindAt, !task.done {
                    Text(TimeFormat.clock(m)).font(.buddy(11).monospacedDigit().weight(.semibold)).foregroundStyle(.orange)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DayColumn: View {
    let day: Date
    let tasks: [PlannerTask]
    let isToday: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(day.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.abbreviated)))
                    .font(.buddyBold(12))
                Spacer(minLength: 0)
                Text(tasks.isEmpty ? "" : "\(Int(((PlannerDay.progress(tasks) ?? 0) * 100).rounded()))%")
                    .font(.buddy(11).monospacedDigit()).opacity(0.65)
            }
            ForEach(tasks.prefix(8)) { t in TaskRow(task: t, font: .caption) }
            if tasks.count > 8 { Text("+\(tasks.count - 8)").font(.buddy(11)).opacity(0.55) }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.white.opacity(isToday ? 0.1 : 0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isToday ? AnyShapeStyle(LinearGradient(colors: accent, startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(.clear), lineWidth: 1.5))
    }
}
