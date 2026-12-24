import AppIntents
import WidgetKit

/// Ticks a planner task from the desktop widget by editing the shared JSON file.
struct ToggleTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Planner Task"
    static let isDiscoverable = false

    @Parameter(title: "Task ID") var taskID: String

    init() {}
    init(taskID: UUID) { self.taskID = taskID.uuidString }

    func perform() async throws -> some IntentResult {
        let repo = ScheduleRepository()
        var schedule = repo.loadForReading()
        if let i = schedule.tasks.firstIndex(where: { $0.id.uuidString == taskID }) {
            schedule.tasks[i].done.toggle()
            try repo.save(schedule)
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Ticks a timetable block from the widget: toggles today's planner task with the same title,
/// creating it (already done) if the planner doesn't have one yet.
struct ToggleBlockDoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Timetable Block Done"
    static let isDiscoverable = false

    @Parameter(title: "Title") var blockTitle: String
    @Parameter(title: "Day") var day: String
    @Parameter(title: "Category") var categoryRaw: String

    init() {}
    init(title: String, day: String, category: Category) {
        blockTitle = title; self.day = day; categoryRaw = category.rawValue
    }

    func perform() async throws -> some IntentResult {
        let repo = ScheduleRepository()
        var schedule = repo.loadForReading()
        if let i = schedule.tasks.firstIndex(where: { $0.day == day && $0.title.lowercased() == blockTitle.lowercased() }) {
            schedule.tasks[i].done.toggle()
        } else {
            let order = (schedule.tasks.filter { $0.day == day }.map(\.order).max() ?? -1) + 1
            schedule.tasks.append(PlannerTask(title: blockTitle, day: day, done: true, category: Category(rawValue: categoryRaw), order: order))
        }
        try repo.save(schedule)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
