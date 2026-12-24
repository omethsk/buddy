import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// View-only state shared by the main window and menu commands.
@Observable
@MainActor
final class MainUIState {
    enum Mode: String, CaseIterable { case week = "Week", day = "Day", planner = "Planner", manage = "Manage", birthdays = "Birthdays", system = "System" }
    var mode: Mode = .week
    var dayViewWeekday = TimeZoneConfig.calendar.component(.weekday, from: Date())
    var editing: Block?
    var showCopyDay = false
    var alertMessage: String?
    var editingBirthday: Birthday?
    var showCommandBar = false
}

struct MainWindow: View {
    static let id = "main"
    @Environment(\.openWindow) private var openWindow
    @Environment(ScheduleStore.self) private var store
    @Environment(MainUIState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView {
            SidebarView().navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            Group {
                switch ui.mode {
                case .week: WeekGridView(weekdays: Weekday.displayOrder)
                case .day: WeekGridView(weekdays: [ui.dayViewWeekday])
                case .planner: PlannerWindow(embedded: true)
                case .manage: ManageView()
                case .birthdays: BirthdaysView()
                case .system: SystemView()
                }
            }
            .toolbar { toolbar }
        }
        .sheet(item: $ui.editing) { block in
            BlockEditor(original: block)
        }
        .sheet(isPresented: $ui.showCopyDay) { CopyDaySheet() }
        .alert("Buddy", isPresented: Binding(get: { ui.alertMessage != nil || store.loadMessage != nil || store.lastError != nil },
                                                 set: { if !$0 { ui.alertMessage = nil; store.loadMessage = nil; store.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(ui.alertMessage ?? store.loadMessage ?? store.lastError ?? "")
        }
        .onAppear { DockPolicy.appeared() }
        .onDisappear { DockPolicy.windowClosed() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var ui = ui
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $ui.mode) {
                ForEach(MainUIState.Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
        }
        if ui.mode == .day {
            ToolbarItem {
                Picker("Day", selection: $ui.dayViewWeekday) {
                    ForEach(Weekday.displayOrder, id: \.self) { Text(Weekday.name($0)).tag($0) }
                }
            }
        }
        ToolbarItemGroup {
            Button { ui.editing = store.newBlock(weekday: ui.mode == .day ? ui.dayViewWeekday : nil) } label: { Label("Add", systemImage: "plus") }
                .help("Add block (⌘N)")
            Button { if let id = store.selectedBlockID { store.duplicate(id: id) } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                .disabled(store.selectedBlockID == nil).help("Duplicate (⌘D)")
            Button { if let id = store.selectedBlockID { store.delete(id: id) } } label: { Label("Delete", systemImage: "trash") }
                .disabled(store.selectedBlockID == nil).help("Delete (⌫)")
            Button { ui.showCopyDay = true } label: { Label("Copy Day", systemImage: "doc.on.doc") }
                .help("Copy a day to other days (⇧⌘C)")
        }
    }
}

struct SidebarView: View {
    @Environment(ScheduleStore.self) private var store
    @Environment(MainUIState.self) private var ui

    var body: some View {
        List {
            Section("Now") {
                if let cur = store.nowNext.primary {
                    Label("\(cur.block.title) · \(TimeFormat.remaining(cur.end.timeIntervalSince(store.now)))", systemImage: cur.block.category.symbol)
                } else {
                    Text("Free").foregroundStyle(.secondary)
                }
                if let next = store.nowNext.next {
                    Text("Next: \(next.block.title), \(Weekday.shortName(next.block.weekday)) \(TimeFormat.clock(next.block.start))")
                        .font(.buddy(12)).foregroundStyle(.secondary)
                }
            }
            Section("Weekly hours") {
                ForEach(store.weeklyHours, id: \.0) { cat, hours in
                    HStack {
                        Circle().fill(cat.color).frame(width: 10, height: 10)
                        Text(cat.displayName)
                        Spacer()
                        Text(hours, format: .number.precision(.fractionLength(0...1))).monospacedDigit()
                        Text("h").foregroundStyle(.secondary)
                    }
                }
            }
            if !store.overlapPairs.isEmpty {
                Section("Overlaps") {
                    ForEach(Array(store.overlapPairs.enumerated()), id: \.offset) { _, pair in
                        Button {
                            ui.editing = pair.1
                        } label: {
                            Label("\(Weekday.shortName(pair.0.weekday)): \(pair.0.title) ↔ \(pair.1.title)", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(PlannerStyle.warn)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section("Settings") {
                Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
            }
        }
        .listStyle(.sidebar)
    }
}
