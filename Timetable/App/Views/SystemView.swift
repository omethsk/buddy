import AppKit
import SwiftUI

/// The System tab: live stats, what's using your Mac, and a junk cleaner.
struct SystemView: View {
    private let stats = StatsPulse.shared.stats
    private let memory = StatsPulse.shared.memory
    private let battery = StatsPulse.shared.battery
    @State private var cleaner = SystemCleaner()
    @State private var freeingRAM = false
    @State private var ramNote: String?
    @State private var confirmClean = false
    @State private var quitting: CPUWatcher.Hog?

    private let cols = [GridItem(.adaptive(minimum: 190), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                LazyVGrid(columns: cols, spacing: 14) {
                    gauge("CPU", stats.cpu, "\(Int(stats.cpu * 100))%", "\(stats.cores) cores", "cpu", .blue)
                    gauge("Memory", memory.reading.fraction, MemoryMonitor.gb(memory.reading.usedBytes),
                          "of \(MemoryMonitor.gb(memory.reading.totalBytes)) · \(memory.reading.pressure.label)", "memorychip",
                          memory.reading.pressure == .normal ? .green : memory.reading.pressure == .warning ? .orange : .red)
                    gauge("Disk", stats.disk.fraction, SystemStats.bytes(stats.disk.free) + " free",
                          "of \(SystemStats.bytes(stats.disk.total))", "internaldrive", stats.disk.fraction > 0.9 ? .red : .purple)
                    if battery.reading.hasBattery {
                        gauge("Battery", Double(battery.reading.percent) / 100, "\(battery.reading.percent)%", batteryDetail,
                              battery.reading.isCharging ? "battery.100percent.bolt" : "battery.75percent",
                              battery.reading.percent < 20 ? .red : .green)
                    }
                }

                HStack(spacing: 14) {
                    pill("arrow.down", "Download", SystemStats.speed(stats.downPerSec))
                    pill("arrow.up", "Upload", SystemStats.speed(stats.upPerSec))
                    pill("clock", "Up for", SystemStats.duration(stats.uptime))
                    pill("thermometer.medium", "Heat", heat)
                    Spacer(minLength: 0)
                    Button {
                        freeingRAM = true
                        Task {
                            let freed = await MemoryCleaner.freeUp()
                            ramNote = freed > 0 ? "Freed \(MemoryMonitor.gb(freed)) of RAM" : "RAM is already in good shape"
                            freeingRAM = false
                        }
                    } label: {
                        Label(freeingRAM ? "Freeing…" : "Free up RAM", systemImage: "wind")
                    }
                    .disabled(freeingRAM)
                }
                if let ramNote { Text(ramNote).font(.callout).foregroundStyle(.secondary) }

                CPUHistory(values: stats.cpuHistory)
                    .frame(height: 60)
                    .card()

                section("Using the most right now", "flame") {
                    VStack(spacing: 0) {
                        ForEach(stats.top) { h in
                            HStack {
                                Text(h.name).lineLimit(1)
                                if let p = h.parentName { Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                Spacer()
                                Text(String(format: "%.0f%% CPU", h.cpu)).monospacedDigit().frame(width: 80, alignment: .trailing)
                                Text(SystemStats.bytes(h.memBytes)).monospacedDigit().foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                Button("Quit") { quitting = h }.buttonStyle(.borderless).disabled(!h.mine)
                                    .help(h.mine ? "Force quit \(h.name)" : "This belongs to macOS")
                            }
                            .padding(.vertical, 5)
                            Divider()
                        }
                    }
                }

                section("Cleanup", "sparkles") {
                    VStack(alignment: .leading, spacing: 10) {
                        if cleaner.lastScan == nil && !cleaner.scanning {
                            Text("Scan to find junk files you can safely remove.").foregroundStyle(.secondary)
                        }
                        ForEach(SystemCleaner.Kind.allCases) { k in
                            HStack(alignment: .top, spacing: 10) {
                                Toggle("", isOn: Binding(get: { cleaner.selected.contains(k) },
                                                         set: { if $0 { cleaner.selected.insert(k) } else { cleaner.selected.remove(k) } }))
                                    .labelsHidden().toggleStyle(.checkbox)
                                Image(systemName: k.symbol).frame(width: 20).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(k.title).fontWeight(.medium)
                                    Text(k.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(cleaner.found[k].map { SystemStats.bytes($0.bytes) } ?? "—").monospacedDigit()
                            }
                        }
                        HStack {
                            Button(cleaner.scanning ? "Scanning…" : cleaner.lastScan == nil ? "Scan" : "Scan again") {
                                Task { await cleaner.scan() }
                            }
                            .disabled(cleaner.scanning || cleaner.cleaning)
                            if cleaner.scanning { ProgressView().controlSize(.small) }
                            Spacer()
                            if let m = cleaner.message { Text(m).font(.callout).foregroundStyle(.secondary) }
                            Button(cleaner.cleaning ? "Cleaning…" : "Clean \(SystemStats.bytes(cleaner.selectedBytes))") { confirmClean = true }
                                .buttonStyle(.borderedProminent)
                                .disabled(cleaner.lastScan == nil || cleaner.selectedBytes == 0 || cleaner.cleaning || cleaner.scanning)
                        }
                        .padding(.top, 4)
                    }
                }

                if !cleaner.bigFiles.isEmpty {
                    section("Big files in your home folder", "doc.badge.ellipsis") {
                        VStack(spacing: 0) {
                            ForEach(cleaner.bigFiles) { f in
                                HStack {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.url.path)).resizable().frame(width: 18, height: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(f.url.lastPathComponent).lineLimit(1)
                                        Text(f.url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(SystemStats.bytes(f.bytes)).monospacedDigit()
                                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }.buttonStyle(.borderless)
                                }
                                .padding(.vertical, 5)
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .onAppear { StatsPulse.shared.windowOpened() }
        .onDisappear { StatsPulse.shared.windowClosed() }
        .task { if cleaner.lastScan == nil { await cleaner.scan() } }
        .confirmationDialog("Clean \(SystemStats.bytes(cleaner.selectedBytes))?", isPresented: $confirmClean) {
            Button("Clean", role: .destructive) { Task { await cleaner.clean() } }
        } message: {
            Text(cleanWarning)
        }
        .confirmationDialog("Force quit \(quitting?.name ?? "")?", isPresented: Binding(get: { quitting != nil }, set: { if !$0 { quitting = nil } })) {
            Button("Force Quit", role: .destructive) { if let q = quitting { CPUWatcher.shared.forceQuit(q) }; quitting = nil }
        } message: { Text("Anything unsaved in it will be lost.") }
    }

    private var cleanWarning: String {
        let gone = cleaner.selected.filter(\.permanent).map(\.title).sorted()
        var s = gone.isEmpty ? "" : gone.joined(separator: ", ") + " will be deleted for good. Apps rebuild caches as needed."
        if cleaner.selected.contains(.installers) { s += (s.isEmpty ? "" : " ") + "Old installers go to the Trash." }
        return s
    }

    private var batteryDetail: String {
        let r = battery.reading
        if r.isCharging { return r.minutesRemaining.map { "Charging · full in \(SystemStats.duration(Double($0 * 60)))" } ?? "Charging" }
        if r.isPluggedIn { return "Plugged in" }
        return r.minutesRemaining.map { "\(SystemStats.duration(Double($0 * 60))) left" } ?? "On battery"
    }

    private var heat: String {
        switch stats.thermal { case .nominal: "Cool"; case .fair: "Warm"; case .serious: "Hot"; case .critical: "Very hot"; @unknown default: "—" }
    }

    // MARK: Pieces

    private func gauge(_ title: String, _ value: Double, _ big: String, _ small: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(tint.opacity(0.15), lineWidth: 7)
                Circle().trim(from: 0, to: max(0.001, min(1, value))).stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90)).animation(.easeOut(duration: 0.6), value: value)
                Image(systemName: symbol).foregroundStyle(tint)
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(big).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Text(small).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .card()
    }

    private func pill(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit().fontWeight(.medium)
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: Capsule())
    }

    private func section<C: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            content()
        }
        .card()
    }
}

private struct CPUHistory: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let pts = values.enumerated().map { i, v in
                CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(59, values.count - 1)), y: g.size.height * (1 - CGFloat(v)))
            }
            ZStack(alignment: .topLeading) {
                if pts.count > 1 {
                    Path { p in p.move(to: CGPoint(x: pts[0].x, y: g.size.height)); pts.forEach { p.addLine(to: $0) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height)) }
                        .fill(LinearGradient(colors: [.blue.opacity(0.35), .blue.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    Path { p in p.addLines(pts) }.stroke(.blue, lineWidth: 1.5)
                }
                Text("CPU, recent").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private extension View {
    func card() -> some View {
        padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
    }
}
