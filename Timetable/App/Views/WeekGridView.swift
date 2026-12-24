import SwiftUI

/// Time grid with one column per weekday; range and row height come from the theme.
struct WeekGridView: View {
    let weekdays: [Int]
    @Environment(ScheduleStore.self) private var store
    @Environment(MainUIState.self) private var ui
    @State private var hovered: UUID?

    private var theme: Theme { store.theme }
    private var startMinute: Int { min(theme.gridStartMinute, theme.gridEndMinute - 60) }
    private var endMinute: Int { theme.gridEndMinute }
    private var hourHeight: CGFloat { CGFloat(theme.hourHeight) }
    private let gutter: CGFloat = 56

    private func y(_ minute: Int) -> CGFloat {
        CGFloat(minute - startMinute) / 60 * hourHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    GeometryReader { geo in
                        let colWidth = (geo.size.width - gutter) / CGFloat(weekdays.count)
                        ZStack(alignment: .topLeading) {
                            hourLines(width: geo.size.width)
                            ForEach(Array(weekdays.enumerated()), id: \.element) { idx, wd in
                                dayColumn(wd, width: colWidth)
                                    .offset(x: gutter + CGFloat(idx) * colWidth)
                            }
                            NowLine(animate: theme.animateNow)
                                .frame(width: nowLineWidth(colWidth))
                                .offset(x: nowLineX(colWidth), y: y(store.minuteOfDay) - 6)
                                .opacity(nowLineVisible ? 1 : 0)
                                .allowsHitTesting(false)
                            Color.clear.frame(width: 1, height: 1).offset(y: max(0, y(store.minuteOfDay) - 160)).id("now")
                        }
                    }
                    .frame(height: max(y(endMinute), 60) + 12)
                    .padding(.top, 8)
                }
                .onAppear { proxy.scrollTo("now", anchor: .top) }
            }
        }
    }

    private var nowLineVisible: Bool {
        (startMinute...endMinute).contains(store.minuteOfDay) && weekdays.contains(store.todayWeekday)
    }
    private func nowLineX(_ colWidth: CGFloat) -> CGFloat {
        weekdays.count == 1 ? gutter - 6 : gutter + CGFloat(weekdays.firstIndex(of: store.todayWeekday) ?? 0) * colWidth - 6
    }
    private func nowLineWidth(_ colWidth: CGFloat) -> CGFloat { colWidth + 8 }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter)
            ForEach(weekdays, id: \.self) { wd in
                let isToday = wd == store.todayWeekday
                VStack(spacing: 4) {
                    Text(weekdays.count == 1 ? Weekday.name(wd) : Weekday.shortName(wd))
                        .font(.buddyBold(14))
                        .textCase(.uppercase).tracking(0.6)
                        .foregroundStyle(isToday ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) {
                            if isToday { Rectangle().fill(Color.accentColor).frame(height: 2).offset(y: 3) }
                        }
                    ForEach(store.allDayBlocks(for: wd)) { b in
                        Text(b.title).font(.buddy(11).weight(.medium)).lineLimit(1)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(b.category.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                            .overlay(alignment: .leading) { Rectangle().fill(b.category.color).frame(width: 2) }
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .onTapGesture { ui.editing = b }
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { withAnimation(.spring) { ui.mode = .day; ui.dayViewWeekday = wd } }
            }
        }
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
    }

    private func hourLines(width: CGFloat) -> some View {
        let first = ((startMinute + 59) / 60) * 60
        return ForEach(Array(stride(from: first, through: endMinute, by: 60)), id: \.self) { m in
            HStack(spacing: 6) {
                Text(TimeFormat.clock(m)).font(.buddy(11).monospacedDigit().weight(.medium)).foregroundStyle(.tertiary)
                    .frame(width: gutter - 8, alignment: .trailing)
                Rectangle().fill(.quaternary).frame(height: 1)
            }
            .offset(y: y(m) - 6)
        }
    }

    private func dayColumn(_ wd: Int, width: CGFloat) -> some View {
        let lanes = store.lanes(for: wd)
        let overlaps = store.overlappingIDs
        let isToday = wd == store.todayWeekday
        let minuteNow = store.minuteOfDay
        let currentIDs = Set(store.nowNext.current.map(\.block.id))
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(isToday ? Color.accentColor.opacity(0.035) : Color.clear)
                .padding(.horizontal, 2)
                .frame(width: width, height: y(endMinute))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { ui.editing = store.newBlock(weekday: wd) }
            ForEach(store.blocks(for: wd).filter { $0.end > startMinute && $0.start < endMinute }) { b in
                let lane = lanes[b.id] ?? (0, 1)
                let w = (width - 6) / CGFloat(lane.count)
                let top = y(max(b.start, startMinute))
                let height = max(y(min(b.end, endMinute)) - top, 16)
                BlockTile(block: b,
                          style: theme.tileStyle,
                          isSelected: store.selectedBlockID == b.id,
                          isCurrent: isToday && currentIDs.contains(b.id),
                          glow: theme.glowCurrent,
                          isPast: theme.dimPast && isToday && b.end <= minuteNow,
                          hasOverlap: overlaps.contains(b.id),
                          isHovered: hovered == b.id,
                          height: height - 3)
                    .frame(width: w - 3, height: height - 3)
                    .offset(x: 3 + CGFloat(lane.lane) * w, y: top + 1.5)
                    .onHover { hovered = $0 ? b.id : (hovered == b.id ? nil : hovered) }
                    .onTapGesture(count: 2) { ui.editing = b }
                    .onTapGesture { withAnimation(.snappy) { store.selectedBlockID = b.id } }
                    .contextMenu {
                        Button("Edit…") { ui.editing = b }
                        Button("Duplicate") { store.duplicate(id: b.id) }
                        Menu("Category") {
                            ForEach(Category.allCases) { c in
                                Button { var nb = b; nb.category = c; store.upsert(nb) } label: { Label(c.displayName, systemImage: c.symbol) }
                            }
                        }
                        Divider()
                        Button("Delete", role: .destructive) { store.delete(id: b.id) }
                    }
            }
        }
        .frame(width: width, alignment: .topLeading)
    }
}

struct NowLine: View {
    let animate: Bool
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Circle().fill(.red.opacity(0.3)).frame(width: 8, height: 8)
                    .scaleEffect(animate && pulse ? 2.0 : 1).opacity(animate && pulse ? 0 : 1)
                    .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse)
                Circle().fill(.red).frame(width: 8, height: 8)
            }
            .frame(width: 12, height: 12)
            Rectangle().fill(.red).frame(height: 1.5)
        }
        .onAppear {
            guard animate else { return }
            pulse = true
        }
    }
}

struct BlockTile: View {
    let block: Block
    let style: Theme.TileStyle
    let isSelected: Bool
    let isCurrent: Bool
    let glow: Bool
    let isPast: Bool
    let hasOverlap: Bool
    let isHovered: Bool
    let height: CGFloat

    private var color: Color { block.category.color }
    private var compact: Bool { height < 36 }
    private var onColor: Bool { style == .gradient || style == .solid }
    private var minimal: Bool { style == .minimal }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: minimal ? 5 : 8, style: .continuous)
        HStack(alignment: .top, spacing: 5) {
            if height >= 28 && !minimal {
                Image(systemName: block.category.symbol).font(.buddyBold(12))
                    .frame(width: 14)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if hasOverlap { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PlannerStyle.warn) }
                    Text(block.title)
                        .font(minimal ? .caption.weight(.semibold) : .system(.caption, design: .default).weight(.bold))
                        .lineLimit(compact ? 1 : 3)
                }
                if !compact {
                    Text("\(TimeFormat.clock(block.start)) – \(TimeFormat.clock(block.end))")
                        .font(.buddy(11).monospacedDigit())
                        .foregroundStyle(minimal ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .opacity(minimal ? 1 : 0.8)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(minimal ? AnyShapeStyle(.primary) : onColor ? AnyShapeStyle(.white) : AnyShapeStyle(color.shifted(-0.3)))
        .padding(.leading, minimal ? 9 : 6).padding(.trailing, 6).padding(.vertical, compact ? 1 : 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { background(shape) }
        .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected || isCurrent || hasOverlap ? (minimal ? 1 : 2) : 0))
        .clipShape(shape)
        .shadow(color: minimal ? .clear : isCurrent && glow ? color.opacity(0.9) : .black.opacity(isHovered ? 0.25 : 0.1),
                radius: isCurrent && glow ? 12 : (isHovered ? 6 : 2), y: isCurrent ? 0 : 1)
        .brightness(minimal && isHovered ? 0.04 : 0)
        .scaleEffect(isHovered && !minimal ? 1.02 : 1)
        .saturation(isPast ? 0.4 : 1)
        .opacity(isPast ? 0.6 : 1)
        .animation(.snappy(duration: 0.18), value: isHovered)
        .help("\(block.title)\n\(TimeFormat.clock(block.start))–\(TimeFormat.clock(block.end)) · \(block.category.displayName)")
    }

    private var borderColor: Color {
        if isSelected { return .accentColor }
        if isCurrent { return minimal ? color : .white.opacity(0.9) }
        if hasOverlap { return PlannerStyle.warn }
        return .clear
    }

    @ViewBuilder private func background(_ shape: RoundedRectangle) -> some View {
        switch style {
        case .minimal:
            shape.fill(color.opacity(0.16))
                .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        case .gradient:
            shape.fill(LinearGradient(colors: [color.shifted(0.35), color, color.shifted(-0.25)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.08), .clear], startPoint: .top, endPoint: .center)
                }
        case .glass:
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(color.opacity(0.28)))
                .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 4) }
        case .solid:
            // A deeper shade of the colour with a soft top light: white text stays crisp and the block has depth.
            shape.fill(LinearGradient(colors: [color.shifted(-0.25), color.shifted(-0.45)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .top) { LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center) }
        case .outline:
            shape.fill(color.opacity(0.08))
                .overlay(shape.strokeBorder(color, lineWidth: 1.5))
        }
    }
}
