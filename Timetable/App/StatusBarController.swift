import AppKit
import SwiftUI

/// Menu bar item ("🏋 Gym · 42m") that opens the today popover.
@MainActor
final class StatusBarController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let store: ScheduleStore

    init(store: ScheduleStore, ui: MainUIState) {
        self.store = store
        super.init()
        item.autosaveName = "TimetableStatusItem"
        item.isVisible = true
        if let button = item.button {
            button.target = self
            button.action = #selector(toggle)
            button.imagePosition = .imageLeading
        }
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: PopoverRoot().environment(store).font(.buddy(14)).environment(ui))
        update()
    }

    /// Re-renders whenever anything the title depends on changes.
    private func update() {
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor in self?.update() }
        }
    }

    private func render() {
        guard let button = item.button else { return }
        let showIcon = store.theme.menuBarShowsIcon
        let image = showIcon ? NSImage(systemSymbolName: store.menuBarSymbol, accessibilityDescription: "Buddy") : nil
        image?.isTemplate = true
        button.image = image
        button.title = showIcon ? " " + store.menuBarTitle : store.menuBarTitle
        button.toolTip = "Buddy"
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct PopoverRoot: View {
    @Environment(ScheduleStore.self) private var store
    var body: some View { TodayPopover().id(store.themeRevision) }
}
