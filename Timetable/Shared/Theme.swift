import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// User-customisable look, shared with the widget via the App Group container.
struct Theme: Codable, Equatable, Sendable {
    enum TileStyle: String, Codable, CaseIterable, Identifiable, Sendable {
        case minimal, gradient, glass, solid, outline
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum Backdrop: String, Codable, CaseIterable, Identifiable, Sendable {
        case aurora, sunset, ocean, mono, none
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var colors: [Color] {
            switch self {
            case .aurora: return [Color(hex: "#2C3E57"), Color(hex: "#3F6B6B"), Color(hex: "#4A4366")]
            case .sunset: return [Color(hex: "#5E3A3A"), Color(hex: "#7A5A3A"), Color(hex: "#4F3A55")]
            case .ocean:  return [Color(hex: "#1F3A4D"), Color(hex: "#3F6F86"), Color(hex: "#1B2A40")]
            case .mono:   return [Color.gray, Color.gray.opacity(0.6), Color.gray.opacity(0.3)]
            case .none:   return [Color.clear]
            }
        }
    }

    var categoryColors: [String: String] = [:]
    var categorySymbols: [String: String] = [:]
    var categoryNames: [String: String] = [:]
    var tileStyle: TileStyle = .minimal
    var backdrop: Backdrop = .none
    var glowCurrent = false
    var animateNow = false
    var dimPast = true
    var use12Hour = false
    var hourHeight: Double = 56
    var gridStartMinute = 4 * 60 + 30
    var gridEndMinute = 23 * 60 + 30
    var defaultAlertMinutes = 5
    var taskSummaryOn = true
    var desktopPlanner = false
    var screenTimeOn = true
    var screenLimitMinutes = 6 * 60
    var breakMinutes = 60
    var weeklySummaryOn = true
    var wakeCheckInOn = true
    /// Minimum time away (minutes) before a wake counts as "coming back".
    var wakeAwayMinutes = 20
    var assistantOn = true
    var assistantServer = "http://localhost:1234"
    /// Empty = use the first chat model LM Studio has loaded.
    var assistantModel = ""
    var assistantLearns = true
    /// Once a day, look over what was done on the Mac and learn from it (local model only).
    var macStudyOn = true
    /// Minute of the day to do it (default 9:30 pm).
    var macStudyMinute = 21 * 60 + 30
    /// Unload the model from memory after this many idle minutes (0 = never).
    var assistantIdleUnloadMinutes = 10
    /// Floating orb on screen that opens the assistant anywhere (also ⌥Space).
    var buddyOrbOn = true
    /// Claude projects Buddy can send work to, by their sidebar names.
    var claudeProjects = "MATHS, MUSIC"
    var claudeModel = "Opus 5.5"
    /// "Low", "Medium", "High", or "" to leave Claude's setting alone.
    var claudeEffort = "Low"
    var morningBriefingOn = true
    /// First time the Mac is opened each day: a spoken rundown (weather, classes, tasks, messages).
    var morningStartupOn = true
    /// …and open the apps used most the day before.
    var startupOpenApps = true
    var wrapUpOn = true
    /// Minute of the day for the evening wrap-up (21:00).
    var wrapUpMinute = 21 * 60
    /// Nudge an hour after a task's time if it's still unticked.
    var nudgesOn = true
    var weatherCity = ""
    var taskSummaryMinute = 7 * 60
    var taskNudgeOn = true
    var taskNudgeMinute = 21 * 60
    var menuBarShowsIcon = true
    var menuBarShowsCountdown = true

    init() {}

    init(from decoder: Decoder) throws {
        // Every key is optional so new settings never break an old file.
        let d = Theme()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        categoryColors = try c.decodeIfPresent([String: String].self, forKey: .categoryColors) ?? d.categoryColors
        categorySymbols = try c.decodeIfPresent([String: String].self, forKey: .categorySymbols) ?? d.categorySymbols
        categoryNames = try c.decodeIfPresent([String: String].self, forKey: .categoryNames) ?? d.categoryNames
        tileStyle = try c.decodeIfPresent(TileStyle.self, forKey: .tileStyle) ?? d.tileStyle
        backdrop = try c.decodeIfPresent(Backdrop.self, forKey: .backdrop) ?? d.backdrop
        glowCurrent = try c.decodeIfPresent(Bool.self, forKey: .glowCurrent) ?? d.glowCurrent
        animateNow = try c.decodeIfPresent(Bool.self, forKey: .animateNow) ?? d.animateNow
        dimPast = try c.decodeIfPresent(Bool.self, forKey: .dimPast) ?? d.dimPast
        use12Hour = try c.decodeIfPresent(Bool.self, forKey: .use12Hour) ?? d.use12Hour
        hourHeight = try c.decodeIfPresent(Double.self, forKey: .hourHeight) ?? d.hourHeight
        gridStartMinute = try c.decodeIfPresent(Int.self, forKey: .gridStartMinute) ?? d.gridStartMinute
        gridEndMinute = try c.decodeIfPresent(Int.self, forKey: .gridEndMinute) ?? d.gridEndMinute
        defaultAlertMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultAlertMinutes) ?? d.defaultAlertMinutes
        taskSummaryOn = try c.decodeIfPresent(Bool.self, forKey: .taskSummaryOn) ?? d.taskSummaryOn
        desktopPlanner = try c.decodeIfPresent(Bool.self, forKey: .desktopPlanner) ?? d.desktopPlanner
        screenTimeOn = try c.decodeIfPresent(Bool.self, forKey: .screenTimeOn) ?? d.screenTimeOn
        screenLimitMinutes = try c.decodeIfPresent(Int.self, forKey: .screenLimitMinutes) ?? d.screenLimitMinutes
        breakMinutes = try c.decodeIfPresent(Int.self, forKey: .breakMinutes) ?? d.breakMinutes
        weeklySummaryOn = try c.decodeIfPresent(Bool.self, forKey: .weeklySummaryOn) ?? d.weeklySummaryOn
        assistantOn = try c.decodeIfPresent(Bool.self, forKey: .assistantOn) ?? d.assistantOn
        wakeCheckInOn = try c.decodeIfPresent(Bool.self, forKey: .wakeCheckInOn) ?? d.wakeCheckInOn
        wakeAwayMinutes = try c.decodeIfPresent(Int.self, forKey: .wakeAwayMinutes) ?? d.wakeAwayMinutes
        assistantServer = try c.decodeIfPresent(String.self, forKey: .assistantServer) ?? d.assistantServer
        assistantModel = try c.decodeIfPresent(String.self, forKey: .assistantModel) ?? d.assistantModel
        assistantLearns = try c.decodeIfPresent(Bool.self, forKey: .assistantLearns) ?? d.assistantLearns
        macStudyOn = try c.decodeIfPresent(Bool.self, forKey: .macStudyOn) ?? d.macStudyOn
        macStudyMinute = try c.decodeIfPresent(Int.self, forKey: .macStudyMinute) ?? d.macStudyMinute
        assistantIdleUnloadMinutes = try c.decodeIfPresent(Int.self, forKey: .assistantIdleUnloadMinutes) ?? d.assistantIdleUnloadMinutes
        buddyOrbOn = try c.decodeIfPresent(Bool.self, forKey: .buddyOrbOn) ?? d.buddyOrbOn
        claudeProjects = try c.decodeIfPresent(String.self, forKey: .claudeProjects) ?? d.claudeProjects
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        claudeEffort = try c.decodeIfPresent(String.self, forKey: .claudeEffort) ?? d.claudeEffort
        morningBriefingOn = try c.decodeIfPresent(Bool.self, forKey: .morningBriefingOn) ?? d.morningBriefingOn
        morningStartupOn = try c.decodeIfPresent(Bool.self, forKey: .morningStartupOn) ?? d.morningStartupOn
        startupOpenApps = try c.decodeIfPresent(Bool.self, forKey: .startupOpenApps) ?? d.startupOpenApps
        wrapUpOn = try c.decodeIfPresent(Bool.self, forKey: .wrapUpOn) ?? d.wrapUpOn
        wrapUpMinute = try c.decodeIfPresent(Int.self, forKey: .wrapUpMinute) ?? d.wrapUpMinute
        nudgesOn = try c.decodeIfPresent(Bool.self, forKey: .nudgesOn) ?? d.nudgesOn
        weatherCity = try c.decodeIfPresent(String.self, forKey: .weatherCity) ?? d.weatherCity
        assistantIdleUnloadMinutes = try c.decodeIfPresent(Int.self, forKey: .assistantIdleUnloadMinutes) ?? d.assistantIdleUnloadMinutes
        desktopPlanner = try c.decodeIfPresent(Bool.self, forKey: .desktopPlanner) ?? d.desktopPlanner
        screenTimeOn = try c.decodeIfPresent(Bool.self, forKey: .screenTimeOn) ?? d.screenTimeOn
        screenLimitMinutes = try c.decodeIfPresent(Int.self, forKey: .screenLimitMinutes) ?? d.screenLimitMinutes
        breakMinutes = try c.decodeIfPresent(Int.self, forKey: .breakMinutes) ?? d.breakMinutes
        weeklySummaryOn = try c.decodeIfPresent(Bool.self, forKey: .weeklySummaryOn) ?? d.weeklySummaryOn
        taskSummaryMinute = try c.decodeIfPresent(Int.self, forKey: .taskSummaryMinute) ?? d.taskSummaryMinute
        taskNudgeOn = try c.decodeIfPresent(Bool.self, forKey: .taskNudgeOn) ?? d.taskNudgeOn
        taskNudgeMinute = try c.decodeIfPresent(Int.self, forKey: .taskNudgeMinute) ?? d.taskNudgeMinute
        menuBarShowsIcon = try c.decodeIfPresent(Bool.self, forKey: .menuBarShowsIcon) ?? d.menuBarShowsIcon
        menuBarShowsCountdown = try c.decodeIfPresent(Bool.self, forKey: .menuBarShowsCountdown) ?? d.menuBarShowsCountdown
    }

    func color(for c: Category) -> Color { categoryColors[c.rawValue].map { Color(hex: $0) } ?? c.defaultColor }
    func symbol(for c: Category) -> String { categorySymbols[c.rawValue] ?? c.defaultSymbol }
    func name(for c: Category) -> String {
        let n = categoryNames[c.rawValue]?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? c.defaultName : n
    }

    // MARK: Process-wide current theme (read by Category.color etc.)

    nonisolated(unsafe) static var current = Theme()

    static var fileURL: URL { AppGroup.containerURL.appendingPathComponent("theme.json") }

    static func load() -> Theme {
        guard let data = try? Data(contentsOf: fileURL), let t = try? JSONDecoder().decode(Theme.self, from: data) else { return Theme() }
        return t
    }

    func save() throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: Self.fileURL, options: .atomic)
    }

    static let symbolChoices = [
        "building.columns", "graduationcap", "person.3", "book", "book.closed", "pencil", "brain.head.profile",
        "dumbbell", "figure.run", "figure.strengthtraining.traditional", "figure.yoga", "sportscourt",
        "cup.and.saucer", "fork.knife", "moon.zzz", "bed.double", "sun.max", "hammer", "laptopcomputer",
        "briefcase", "music.note", "guitars", "paintpalette", "gamecontroller", "car", "bus", "star", "heart", "flame", "leaf",
    ]
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count == 8 {
            self.init(.sRGB, red: Double((v >> 24) & 0xFF) / 255, green: Double((v >> 16) & 0xFF) / 255,
                      blue: Double((v >> 8) & 0xFF) / 255, opacity: Double(v & 0xFF) / 255)
        } else {
            self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        }
    }

    #if canImport(AppKit)
    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#888888" }
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
    #endif

    /// A lighter/darker companion for gradients.
    func shifted(_ amount: Double) -> Color {
        #if canImport(AppKit)
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return self }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h) + amount * 0.08, saturation: Double(s), brightness: min(1, max(0, Double(b) + amount * 0.25)), opacity: Double(a))
        #else
        return self
        #endif
    }
}
