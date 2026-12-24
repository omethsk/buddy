import AppKit
import Foundation
import Observation

/// CleanMyMac-style junk scan: finds space that's safe to reclaim, shows its size, and cleans only what you pick.
/// Caches, logs and developer junk are deleted (apps rebuild them). Old installers go to the Trash so you can undo.
@Observable @MainActor
final class SystemCleaner {
    enum Kind: String, CaseIterable, Identifiable {
        case caches, logs, xcode, installers, trash
        var id: String { rawValue }
        var title: String {
            switch self {
            case .caches: "App caches"
            case .logs: "Logs & crash reports"
            case .xcode: "Xcode build junk"
            case .installers: "Old installers"
            case .trash: "Trash"
            }
        }
        var detail: String {
            switch self {
            case .caches: "Temporary files apps rebuild on their own. Skips Apple, Spotify downloads and Wallspace wallpapers."
            case .logs: "Old log files and crash reports."
            case .xcode: "DerivedData, old simulator and device support files."
            case .installers: ".dmg and .pkg files in Downloads older than a week. Moved to the Trash."
            case .trash: "Empties the Trash for good."
            }
        }
        var symbol: String {
            switch self {
            case .caches: "shippingbox"
            case .logs: "doc.text.magnifyingglass"
            case .xcode: "hammer"
            case .installers: "arrow.down.app"
            case .trash: "trash"
            }
        }
        /// Deleted for good (true) or moved to the Trash (false).
        var permanent: Bool { self != .installers }
    }

    struct Found: Identifiable { let kind: Kind; var bytes: Double; var items: [URL]; var id: Kind { kind } }
    struct BigFile: Identifiable { let url: URL; let bytes: Double; var id: URL { url } }

    private(set) var found: [Kind: Found] = [:]
    private(set) var bigFiles: [BigFile] = []
    private(set) var scanning = false
    private(set) var cleaning = false
    private(set) var lastScan: Date?
    private(set) var message: String?
    var selected: Set<Kind> = [.caches, .logs, .xcode, .installers]

    var selectedBytes: Double { selected.compactMap { found[$0]?.bytes }.reduce(0, +) }
    var totalBytes: Double { found.values.map(\.bytes).reduce(0, +) }

    func scan() async {
        guard !scanning else { return }
        scanning = true; message = nil
        let results = await Task.detached(priority: .userInitiated) { Kind.allCases.map { Self.find($0) } }.value
        found = Dictionary(uniqueKeysWithValues: results.map { ($0.kind, $0) })
        bigFiles = await Task.detached(priority: .utility) { Self.largeFiles() }.value
        lastScan = Date(); scanning = false
    }

    func clean() async {
        guard !cleaning else { return }
        cleaning = true
        let picks = selected.compactMap { found[$0] }
        let (freed, failed) = await Task.detached(priority: .userInitiated) { () -> (Double, Int) in
            var freed = 0.0, failed = 0
            for f in picks {
                for url in f.items {
                    let size = Self.size(of: url)
                    do {
                        if f.kind.permanent { try FileManager.default.removeItem(at: url) }
                        else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                        freed += size
                    } catch { failed += 1 }
                }
            }
            return (freed, failed)
        }.value
        message = "Freed \(SystemStats.bytes(freed))." + (failed > 0 ? " \(failed) item\(failed == 1 ? " was" : "s were") in use or protected and got skipped." : "")
        cleaning = false
        await scan()
        if let m = message { message = m } // keep the result after the rescan
    }

    // MARK: Finding junk

    nonisolated private static let home = FileManager.default.homeDirectoryForCurrentUser
    nonisolated private static let keepInCaches = ["com.apple.", "wallspace", "com.spotify.client", "com.osk.", "CloudKit", "FamilyCircle", "Homebrew/downloads.lock"]

    nonisolated private static func find(_ kind: Kind) -> Found {
        let items: [URL]
        switch kind {
        case .caches:
            items = children(of: home.appendingPathComponent("Library/Caches")).filter { u in
                !keepInCaches.contains { u.lastPathComponent.lowercased().hasPrefix($0.lowercased()) || u.lastPathComponent.lowercased().contains("wallspace") }
            }
        case .logs:
            items = children(of: home.appendingPathComponent("Library/Logs")).filter { $0.lastPathComponent != "DiagnosticReports" }
                + children(of: home.appendingPathComponent("Library/Logs/DiagnosticReports"))
                    .filter { !$0.lastPathComponent.hasPrefix("WallspaceWallpaperExtension") } // the lock-screen watchdog reads these
        case .xcode:
            let dev = home.appendingPathComponent("Library/Developer")
            items = children(of: dev.appendingPathComponent("Xcode/DerivedData"))
                + children(of: dev.appendingPathComponent("Xcode/iOS DeviceSupport"))
                + children(of: dev.appendingPathComponent("CoreSimulator/Caches"))
        case .installers:
            let weekAgo = Date().addingTimeInterval(-7 * 86400)
            items = children(of: home.appendingPathComponent("Downloads")).filter {
                ["dmg", "pkg"].contains($0.pathExtension.lowercased())
                    && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()) < weekAgo
            }
        case .trash:
            items = children(of: home.appendingPathComponent(".Trash"))
        }
        let sized = items.map { ($0, size(of: $0)) }.filter { $0.1 > 0 }
        return Found(kind: kind, bytes: sized.map(\.1).reduce(0, +), items: sized.map(\.0))
    }

    nonisolated private static func children(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    nonisolated static func size(of url: URL) -> Double {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isDirectory != true { return Double(v.totalFileAllocatedSize ?? 0) }
        var total = 0.0
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) {
            for case let f as URL in e { total += Double((try? f.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Files over 500 MB in your home folder (shown only, never deleted automatically).
    nonisolated private static func largeFiles() -> [BigFile] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", home.path, "kMDItemFSSize > 524288000"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .map { URL(fileURLWithPath: String($0)) }
            .filter { !$0.path.contains("/Library/") && !$0.path.contains(".app/") }
            .map { BigFile(url: $0, bytes: size(of: $0)) }
            .sorted { $0.bytes > $1.bytes }
            .prefix(12).map { $0 }
    }
}
