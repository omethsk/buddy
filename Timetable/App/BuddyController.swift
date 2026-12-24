import AppKit
import Carbon.HIToolbox
import CoreGraphics
import QuartzCore
import SwiftUI

extension Notification.Name {
    /// Asks the desktop Planner's Ask card to take keyboard focus.
    static let focusDesktopAsk = Notification.Name("focusDesktopAsk")
    /// Buddy just flew into the desktop Ask card: the card glows to catch it.
    static let buddyDocked = Notification.Name("buddyDocked")
}

/// The pop-up assistant. Press ⌘⇧A anywhere: on the desktop it focuses the Planner's Ask card,
/// over other windows it pops up a floating Buddy you can chat with and drag anywhere.
@MainActor
final class BuddyController {
    private let store: ScheduleStore
    private var popup: NSPanel?
    private var hideCount = 0
    private var hotKey: EventHotKeyRef?
    private var captureTaskKey: EventHotKeyRef?
    private var captureNoteKey: EventHotKeyRef?
    private var openObserver: NSObjectProtocol?
    private static let frameKey = "buddyPopupFrame"
    /// Where the desktop Planner's Ask card is on screen (reported by the card itself).
    static var desktopAskFrame: NSRect?
    /// Tucked into the desktop Ask card because you went to the desktop; pops back out when you leave it.
    private var docked = false
    fileprivate var animating = false
    private var watchTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    fileprivate static weak var shared: BuddyController?

    init(store: ScheduleStore) {
        self.store = store
        Self.shared = self
        registerHotKey()
        openObserver = NotificationCenter.default.addObserver(forName: .openBuddy, object: nil, queue: .main) { _ in
            Task { @MainActor in BuddyController.shared?.show() }
        }
    }

    fileprivate func hotKeyPressed(_ id: UInt32) {
        switch id {
        case 2: Task { await QuickCapture.capture(asTask: true, store: store) }
        case 3: Task { await QuickCapture.capture(asTask: false, store: store) }
        default:
            // Note what you were reading before the pop-up takes focus, so "dictate this" knows what "this" is.
            if popup?.isVisible != true {
                Task {
                    await ReadAloud.snapshot()
                    toggle()
                }
            } else { toggle() }
        }
    }

    /// Opens Buddy if it isn't already showing (used by notifications).
    func show() {
        if let popup, popup.isVisible { popup.makeKeyAndOrderFront(nil); return }
        toggle()
    }

    // MARK: Show / hide

    func toggle() {
        guard store.theme.assistantOn else { return }
        if let popup, popup.isVisible { hide(); return }
        if store.theme.desktopPlanner, Self.desktopIsShowing() {
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .focusDesktopAsk, object: nil)
            return
        }
        let p = popup ?? makePopup()
        popup = p
        p.setFrame(savedFrame(default: p.frame.size), display: false)
        p.alphaValue = 0
        // A non-activating panel takes typing without bringing Timetable's other windows forward.
        p.makeKeyAndOrderFront(nil)
        Motion.materialize(p, appearing: true)
        store.assistant.warmUp()
        startWatching()
    }

    func hide() {
        docked = false
        stopWatching()
        guard let p = popup else { return }
        hideCount += 1
        let ticket = hideCount
        Motion.materialize(p, appearing: false) { [weak self] in
            p.orderOut(nil)
            // Throw the closed pop-up away (it's rebuilt in a few ms next time) so its animations and views
            // stop costing CPU and memory while you're not using it.
            guard let self, self.hideCount == ticket, self.popup === p, !p.isVisible else { return }
            p.contentView = nil
            self.popup = nil
        }
        // Closing Buddy gives Gemma's memory back straight away (it reloads when you open Buddy again).
        let assistant = store.assistant
        Task { @MainActor in
            // If it's still answering, wait for that to finish first.
            while assistant.busy { try? await Task.sleep(for: .milliseconds(500)) }
            await assistant.unloadNow()
        }
    }

    /// True when no ordinary app window is really on screen, i.e. you're looking at the desktop.
    /// Windows pushed aside by "Show Desktop" (only a sliver left on screen) don't count.
    static func desktopIsShowing() -> Bool {
        // Stage Manager: clicking the wallpaper tucks every app into the side strip, but their windows still
        // report full-size bounds. There, the desktop is showing when Finder (the desktop itself, with no Finder
        // windows open) or Timetable's own desktop Planner is the front app.
        if stageManagerOn {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier == "com.apple.finder" && !hasVisibleWindow(ownerPID: front?.processIdentifier) { return true }
            if front?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
               let key = NSApp.keyWindow, key.level.rawValue < NSWindow.Level.normal.rawValue { return true }
            return false
        }
        return noAppWindowVisible()
    }

    static var stageManagerOn: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    private static func hasVisibleWindow(ownerPID: pid_t?) -> Bool {
        guard let pid = ownerPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0
                && ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1
                && ((w[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 120
        }
    }

    private static func noAppWindowVisible() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let screens = NSScreen.screens.map { s -> CGRect in
            // CG uses top-left origin; convert each screen to that space.
            let primary = NSScreen.screens.first?.frame.height ?? s.frame.height
            return CGRect(x: s.frame.minX, y: primary - s.frame.maxY, width: s.frame.width, height: s.frame.height)
        }
        return !list.contains { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  ((w[kCGWindowAlpha as String] as? Double) ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.height > 120, r.width > 120 else { return false }
            let visible = screens.reduce(0) { $0 + $1.intersection(r).width * $1.intersection(r).height }
            return visible > r.width * r.height * 0.2
        }
    }

    // MARK: Docking into the desktop Ask card

    private func startWatching() {
        guard watchTimer == nil else { return }
        watchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDesktop() }
        }
        // Switching apps (e.g. clicking the wallpaper, which brings Finder forward) reacts straight away.
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkDesktop() }
        }
    }

    private func stopWatching() {
        watchTimer?.invalidate(); watchTimer = nil
        if let o = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); activationObserver = nil }
    }

    private func checkDesktop() {
        guard let p = popup, !animating else { return }
        let onDesktop = store.theme.desktopPlanner && Self.desktopIsShowing()
        if !docked, p.isVisible, onDesktop { dock(p) }
        else if docked, !onDesktop { undock(p) }
        else if !docked, !p.isVisible { stopWatching() }
    }

    /// Buddy shrinks and flies into the Ask card, which glows as it lands. The chat carries on there.
    private func dock(_ p: NSPanel) {
        let target = Self.desktopAskFrame ?? NSRect(x: p.frame.midX - 40, y: 40, width: 80, height: 60)
        animating = true
        docked = true
        let ghost = Ghost(of: p)
        p.orderOut(nil)
        ghost.fly(to: target, fadeTo: 0, duration: 0.42) { [weak self] in
            self?.animating = false
            NotificationCenter.default.post(name: .buddyDocked, object: nil)
            NotificationCenter.default.post(name: .focusDesktopAsk, object: nil)
        }
    }

    /// The reverse: Buddy springs back out of the Ask card to where you left it.
    private func undock(_ p: NSPanel) {
        let from = Self.desktopAskFrame ?? NSRect(x: p.frame.midX - 40, y: 40, width: 80, height: 60)
        animating = true
        docked = false
        let end = savedFrame(default: p.frame.size)
        p.setFrame(end, display: true)
        let ghost = Ghost(of: p, startingAt: from, alpha: 0.2)
        ghost.fly(to: end, fadeTo: 1, duration: 0.4) { [weak self] in
            p.alphaValue = 1
            p.makeKeyAndOrderFront(nil)
            self?.animating = false
        }
    }

    private func makePopup() -> NSPanel {
        let size = NSSize(width: 380, height: 560)
        let p = BuddyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.isReleasedWhenClosed = false
        p.isExcludedFromWindowsMenu = true
        p.minSize = NSSize(width: 300, height: 380)
        p.maxSize = NSSize(width: 900, height: 1200)
        p.contentView = NSHostingView(rootView:
            BuddyPopupView(onClose: { [weak self] in self?.hide() })
                .environment(store).font(.buddy(14))
                .environment(\.colorScheme, .dark)
        )
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: p, queue: .main) { [weak p] _ in
                guard let p, p.isVisible, BuddyController.shared?.animating != true else { return }
                UserDefaults.standard.set(NSStringFromRect(p.frame), forKey: BuddyController.frameKey)
            }
        }
        return p
    }

    /// Where and how big you last left it, or bottom-right of the screen with the mouse.
    private func savedFrame(default size: NSSize) -> NSRect {
        if let s = UserDefaults.standard.string(forKey: Self.frameKey) {
            let f = NSRectFromString(s)
            if f.width >= 300, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(f.insetBy(dx: 60, dy: 60)) }) { return f }
        }
        let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        return NSRect(x: screen.maxX - size.width - 24, y: screen.minY + 24, width: size.width, height: size.height)
    }

    // MARK: Shortcuts

    /// ⌘⇧A, system-wide. Needs no permission.
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            Task { @MainActor in BuddyController.shared?.hotKeyPressed(which) }
            return noErr
        }, 1, &spec, nil, nil)
        let sig = OSType(0x42554459) // "BUDY"
        // ⌘⇧A: Buddy. ⌃⌥T: selection → task. ⌃⌥N: selection → note.
        RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(cmdKey | shiftKey), EventHotKeyID(signature: sig, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey), EventHotKeyID(signature: sig, id: 2), GetApplicationEventTarget(), 0, &captureTaskKey)
        RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), EventHotKeyID(signature: sig, id: 3), GetApplicationEventTarget(), 0, &captureNoteKey)
    }
}

/// Borderless panels can't take typing by default; the chat needs to.
private final class BuddyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The pop-up: Buddy on top, the chat below, on dark glass. Drag the background to move it.
private struct BuddyPopupView: View {
    var onClose: () -> Void
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        VStack(spacing: 6) {
            // The top strip (with Buddy) is the handle: drag it to move the panel.
            ZStack(alignment: .top) {
                WindowDragArea()
                VStack(spacing: 2) {
                    Capsule().fill(.white.opacity(0.25)).frame(width: 36, height: 4)
                    BuddyBot(scale: 1.25).allowsHitTesting(false)
                }
                .padding(.top, 2)
                .allowsHitTesting(false)
            }
            .frame(height: 86)
            .help("Drag to move")
            BuddyChatView(showsAvatar: false, onClose: onClose)
        }
        .padding(16)
        .overlay(alignment: .bottomTrailing) {
            ResizeGrip().frame(width: 22, height: 22).padding(4).help("Drag to resize")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)))
    }
}

/// The floating buddy: a little robot head whose eyes and glow show what it's doing.
struct BuddyBot: View {
    var scale: CGFloat = 1
    @Environment(ScheduleStore.self) private var store
    @State private var hovering = false
    @State private var blink = false
    @State private var bob = false

    var body: some View {
        let a = store.assistant
        let glow: Color = switch a.modelState {
        case .ready: Color(hex: "#C9D3DC")
        case .loading: Color(hex: "#C9A574")
        case .asleep, .unknown: Color(hex: "#8B93A5")
        }
        let asleep = a.modelState == .asleep || a.modelState == .unknown
        VStack(spacing: -2) {
            // Antenna
            VStack(spacing: 0) {
                Circle().fill(glow).frame(width: 7, height: 7).shadow(color: glow, radius: a.busy ? 6 : 3)
                Rectangle().fill(.white.opacity(0.5)).frame(width: 2, height: 6)
            }
            // Head
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: "#1A1C1F"), Color(hex: "#0B0C0E")], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(glow.opacity(hovering ? 0.9 : 0.5), lineWidth: 1.5))
                // Face screen
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.6))
                    .padding(5)
                HStack(spacing: 9) {
                    ForEach(0..<2, id: \.self) { _ in
                        Capsule().fill(glow)
                            .frame(width: 6, height: asleep ? 2 : (blink ? 1.5 : 9))
                            .shadow(color: glow, radius: 3)
                    }
                }
                .offset(y: -1)
                // Mouth: a smile when ready, flat when asleep, dots while thinking
                Group {
                    if a.busy {
                        HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Circle().fill(glow).frame(width: 2.5, height: 2.5) } }
                    } else {
                        Capsule().fill(glow.opacity(0.8)).frame(width: asleep ? 8 : 11, height: 2)
                    }
                }
                .offset(y: 9)
                if asleep {
                    Text("z").font(.buddy(9)).foregroundStyle(.white.opacity(0.7))
                        .offset(x: 17, y: -15)
                }
            }
            .frame(width: 42, height: 36)
            .shadow(color: glow.opacity(0.45), radius: hovering ? 10 : 6)
        }
        .offset(y: bob ? -1.5 : 1.5)
        .scaleEffect(hovering ? 1.1 : 1)
        .animation(Motion.ui, value: hovering)
        .animation(.easeInOut(duration: 0.12), value: blink)
        .scaleEffect(scale)
        .frame(width: 64 * scale, height: 64 * scale)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task {
            if !Motion.reduced { withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { bob = true } }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 2.5...5)))
                blink = true
                try? await Task.sleep(for: .milliseconds(130))
                blink = false
            }
        }
    }
}

/// Drag anywhere in this area to move the window.
private struct WindowDragArea: NSViewRepresentable {
    final class V: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

/// Corner grip: drag to resize, keeping the top-left corner where it is.
private struct ResizeGrip: NSViewRepresentable {
    final class V: NSView {
        private var start: (mouse: NSPoint, frame: NSRect)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.withAlphaComponent(0.35).setStroke()
            for i in 0..<3 {
                let o = CGFloat(i) * 5 + 5
                let path = NSBezierPath()
                path.move(to: NSPoint(x: bounds.maxX - o, y: bounds.minY + 3))
                path.line(to: NSPoint(x: bounds.maxX - 3, y: bounds.minY + o))
                path.lineWidth = 1.5
                path.stroke()
            }
        }
        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            start = (NSEvent.mouseLocation, w.frame)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let w = window, let start else { return }
            let now = NSEvent.mouseLocation
            let width = min(max(start.frame.width + now.x - start.mouse.x, w.minSize.width), w.maxSize.width)
            let height = min(max(start.frame.height - (now.y - start.mouse.y), w.minSize.height), w.maxSize.height)
            w.setFrame(NSRect(x: start.frame.minX, y: start.frame.maxY - height, width: width, height: height), display: true)
        }
        override func mouseUp(with event: NSEvent) { start = nil }
    }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

/// A picture of the Buddy panel, animated by Core Animation inside a full-screen, click-through overlay.
/// Moving a layer runs on the GPU at the display's refresh rate, unlike resizing a window frame by frame.
@MainActor
private final class Ghost {
    private let window: NSWindow
    private let layer = CALayer()
    private let screenOrigin: CGPoint

    init(of panel: NSPanel, startingAt start: NSRect? = nil, alpha: CGFloat = 1) {
        let view = panel.contentView!
        var image: CGImage?
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            image = rep.cgImage
        }
        let startRect = start ?? panel.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(startRect) } ?? NSScreen.main!
        screenOrigin = screen.frame.origin
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        host.wantsLayer = true
        window.contentView = host
        layer.contents = image
        layer.contentsGravity = .resize
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.frame = local(startRect)
        layer.opacity = Float(alpha)
        host.layer?.addSublayer(layer)
        window.orderFrontRegardless()
    }

    private func local(_ r: NSRect) -> CGRect { r.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y) }

    func fly(to target: NSRect, fadeTo alpha: CGFloat, duration: Double, completion: @escaping () -> Void) {
        let from = layer.frame
        // Reduce Motion: no flying across the screen, just a cross-fade where it is.
        let end = Motion.reduced ? from : local(target)
        CATransaction.begin()
        // Only the explicit animations below should run, not the layer's own implicit ones.
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [window] in
            window.orderOut(nil)
            completion()
        }
        // Springy for growing out, a smooth pull-in for docking.
        func anim(_ key: String, _ a: Any, _ b: Any) -> CAAnimation {
            if alpha > 0.5 {
                // Undocking isn't a flick, so barely any overshoot: damping ratio 0.9, response 0.4 s.
                return Motion.spring(key, from: a, to: b, damping: 0.9, response: 0.4)
            }
            let c = CABasicAnimation(keyPath: key)
            c.fromValue = a; c.toValue = b
            c.duration = duration
            c.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, -0.1, 0.2, 1)
            return c
        }
        let pos = anim("position", NSValue(point: CGPoint(x: from.midX, y: from.midY)), NSValue(point: CGPoint(x: end.midX, y: end.midY)))
        let size = anim("bounds.size", NSValue(size: from.size), NSValue(size: end.size))
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.opacity
        fade.toValue = Float(alpha)
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: alpha > 0.5 ? .easeOut : .easeIn)
        layer.position = CGPoint(x: end.midX, y: end.midY)
        layer.bounds.size = end.size
        layer.opacity = Float(alpha)
        layer.add(pos, forKey: "pos")
        layer.add(size, forKey: "size")
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}

/// Apple-style motion: springs described by damping ratio and response (WWDC "Designing Fluid Interfaces"),
/// surfaces that materialize rather than just fade, and gentler versions when Reduce Motion is on.
@MainActor
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The house spring: critically damped (no bounce), 0.35 s response.
    static var ui: Animation { reduced ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 1) }

    /// A Core Animation spring from Apple's two designer parameters.
    static func spring(_ key: String, from: Any, to: Any, damping: Double, response: Double) -> CASpringAnimation {
        let s = CASpringAnimation(keyPath: key)
        s.fromValue = from; s.toValue = to
        s.mass = 1
        s.stiffness = pow(2 * .pi / response, 2)
        s.damping = 4 * .pi * damping / response
        s.duration = s.settlingDuration
        return s
    }

    /// Opens or closes a panel as a material arriving: it scales up from 96 % while fading in, and leaves the
    /// same way it came. With Reduce Motion it only fades.
    static func materialize(_ p: NSWindow, appearing: Bool, completion: (() -> Void)? = nil) {
        p.contentView?.wantsLayer = true
        if !reduced, let layer = p.contentView?.layer {
            let b = layer.bounds
            let small = CATransform3DConcat(CATransform3DMakeScale(0.96, 0.96, 1),
                                            CATransform3DMakeTranslation(b.width * 0.02, b.height * 0.02, 0))
            let a: CAAnimation
            if appearing {
                a = spring("transform", from: NSValue(caTransform3D: small), to: NSValue(caTransform3D: CATransform3DIdentity), damping: 1, response: 0.3)
            } else {
                let c = CABasicAnimation(keyPath: "transform")
                c.fromValue = NSValue(caTransform3D: CATransform3DIdentity); c.toValue = NSValue(caTransform3D: small)
                c.duration = 0.16; c.timingFunction = CAMediaTimingFunction(name: .easeIn)
                c.fillMode = .forwards; c.isRemovedOnCompletion = false
                a = c
            }
            layer.add(a, forKey: "materialize")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = appearing ? 0.2 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: appearing ? .easeOut : .easeIn)
            p.animator().alphaValue = appearing ? 1 : 0
        }, completionHandler: {
            if !appearing { p.contentView?.layer?.removeAnimation(forKey: "materialize") }
            completion?()
        })
    }
}

/// Buttons that answer on mouse-down: a quick 96 % press, released with the house spring.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.08) : Motion.ui, value: configuration.isPressed)
    }
}
