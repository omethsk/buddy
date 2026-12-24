import SwiftUI

/// The assistant's chat, used both in the desktop Planner's Ask card (compact) and in the floating buddy panel.
struct BuddyChatView: View {
    var compact = false
    /// The pop-up shows the big animated Buddy above the chat, so the header skips its small avatar.
    var showsAvatar = true
    /// Called when the panel should close (Esc); nil in the desktop card.
    var onClose: (() -> Void)? = nil
    @Environment(ScheduleStore.self) private var store
    @State private var text = ""
    @FocusState private var focused: Bool

    private static let suggestions = ["What's left today?", "Plan my study for this week", "Get to know me", "How's my week going?"]

    var body: some View {
        let a = store.assistant
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            header(a)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: compact ? 6 : 10) {
                        if a.turns.isEmpty { empty(a) }
                        ForEach(compact ? Array(a.turns.suffix(6)) : a.turns) { t in bubble(t) }
                        if a.busy {
                            HStack(spacing: 8) {
                                TypingDots()
                                if let st = a.status { Text(st).font(.buddy(12)).foregroundStyle(.secondary) }
                            }
                            .padding(.leading, 4)
                        }
                        if !a.lastLearned.isEmpty {
                            Label("Remembered: " + a.lastLearned.joined(separator: "; "), systemImage: "brain")
                                .font(.buddy(11)).foregroundStyle(Color(hex: "#9AA4AE")).lineLimit(2)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
                .onChange(of: a.turns.count) { withAnimation(Motion.ui) { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: a.busy) { withAnimation(Motion.ui) { proxy.scrollTo("end", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            input(a)
        }
        .onExitCommand { onClose?() }
        .onReceive(NotificationCenter.default.publisher(for: .focusDesktopAsk)) { _ in
            if compact { focused = true; a.warmUp() }
        }
        .onAppear { if !compact { focused = true; a.warmUp() } }
    }

    // MARK: Pieces

    private func header(_ a: Assistant) -> some View {
        HStack(spacing: 8) {
            if showsAvatar { BuddyAvatar(state: a.modelState, busy: a.busy, size: compact ? 18 : 26) }
            VStack(alignment: .leading, spacing: 0) {
                // Larger type tracks tighter; small captions a touch looser for legibility over the glass.
                Text("Buddy").font(.buddyBold(compact ? 14 : 16)).tracking(-0.2)
                if !compact || a.modelState != .ready { stateLine(a) }
            }
            Spacer()
            if !a.turns.isEmpty {
                iconButton("arrow.counterclockwise", "New conversation") { a.clear() }
            }
            iconButton("brain", "Open the assistant's memory") { a.openInObsidian() }
            if let onClose { iconButton("xmark", "Close (Esc)", action: onClose) }
        }
    }

    @ViewBuilder private func stateLine(_ a: Assistant) -> some View {
        switch a.modelState {
        case .loading: Text("Waking up…").font(.buddy(11)).foregroundStyle(PlannerStyle.warn)
        case .asleep: Text("Model unloaded to save memory · loads when you type").font(.buddy(11)).tracking(0.2).foregroundStyle(.secondary)
        case .ready: Text(a.busy ? "Thinking…" : "Here for you").font(.buddy(11)).tracking(0.2).foregroundStyle(.secondary)
        case .unknown: Text("Start LM Studio to chat").font(.buddy(11)).tracking(0.2).foregroundStyle(.secondary)
        }
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.buddy(11))
                .frame(width: 24, height: 24)
                .background(.white.opacity(0.07), in: Circle())
        }
        .buttonStyle(PressableStyle()).foregroundStyle(.secondary).help(help)
    }

    private func empty(_ a: Assistant) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                Text("What's next, \(NSFullUserName().split(separator: " ").first.map(String.init) ?? "")?")
                    .font(.buddyBold(24))
                    .padding(.top, 4)
                FlowChips(items: Array(Self.suggestions.prefix(3))) { send($0, a) }
                    .padding(.top, 4)
            } else {
            Text("Hi! Ask me about your day, look something up on the web, open an app, or tell me about yourself. I remember what matters.")
                .font(.buddy(15)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !compact {
                ForEach(Self.suggestions, id: \.self) { s in
                    Button { send(s, a) } label: {
                        Text(s).font(.buddy(15).weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.white.opacity(0.07), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
        }
    }

    private func bubble(_ t: Assistant.Turn) -> some View {
        VStack(alignment: t.fromUser ? .trailing : .leading, spacing: 4) {
            Text(t.text)
                .font(compact ? .caption : .callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, compact ? 9 : 12).padding(.vertical, compact ? 6 : 8)
                .foregroundStyle(t.fromUser ? Color(hex: "#0B0C0E") : .primary)
                .background {
                    let shape = UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: t.fromUser ? 14 : 4,
                                                       bottomTrailingRadius: t.fromUser ? 4 : 14, topTrailingRadius: 14, style: .continuous)
                    if t.fromUser {
                        shape.fill(Color(hex: "#BFE6F7"))
                    } else {
                        shape.fill(.white.opacity(0.08)).overlay(shape.strokeBorder(.white.opacity(0.08)))
                    }
                }
            if !t.choices.isEmpty, t.id == store.assistant.turns.last?.id {
                HStack(spacing: 6) {
                    ForEach(t.choices, id: \.self) { c in
                        Button { send(c, store.assistant) } label: {
                            Text(c).font(.buddyBold(12))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Color(hex: "#C9D3DC").opacity(0.12), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color(hex: "#C9D3DC").opacity(0.35)))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
            if let n = t.note {
                Label(n, systemImage: "checkmark.circle.fill")
                    .font(.buddyBold(11)).foregroundStyle(Color(hex: "#93AD80"))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(hex: "#93AD80").opacity(0.14), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, alignment: t.fromUser ? .trailing : .leading)
        .padding(t.fromUser ? .leading : .trailing, compact ? 16 : 40)
        // Messages grow out of their own corner (yours bottom-right, Buddy's bottom-left).
        .transition(Motion.reduced ? .opacity : .scale(scale: 0.9, anchor: t.fromUser ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
    }

    private func input(_ a: Assistant) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            inputBar(a)
        }
    }

    private func inputBar(_ a: Assistant) -> some View {
        HStack(spacing: 6) {
            TextField(a.modelState == .asleep ? "Message (wakes Buddy)" : "Message", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(compact ? .callout : .body)
                .lineLimit(1...4)
                .focused($focused)
                .disabled(a.busy)
                .onSubmit { send(text, a) }
                .onChange(of: focused) { if focused { a.warmUp() } }
                .onChange(of: text) { if !text.isEmpty && a.modelState == .asleep { a.warmUp() } }
            Button { send(text, a) } label: {
                Image(systemName: "arrow.up").font(.buddy(compact ? 10 : 12))
                    .foregroundStyle(canSend(a) ? Color(hex: "#0B0C0E") : .white)
                    .frame(width: compact ? 20 : 26, height: compact ? 20 : 26)
                    .background(Circle().fill(canSend(a) ? Color(hex: "#BFE6F7") : .white.opacity(0.12)))
            }
            .buttonStyle(PressableStyle()).disabled(!canSend(a))
        }
        .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 5)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(focused ? Color(hex: "#BFE6F7").opacity(0.7) : .white.opacity(0.08)))
        .animation(Motion.ui, value: focused)
        .animation(Motion.ui, value: canSend(a))
    }

    private func canSend(_ a: Assistant) -> Bool { !a.busy && !text.trimmingCharacters(in: .whitespaces).isEmpty }

    private func send(_ s: String, _ a: Assistant) {
        let q = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !a.busy else { return }
        withAnimation(Motion.ui) { a.ask(q) }
        text = ""
        focused = true
    }
}

/// Glowing orb whose colour shows the model's state: purple ready, orange waking, grey asleep.
struct BuddyAvatar: View {
    var state: Assistant.ModelState
    var busy = false
    var size: CGFloat = 26
    @State private var pulse = false

    private var colors: [Color] {
        switch state {
        case .ready: [Color(hex: "#8E99A3"), Color(hex: "#E4EAEF")]
        case .loading: [Color(hex: "#B08A4E"), Color(hex: "#C9A574")]
        case .asleep, .unknown: [Color(hex: "#2A2D31"), Color(hex: "#4A4F55")]
        }
    }

    var body: some View {
        Circle()
            .fill(AngularGradient(colors: colors + [colors[0]], center: .center))
            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .frame(width: size, height: size)
            .shadow(color: colors[0].opacity(state == .ready ? 0.35 : 0.15), radius: pulse ? size * 0.3 : size * 0.12)
            .scaleEffect(pulse ? 1.03 : 1)
            .animation((busy || state == .loading) ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default, value: pulse)
            .onChange(of: busy || state == .loading, initial: true) { _, on in pulse = on }
    }
}

private struct TypingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle().fill(.secondary).frame(width: 6, height: 6)
                    .opacity(on ? 1 : 0.3)
                    .animation(Motion.reduced ? nil : .easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.15), value: on)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.white.opacity(0.08), in: Capsule())
        .onAppear { on = true }
    }
}

/// Small outlined suggestion chips that wrap onto new lines.
private struct FlowChips: View {
    let items: [String]
    let tap: (String) -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { chips }
            VStack(alignment: .leading, spacing: 6) { chips }
        }
    }
    private var chips: some View {
        ForEach(items, id: \.self) { s in
            Button { tap(s) } label: {
                Text(s).font(.buddy(12)).foregroundStyle(Color(hex: "#BFE6F7"))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .overlay(Capsule().strokeBorder(Color(hex: "#BFE6F7").opacity(0.35)))
            }
            .buttonStyle(PressableStyle())
        }
    }
}
