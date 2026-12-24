import SwiftUI

/// Ice: near-black, white, greys, and one pale ice-blue accent.
enum PlannerStyle {
    static let accent = Color(hex: "#BFE6F7")
    static let obsidian = Color(hex: "#08090B")
    static let graphite = Color(hex: "#121418")
    static let ink = Color(hex: "#F5F7FA")
    static let mute = Color(hex: "#8A9099")
    static let good = Color(hex: "#9FD8C4")
    static let warn = Color(hex: "#BFE6F7")
    static let bad = Color(hex: "#E59A9A")
    static let soft = Color(hex: "#C9CED4")
    static let radius: CGFloat = 6
    static let fill = Color(hex: "#121418")
    static let stroke = Color(hex: "#1F2227")

    /// Dark or light text, whichever reads on a colour block.
    static func text(on c: Color) -> Color {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return obsidian }
        let l = 0.2126 * n.redComponent + 0.7152 * n.greenComponent + 0.0722 * n.blueComponent
        return l > 0.42 ? obsidian : ink
    }
}

private extension View {
    func plannerSurface(highlight: Color? = nil) -> some View {
        background(PlannerStyle.fill, in: RoundedRectangle(cornerRadius: PlannerStyle.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: PlannerStyle.radius, style: .continuous)
                .strokeBorder(highlight ?? PlannerStyle.stroke, lineWidth: 1))
    }
}

/// Separate window: a weekly to-do planner with progress per day.
struct PlannerWindow: View {
    static let id = "planner"
    /// True when drawn full-screen on the desktop instead of in its own window.
    var onDesktop = false
    /// True when shown as a tab inside the main window.
    var embedded = false
    @Environment(ScheduleStore.self) private var store
    @State private var weekOffset = 0
    @State private var toast: String?

    private var days: [Date] { PlannerDay.weekDays(containing: store.now, offset: weekOffset) }
    private var accent: [Color] { [PlannerStyle.accent, PlannerStyle.accent] }

    var body: some View {
        Group {
            // On the desktop the page is exactly one screen: the day columns stretch to fill it, no scrolling.
            if onDesktop {
                DialPlanner()
            } else { ScrollView { content } }
        }
        .background {
            Color.clear
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let toast {
                    Text(toast).font(.buddy(15).weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                UndoToast()
            }
            .padding(.bottom, 16)
        }
        .task(id: weekOffset) { store.ensureWeek(containing: days[0]) }
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 18) {
                header
                if onDesktop {
                    HStack(alignment: .top, spacing: 18) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(days, id: \.self) { d in
                                PlannerDayCard(day: d, accent: accent, onToast: show, fill: true)
                                    .frame(minWidth: 0, maxWidth: .infinity)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 420), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        ForEach(days, id: \.self) { d in
                            PlannerDayCard(day: d, accent: accent, onToast: show)
                        }
                    }
                }
                if onDesktop {
                    // Everything in one row; cards share the width so the page fits one screen.
                    HStack(alignment: .top, spacing: 12) {
                        WeeklySummaryCard(weekStart: days[0]).frame(minWidth: 200, maxWidth: .infinity)
                        if store.theme.assistantOn { AskPanel(onDesktop: true) }
                        DesktopBirthdaysPanel()
                    }
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        WeeklySummaryCard(weekStart: days[0])
                        if store.theme.assistantOn { AskPanel() }
                        ScreenTimePanel()
                    }
                }
            }
            .padding(22)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 22) {
            if onDesktop {
                VStack(alignment: .leading, spacing: 8) {
                    Text(dayLabel).font(.buddy(11)).tracking(1.3).foregroundStyle(PlannerStyle.mute)
                    TimelineView(.everyMinute) { ctx in
                        Text(ctx.date.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.defaultDigits(amPM: .omitted)).minute()))
                            .font(.buddy(80)).tracking(-5)
                            .lineLimit(1).minimumScaleFactor(0.5).fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(PlannerStyle.ink)
                    }
                    .frame(height: 72)
                }
                .frame(width: 250, alignment: .leading)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(weekOffset == 0 ? greeting + "." : weekOffset == 1 ? "Next week" : weekOffset == -1 ? "Last week" : "Week")
                    .font(.buddy(onDesktop ? 42 : 30)).tracking(-1.2)
                    .contentTransition(.opacity)
                HStack(spacing: 10) {
                    Text(rangeLabel).font(.buddy(14)).foregroundStyle(.secondary).monospacedDigit()
                    if weekOffset == 0 { NowNextChip() }
                }
            }
            Spacer()
            FocusPill()
            if onDesktop {
                Menu {
                    if weekOffset == 0 {
                        Button("Carry Over Unfinished to Today") {
                            let n = store.carryOverUnfinished(to: store.now)
                            show(n == 0 ? "Nothing left over" : "Moved \(n) unfinished to today")
                        }
                    }
                    Button("Make This the Repeating Week") { store.makeTemplate(fromWeekContaining: days[0]) }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else {
            Menu {
                Button("Make This the Repeating Week") { store.makeTemplate(fromWeekContaining: days[0]) }
                Text("New weeks start as a copy of the repeating week. Changes to a week only affect that week.")
            } label: {
                Label("Repeat", systemImage: "repeat")
            }
            .fixedSize()
            .help("Every week starts as a copy of your repeating week")
            if weekOffset == 0 {
                Button {
                    let n = store.carryOverUnfinished(to: store.now)
                    show(n == 0 ? "Nothing left over" : "Moved \(n) unfinished to today")
                } label: { Label("Carry over", systemImage: "arrow.uturn.forward") }
                    .help("Move unfinished tasks from earlier days to today")
            }
            }
            ControlGroup {
                Button { withAnimation(.snappy) { weekOffset -= 1 } } label: { Image(systemName: "chevron.left") }
                Button("Today") { withAnimation(.snappy) { weekOffset = 0 } }.disabled(weekOffset == 0)
                Button { withAnimation(.snappy) { weekOffset += 1 } } label: { Image(systemName: "chevron.right") }
            }
            .fixedSize()
            if onDesktop { DesktopSettingsButton() }
        }
        .padding(.bottom, onDesktop ? 16 : 0)
        .overlay(alignment: .bottom) { if onDesktop { Rectangle().fill(PlannerStyle.ink).frame(height: 2) } }
    }

    /// "THURSDAY · WEEK 46"
    private var dayLabel: String {
        let wd = store.now.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.wide)).uppercased()
        return "\(wd) · WEEK \(TimeZoneConfig.calendar.component(.weekOfYear, from: store.now))"
    }

    /// "Good afternoon, Alex", from the Mac's own account name.
    private var greeting: String {
        let h = TimeZoneConfig.calendar.component(.hour, from: store.now)
        let part = h < 5 ? "Still up" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
    }

    private var rangeLabel: String {
        let f = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day().month(.abbreviated)
        return "\(days.first!.formatted(f)) – \(days.last!.formatted(f))"
    }

    private func show(_ message: String) {
        withAnimation(.snappy) { toast = message }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation(.snappy) { if toast == message { toast = nil } }
        }
    }
}

struct ProgressRing: View {
    let progress: Double
    let accent: [Color]
    var lineWidth: CGFloat = 7

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.08), lineWidth: lineWidth)
            Circle().trim(from: 0, to: progress)
                .stroke(AngularGradient(colors: accent + [accent[0]], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int((progress * 100).rounded()))%")
                .font(.buddy(lineWidth * 1.9).monospacedDigit())
        }
        .animation(.spring(duration: 0.5), value: progress)
    }
}

private struct PlannerDayCard: View {
    let day: Date
    let accent: [Color]
    let onToast: (String) -> Void
    /// Stretch to the full column height (desktop).
    var fill = false
    @Environment(ScheduleStore.self) private var store
    @State private var draft = ""
    @State private var dropTargeted = false
    @State private var cardHover = false
    @FocusState private var addFocused: Bool

    private var isToday: Bool { PlannerDay.key(day) == PlannerDay.key(store.now) }
    private var isPast: Bool { PlannerDay.key(day) < PlannerDay.key(store.now) }

    var body: some View {
        let tasks = store.tasks(on: day)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(day.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day()))
                        .font(.buddy(38)).tracking(-2)
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(isToday ? PlannerStyle.accent : PlannerStyle.ink)
                    Text(day.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.abbreviated)))
                        .font(.buddy(13))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    menu(tasks).opacity(cardHover ? 1 : 0)
                }
            }

            VStack(spacing: 3) {
                ForEach(tasks) { t in
                    PlannerTaskRow(task: t, day: day)
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                removal: .scale(scale: 0.9).combined(with: .opacity)))
                }
            }
            .animation(.snappy, value: tasks)

            HStack(spacing: 8) {
                Image(systemName: "plus").font(.buddy(12))
                    .foregroundStyle(addFocused ? AnyShapeStyle(PlannerStyle.accent) : AnyShapeStyle(.tertiary))
                TextField("Add task", text: $draft)
                    .help("Type a task; add a time like 5pm to get a reminder")
                    .textFieldStyle(.plain)
                    .focused($addFocused)
                    .onSubmit {
                        withAnimation(.snappy) { store.addTask(draft, on: day) }
                        draft = ""
                        addFocused = true
                    }
            }
            .font(.buddy(15))
            .padding(.horizontal, 6).padding(.vertical, 6)
            .background(.white.opacity(addFocused ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 4).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .top)
        .contentShape(Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(isToday ? PlannerStyle.accent : PlannerStyle.stroke).frame(height: isToday ? 3 : 1) }
        .overlay(RoundedRectangle(cornerRadius: PlannerStyle.radius, style: .continuous)
            .strokeBorder(dropTargeted ? PlannerStyle.accent : Color.clear, lineWidth: 2))
        .opacity(isPast && !isToday ? 0.8 : 1)
        .onHover { h in withAnimation(Motion.ui) { cardHover = h } }
        .dropDestination(for: String.self) { items, _ in
            for s in items { if let id = UUID(uuidString: s) { store.moveTask(id: id, to: day) } }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private func menu(_ tasks: [PlannerTask]) -> some View {
        Menu {
            Button("Add from Timetable") {
                let n = store.importTimetable(into: day)
                onToast(n == 0 ? "Nothing new from the timetable" : "Added \(n) from the timetable")
            }
            Button("Clear All", role: .destructive) { store.deleteTasks(ids: Set(tasks.map(\.id))) }
                .disabled(tasks.isEmpty)
        } label: {
            Image(systemName: "ellipsis").font(.buddy(13)).foregroundStyle(.secondary)
                .frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

private struct PlannerTaskRow: View {
    let task: PlannerTask
    let day: Date
    @Environment(ScheduleStore.self) private var store
    @State private var hover = false
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    /// Days in a row this repeating task was done (shown on today's card only).
    private var streak: Int {
        let today = PlannerDay.key(store.now)
        guard task.day == today, store.schedule.taskTemplate.contains(where: { $0.title.caseInsensitiveCompare(task.title) == .orderedSame }) else { return 0 }
        return HabitStreak.days(for: task.title, tasks: store.schedule.tasks, today: today)
    }

    var body: some View {
        let tint = task.category?.color ?? Category.study.color
        let filled = false
        let onTint = filled ? PlannerStyle.text(on: tint) : PlannerStyle.ink
        HStack(spacing: 7) {
            if editing {
                TextField("Task", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(save)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, f in if !f { save() } }
            } else {
                Text(task.title)
                    .font(.buddy(15))
                    .foregroundStyle(onTint)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { text = task.title; editing = true; focused = true }
            }

            if streak >= 2 {
                Text("\(streak)d").font(.buddy(11).monospacedDigit().weight(.semibold))
                    .foregroundStyle(PlannerStyle.warn.opacity(0.9))
                    .help("\(streak)-day streak")
            }
            if let m = task.remindAt {
                Label(TimeFormat.clock(m), systemImage: "bell.fill")
                    .labelStyle(.titleAndIcon).font(.buddy(11).monospacedDigit().weight(.semibold))
                    .foregroundStyle(PlannerStyle.warn)
                    .help("Reminds you at \(TimeFormat.clock(m))")
            }
            if hover && !editing {
                // One-click productivity: focus on this now, or push it to tomorrow.
                if PlannerDay.key(day) == PlannerDay.key(store.now) {
                    Button { store.focus.start(title: task.title, minutes: 25) } label: {
                        Image(systemName: "scope").foregroundStyle(PlannerStyle.warn)
                    }
                    .buttonStyle(PressableStyle()).help("Focus on this for 25 minutes")
                }
                Button { withAnimation(.snappy) { store.moveTask(id: task.id, to: shift(1)) } } label: {
                    Image(systemName: "arrow.right.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(PressableStyle()).help("Push to tomorrow")
            }
            if hover && !editing {
                Button { withAnimation(.snappy) { store.deleteTasks(ids: [task.id]) } } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(PlannerStyle.bad)
                }
                .buttonStyle(PressableStyle()).help("Remove")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(PlannerStyle.ink.opacity(hover ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .trailing) {
            if !hover { Circle().fill(tint.opacity(0.9)).frame(width: 6, height: 6).padding(.trailing, 8) }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .draggable(task.id.uuidString) {
            Text(task.title).padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .contextMenu {
            Button("Rename") { text = task.title; editing = true; focused = true }
            Menu("Move To") {
                Button("Tomorrow") { store.moveTask(id: task.id, to: shift(1)) }
                Button("Next Week") { store.moveTask(id: task.id, to: shift(7)) }
                if PlannerDay.key(day) != PlannerDay.key(store.now) {
                    Button("Today") { store.moveTask(id: task.id, to: store.now) }
                }
            }
            remindMenu
            Menu("Tag") {
                Button("None") { var t = task; t.category = nil; store.updateTask(t) }
                ForEach(Category.allCases) { c in
                    Button { var t = task; t.category = c; store.updateTask(t) } label: { Label(c.displayName, systemImage: c.symbol) }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { store.deleteTasks(ids: [task.id]) }
        }
    }

    private static let remindTimes: [Int] = [8, 12, 15, 17, 19, 21].map { $0 * 60 }

    private func setReminder(_ minute: Int?) {
        var t = task
        t.remindAt = minute
        store.updateTask(t)
    }

    /// On its own so the Swift compiler can check the row quickly.
    @ViewBuilder private var remindMenu: some View {
        Menu("Remind Me") {
            ForEach(Self.remindTimes, id: \.self) { m in
                Button(TimeFormat.clock(m)) { setReminder(m) }
            }
            Button("In 1 Hour") {
                setReminder(min(23 * 60 + 59, store.minuteOfDay + 60))
            }
            .disabled(PlannerDay.key(day) != PlannerDay.key(store.now))
            if task.remindAt != nil {
                Divider()
                Button("No Reminder") { setReminder(nil) }
            }
        }
    }

    private func shift(_ days: Int) -> Date { TimeZoneConfig.calendar.date(byAdding: .day, value: days, to: day)! }

    private func save() {
        guard editing else { return }
        editing = false
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != task.title else { return }
        var nt = task; nt.title = t
        store.updateTask(nt)
    }
}

/// Bottom-right corner of the desktop Planner: today's and upcoming birthdays.
private struct DesktopBirthdaysPanel: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let upcoming = Array(store.upcomingBirthdays.filter { $0.daysAway > 0 }.prefix(3))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PanelTitle(text: "Birthdays")
                Button {
                    AppContext.openWindow(menuTitle: "New Birthday…")
                } label: { Image(systemName: "plus.circle.fill").font(.buddy(20)) }
                    .buttonStyle(PressableStyle()).foregroundStyle(.secondary)
                    .help("Add a birthday")
            }
            ForEach(store.birthdaysToday) { o in TodayBirthdayBanner(occurrence: o, compact: true) }
            if upcoming.isEmpty {
                Text("No birthdays yet. Click + to add the people you care about.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(upcoming.filter { $0.daysAway > 0 }.prefix(store.birthdaysToday.isEmpty ? 3 : 2)) { o in row(o) }
        }
        .frame(minWidth: 170, maxWidth: .infinity, minHeight: 174, maxHeight: 174, alignment: .topLeading)
        .modifier(PanelBackground())
    }

    private func row(_ o: BirthdayOccurrence) -> some View {
        let soon = o.daysAway <= 7
        return HStack(spacing: 12) {
            VStack(spacing: 0) {
                Text(o.date, format: Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).month(.abbreviated))
                    .font(.buddy(9)).textCase(.uppercase)
                    .foregroundStyle(soon ? PlannerStyle.soft : .secondary)
                Text(o.date, format: Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).day())
                    .font(.buddy(16).monospacedDigit())
            }
            .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(o.birthday.name.replacingOccurrences(of: "’s birthday", with: "").replacingOccurrences(of: "'s birthday", with: ""))
                    .font(.buddy(15).weight(.medium)).lineLimit(1)
                Text(o.turning.map { "Turning \($0)" } ?? (o.birthday.note.isEmpty ? " " : o.birthday.note))
                    .font(.buddy(12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(o.label)
                .font(.buddy(12).monospacedDigit())
                .foregroundStyle(soon ? AnyShapeStyle(PlannerStyle.soft) : AnyShapeStyle(.secondary))
                .lineLimit(1).fixedSize()
        }
    }
}

/// Square RAM card: memory used, pressure, swap, and whether the assistant's model is holding memory.
private struct DesktopMemoryPanel: View {
    @Environment(ScheduleStore.self) private var store
    private let monitor = StatsPulse.shared.memory
    @State private var cleaning = false
    @State private var result: Double?

    var body: some View {
        let r = monitor.reading
        let tint = tint(r)
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle(text: "Memory", trailing: r.pressure.label, trailingColor: r.pressure == .normal ? .secondary : tint)
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle().stroke(.white.opacity(0.08), lineWidth: 5)
                    Circle().trim(from: 0, to: r.fraction)
                        .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((r.fraction * 100).rounded()))%").font(.buddy(13).monospacedDigit())
                }
                .frame(width: 50, height: 50)
                // Animate only when the whole-percent figure moves, not on every byte of the per-second reading.
                .animation(.spring(response: 0.4, dampingFraction: 1), value: Int((r.fraction * 100).rounded()))
                VStack(alignment: .leading, spacing: 2) {
                    Text(MemoryMonitor.gb(r.usedBytes))
                        .font(.buddy(22).monospacedDigit()).tracking(-0.3)
                    Text("of \(MemoryMonitor.gb(r.totalBytes)) used").font(.buddy(12)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(assistantLine).font(.buddy(12).weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    Menu {
                        Button(cleaning ? "Freeing up…" : "Free up RAM now") {
                            cleaning = true
                            Task { let f = await MemoryCleaner.freeUp(); cleaning = false; result = f }
                        }
                        .disabled(cleaning)
                        let heavy = MemoryCleaner.heavyApps()
                        if !heavy.isEmpty {
                            Section("Quit a heavy app") {
                                ForEach(heavy) { a in
                                    Button("\(a.name) · \(RAMSnapshot.gb(a.bytes))") { a.app.terminate() }
                                }
                            }
                        }
                        Divider()
                        if !CloudModel.runsEverything {
                            Button("Unload Buddy's model") { Task { await store.assistant.unloadNow() } }
                                .disabled(store.assistant.modelState != .ready)
                        }
                        Button("Open Activity Monitor") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                        }
                    } label: {
                        Text("Free up").font(.buddy(12).weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.white.opacity(0.08), in: Capsule())
                    }
                    .menuStyle(.button).buttonStyle(PressableStyle()).menuIndicator(.hidden).fixedSize()
                    .help("Free up memory")
                }
                Text(cleaning ? "Freeing up memory…" : result.map { "Freed \(RAMSnapshot.gb($0))" } ?? "Swap \(MemoryMonitor.gb(r.swapUsedBytes)) · compressed \(MemoryMonitor.gb(r.compressedBytes))")
                    .font(.buddy(12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minWidth: 150, maxWidth: 230, minHeight: 174, maxHeight: 174, alignment: .topLeading)
        .modifier(PanelBackground())
    }

    private var assistantLine: String {
        if CloudModel.runsEverything { return "Buddy runs in the cloud · 0 GB" }
        switch store.assistant.modelState {
        case .ready: return "Buddy's model loaded"
        case .loading: return "Buddy's model loading…"
        case .asleep: return "AI model unloaded (LM Studio still open)"
        case .unknown: return "LM Studio off"
        }
    }

    private func tint(_ r: MemoryMonitor.Reading) -> Color {
        switch r.pressure {
        case .critical: PlannerStyle.bad
        case .warning: PlannerStyle.warn
        case .normal: r.fraction > 0.85 ? PlannerStyle.warn : .white.opacity(0.75)
        }
    }
}

/// Square battery card: level, power draw, and time left / time to full.
private struct DesktopBatteryPanel: View {
    private let monitor = StatsPulse.shared.battery

    var body: some View {
        let r = monitor.reading
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle(text: "Battery", trailing: status(r), trailingColor: r.isCharging ? PlannerStyle.good : .secondary)
            if !r.hasBattery {
                Spacer()
                Text("No battery found").font(.buddy(15)).foregroundStyle(.secondary)
                Spacer()
            } else {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.08), lineWidth: 5)
                        Circle().trim(from: 0, to: Double(r.percent) / 100)
                            .stroke(tint(r), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(r.percent)%").font(.buddy(13).monospacedDigit())
                    }
                    .frame(width: 50, height: 50)
                    .animation(.spring(duration: 0.6), value: r.percent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.systemWatts.map { String(format: "%.1f W", $0) } ?? "– W")
                            .font(.buddy(22).monospacedDigit()).tracking(-0.3)
                        Text("being used").font(.buddy(12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(timeLine(r)).font(.buddy(12).weight(.medium)).monospacedDigit()
                    if let detail = detail(r) {
                        Text(detail).font(.buddy(12)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(minWidth: 150, maxWidth: 230, minHeight: 174, maxHeight: 174, alignment: .topLeading)
        .modifier(PanelBackground())
    }

    private func tint(_ r: BatteryMonitor.Reading) -> Color {
        if r.isCharging || r.isPluggedIn { return PlannerStyle.good }
        return r.percent <= 10 ? PlannerStyle.bad : r.percent <= 20 ? PlannerStyle.warn : .white.opacity(0.75)
    }

    private func symbol(_ p: Int) -> String {
        p > 87 ? "battery.100percent" : p > 62 ? "battery.75percent" : p > 37 ? "battery.50percent" : p > 12 ? "battery.25percent" : "battery.0percent"
    }

    private func status(_ r: BatteryMonitor.Reading) -> String {
        r.isCharging ? "Charging" : r.isPluggedIn ? (r.percent >= 99 ? "Full" : "Plugged in") : "On battery"
    }

    private func hm(_ m: Int) -> String { m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m" }

    private func timeLine(_ r: BatteryMonitor.Reading) -> String {
        if r.isCharging { return r.minutesRemaining.map { "Full in \(hm($0))" } ?? "Working out charge time…" }
        if r.isPluggedIn { return r.percent >= 99 ? "Fully charged" : "Not charging" }
        return r.minutesRemaining.map { "\(hm($0)) left" } ?? "Working out time left…"
    }

    private func detail(_ r: BatteryMonitor.Reading) -> String? {
        if r.isPluggedIn {
            var parts: [String] = []
            if let a = r.adapterWatts { parts.append("\(a) W charger") }
            if let b = r.batteryWatts, b > 0.5 { parts.append(String(format: "%.1f W into battery", b)) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        return r.batteryWatts.map { String(format: "Battery giving %.1f W", abs($0)) }
    }
}

/// Shared look for the bottom panels.
private struct PanelBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .plannerSurface()
    }
}

private struct PanelTitle: View {
    let text: String
    var trailing: String? = nil
    var trailingColor: Color = .secondary
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.buddyBold(11)).textCase(.uppercase).tracking(0.8).foregroundStyle(.secondary)
            Spacer()
            if let trailing { Text(trailing).font(.buddyBold(12)).foregroundStyle(trailingColor) }
        }
    }
}

/// The week in numbers: completion vs last week, streak, best day, what slipped, screen time.
private struct WeeklySummaryCard: View {
    let weekStart: Date
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let s = store.weeklySummary(containing: weekStart)
        VStack(alignment: .leading, spacing: 12) {
            PanelTitle(text: "Weekly summary",
                       trailing: s.streak > 0 ? "\(s.streak)-day streak" : nil, trailingColor: PlannerStyle.warn)
            HStack(alignment: .top, spacing: 22) {
                stat(value: "\(s.total)", label: "tasks", detail: nil)
                stat(value: s.screenDaysCounted > 0 ? TimeFormat.hm(s.screenDailyAverage) : "–",
                     label: "screen / day",
                     detail: s.screenDaysCounted == 0 ? nil : s.daysOverLimit == 0 ? "within limit" : "over limit \(s.daysOverLimit)×",
                     detailColor: s.daysOverLimit > 0 ? PlannerStyle.warn : .secondary)
            }
            Divider().opacity(0.4)
            VStack(alignment: .leading, spacing: 5) {
                if !s.mostMissed.isEmpty {
                    row("Slipped", s.mostMissed.map { "\($0.0)\($0.1 > 1 ? " ×\($0.1)" : "")" }.joined(separator: ", "))
                }
                if !s.plannedHours.isEmpty {
                    row("Planned", s.plannedHours.prefix(3).map { "\($0.0.displayName) \(Int($0.1.rounded()))h" }.joined(separator: " · "))
                }
                if s.mostMissed.isEmpty && s.plannedHours.isEmpty {
                    Text("Nothing to report yet.").font(.buddy(12)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 174, maxHeight: 174, alignment: .topLeading)
        .modifier(PanelBackground())
    }

    private func delta(_ s: WeeklySummary) -> String? {
        guard let p = s.progress, let prev = s.previousProgress else { return nil }
        let d = Int(((p - prev) * 100).rounded())
        return d == 0 ? "same as last week" : d > 0 ? "▲ \(d)% vs last week" : "▼ \(-d)% vs last week"
    }

    private func stat(value: String, label: String, detail: String?, detailColor: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.buddy(22).monospacedDigit()).tracking(-0.3)
                .lineLimit(1).fixedSize()
            Text(label).font(.buddy(12)).foregroundStyle(.secondary)
            if let detail { Text(detail).font(.buddy(11)).foregroundStyle(detailColor) }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.buddy(12)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(value).font(.buddy(12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Today's screen time against the limit, the week's bars and the top apps.
private struct ScreenTimePanel: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let tracker = store.screenTime
        let limit = store.theme.screenLimitMinutes
        let today = tracker.log.seconds(on: store.now)
        let level = ScreenTimeLevel(seconds: today, limitMinutes: limit)
        let week = PlannerDay.weekDays(containing: store.now)
        let maxSecs = max(Double(limit) * 60, week.map { tracker.log.seconds(on: $0) }.max() ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle(text: "Screen time", trailing: store.theme.screenTimeOn ? level.label : "Off", trailingColor: color(level))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(TimeFormat.hm(today)).font(.buddy(22).monospacedDigit()).tracking(-0.3)
                Text("of \(TimeFormat.hm(Double(limit) * 60))").font(.buddy(12)).foregroundStyle(.secondary)
            }
            // Week bars with the limit as a dashed line.
            GeometryReader { g in
                let h = g.size.height
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(week, id: \.self) { d in
                            let secs = tracker.log.seconds(on: d)
                            let isToday = PlannerDay.key(d) == PlannerDay.key(store.now)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(ScreenTimeLevel(seconds: secs, limitMinutes: limit)).opacity(isToday ? 1 : 0.55))
                                .frame(height: max(2, h * secs / maxSecs))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    Path { p in
                        let y = h - h * Double(limit) * 60 / maxSecs
                        p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: g.size.width, y: y))
                    }
                    .stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .frame(height: 38)
            if let top = tracker.topApps(on: store.now, limit: 2).first {
                Text("Most used: \(top.0) \(TimeFormat.hm(top.1))").font(.buddy(11)).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("No use recorded yet today").font(.buddy(11)).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 150, maxWidth: 190, minHeight: 174, maxHeight: 174, alignment: .topLeading)
        .modifier(PanelBackground())
    }

    private func color(_ l: ScreenTimeLevel) -> Color {
        switch l { case .healthy: PlannerStyle.good; case .high: PlannerStyle.warn; case .over: PlannerStyle.bad }
    }
}

/// Ask the local assistant; it remembers what it learns in the Brain vault.
private struct AskPanel: View {
    /// Only the desktop card is Buddy's landing spot.
    var onDesktop = false
    @State private var glow = false

    var body: some View {
        BuddyChatView(compact: true)
            .frame(minWidth: 180, maxWidth: .infinity, minHeight: 174, maxHeight: 174, alignment: .topLeading)
            .padding(16)
            .background(PlannerStyle.graphite.opacity(onDesktop ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PlannerStyle.accent.opacity(onDesktop ? 0.18 : 0)))
            .background { if onDesktop { ScreenFrameReporter() } }
            // Lights up when the pop-up Buddy flies in.
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [PlannerStyle.accent, PlannerStyle.accent.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                    .shadow(color: PlannerStyle.accent.opacity(0.35), radius: 8)
                    .opacity(glow ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(glow ? 1.03 : 1)
            .onReceive(NotificationCenter.default.publisher(for: .buddyDocked)) { _ in
                withAnimation(.spring(duration: 0.3, bounce: 0.15)) { glow = true }
                withAnimation(.easeOut(duration: 1.2).delay(0.5)) { glow = false }
            }
    }
}

/// Tells Buddy where the Ask card is on screen, so the pop-up knows where to fly.
private struct ScreenFrameReporter: NSViewRepresentable {
    final class V: NSView {
        override func layout() { super.layout(); report() }
        override func viewDidMoveToWindow() { report() }
        func report() {
            guard let w = window else { return }
            BuddyController.desktopAskFrame = w.convertToScreen(convert(bounds, to: nil))
        }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) { v.report() }
}

/// Gear in the desktop Planner's top-right corner that opens Settings and brings it to the front.
private struct DesktopSettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    @State private var hovering = false

    var body: some View {
        Button {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.buddy(15))
                .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6))
                .frame(width: 34, height: 34)
                .background(.white.opacity(hovering ? 0.16 : 0.08), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .help("Settings")
    }
}

/// Running focus timer with a stop button; hidden when no session is on.
private struct FocusPill: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        if store.focus.isActive, let title = store.focus.title {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = Int(store.focus.remaining(at: ctx.date))
                HStack(spacing: 8) {
                    Image(systemName: "scope").foregroundStyle(PlannerStyle.warn)
                    Text(title).lineLimit(1)
                    Text(String(format: "%d:%02d", left / 60, left % 60)).monospacedDigit().foregroundStyle(PlannerStyle.warn)
                    // 24 pt target (WCAG 2.2 minimum) around the small stop icon.
                    Button { store.focus.stop() } label: { Image(systemName: "stop.fill").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(PressableStyle()).foregroundStyle(.secondary).help("Stop focus")
                }
                .font(.buddyBold(15))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(PlannerStyle.warn.opacity(0.15), in: Capsule())
                .overlay(Capsule().strokeBorder(PlannerStyle.warn.opacity(0.4)))
            }
            .transition(.scale.combined(with: .opacity))
        }
    }
}

/// "Now · Physics theory class · 25m left" or "Next · Gym at 17:30", from the timetable, else the next open task.
private struct NowNextChip: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let nn = store.nowNext
        let clock = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        if let cur = nn.primary {
            chip("Now", cur.block.title, "\(TimeFormat.hm(cur.end.timeIntervalSince(store.now))) left", cur.block.category.color, live: true)
        } else if let next = nn.next, TimeZoneConfig.calendar.isDate(next.start, inSameDayAs: store.now) {
            chip("Next", next.block.title, "at " + next.start.formatted(clock), next.block.category.color, live: false)
        } else if let task = store.tasks(on: store.now).first {
            chip("Up next", task.title, nil, task.category?.color ?? PlannerStyle.accent, live: false)
        }
    }

    private func chip(_ label: String, _ title: String, _ detail: String?, _ color: Color, live: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
                .shadow(color: color, radius: live ? 4 : 0)
            Text(label.uppercased()).font(.buddyBold(11)).tracking(0.6).foregroundStyle(color)
            Text(title).font(.buddy(14).weight(.medium)).lineLimit(1)
            if let detail { Text(detail).font(.buddy(14)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.25)))
    }
}

/// Left column on the desktop: today's timetable as blocks sized by length, with a line at the current time.
private struct TodayTimeline: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let occ = ScheduleEngine.occurrences(on: store.now, in: store.schedule)
        let start = TimeZoneConfig.calendar.startOfDay(for: store.now)
        let h0 = max(0, min(6, (occ.map { Int($0.start.timeIntervalSince(start) / 3600) }.min() ?? 6)))
        let h1 = min(24, max(22, (occ.map { Int(ceil($0.end.timeIntervalSince(start) / 3600)) }.max() ?? 22)))
        let total = store.tasks(on: store.now).count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("TODAY").font(.buddy(11)).tracking(1.3).foregroundStyle(PlannerStyle.mute)
                Spacer()
                Text("\(total) task\(total == 1 ? "" : "s")").font(.buddy(11)).foregroundStyle(PlannerStyle.mute)
            }
            GeometryReader { g in
                let px = g.size.height / Double(h1 - h0)
                let y: (Date) -> Double = { ($0.timeIntervalSince(start) / 3600 - Double(h0)) * px }
                ZStack(alignment: .topLeading) {
                    ForEach(h0...h1, id: \.self) { h in
                        HStack(spacing: 6) {
                            Text(h % 12 == 0 ? "12" : "\(h % 12)").font(.buddy(9))
                                .foregroundStyle(PlannerStyle.mute).frame(width: 18, alignment: .trailing)
                            Rectangle().fill(PlannerStyle.stroke).frame(height: 1)
                        }
                        .offset(y: Double(h - h0) * px - 6)
                    }
                    ForEach(occ) { o in
                        let c = o.block.category.color
                        let height = max(14, y(o.end) - y(o.start) - 2)
                        HStack(alignment: .top) {
                            Text(o.block.title).font(.buddy(11.5)).lineLimit(height > 30 ? 2 : 1)
                            Spacer(minLength: 2)
                            if height > 18 {
                                Text(o.start.formatted(Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.defaultDigits(amPM: .omitted)).minute()))
                                    .font(.buddy(9.5)).opacity(0.75)
                            }
                        }
                        .foregroundStyle(PlannerStyle.text(on: c))
                        .padding(.horizontal, 7).padding(.vertical, height > 22 ? 4 : 1)
                        .frame(width: g.size.width - 28, height: height, alignment: .topLeading)
                        .background(c, in: RoundedRectangle(cornerRadius: 3))
                        .opacity(o.end < store.now ? 0.45 : 1)
                        .offset(x: 28, y: y(o.start) + 1)
                    }
                    Rectangle().fill(PlannerStyle.accent).frame(width: g.size.width - 22, height: 2)
                        .offset(x: 22, y: y(store.now))
                }
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PlannerStyle.fill, in: RoundedRectangle(cornerRadius: PlannerStyle.radius))
    }
}

/// The desktop: today as a 24-hour clock face. Timetable blocks are arcs, a white needle marks now,
/// and beside it are what's later, today's tasks and Buddy.
private struct DialPlanner: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        GeometryReader { g in
            HStack(alignment: .top, spacing: 48) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(dateLine)
                        .font(.buddy(11)).tracking(3).foregroundStyle(PlannerStyle.mute)
                    headline.padding(.top, 28)
                    Text(subline).font(.buddy(22)).foregroundStyle(PlannerStyle.soft).padding(.top, 22)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    DayBar().frame(height: 64).padding(.top, 40)
                    Spacer(minLength: 24)
                    if store.theme.assistantOn { AskPanel(onDesktop: true).frame(maxWidth: 760) }
                }
                .padding(.trailing, 48)
                .overlay(alignment: .trailing) { Rectangle().fill(PlannerStyle.stroke).frame(width: 1) }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 28) {
                    TimelineView(.everyMinute) { ctx in
                        let c = TimeZoneConfig.calendar.dateComponents([.hour, .minute], from: ctx.date)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(((c.hour ?? 0) + 11) % 12 + 1):\(String(format: "%02d", c.minute ?? 0))")
                                .font(.buddyBold(64)).monospacedDigit().tracking(-1)
                            Text((c.hour ?? 0) < 12 ? "am" : "pm").font(.buddy(20)).foregroundStyle(PlannerStyle.mute)
                        }
                    }
                    Text(greeting).font(.buddy(15)).foregroundStyle(PlannerStyle.mute)
                    TodayTasks()
                    Spacer(minLength: 12)
                    EditorialStats()
                }
                .frame(width: min(420, g.size.width * 0.3), alignment: .topLeading)
            }
            .foregroundStyle(PlannerStyle.ink)
            .padding(.horizontal, 56).padding(.top, 48).padding(.bottom, 40)
            .overlay(alignment: .topTrailing) { DesktopSettingsButton().padding(20) }
        }
    }

    @ViewBuilder private var headline: some View {
        let nn = store.nowNext
        let title = nn.primary?.block.title ?? nn.next?.block.title ?? "Free time"
        let tag = nn.primary != nil ? "now." : nn.next != nil ? "next." : "enjoy."
        VStack(alignment: .leading, spacing: -10) {
            Text(title + ",").font(.system(size: 130, weight: .regular, design: .serif).italic())
            Text(tag).font(.buddyBold(130)).foregroundStyle(PlannerStyle.accent)
        }
        .lineLimit(1).minimumScaleFactor(0.4)
    }

    private var subline: String {
        let nn = store.nowNext
        let later = ScheduleEngine.occurrences(on: store.now, in: store.schedule)
            .filter { $0.start > store.now && !$0.block.isAllDay }.prefix(2)
        let hm = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.twoDigits(amPM: .omitted)).minute()
        let then = later.map { "\($0.block.title) at \($0.start.formatted(hm))" }.joined(separator: ", ")
        var parts: [String] = []
        if let cur = nn.primary { parts.append("\(TimeFormat.hm(cur.end.timeIntervalSince(store.now))) left.") }
        else if let n = nn.next { parts.append("Starts in \(TimeFormat.hm(n.start.timeIntervalSince(store.now))).") }
        if !then.isEmpty { parts.append("Then \(then).") }
        return parts.joined(separator: " ")
    }

    private var dateLine: String {
        let f = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).weekday(.wide).day().month(.wide)
        return "\(store.now.formatted(f).uppercased()) · WEEK \(TimeZoneConfig.calendar.component(.weekOfYear, from: store.now))"
    }

    private var center: some View {
        let nn = store.nowNext
        let cal = TimeZoneConfig.calendar
        return VStack(spacing: 0) {
            TimelineView(.everyMinute) { ctx in
                let c = cal.dateComponents([.hour, .minute], from: ctx.date)
                                VStack(spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(((c.hour ?? 0) + 11) % 12 + 1)").font(.buddyBold(96))
                        Text(":").foregroundStyle(PlannerStyle.accent)
                        Text(String(format: "%02d", c.minute ?? 0)).foregroundStyle(PlannerStyle.soft)
                    }
                    .font(.buddy(96)).monospacedDigit().tracking(-2)
                    .lineLimit(1).minimumScaleFactor(0.5).fixedSize()
                }
            }
            if let cur = nn.primary {
                let total = cur.end.timeIntervalSince(cur.start)
                let p = total > 0 ? min(max(store.now.timeIntervalSince(cur.start) / total, 0), 1) : 0
                pill("NOW", filled: true).padding(.top, 26)
                Text(cur.block.title).font(.buddyBold(24)).lineLimit(1).padding(.top, 10)
                ZStack(alignment: .leading) {
                    Capsule().fill(PlannerStyle.stroke)
                    Capsule().fill(PlannerStyle.accent).frame(width: 150 * p)
                }
                .frame(width: 150, height: 3).padding(.top, 14)
                Text("\(TimeFormat.hm(cur.end.timeIntervalSince(store.now))) left")
                    .font(.buddy(12)).foregroundStyle(PlannerStyle.mute).padding(.top, 8)
            } else if let next = nn.next, cal.isDate(next.start, inSameDayAs: store.now) {
                pill("NEXT", filled: false).padding(.top, 26)
                Text(next.block.title).font(.buddyBold(24)).lineLimit(1).padding(.top, 10)
                Text("in \(TimeFormat.hm(next.start.timeIntervalSince(store.now)))")
                    .font(.buddy(12)).foregroundStyle(PlannerStyle.accent).padding(.top, 8)
            }
        }
        .foregroundStyle(PlannerStyle.ink)
        .frame(maxWidth: 340)
    }

    private func pill(_ t: String, filled: Bool) -> some View {
        Text(t).font(.buddy(10)).tracking(1.8)
            .foregroundStyle(filled ? PlannerStyle.obsidian : PlannerStyle.accent)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(filled ? PlannerStyle.accent : .clear))
            .overlay(Capsule().strokeBorder(PlannerStyle.accent.opacity(filled ? 0 : 0.5), lineWidth: 1))
    }

    private var greeting: String {
        let h = TimeZoneConfig.calendar.component(.hour, from: store.now)
        let part = h < 5 ? "Still up" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part + "." : "\(part), \(first)."
    }

    private var side: some View {
        let later = ScheduleEngine.occurrences(on: store.now, in: store.schedule).filter { $0.start > store.now }.prefix(3)
        let week = PlannerDay.weekDays(containing: store.now).flatMap { store.tasks(on: $0) }
        return VStack(alignment: .leading, spacing: 0) {
            Text(greeting).font(.buddyBold(36)).tracking(-0.5).foregroundStyle(PlannerStyle.ink)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text("\(week.count) task\(week.count == 1 ? "" : "s") this week.")
                .font(.buddy(15)).foregroundStyle(PlannerStyle.mute).padding(.top, 10)
            if !later.isEmpty {
                Text("LATER").font(.buddy(11)).tracking(1.6).foregroundStyle(PlannerStyle.mute)
                    .padding(.top, 26).padding(.bottom, 10)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(later.enumerated()), id: \.element.id) { i, o in
                        LaterRow(o: o, first: i == 0, last: i == later.count - 1)
                    }
                }
            }
            TodayTasks().padding(.top, 22)
            Spacer(minLength: 12)
            if store.theme.assistantOn { AskPanel(onDesktop: true) }
        }
    }
}

/// The ring: hour ticks, one arc per timetable block (done = dim, now = ice, later = white/grey), and the needle.
private struct DialFace: View {
    let size: CGFloat
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let cal = TimeZoneConfig.calendar
        let pm = cal.component(.hour, from: store.now) >= 12
        let ws = cal.startOfDay(for: store.now).addingTimeInterval(pm ? 43200 : 0)
        // Hours since the start of this half of the day, clipped to the 12-hour face.
        let hour: (Date) -> Double = { min(max($0.timeIntervalSince(ws) / 3600, 0), 12) }
        let occ = ScheduleEngine.occurrences(on: store.now, in: store.schedule).filter { hour($0.end) > hour($0.start) }
        let r = size / 2 - 46, w: CGFloat = 30
        ZStack {
            Circle().stroke(PlannerStyle.stroke, lineWidth: w).frame(width: r * 2, height: r * 2)
            ForEach(occ) { o in
                let now = o.start <= store.now && store.now < o.end
                Arc(from: hour(o.start) + 0.03, to: hour(o.end) - 0.03)
                    .stroke(now ? PlannerStyle.accent : o.end <= store.now ? Color(hex: "#3A3F46") : Color(hex: "#9AA3AD"), style: StrokeStyle(lineWidth: w))
                    .frame(width: r * 2, height: r * 2)
            }
            ForEach(0..<60, id: \.self) { m in
                let h = m % 5 == 0
                Rectangle().fill(PlannerStyle.mute.opacity(h ? 1 : 0.3)).frame(width: h ? 2 : 1, height: h ? 9 : 4)
                    .offset(y: -(r + w / 2 + 10)).rotationEffect(.degrees(Double(m) * 6))
            }
            ForEach(0..<12, id: \.self) { h in
                let big = h % 3 == 0
                Text("\(h == 0 ? 12 : h)")
                    .font(.buddy(big ? 17 : 13))
                    .foregroundStyle(big ? PlannerStyle.ink : PlannerStyle.mute)
                    .offset(x: (r + w / 2 + 32) * sin(Double(h) * .pi / 6), y: -(r + w / 2 + 32) * cos(Double(h) * .pi / 6))
            }
            Text(pm ? "PM" : "AM").font(.buddy(11)).tracking(1.6).foregroundStyle(PlannerStyle.mute)
                .offset(y: -(r - w / 2 - 26))
            ForEach(occ.filter { hour($0.end) - hour($0.start) >= 1.5 }) { o in
                let mid = (hour(o.start) + hour(o.end)) / 2
                let rr = r - w / 2 - 44
                let now = o.start <= store.now && store.now < o.end
                Text(o.block.title.split(separator: " ").first.map(String.init) ?? o.block.title)
                    .font(.buddy(11))
                    .foregroundStyle(now ? PlannerStyle.accent : PlannerStyle.mute)
                    .lineLimit(1).fixedSize()
                    .offset(x: rr * sin(mid * .pi / 6), y: -rr * cos(mid * .pi / 6))
            }
            Circle().fill(PlannerStyle.ink).frame(width: w * 0.62, height: w * 0.62)
                .overlay(Circle().stroke(PlannerStyle.obsidian, lineWidth: 3))
                .offset(y: -r).rotationEffect(.degrees(store.now.timeIntervalSince(ws) / 3600 * 30))
        }
        .frame(width: size, height: size)
    }
}

/// An arc on a 12-hour face, 12 at the top.
private struct Arc: Shape {
    let from: Double, to: Double
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                 startAngle: .degrees(from * 30 - 90), endAngle: .degrees(to * 30 - 90), clockwise: false)
        return p
    }
}

/// Today's tasks on the Dial desktop: a count and ice progress line, roomy rows, and an add field.
private struct TodayTasks: View {
    @Environment(ScheduleStore.self) private var store
    @State private var draft = ""
    @FocusState private var adding: Bool

    var body: some View {
        let tasks = store.tasks(on: store.now)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("TODAY").font(.buddy(11)).tracking(1.6).foregroundStyle(PlannerStyle.mute)
                Spacer()
                Text(tasks.isEmpty ? "" : "\(tasks.count) task\(tasks.count == 1 ? "" : "s")")
                    .font(.buddy(12)).foregroundStyle(PlannerStyle.mute)
            }
            VStack(spacing: 1) {
                ForEach(tasks) { t in PlannerTaskRow(task: t, day: store.now) }
            }
            .padding(.horizontal, -8)
            .animation(.snappy, value: tasks)
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.buddy(13))
                    .foregroundStyle(adding ? PlannerStyle.accent : PlannerStyle.mute)
                TextField("Add a task", text: $draft)
                    .textFieldStyle(.plain).font(.buddy(15))
                    .focused($adding)
                    .onSubmit { withAnimation(.snappy) { store.addTask(draft, on: store.now) }; draft = ""; adding = true }
            }
            .padding(.vertical, 6)
        }
    }
}

/// One upcoming block: start time, a small timeline rail with a dot, the title and how long it runs.
/// The next one is brighter and shows a countdown.
private struct LaterRow: View {
    let o: Occurrence
    let first: Bool
    let last: Bool
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        let clock = Date.FormatStyle(timeZone: TimeZoneConfig.timeZone).hour(.defaultDigits(amPM: .omitted)).minute()
        HStack(alignment: .top, spacing: 14) {
            Text(o.start.formatted(clock))
                .font(.buddy(13))
                .foregroundStyle(first ? PlannerStyle.ink : PlannerStyle.mute)
                .frame(width: 44, alignment: .leading).padding(.top, 1)
            VStack(spacing: 0) {
                Circle().fill(first ? PlannerStyle.accent : o.block.category.color).frame(width: 8, height: 8).padding(.top, 5)
                if !last { Rectangle().fill(PlannerStyle.stroke).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(o.block.title).font(first ? .buddyBold(18) : .buddy(16))
                    .foregroundStyle(first ? PlannerStyle.ink : PlannerStyle.ink.opacity(0.85)).lineLimit(1)
                HStack(spacing: 8) {
                    Text(TimeFormat.hm(o.end.timeIntervalSince(o.start)))
                    if first { Text("in \(TimeFormat.hm(o.start.timeIntervalSince(store.now)))").foregroundStyle(PlannerStyle.accent) }
                }
                .font(.buddy(12)).foregroundStyle(PlannerStyle.mute)
            }
            .padding(.bottom, last ? 0 : 14)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Today's blocks as one horizontal strip, 6 AM to midnight, with a line at now.
private struct DayBar: View {
    @Environment(ScheduleStore.self) private var store
    var body: some View {
        let cal = TimeZoneConfig.calendar
        let day = cal.startOfDay(for: store.now)
        let from = day.addingTimeInterval(6 * 3600), to = day.addingTimeInterval(24 * 3600)
        let span = to.timeIntervalSince(from)
        let occ = ScheduleEngine.occurrences(on: store.now, in: store.schedule).filter { !$0.block.isAllDay }
        GeometryReader { g in
            let w = g.size.width, h = g.size.height - 20
            let x = { (d: Date) in w * CGFloat(max(0, min(1, d.timeIntervalSince(from) / span))) }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(PlannerStyle.stroke.opacity(0.5)).frame(height: h)
                ForEach(occ, id: \.id) { o in
                    let live = o.start <= store.now && o.end > store.now
                    RoundedRectangle(cornerRadius: 8)
                        .fill(live ? PlannerStyle.accent : PlannerStyle.soft.opacity(o.end < store.now ? 0.25 : 0.55))
                        .overlay(alignment: .topLeading) {
                            Text(o.block.title).font(.buddy(11)).foregroundStyle(PlannerStyle.obsidian.opacity(0.8))
                                .lineLimit(1).padding(.horizontal, 7).padding(.top, 6)
                        }
                        .frame(width: max(2, x(o.end) - x(o.start) - 3), height: h)
                        .offset(x: x(o.start))
                }
                Rectangle().fill(PlannerStyle.ink).frame(width: 2, height: h + 12).offset(x: x(store.now), y: -6)
                ForEach(Array(stride(from: 6, through: 24, by: 3)), id: \.self) { hr in
                    Text("\((hr + 11) % 12 + 1)").font(.buddy(10)).foregroundStyle(PlannerStyle.mute)
                        .offset(x: w * CGFloat(hr - 6) / 18 - 3, y: h + 6)
                }
            }
        }
    }
}

/// The poster's small print: Mac stats as a quiet table.
private struct EditorialStats: View {
    private let stats = StatsPulse.shared.stats
    private let memory = StatsPulse.shared.memory
    private let battery = StatsPulse.shared.battery
    @State private var cleaner = SystemCleaner()
    @State private var note: String?
    @State private var freeing = false
    @State private var confirm = false

    var body: some View {
        let m = memory.reading, b = battery.reading
        VStack(alignment: .leading, spacing: 7) {
            if b.hasBattery {
                let tint: Color = b.percent < 20 ? .red : b.percent < 40 ? .orange : .green
                HStack(spacing: 14) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(PlannerStyle.soft, lineWidth: 2).frame(width: 46, height: 22)
                        RoundedRectangle(cornerRadius: 3).fill(tint).frame(width: 40 * CGFloat(b.percent) / 100, height: 16).padding(.leading, 3)
                        if b.isCharging { Image(systemName: "bolt.fill").font(.system(size: 11)).frame(width: 46) }
                    }
                    .overlay(alignment: .trailing) { Capsule().fill(PlannerStyle.soft).frame(width: 3, height: 8).offset(x: 5) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(b.isCharging ? "Charging" : b.isPluggedIn ? "Plugged in"
                             : b.minutesRemaining.map { SystemStats.duration(Double($0 * 60)) + " left" } ?? "On battery")
                            .font(.buddyBold(24)).monospacedDigit()
                        Text("\(b.percent)% battery").font(.buddy(12)).foregroundStyle(PlannerStyle.mute)
                    }
                }
                .padding(.bottom, 6)
            }
            Rectangle().fill(PlannerStyle.stroke).frame(height: 1).padding(.bottom, 8)
            row("CPU", "\(Int(stats.cpu * 100))%")
            row("Memory", "\(MemoryMonitor.gb(m.usedBytes)) / \(MemoryMonitor.gb(m.totalBytes))", hot: m.pressure != .normal)
            row("Disk", "\(SystemStats.bytes(stats.disk.free)) free", hot: stats.disk.fraction > 0.9)
            if b.hasBattery {
                let left = b.minutesRemaining.flatMap { $0 > 0 && $0 < 24 * 60 ? SystemStats.duration(Double($0 * 60)) : nil }
                let tail = b.isCharging ? " · charging" : b.isPluggedIn ? " · plugged in" : left.map { " · \($0) left" } ?? " · on battery"
                row("Battery", "\(b.percent)%" + tail, hot: b.percent < 20)
            }
            HStack(spacing: 6) {
                Button(freeing ? "Freeing…" : "Free RAM") {
                    freeing = true; note = nil
                    Task {
                        let f = await MemoryCleaner.freeUp()
                        note = f > 0 ? "Freed \(MemoryMonitor.gb(f))" : "RAM's already fine"
                        freeing = false
                    }
                }
                .disabled(freeing || cleaner.cleaning)
                Text("·").foregroundStyle(PlannerStyle.mute)
                Button(cleaner.scanning ? "Scanning…" : cleaner.cleaning ? "Cleaning…" : "Clean up") {
                    note = nil
                    Task {
                        await cleaner.scan()
                        if cleaner.selectedBytes > 0 { confirm = true } else { note = "Nothing to clean" }
                    }
                }
                .disabled(cleaner.scanning || cleaner.cleaning || freeing)
            }
            .contentShape(Rectangle())
            .buttonStyle(.plain).foregroundStyle(PlannerStyle.accent).padding(.top, 4)
            if let note { Text(note).foregroundStyle(PlannerStyle.mute) }
            else if let m = cleaner.message { Text(m).foregroundStyle(PlannerStyle.mute) }
        }
        .font(.buddy(13))
        .confirmationDialog("Clean \(SystemStats.bytes(cleaner.selectedBytes)) of junk?", isPresented: $confirm) {
            Button("Clean", role: .destructive) { Task { await cleaner.clean() } }
        } message: {
            Text("App caches, logs and Xcode junk are deleted for good (apps rebuild them). Old installers go to the Trash.")
        }
    }

    private func row(_ k: String, _ v: String, hot: Bool = false) -> some View {
        HStack {
            Text(k).foregroundStyle(PlannerStyle.mute).frame(width: 90, alignment: .leading)
            Text(v).monospacedDigit().foregroundStyle(hot ? Color.orange : PlannerStyle.ink)
        }
    }
}
