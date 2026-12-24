import SwiftUI

struct TodayPopover: View {
    @Environment(ScheduleStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            ForEach(store.todayAllDay) { b in
                Label(b.title, systemImage: "pin.fill")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(store.todayOccurrences) { o in
                            OccurrenceRow(occurrence: o, isCurrent: store.isCurrent(o), isPast: store.isPast(o), now: store.now)
                                .id(o.id)
                        }
                        if store.todayOccurrences.isEmpty {
                            Text("Nothing scheduled today").foregroundStyle(.secondary).padding()
                        }
                    }
                }
                .frame(maxHeight: 380)
                .onAppear { if let id = store.nowNext.primary?.id ?? store.nowNext.next?.id { proxy.scrollTo(id, anchor: .center) } }
            }
            Divider()
            HStack {
                Button("Open Timetable") {
                    AppContext.openWindow(menuTitle: "Open Buddy Window")
                }
                .keyboardShortcut("o")
                Button("Planner") {
                    AppContext.openWindow(menuTitle: "Open Planner")
                }
                .keyboardShortcut("p")
                Button(store.theme.desktopPlanner ? "Hide Desktop" : "Desktop") {
                    var t = store.theme; t.desktopPlanner.toggle(); store.updateTheme(t)
                }
                .help("Show the Planner full-screen on your desktop")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(12)
        .frame(width: 320)
    }

    @ViewBuilder private var header: some View {
        let nn = store.nowNext
        VStack(alignment: .leading, spacing: 4) {
            Text(store.now, format: .dateTime.weekday(.wide).day().month().hour().minute())
                .font(.buddy(12)).foregroundStyle(.secondary)
            if let cur = nn.primary {
                Text(cur.block.title).font(.buddy(15))
                ProgressView(value: store.now.timeIntervalSince(cur.start), total: cur.end.timeIntervalSince(cur.start))
                    .tint(cur.block.category.color)
                Text("\(TimeFormat.remaining(cur.end.timeIntervalSince(store.now))) left")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            } else {
                Text("Free time").font(.buddy(15))
            }
            if let next = nn.next {
                Text("Next: \(next.block.title) at \(TimeFormat.clock(next.block.start))")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
        }
    }
}

struct OccurrenceRow: View {
    let occurrence: Occurrence
    let isCurrent: Bool
    let isPast: Bool
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(occurrence.block.category.color).frame(width: 4)
            Text("\(TimeFormat.clock(occurrence.block.start))–\(TimeFormat.clock(occurrence.block.end))")
                .font(.buddy(12).monospacedDigit()).foregroundStyle(.secondary)
            Text(occurrence.block.title).lineLimit(1)
            Spacer()
            if isCurrent {
                Text(TimeFormat.remaining(occurrence.end.timeIntervalSince(now))).font(.buddyBold(12))
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(isCurrent ? occurrence.block.category.color.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .opacity(isPast ? 0.4 : 1)
    }
}
