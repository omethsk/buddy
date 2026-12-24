import SwiftUI

// MARK: - Quick add bar

/// One-line natural-language entry with a live preview of what will be added.
struct QuickAddBar: View {
    var compact = false
    @Environment(ScheduleStore.self) private var store
    @State private var text = ""
    @State private var confirmation: String?
    @State private var exampleIndex = 0
    @FocusState private var focused: Bool

    private static let examples = [
        "Gym mon wed fri 5pm-7pm",
        "Piano weekends 9:30-10:30 #classes",
        "Read daily 21-21:30 !10",
        "bday Amma oct 28 1980",
        "Physics revision tue 20:30-21:30",
    ]

    private var result: Result<QuickEntry, QuickEntryParser.Failure>? {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? nil
            : QuickEntryParser.parse(text, defaultWeekday: store.todayWeekday, defaultAlert: store.theme.defaultAlertMinutes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.buddyBold(14))
                    .foregroundStyle(focused ? Color.accentColor : .secondary)
                    .rotationEffect(.degrees(focused ? 90 : 0))
                TextField(Self.examples[exampleIndex], text: $text)
                    .textFieldStyle(.plain)
                    .font(.buddy(compact ? 14 : 20))
                    .focused($focused)
                    .onSubmit(submit)
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                }
                Text("↩").font(.buddy(12).monospaced()).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                    .opacity(isValid ? 1 : 0.3)
            }
            .padding(.horizontal, 14).padding(.vertical, compact ? 9 : 12)
            .background(.thinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(focused ? 0.12 : 0.04), radius: focused ? 12 : 4, y: 2)
            .animation(.snappy(duration: 0.2), value: focused)

            preview
                .padding(.horizontal, 14)
                .animation(.snappy(duration: 0.2), value: text)
        }
        .onAppear(perform: rotateExamples)
    }

    private var isValid: Bool { if case .success = result { return true }; return false }

    @ViewBuilder private var preview: some View {
        if let confirmation {
            Label(confirmation, systemImage: "checkmark.circle.fill")
                .font(.buddy(12).weight(.medium)).foregroundStyle(.green)
                .transition(.move(edge: .top).combined(with: .opacity))
        } else {
            switch result {
            case .success(.blocks(let bs)):
                HStack(spacing: 6) {
                    Circle().fill(bs[0].category.color).frame(width: 7, height: 7)
                    Text(bs[0].category.displayName).foregroundStyle(.secondary)
                    Text("\(TimeFormat.clock(bs[0].start))–\(TimeFormat.clock(bs[0].end))").monospacedDigit()
                    ForEach(bs, id: \.id) { b in
                        Text(Weekday.shortName(b.weekday))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(bs[0].category.color.opacity(0.18), in: Capsule())
                    }
                }
                .font(.buddy(12))
            case .success(.birthday(let b)):
                Text("🎂 \(b.name) · \(Calendar(identifier: .gregorian).monthSymbols[b.month - 1]) \(b.day)\(b.year.map { ", \($0)" } ?? "")")
                    .font(.buddy(12))
            case .failure(let f):
                Text(f.message).font(.buddy(12)).foregroundStyle(.tertiary)
            case nil:
                if !compact {
                    Text("Days: mon…sun, weekdays, weekends, daily · #category · !10 for alert · “bday Name oct 28”")
                        .font(.buddy(12)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func submit() {
        guard case .success(let entry) = result else { return }
        withAnimation(.snappy) {
            confirmation = store.add(entry)
            text = ""
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { confirmation = nil }
        }
    }

    private func rotateExamples() {
        Task {
            while true {
                try? await Task.sleep(for: .seconds(4))
                if text.isEmpty { withAnimation { exampleIndex = (exampleIndex + 1) % Self.examples.count } }
            }
        }
    }
}

// MARK: - Manage view

/// Minimal list for quickly scanning, adding and removing things. Two columns when wide, stacked when narrow.
struct ManageView: View {
    @Environment(ScheduleStore.self) private var store
    @Environment(MainUIState.self) private var ui
    @State private var day: Int? // nil = all days

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 780
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    QuickAddBar()
                    dayStrip
                    if wide {
                        HStack(alignment: .top, spacing: 28) {
                            blockList.frame(maxWidth: .infinity)
                            birthdayList.frame(width: min(320, geo.size.width * 0.34))
                        }
                    } else {
                        blockList
                        birthdayList
                    }
                }
                .padding(.horizontal, wide ? 40 : 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var dayStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip(nil, label: "All", count: store.schedule.blocks.count)
                ForEach(Weekday.displayOrder, id: \.self) { wd in
                    chip(wd, label: Weekday.shortName(wd), count: store.schedule.blocks.filter { $0.weekday == wd }.count)
                }
            }
        }
    }

    private func chip(_ wd: Int?, label: String, count: Int) -> some View {
        let selected = day == wd
        return Button { withAnimation(.snappy(duration: 0.2)) { day = wd } } label: {
            HStack(spacing: 5) {
                Text(label).fontWeight(selected ? .semibold : .regular)
                Text("\(count)").font(.buddy(11).monospacedDigit()).foregroundStyle(selected ? .white.opacity(0.8) : .secondary)
                if wd == store.todayWeekday { Circle().fill(selected ? .white : .red).frame(width: 4, height: 4) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(selected ? .white : .primary)
            .background(selected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.quaternary.opacity(0.5)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var visibleDays: [Int] { day.map { [$0] } ?? Weekday.displayOrder }

    private var blockList: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(visibleDays, id: \.self) { wd in
                let items = store.schedule.blocks.filter { $0.weekday == wd }.sorted { ($0.isAllDay ? -1 : $0.start) < ($1.isAllDay ? -1 : $1.start) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(Weekday.name(wd).uppercased())
                            .font(.buddyBold(12)).tracking(1.2)
                            .foregroundStyle(wd == store.todayWeekday ? Color.red : .secondary)
                        Spacer()
                        if !items.isEmpty {
                            Button("Clear") { store.delete(ids: Set(items.map(\.id))) }
                                .buttonStyle(.plain).font(.buddy(12)).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.bottom, 4)
                    if items.isEmpty {
                        Text("Nothing yet").font(.buddy(15)).foregroundStyle(.tertiary).padding(.vertical, 6)
                    }
                    ForEach(items) { b in
                        MinimalRow(
                            color: b.category.color,
                            leading: b.isAllDay ? "all day" : "\(TimeFormat.clock(b.start))–\(TimeFormat.clock(b.end))",
                            title: b.title,
                            trailing: b.alertMinutesBefore.map { "\($0)m" },
                            warn: store.overlappingIDs.contains(b.id),
                            onOpen: { ui.editing = b },
                            onDelete: { withAnimation(.snappy) { store.delete(id: b.id) } })
                        .transition(.asymmetric(insertion: .push(from: .top).combined(with: .opacity), removal: .scale(scale: 0.9).combined(with: .opacity)))
                    }
                }
            }
        }
        .animation(.snappy, value: store.schedule.blocks)
    }

    private var birthdayList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("BIRTHDAYS").font(.buddyBold(12)).tracking(1.2).foregroundStyle(.secondary).padding(.bottom, 4)
            if store.upcomingBirthdays.isEmpty {
                Text("Type “bday Name oct 28” above").font(.buddy(15)).foregroundStyle(.tertiary).padding(.vertical, 6)
            }
            ForEach(store.upcomingBirthdays) { o in
                MinimalRow(
                    color: o.daysAway <= 7 ? Color(hex: "#9C6B7E") : .secondary,
                    leading: o.date.formatted(.dateTime.month(.abbreviated).day()),
                    title: o.birthday.name + (o.turning.map { " · \($0)" } ?? ""),
                    trailing: o.label,
                    warn: false,
                    onOpen: { ui.editingBirthday = o.birthday },
                    onDelete: { withAnimation(.snappy) { store.deleteBirthday(id: o.birthday.id) } })
            }
        }
        .animation(.snappy, value: store.schedule.birthdays)
    }
}

/// A quiet row: dot, time, title. Hover reveals the delete button.
struct MinimalRow: View {
    let color: Color
    let leading: String
    let title: String
    let trailing: String?
    let warn: Bool
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(color).frame(width: 8, height: 8)
                .scaleEffect(hover ? 1.3 : 1)
            Text(leading)
                .font(.buddy(15).monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(title).font(.buddy(14)).lineLimit(1)
            if warn { Image(systemName: "exclamationmark.triangle.fill").font(.buddy(12)).foregroundStyle(PlannerStyle.warn) }
            Spacer(minLength: 8)
            if let trailing, !hover {
                Text(trailing).font(.buddy(12)).foregroundStyle(.tertiary)
            }
            if hover {
                Button(action: onDelete) {
                    Image(systemName: "minus.circle.fill").font(.buddy(20))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .help("Remove")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(hover ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.snappy(duration: 0.15)) { hover = h } }
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Button("Edit…", action: onOpen)
            Button("Remove", role: .destructive, action: onDelete)
        }
    }
}

// MARK: - Undo toast

struct UndoToast: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        ZStack {
            if let r = store.lastRemoved {
                HStack(spacing: 14) {
                    Text("Removed \(r.label)").lineLimit(1)
                    Button("Undo") { withAnimation(.snappy) { store.undoRemove() } }
                        .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Color.accentColor)
                        .keyboardShortcut("z")
                }
                .font(.buddy(15))
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: r.id) {
                    try? await Task.sleep(for: .seconds(6))
                    withAnimation(.snappy) { store.dismissUndo() }
                }
            }
        }
        .animation(.snappy, value: store.lastRemoved)
        .padding(.bottom, 20)
    }
}

// MARK: - ⌘K command bar overlay

struct CommandBarOverlay: View {
    @Environment(MainUIState.self) private var ui

    var body: some View {
        if ui.showCommandBar {
            ZStack(alignment: .top) {
                Color.black.opacity(0.18).ignoresSafeArea()
                    .onTapGesture { ui.showCommandBar = false }
                QuickAddBar()
                    .frame(maxWidth: 560)
                    .padding(.top, 80).padding(.horizontal, 24)
                    .onExitCommand { ui.showCommandBar = false }
            }
            .transition(.opacity)
        }
    }
}
