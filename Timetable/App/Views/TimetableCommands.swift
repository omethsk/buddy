import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TimetableCommands: Commands {
    let store: ScheduleStore
    let ui: MainUIState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Block") { showMain(); ui.editing = store.newBlock(weekday: ui.mode == .day ? ui.dayViewWeekday : nil) }
                .keyboardShortcut("n")
            Button("Open Buddy Window") { showMain() }
                .keyboardShortcut("0")
            Button("Open Planner") { showMain(); ui.mode = .planner }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button(store.theme.desktopPlanner ? "Hide Planner on Desktop" : "Show Planner on Desktop") {
                var t = store.theme; t.desktopPlanner.toggle(); store.updateTheme(t)
            }
            // No keyboard shortcut: it was too easy to hide the desktop view by accident.
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Edit Block…") { ui.editing = store.block(id: store.selectedBlockID) }
                .keyboardShortcut(.return).disabled(store.selectedBlockID == nil)
            Button("Duplicate Block") { if let id = store.selectedBlockID { store.duplicate(id: id) } }
                .keyboardShortcut("d").disabled(store.selectedBlockID == nil)
            Button("Delete Block") { if let id = store.selectedBlockID { store.delete(id: id) } }
                .keyboardShortcut(.delete).disabled(store.selectedBlockID == nil)
            Button("Copy Day to Other Days…") { showMain(); ui.showCopyDay = true }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        CommandMenu("Schedule") {
            Button("Week View") { ui.mode = .week }.keyboardShortcut("1")
            Button("Day View") { ui.mode = .day }.keyboardShortcut("2")
            Button("Go to Today") { ui.mode = .day; ui.dayViewWeekday = store.todayWeekday }.keyboardShortcut("t")
            Divider()
            Button("Import JSON…") { importJSON() }.keyboardShortcut("o")
            Button("Export JSON…") { save(name: "timetable.json", type: .json) { try store.exportJSON() } }
                .keyboardShortcut("e")
            Button("Export to Calendar (.ics)…") { save(name: "timetable.ics", type: UTType(filenameExtension: "ics") ?? .data) { store.exportICS() } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button("Reset to Default Week…") { confirmReset() }
        }
    }

    private func showMain() {
        openWindow(id: MainWindow.id)
        DockPolicy.windowOpened()
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try store.importJSON(Data(contentsOf: url)) } catch { ui.alertMessage = "Import failed: \(error.localizedDescription)" }
    }

    private func save(name: String, type: UTType, data: () throws -> Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data().write(to: url, options: .atomic) } catch { ui.alertMessage = "Export failed: \(error.localizedDescription)" }
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = "Replace your schedule with the default week?"
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { store.resetToSeed() }
    }
}
