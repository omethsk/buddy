import Foundation
import IOKit
import IOKit.ps
import AppKit
import UserNotifications

/// Keeps Buddy reachable from the phone with the lid closed: on the charger, the Mac stays awake but locks
/// the moment the lid shuts. On battery it sleeps normally. Uses `pmset disablesleep`, allowed without a
/// password by /etc/sudoers.d/buddy-sleep.
@MainActor
final class LidMode {
    static let shared = LidMode()
    private var timer: Timer?
    private var wasClosed = false
    private var sleepDisabled: Bool?
    /// The phone link is on: stay awake on the charger so the phone can reach Buddy.
    var active = false { didSet { refresh() } }
    /// Headphones are the sound output. Stays awake only while music is actually playing (see musicHold).
    var headphones = false { didSet { if headphones != oldValue { refresh() } } }
    private func refresh() { start() }

    private func start() {
        guard timer == nil else { return }
        wasClosed = Self.lidClosed
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Task { @MainActor in LidMode.shared.tick() } }
        timer?.tolerance = 1
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        setSleepDisabled(false)
    }

    /// Last moment sound was actually playing through the headphones.
    private var lastPlaying = Date.distantPast
    /// Why the music hold let go last time (so it's only announced once).
    private var lastReason = ""

    private func tick() {
        let closed = Self.lidClosed
        setSleepDisabled((active && Self.onCharger) || musicHold(closed: closed))
        if closed && !wasClosed { Self.lockScreen() }
        wasClosed = closed
    }

    /// Smart music hold: only while something is really playing through the headphones (plus a short grace
    /// so a pause or skip doesn't put the Mac to sleep), and never when that would hurt the Mac.
    /// Ready mode: after you've listened on headphones, closing the lid keeps the Mac awake (screen off, locked)
    /// for a few hours, so switching the headphones back on and pressing play just works. A sleeping Mac can't
    /// accept a headphone connection at all, so this is the only way that's instant.
    private let readyFor: TimeInterval = 4 * 3600
    private var lastMusic: Date {
        get { UserDefaults.standard.object(forKey: "lidLastMusic") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "lidLastMusic") }
    }

    private func musicHold(closed: Bool) -> Bool {
        let playing = headphones && Self.outputPlaying
        if playing { lastMusic = Date(); lastPlaying = Date() }
        let since = Date().timeIntervalSince(lastMusic)
        // Hold through the whole ready window, lid open or shut: lid sleep happens instantly, so the hold must
        // already be in place when the lid closes. (The screen still turns off and locks as normal.)
        let want = since < readyFor
        guard want else { lastReason = ""; return false }
        let battery = Self.batteryPercent, charger = Self.onCharger
        let thermal = ProcessInfo.processInfo.thermalState
        var reason = ""
        if !charger && battery < (playing ? 15 : 20) { reason = "battery" }
        else if thermal == .critical || (closed && thermal == .serious) { reason = "heat" }
        if !reason.isEmpty, reason != lastReason, closed {
            Notify.send(id: "lid-music", title: reason == "battery" ? "Letting the Mac sleep" : "Mac is getting hot",
                        body: reason == "battery" ? "Battery is at \(battery)%, so Buddy is letting the Mac sleep to save it." : "It's too warm to stay awake with the lid shut, so the Mac is going to sleep.")
        }
        lastReason = reason
        return reason.isEmpty
    }

    /// Is Spotify (or Apple Music) actually playing? Asks the app itself and never launches it.
    /// (Core Audio's "device running" flag stays on whenever a browser has a tab open, so it can't tell.)
    static var outputPlaying: Bool {
        let apps = [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")]
        for (id, name) in apps where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            var err: NSDictionary?
            let src = "tell application \"\(name)\" to return (player state as string)"
            if NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue == "playing" { return true }
        }
        return false
    }

    private func setSleepDisabled(_ on: Bool) {
        guard sleepDisabled != on else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil { p.waitUntilExit(); if p.terminationStatus == 0 { sleepDisabled = on } }
    }

    /// Call on quit so the Mac never stays sleepless without Buddy around.
    func shutdown() { setSleepDisabled(false) }

    static var lidClosed: Bool {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(s) }
        return (IORegistryEntryCreateCFProperty(s, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) ?? false
    }

    static var batteryPercent: Int {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return 100 }
        for src in list {
            if let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
               let c = d[kIOPSCurrentCapacityKey] as? Int, let m = d[kIOPSMaxCapacityKey] as? Int, m > 0 { return c * 100 / m }
        }
        return 100
    }

    static var onCharger: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) == kIOPMACPowerKey
    }

    static func lockScreen() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let f = dlsym(h, "SACLockScreenImmediate") else { return }
        typealias Fn = @convention(c) () -> Int32
        _ = unsafeBitCast(f, to: Fn.self)()
    }
}

