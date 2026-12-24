import AppKit
import IOKit.ps
import SwiftUI

/// Shows the Planner full-screen on the desktop, above the wallpaper and below every window.
@MainActor
final class DesktopPlannerController {
    private let store: ScheduleStore
    private var windows: [NSWindow] = []
    /// The screen frame and menu bar height the current windows were built for.
    private var builtFor: (NSRect, CGFloat)?
    private var screenObserver: NSObjectProtocol?
    private var focusObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?
    private var powerTimer: Timer?
    private var healTimer: Timer?
    private var wakeObservers: [NSObjectProtocol] = []
    private var host: NSView?
    /// Where each window must sit; macOS sometimes shoves them (e.g. when the menu bar setting changes).
    private var frames: [ObjectIdentifier: NSRect] = [:]

    init(store: ScheduleStore) {
        self.store = store
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
        watch()
        // Check once a minute whether the Mac is on battery; go solid there to save compositing work.
        powerTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.applyPower() }
        }
        powerTimer?.tolerance = 20
        // Self-heal: after sleep, Space switches or login, macOS sometimes drops the desktop window
        // (or never tells it it's visible again), leaving a bare desktop.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            wakeObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.heal() }
            })
        }
        healTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.heal() }
        }
        healTimer?.tolerance = 2
        focusObserver = NotificationCenter.default.addObserver(forName: .focusDesktopAsk, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.windows.first?.makeKey() }
        }
    }

    private func watch() {
        withObservationTracking {
            _ = store.theme.desktopPlanner
        } onChange: { [weak self] in
            Task { @MainActor in self?.rebuild(); self?.watch() }
        }
        rebuild()
    }

    /// Puts the planner back if it went missing or blank.
    private func heal() {
        guard store.theme.desktopPlanner else { return }
        guard let w = windows.first, (NSScreen.main ?? NSScreen.screens.first) != nil else { builtFor = nil; rebuild(); return }
        if !w.isVisible || w.windowNumber <= 0 {
            builtFor = nil; rebuild(); return
        }
        if w.occlusionState.contains(.visible), host?.isHidden == true { host?.isHidden = false }
        StatsPulse.shared.desktopVisible = w.occlusionState.contains(.visible)
        for win in windows {
            if !win.isVisible { win.orderBack(nil) }
            if let f = frames[ObjectIdentifier(win)], win.frame != f { win.setFrame(f, display: true) }
        }
    }

    private static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }

    /// On battery or in Low Power Mode the planner is fully opaque, so WindowServer
    /// doesn't blend it with a moving wallpaper on every frame.
    private func applyPower() {
        // Always see-through: the wallpaper must stay visible, even on battery / Low Power Mode.
        let colour = NSColor(PlannerStyle.obsidian.opacity(0.86))
        for w in windows {
            w.isOpaque = false
            w.backgroundColor = colour
        }
    }

    private func tearDown() {
        if let o = occlusionObserver { NotificationCenter.default.removeObserver(o); occlusionObserver = nil }
        host = nil
        StatsPulse.shared.desktopVisible = false
        // Close for real: hiding them left every old copy (and its timers) alive.
        for w in windows {
            w.orderOut(nil)
            w.contentView = nil
            w.close()
        }
        windows = []
        builtFor = nil
    }

    private func rebuild() {
        guard store.theme.desktopPlanner, let screen = NSScreen.main ?? NSScreen.screens.first else { tearDown(); return }

        // Leave the top strip to the menu bar (even when it auto-hides), so moving the
        // mouse up still reveals it. A click-through black strip fills that area instead.
        let barHeight = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        // Screen notifications fire often (menu bar showing/hiding, wake); only rebuild when the size really changed.
        if let b = builtFor, b.0 == screen.frame, abs(b.1 - barHeight) < 1, !windows.isEmpty { return }
        tearDown()
        builtFor = (screen.frame, barHeight)
        var plannerFrame = screen.frame
        plannerFrame.size.height -= barHeight
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

        let strip = PinnedWindow(contentRect: NSRect(x: screen.frame.minX, y: plannerFrame.maxY, width: screen.frame.width, height: barHeight),
                             styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        strip.level = level
        strip.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone, .transient]
        strip.isExcludedFromWindowsMenu = true
        strip.ignoresMouseEvents = true
        strip.isOpaque = false
        strip.backgroundColor = NSColor(PlannerStyle.obsidian.opacity(0.86))
        strip.hasShadow = false
        strip.isReleasedWhenClosed = false
        strip.orderBack(nil)

        let window = DesktopWindow(contentRect: plannerFrame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        // Above Finder's desktop-icon layer (which would otherwise swallow clicks), below normal windows.
        window.level = level
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone, .transient]
        window.isExcludedFromWindowsMenu = true
        window.isOpaque = false
        window.backgroundColor = NSColor(PlannerStyle.obsidian.opacity(0.86))
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView:
            PlannerWindow(onDesktop: true)
                .environment(store).font(.buddy(14))
                .environment(\.colorScheme, .dark)
        )
        // The window's size is fixed to the screen, so don't re-measure the whole planner after every update.
        host.sizingOptions = []
        window.contentView = host
        // Never let the content push the window past the screen edge.
        window.contentMinSize = plannerFrame.size
        window.contentMaxSize = plannerFrame.size
        window.setFrame(plannerFrame, display: true)
        window.orderBack(nil)
        windows = [window, strip]
        frames = [ObjectIdentifier(window): window.frame, ObjectIdentifier(strip): strip.frame]
        self.host = host
        applyPower()
        StatsPulse.shared.desktopVisible = true
        // Stop drawing while the planner is fully covered (fullscreen video, maximised windows).
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
            Task { @MainActor in
                guard let window else { return }
                let visible = window.occlusionState.contains(.visible)
                self?.host?.isHidden = !visible
                StatsPulse.shared.desktopVisible = visible
            }
        }
    }
}

/// Borderless windows can't take keyboard focus by default; this one needs to for "Add a task".
private final class DesktopWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A window macOS isn't allowed to nudge out of the menu bar area.
private final class PinnedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
