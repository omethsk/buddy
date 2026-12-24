import SwiftUI
import WidgetKit

struct MemoryEntry: TimelineEntry { let date: Date; let ram: RAMSnapshot.Value; let freed: (bytes: Double, at: Date)? }

struct MemoryProvider: TimelineProvider {
    private func entry() -> MemoryEntry { MemoryEntry(date: Date(), ram: RAMSnapshot.now(), freed: RAMSnapshot.lastFreed) }
    func placeholder(in context: Context) -> MemoryEntry { entry() }
    func getSnapshot(in context: Context, completion: @escaping (MemoryEntry) -> Void) { completion(entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MemoryEntry>) -> Void) {
        // macOS caps widget refreshes anyway; every 15 minutes keeps it cheap.
        completion(Timeline(entries: [entry()], policy: .after(Date().addingTimeInterval(900))))
    }
}

struct MemoryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MemoryWidget", provider: MemoryProvider()) { e in
            MemoryWidgetView(entry: e).containerBackground(Color(hex: "#08090B"), for: .widget)
        }
        .configurationDisplayName("Memory")
        .description("How much RAM is in use, with a button to free some up.")
        .supportedFamilies([.systemSmall])
    }
}

struct MemoryWidgetView: View {
    let entry: MemoryEntry
    private let ice = Color(hex: "#BFE6F7")

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Memory").font(.buddyBold(13)).opacity(0.6)
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(.white.opacity(0.1), lineWidth: 6)
                    Circle().trim(from: 0, to: entry.ram.fraction).stroke(ice, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                    Text("\(Int((entry.ram.fraction * 100).rounded()))%").font(.buddyBold(13).monospacedDigit())
                }
                .frame(width: 50, height: 50)
                VStack(alignment: .leading, spacing: 1) {
                    Text(RAMSnapshot.gb(entry.ram.used)).font(.buddyBold(18).monospacedDigit())
                    Text("of \(RAMSnapshot.gb(entry.ram.total))").font(.buddy(11)).opacity(0.6)
                }
            }
            Spacer(minLength: 0)
            Link(destination: RAMSnapshot.freeURL) {
                Text("Free up RAM").font(.buddyBold(13)).foregroundStyle(Color(hex: "#08090B"))
                    .frame(maxWidth: .infinity).padding(.vertical, 7).background(ice, in: Capsule())
            }
            if let f = entry.freed, Date().timeIntervalSince(f.at) < 3600 {
                Text("Freed \(RAMSnapshot.gb(f.bytes))").font(.buddy(10)).opacity(0.6).frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(.white)
    }
}
