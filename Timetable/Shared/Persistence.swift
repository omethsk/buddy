import Foundation

enum AppGroup {
    static let identifier = "group.com.osk.timetable"

    static var isSandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }

    /// The real home folder, even inside a sandbox.
    static var realHome: URL? {
        guard let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home))
    }

    static var legacyContainer: URL? {
        realHome?.appendingPathComponent("Library/Containers/com.osk.timetable/Data/Library/Application Support/Timetable", isDirectory: true)
    }

    /// Once, after the app stops being sandboxed: copy its old settings (stored inside the sandbox
    /// container) into the normal preferences, without overwriting anything already set.
    static func migrateSandboxedDefaults() {
        let done = "migratedSandboxDefaults"
        guard !isSandboxed, NSClassFromString("XCTestCase") == nil, !UserDefaults.standard.bool(forKey: done),
              let plist = dataDirectory?.appendingPathComponent("defaults-export.plist"),
              let old = NSDictionary(contentsOf: plist) as? [String: Any] else { return }
        let ud = UserDefaults.standard
        for (k, v) in old where ud.object(forKey: k) == nil && !k.hasPrefix("NS") && !k.hasPrefix("Apple") {
            ud.set(v, forKey: k)
        }
        ud.set(true, forKey: done)
    }

    /// Where the app and widget keep their data: ~/Library/Application Support/Timetable.
    /// The widget (sandboxed) reaches it through a temporary-exception entitlement.
    static var dataDirectory: URL? {
        realHome?.appendingPathComponent("Library/Application Support/Timetable", isDirectory: true)
    }

    static var containerURL: URL {
        let fm = FileManager.default
        // Still sandboxed (old builds): its own Application Support, i.e. the original container.
        if isSandboxed && Bundle.main.bundleIdentifier == "com.osk.timetable" {
            let own = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Timetable", isDirectory: true)
            try? fm.createDirectory(at: own, withIntermediateDirectories: true)
            // One-off export run: copy the container's data out to the unsandboxed app's folder.
            if !migrated, NSClassFromString("XCTestCase") == nil, let dir = dataDirectory,
               !fm.fileExists(atPath: dir.appendingPathComponent("schedule.json").path),
               fm.fileExists(atPath: own.appendingPathComponent("schedule.json").path) {
                migrated = true
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for item in (try? fm.contentsOfDirectory(at: own, includingPropertiesForKeys: nil)) ?? [] {
                    try? fm.copyItem(at: item, to: dir.appendingPathComponent(item.lastPathComponent))
                }
            }
            // Settings kept in UserDefaults travel in a file the unsandboxed app imports once.
            if let dir = dataDirectory, fm.fileExists(atPath: dir.path),
               !fm.fileExists(atPath: dir.appendingPathComponent("defaults-export.plist").path),
               let all = UserDefaults.standard.persistentDomain(forName: "com.osk.timetable") {
                (all as NSDictionary).write(to: dir.appendingPathComponent("defaults-export.plist"), atomically: true)
            }
            return own
        }
        guard let dir = dataDirectory else { return fm.temporaryDirectory }
        if !isSandboxed { migrateLegacyDataOnce(to: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated(unsafe) private static var migrated = false

    /// The first time the unsandboxed app runs: copy everything from its old sandbox container
    /// (tasks, settings, Brain notes…) into the new folder. The original is left untouched as a backup.
    /// macOS may ask once to allow Timetable to access data from other apps.
    private static func migrateLegacyDataOnce(to dir: URL) {
        guard !migrated else { return }
        migrated = true
        guard NSClassFromString("XCTestCase") == nil, let legacy = legacyContainer else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("schedule.json").path) { return }
        guard let items = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil) else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for item in items {
            let target = dir.appendingPathComponent(item.lastPathComponent)
            if !fm.fileExists(atPath: target.path) { try? fm.copyItem(at: item, to: target) }
        }
    }
}

enum ScheduleCodec {
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func encode(_ schedule: Schedule) throws -> Data { try encoder().encode(schedule) }
    static func decode(_ data: Data) throws -> Schedule { try decoder().decode(Schedule.self, from: data) }
}

/// Reads and writes the schedule JSON file. Never crashes on bad data.
struct ScheduleRepository: Sendable {
    let fileURL: URL

    init(directory: URL = AppGroup.containerURL) {
        fileURL = directory.appendingPathComponent("schedule.json")
    }

    enum LoadResult: Equatable {
        case loaded
        case seeded
        case recoveredFromCorruption(backup: URL)
    }

    func load() -> (Schedule, LoadResult) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            let seed = SeedData.schedule()
            try? save(seed)
            return (seed, .seeded)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return (try ScheduleCodec.decode(data), .loaded)
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent("schedule.corrupt-\(stamp).json")
            try? fm.moveItem(at: fileURL, to: backup)
            let seed = SeedData.schedule()
            try? save(seed)
            return (seed, .recoveredFromCorruption(backup: backup))
        }
    }

    /// Read-only load for the widget: never writes.
    var modificationDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    func loadForReading() -> Schedule {
        guard let data = try? Data(contentsOf: fileURL), let s = try? ScheduleCodec.decode(data) else {
            return SeedData.schedule()
        }
        return s
    }

    func save(_ schedule: Schedule) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ScheduleCodec.encode(schedule).write(to: fileURL, options: .atomic)
    }
}
