import AppKit
import SwiftUI

/// Watches every process the way Activity Monitor's CPU tab does. When something stays above
/// `threshold` for `sustainFor` seconds, a small floating widget pops up with its details and a Force Quit button.
@MainActor
final class CPUWatcher: ObservableObject {
    static let shared = CPUWatcher()

    struct Hog: Identifiable, Equatable {
        let pid: Int32
        var name: String
        var path: String
        var user: String
        var cpu: Double
        var memBytes: Double
        var runningFor: String
        var parentName: String?
        var mine: Bool
        var id: Int32 { pid }
    }

    var threshold = 80.0          // % of one core, like Activity Monitor
    let sustainFor: TimeInterval = 20
    /// Listing every process is Buddy's costliest check, so do it less often on battery.
    private var interval: TimeInterval { PowerSaver.saving ? 10 : 4 }

    @Published private(set) var hogs: [Hog] = []
    private var highSince: [Int32: Date] = [:]
    private var lowTicks: [Int32: Int] = [:]   // a brief dip doesn't reset the clock
    private var ignored: Set<Int32> = []
    private var timer: Timer?
    private var panel: NSPanel?

    func start() {
        guard timer == nil else { return }
        schedule()
        NotificationCenter.default.addObserver(forName: .powerChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = interval * 0.2
    }

    private func tick() {
        Task.detached(priority: .utility) {
            let rows = Self.snapshot()
            await MainActor.run { self.apply(rows) }
        }
    }

    private func apply(_ rows: [Hog]) {
        let now = Date()
        let me = ProcessInfo.processInfo.processIdentifier
        let alive = Set(rows.map(\.pid))
        ignored.formIntersection(alive)
        var hot: [Hog] = []
        for r in rows where r.pid != me && r.pid > 1 && r.name != "kernel_task" {
            let shown = hogs.contains { $0.pid == r.pid }
            if r.cpu >= (shown ? threshold * 0.6 : threshold) || (highSince[r.pid] != nil && (lowTicks[r.pid] ?? 0) < 2 && r.cpu < threshold) {
                if r.cpu < threshold { lowTicks[r.pid, default: 0] += 1 } else { lowTicks[r.pid] = 0 }
                let since = highSince[r.pid] ?? now
                highSince[r.pid] = since
                if now.timeIntervalSince(since) >= sustainFor, !ignored.contains(r.pid) { hot.append(r) }
            } else {
                highSince[r.pid] = nil; lowTicks[r.pid] = nil
            }
        }
        highSince = highSince.filter { alive.contains($0.key) }
        hogs = hot.sorted { $0.cpu > $1.cpu }
        hogs.isEmpty ? hide() : show()
    }

    // MARK: Actions

    func forceQuit(_ h: Hog) {
        if let app = NSRunningApplication(processIdentifier: h.pid), app.forceTerminate() {
        } else {
            kill(h.pid, SIGKILL)
        }
        drop(h.pid)
    }

    func ignore(_ h: Hog) { ignored.insert(h.pid); drop(h.pid) }

    func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    private func drop(_ pid: Int32) {
        hogs.removeAll { $0.pid == pid }
        highSince[pid] = nil
        if hogs.isEmpty { hide() }
    }

    // MARK: Widget window

    private func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 160),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isMovableByWindowBackground = true
            // Lives on the desktop like a widget: under your windows, never over them.
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            p.hidesOnDeactivate = false
            p.standardWindowButton(.closeButton)?.isHidden = true
            p.standardWindowButton(.miniaturizeButton)?.isHidden = true
            p.standardWindowButton(.zoomButton)?.isHidden = true
            p.contentView = NSHostingView(rootView: CPUHogWidget(watcher: self))
            if let s = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: s.maxX - 360, y: s.maxY - 200))
            }
            panel = p
        }
        if let p = panel, let v = p.contentView {
            p.setContentSize(v.fittingSize)
            p.orderFrontRegardless()
        }
    }

    private func hide() { panel?.orderOut(nil) }

    // MARK: Reading processes (same numbers Activity Monitor shows)

    nonisolated static func snapshot() -> [Hog] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-Axo", "pid=,ppid=,pcpu=,rss=,etime=,user=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let me = NSUserName()
        var names: [Int32: String] = [:]
        var rows: [(Hog, Int32)] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard parts.count == 7, let pid = Int32(parts[0]), let ppid = Int32(parts[1]),
                  let cpu = Double(parts[2]), let rss = Double(parts[3]) else { continue }
            let path = String(parts[6])
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? (path as NSString).lastPathComponent
            names[pid] = name
            let user = String(parts[5])
            rows.append((Hog(pid: pid, name: name, path: path, user: user, cpu: cpu, memBytes: rss * 1024,
                             runningFor: pretty(String(parts[4])), parentName: nil, mine: user == me), ppid))
        }
        return rows.map { h, ppid in
            var h = h
            if ppid > 1, let p = names[ppid], p != h.name { h.parentName = p }
            return h
        }
    }

    /// "1-02:03:04" / "02:03:04" / "03:04" → "1d 2h", "2h 3m", "3m".
    nonisolated static func pretty(_ e: String) -> String {
        var days = 0, rest = e
        if let dash = e.firstIndex(of: "-") { days = Int(e[..<dash]) ?? 0; rest = String(e[e.index(after: dash)...]) }
        let n = rest.split(separator: ":").compactMap { Int($0) }
        let (h, m) = n.count == 3 ? (n[0], n[1]) : (0, n.first ?? 0)
        if days > 0 { return "\(days)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return m > 0 ? "\(m)m" : "under a minute"
    }
}

/// The floating widget: one row per process that's hogging the CPU.
struct CPUHogWidget: View {
    @ObservedObject var watcher: CPUWatcher

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "flame.fill").foregroundStyle(.orange)
                Text("High CPU").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Activity Monitor") { watcher.openActivityMonitor() }
                    .buttonStyle(.link).font(.system(size: 11))
            }
            ForEach(watcher.hogs) { h in row(h) }
        }
        .padding(16)
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ h: CPUWatcher.Hog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                icon(h).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text("\(Int(h.cpu))% CPU · \(mem(h.memBytes)) · running \(h.runningFor)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("PID \(h.pid) · \(h.user)\(h.parentName.map { " · from \($0)" } ?? "")")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Text(h.path).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        .help(h.path)
                }
            }
            HStack {
                Button("Ignore") { watcher.ignore(h) }
                Spacer()
                Button("Force Quit") { watcher.forceQuit(h) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!h.mine)
                    .help(h.mine ? "Kill this process now. Unsaved work in it is lost." : "This is a system process; macOS won't let Buddy quit it.")
            }
        }
    }

    private func icon(_ h: CPUWatcher.Hog) -> Image {
        if let i = NSRunningApplication(processIdentifier: h.pid)?.icon { return Image(nsImage: i) }
        return Image(nsImage: NSWorkspace.shared.icon(forFile: h.path))
    }

    private func mem(_ b: Double) -> String {
        b >= 1_073_741_824 ? String(format: "%.1f GB", b / 1_073_741_824) : "\(Int(b / 1_048_576)) MB"
    }
}
