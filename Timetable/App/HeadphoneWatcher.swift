import AppKit
import CoreAudio

/// When headphones become the Mac's sound output (Bluetooth, USB, or plugged into the headphone jack),
/// opens Spotify so you can hit play.
@MainActor
final class HeadphoneWatcher {
    static let shared = HeadphoneWatcher()
    private var wasHeadphones = false
    private var watchedJack: AudioObjectID = 0
    private var lastOpened = Date.distantPast
    private var sync: Timer?

    func start() {
        wasHeadphones = Self.headphonesActive()   // already connected at launch: don't open anything
        LidMode.shared.headphones = wasHeadphones
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.changed() }
        }
        watchJack()
        // Core Audio can report nothing right at launch; keep lid mode in sync with what's really connected.
        sync = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in LidMode.shared.headphones = Self.headphonesActive() }
        }
        sync?.tolerance = 3
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            let now = Self.headphonesActive()
            LidMode.shared.headphones = now
            self?.wasHeadphones = now
        }
    }

    /// The built-in output switches between speakers and the headphone jack without changing device.
    private func watchJack() {
        let dev = Self.defaultOutput()
        guard dev != 0, dev != watchedJack, Self.transport(dev) == kAudioDeviceTransportTypeBuiltIn else { return }
        watchedJack = dev
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                              mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(dev, &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    private func changed() {
        watchJack()
        let now = Self.headphonesActive()
        LidMode.shared.headphones = now
        defer { wasHeadphones = now }
        guard now, !wasHeadphones, Date().timeIntervalSince(lastOpened) > 30 else { return }
        lastOpened = Date()
        openSpotify()
    }

    private func openSpotify() {
        let ws = NSWorkspace.shared
        guard let url = ws.urlForApplication(withBundleIdentifier: "com.spotify.client") else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        ws.openApplication(at: url, configuration: cfg) { _, _ in
            Task {
                // Online: carry on with whatever you were listening to. Offline: switch to your local songs.
                let online = await Self.online()
                let offlineURI = UserDefaults.standard.string(forKey: "offlinePlaylistURI") ?? ""
                await MainActor.run {
                    if !online, !offlineURI.isEmpty {
                        HeadphoneWatcher.playOffline(uri: offlineURI, tries: 20)
                    } else {
                        HeadphoneWatcher.play(tries: 20)
                    }
                }
            }
        }
    }

    /// Quick check that the internet (and Spotify) is reachable.
    nonisolated static func online() async -> Bool {
        var req = URLRequest(url: URL(string: "https://apresolve.spotify.com/")!, timeoutInterval: 4)
        req.httpMethod = "HEAD"
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse) != nil
    }

    /// Starts the offline playlist (your local files) once Spotify is ready.
    private static func playOffline(uri: String, tries: Int) {
        let safe = uri.replacingOccurrences(of: "\"", with: "")
        let src = """
        tell application "Spotify"
            play track "\(safe)"
            delay 1
            return (player state as string)
        end tell
        """
        var err: NSDictionary?
        let state = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue
        guard state != "playing", tries > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { playOffline(uri: uri, tries: tries - 1) }
    }

    /// Presses play once Spotify is ready (a fresh launch ignores it for a few seconds). Works with the lid closed too.
    private static func play(tries: Int) {
        let src = """
        tell application "Spotify"
            if player state is not playing then play
            return (player state as string)
        end tell
        """
        var err: NSDictionary?
        let state = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue
        guard state != "playing", tries > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { play(tries: tries - 1) }
    }

    // MARK: Core Audio

    private static func defaultOutput() -> AudioObjectID {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func transport(_ dev: AudioObjectID) -> UInt32 {
        var t: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &t)
        return t
    }

    private static func name(_ dev: AudioObjectID) -> String {
        var n: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &n) == noErr, let s = n?.takeRetainedValue() else { return "" }
        return s as String
    }

    static func headphonesActive() -> Bool {
        let dev = defaultOutput()
        guard dev != 0 else { return false }
        switch transport(dev) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB:
            // Skip things that are clearly not headphones (displays, TVs, speakers).
            let n = name(dev).lowercased()
            return !["display", "monitor", "tv", "speaker", "soundbar", "homepod"].contains { n.contains($0) }
        case kAudioDeviceTransportTypeBuiltIn:
            var src: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &src) == noErr else { return false }
            return src == 0x6864_706E   // 'hdpn'
        default:
            return false
        }
    }
}
