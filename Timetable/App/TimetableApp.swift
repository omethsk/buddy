import CoreText
import AppKit
import SwiftUI

@main
struct TimetableApp: App {
    @State private var store: ScheduleStore
    @State private var ui: MainUIState
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        BuddyFont.register()
        let isTesting = NSClassFromString("XCTestCase") != nil
        if !isTesting { AppGroup.migrateSandboxedDefaults() }
        let store = isTesting
            ? ScheduleStore(repository: ScheduleRepository(directory: FileManager.default.temporaryDirectory), notifications: nil)
            : ScheduleStore()
        if !isTesting { store.start(); store.migrateLoginItemAfterRename() }
        _store = State(initialValue: store)
        let ui = MainUIState()
        _ui = State(initialValue: ui)
        AppContext.store = isTesting ? nil : store
        AppContext.ui = ui
    }

    var body: some Scene {
        Window("Buddy", id: MainWindow.id) {
            MainWindow()
                .background(PlannerStyle.obsidian)
                .environment(store).font(.buddy(14))
                .environment(ui)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1200, height: 800)
        .commands { TimetableCommands(store: store, ui: ui) }
        Settings {
            SettingsView()
                .environment(store).font(.buddy(14))
                .environment(ui)
        }
    }
}

extension Notification.Name {
    static let openTimetableWindow = Notification.Name("openTimetableWindow")
}

@MainActor
enum AppContext {
    static var store: ScheduleStore?
    static var ui = MainUIState()

    /// Opens a SwiftUI window from AppKit by running its menu command.
    static func openWindow(menuTitle: String) {
        func find(_ menu: NSMenu?) -> (NSMenu, Int)? {
            guard let menu else { return nil }
            for (i, item) in menu.items.enumerated() {
                if item.title == menuTitle { return (menu, i) }
                if let hit = find(item.submenu) { return hit }
            }
            return nil
        }
        if let (menu, i) = find(NSApp.mainMenu) {
            menu.performActionForItem(at: i)
            DockPolicy.windowOpened()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?
    private var desktopPlanner: DesktopPlannerController?
    private var buddy: BuddyController?
    private var rhythm: DailyRhythm?

    private var termSource: DispatchSourceSignal?

    /// Close every window on the way out, so the Dock doesn't keep stale entries for them.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { LidMode.shared.shutdown() }
        MainActor.assumeIsolated { NSApp.windows.forEach { $0.orderOut(nil); $0.close() } }
    }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill`/`pkill` (SIGTERM) should quit cleanly too, not vanish mid-flight.
        signal(SIGTERM, SIG_IGN)
        // Warm up the natural voice now so the first thing Buddy says isn't in the Mac's robot voice.
        if NeuralVoice.installed { Task { @MainActor in _ = await NeuralVoice.shared.audio("Hi.") } }
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        termSource = src
        NSApp.setActivationPolicy(.accessory)
        PowerSaver.start()
        CPUWatcher.shared.start()
        HeadphoneWatcher.shared.start()
        LockScreenWatchdog.shared.start()
        // Obsidian black everywhere, in every window and pop-up.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let store = AppContext.store {
            // No menu bar item: the desktop planner and Buddy are the way in.
            desktopPlanner = DesktopPlannerController(store: store)
            buddy = BuddyController(store: store)
            rhythm = DailyRhythm(store: store)
        }
        // Launched by hand (not at login): show the window so the app is findable even if the menu bar icon is hidden.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { AppContext.openWindow(menuTitle: "Open Buddy Window") } }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in AppContext.openWindow(menuTitle: "Open Buddy Window") } }
        return true
    }

    /// buddytimetable://free-ram — from the Memory widget's button.
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.host == "free-ram" }) { Task { @MainActor in await MemoryCleaner.freeUp() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// The Dock icon shows while any of our windows is open.
@MainActor
enum DockPolicy {
    private static var open = 0

    static func windowOpened() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func appeared() { open += 1; windowOpened() }

    static func windowClosed() {
        open = max(0, open - 1)
        if open == 0 { NSApp.setActivationPolicy(.accessory) }
    }
}


/// Buddy Round, the app's own display font, shipped in the asset catalog.
enum BuddyFont {
    static func register() {
        for name in ["BuddyRound", "BuddyRoundBold"] {
            guard let data = NSDataAsset(name: name)?.data,
                  let provider = CGDataProvider(data: data as CFData),
                  let font = CGFont(provider) else { continue }
            CTFontManagerRegisterGraphicsFont(font, nil)
        }
    }
}

extension Font {
    /// The app's text font: Apple's San Francisco.
    static func buddy(_ size: CGFloat) -> Font { .system(size: size) }
    /// Headings.
    static func buddyBold(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
}
