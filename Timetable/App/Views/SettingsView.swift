import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            AppearanceSettings().tabItem { Label("Appearance", systemImage: "paintbrush") }
            AssistantSettings().tabItem { Label("Assistant", systemImage: "brain") }
            CategorySettings().tabItem { Label("Categories", systemImage: "swatchpalette") }
            PhoneSettings().tabItem { Label("Phone", systemImage: "iphone") }
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 560, height: 520)
    }
}

/// Binding into one field of the store's theme; every change is saved immediately.
@MainActor
private func themeBinding<T>(_ store: ScheduleStore, _ key: WritableKeyPath<Theme, T>) -> Binding<T> {
    Binding(get: { store.theme[keyPath: key] },
            set: { var t = store.theme; t[keyPath: key] = $0; store.updateTheme(t) })
}

private struct AppearanceSettings: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        Form {
            Section("Style") {
                Picker("Block style", selection: themeBinding(store, \.tileStyle)) {
                    ForEach(Theme.TileStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Backdrop", selection: themeBinding(store, \.backdrop)) {
                    ForEach(Theme.Backdrop.allCases) { b in
                        HStack {
                            LinearGradient(colors: b.colors, startPoint: .leading, endPoint: .trailing)
                                .frame(width: 40, height: 12).clipShape(Capsule())
                            Text(b.label)
                        }.tag(b)
                    }
                }
                Toggle("Glow around the current block", isOn: themeBinding(store, \.glowCurrent))
                Toggle("Animate the “now” line", isOn: themeBinding(store, \.animateNow))
                Toggle("Dim blocks that have finished", isOn: themeBinding(store, \.dimPast))
            }
            Section("Grid") {
                LabeledContent("Row height") {
                    Slider(value: themeBinding(store, \.hourHeight), in: 32...110) { Text("Row height") }
                        .labelsHidden()
                }
                MinutePicker(label: "Day starts", minutes: themeBinding(store, \.gridStartMinute))
                MinutePicker(label: "Day ends", minutes: themeBinding(store, \.gridEndMinute))
                Toggle("12-hour clock", isOn: themeBinding(store, \.use12Hour))
            }
            Section("Menu bar") {
                Toggle("Show category icon", isOn: themeBinding(store, \.menuBarShowsIcon))
                Toggle("Show time left", isOn: themeBinding(store, \.menuBarShowsCountdown))
            }
            Section {
                Button("Restore default look") { store.resetTheme() }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CategorySettings: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        Form {
            ForEach(Category.allCases) { c in
                HStack(spacing: 12) {
                    ColorPicker("", selection: Binding(
                        get: { store.theme.color(for: c) },
                        set: { var t = store.theme; t.categoryColors[c.rawValue] = $0.hexString; store.updateTheme(t) }),
                        supportsOpacity: false)
                        .labelsHidden()
                    Picker("", selection: Binding(
                        get: { store.theme.symbol(for: c) },
                        set: { var t = store.theme; t.categorySymbols[c.rawValue] = $0; store.updateTheme(t) })) {
                        ForEach(Array(Set(Theme.symbolChoices + [c.defaultSymbol])).sorted(), id: \.self) { s in
                            Image(systemName: s).tag(s)
                        }
                    }
                    .labelsHidden().frame(width: 64)
                    TextField(c.defaultName, text: Binding(
                        get: { store.theme.categoryNames[c.rawValue] ?? "" },
                        set: { var t = store.theme; t.categoryNames[c.rawValue] = $0; store.updateTheme(t) }))
                    CategoryChip(category: c)
                }
            }
            Button("Reset category colours, icons and names") {
                var t = store.theme
                t.categoryColors = [:]; t.categorySymbols = [:]; t.categoryNames = [:]
                store.updateTheme(t)
            }
        }
        .formStyle(.grouped)
    }
}

private struct GeneralSettings: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        Form {
            Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
            Stepper("Default alert: \(store.theme.defaultAlertMinutes) min before",
                    value: themeBinding(store, \.defaultAlertMinutes), in: 0...120, step: 5)
            Toggle("Show Planner full-screen on the desktop", isOn: themeBinding(store, \.desktopPlanner))
            Section("Screen time") {
                Toggle("Track my screen time", isOn: themeBinding(store, \.screenTimeOn))
                if store.theme.screenTimeOn {
                    Stepper("Daily limit: \(TimeFormat.hm(Double(store.theme.screenLimitMinutes) * 60))",
                            value: themeBinding(store, \.screenLimitMinutes), in: 60...16 * 60, step: 30)
                    Picker("Break reminder", selection: themeBinding(store, \.breakMinutes)) {
                        Text("Off").tag(0)
                        Text("Every 30 min").tag(30)
                        Text("Every 45 min").tag(45)
                        Text("Every hour").tag(60)
                        Text("Every 90 min").tag(90)
                    }
                    Text("Counts time while your Mac is awake, unlocked and you've typed or moved the mouse in the last 2 minutes. Only while Timetable is running. Stays on this Mac.")
                        .font(.buddy(12)).foregroundStyle(.secondary)
                }
                Toggle("Weekly summary notification (Sunday 20:00)", isOn: themeBinding(store, \.weeklySummaryOn))
            }
            Section("Daily rhythm") {
                Toggle("Morning briefing from Buddy", isOn: themeBinding(store, \.morningBriefingOn))
                TextField("Weather for", text: themeBinding(store, \.weatherCity), prompt: Text("Your city"))
                Toggle("Evening wrap-up", isOn: themeBinding(store, \.wrapUpOn))
                if store.theme.wrapUpOn {
                    Picker("Wrap-up at", selection: themeBinding(store, \.wrapUpMinute)) {
                        ForEach([19, 20, 21, 22, 23], id: \.self) { h in Text(TimeFormat.clock(h * 60)).tag(h * 60) }
                    }
                }
                Toggle("Nudge me an hour after a task's time if it's still unticked", isOn: themeBinding(store, \.nudgesOn))
                Text("Quick capture: select text in any app, then ⌃⌥T adds it as a task for today, ⌃⌥N saves it to Buddy's memory.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
            Section("Welcome back") {
                Toggle("Check in when I open my Mac after being away", isOn: themeBinding(store, \.wakeCheckInOn))
                Toggle("Morning startup the first time I open my Mac each day", isOn: themeBinding(store, \.morningStartupOn))
                if store.theme.morningStartupOn {
                    Toggle("Also open the apps I used most yesterday", isOn: themeBinding(store, \.startupOpenApps))
                    Button("Run the morning startup now") { store.morningStartup(since: Date().addingTimeInterval(-10 * 3600)) }
                }
                if store.theme.wakeCheckInOn {
                    Picker("Away for at least", selection: themeBinding(store, \.wakeAwayMinutes)) {
                        Text("5 min").tag(5); Text("20 min").tag(20); Text("1 hour").tag(60); Text("3 hours").tag(180)
                    }
                    Text("Asks about timed tasks whose time passed while your Mac was asleep or off (with Mark Done), yesterday's unticked tasks on the first wake of the day, and what's coming up in the next 2 hours.")
                        .font(.buddy(12)).foregroundStyle(.secondary)
                }
            }
            Section("Planner notifications") {
                Toggle("Morning summary of today's tasks", isOn: themeBinding(store, \.taskSummaryOn))
                if store.theme.taskSummaryOn { MinutePicker(label: "Send at", minutes: themeBinding(store, \.taskSummaryMinute)) }
                Toggle("Evening nudge if tasks are left", isOn: themeBinding(store, \.taskNudgeOn))
                if store.theme.taskNudgeOn { MinutePicker(label: "Send at", minutes: themeBinding(store, \.taskNudgeMinute)) }
                Text("Tasks with a time (e.g. “Call bank 5pm”) remind you at that time. Ticking a task off cancels its reminder; “Mark Done” on the notification ticks it in the planner.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
            Text("Changes save instantly and also update the desktop widget.")
                .font(.buddy(12)).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct AssistantSettings: View {
    @Environment(ScheduleStore.self) private var store
    @State private var connection = "Checking…"
    @State private var models: [String] = []

    var body: some View {
        let a = store.assistant
        Form {
            Toggle("Show the Ask panel in the Planner", isOn: themeBinding(store, \.assistantOn))
            Section("Local model (LM Studio)") {
                TextField("Server", text: themeBinding(store, \.assistantServer))
                Picker("Model", selection: themeBinding(store, \.assistantModel)) {
                    Text("Automatic (prefers Gemma)").tag("")
                    ForEach(models.filter { !LocalModel.isEmbedding($0) }, id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Text(connection).font(.buddy(12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check") { Task { await check() } }
                }
                Picker("Unload from memory when idle", selection: themeBinding(store, \.assistantIdleUnloadMinutes)) {
                    Text("After 5 min").tag(5); Text("After 10 min").tag(10); Text("After 30 min").tag(30); Text("Never").tag(0)
                }
                Text("Frees about 7 GB of RAM. It loads again (about 10 s) as soon as you click into the Ask box.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
                TextField("Claude projects", text: themeBinding(store, \.claudeProjects), prompt: Text("MATHS, MUSIC"))
                TextField("Claude model", text: themeBinding(store, \.claudeModel), prompt: Text("Opus 5.5"))
                Picker("Claude effort", selection: themeBinding(store, \.claudeEffort)) {
                    Text("Low").tag("Low"); Text("Medium").tag("Medium"); Text("High").tag("High"); Text("Don't change").tag("")
                }
                Text("Ask Buddy to make a document, report or anything long (or say “use Claude…”) and it opens the right project in the Claude app, picks the model and sends your request. Project names must match Claude's sidebar. Needs Accessibility (System Settings → Privacy & Security).")
                    .font(.buddy(12)).foregroundStyle(.secondary)
                Text("Press ⌘⇧A anywhere to pop up Buddy. On the desktop it jumps to the Ask card instead. Drag the top of Buddy to move it and the corner to resize; it remembers both.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
                    .font(.buddy(12)).foregroundStyle(.secondary)
                Picker("Unload from memory when idle", selection: themeBinding(store, \.assistantIdleUnloadMinutes)) {
                    Text("After 5 min").tag(5); Text("After 10 min").tag(10); Text("After 30 min").tag(30); Text("Never").tag(0)
                }
                Text("Frees about 7 GB of RAM. It loads again (about 10 s) as soon as you click into the Ask box.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
                Text("In LM Studio: load Gemma (and optionally an embedding model like nomic-embed-text for smarter memory search), then turn on the local server in the Developer tab. Nothing leaves this Mac.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
            Section("Cloud AI (Groq)") {
                CloudSettings()
            }
            Section("Memory") {
                Toggle("Learn from my chats", isOn: themeBinding(store, \.assistantLearns))
                Toggle("Study my Mac each evening", isOn: themeBinding(store, \.macStudyOn))
                if store.theme.macStudyOn {
                    Picker("At", selection: themeBinding(store, \.macStudyMinute)) {
                        ForEach(Array(stride(from: 17 * 60, through: 23 * 60 + 30, by: 30)), id: \.self) { m in
                            Text(TimeFormat.clock(m)).tag(m)
                        }
                    }
                    Text("Looks over the apps you used, the files you worked on, your downloads, the sites you visited and your calendar, and notes what it learns about you in the Brain folder (Mac/ notes). Only the local model sees it; nothing leaves this Mac. Say “study my Mac” to run it now.")
                        .font(.buddy(12)).foregroundStyle(.secondary)
                    HStack {
                        Button("Study today now") { Task { a.say(await a.studyMac(day: store.now)) } }
                        Button("Forget learned shortcuts") { LearnedShortcuts.forgetAll() }
                    }
                }
                LabeledContent("Brain folder") {
                    Text(a.vaultURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.buddy(12)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("Choose Folder…") { a.chooseVault() }
                    if a.vaultURL != Assistant.defaultVault { Button("Use Default") { a.resetVaultLocation() } }
                    Spacer()
                    Button("Show in Finder") { a.revealInFinder() }
                    Button("Open in Obsidian") { a.openInObsidian() }
                }
                Text("The assistant keeps Markdown notes about you (About me, Habits, People…) plus a daily journal of tasks and screen time. Once a week it reads the journal and notes patterns in Habits. Pick an Obsidian vault folder to browse its memory as a graph; edit or delete any line and it forgets.")
                    .font(.buddy(12)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: store.theme.assistantServer) { await check() }
    }

    private func check() async {
        connection = "Checking…"
        models = (try? await LocalModel(server: store.theme.assistantServer, model: "").listModels()) ?? []
        connection = await store.assistant.checkConnection()
    }
}

struct CategoryChip: View {
    let category: Category
    var body: some View {
        Label(category.displayName, systemImage: category.symbol)
            .font(.buddyBold(12))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [category.color.shifted(0.4), category.color], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Capsule())
    }
}


/// Groq key and whether Groq does all the thinking (no local model in memory).
private struct CloudSettings: View {
    @State private var everything = CloudModel.everything
    @State private var key = CloudModel.key ?? ""
    var body: some View {
        Toggle("Use Groq for everything (no local model)", isOn: $everything)
            .onChange(of: everything) { CloudModel.everything = everything }
        SecureField("Groq API key", text: $key)
            .onSubmit { CloudModel.key = key }
            .onChange(of: key) { CloudModel.key = key }
        Text(everything
             ? "All of Buddy's thinking runs on Groq's free tier: fast, and uses no RAM. Your planner, memories and messages Buddy reads are sent to Groq. If Groq is down or the daily limit runs out, Buddy says so instead of loading the local model."
             : "General questions go to Groq; anything personal stays on the local model in LM Studio.")
            .font(.buddy(12)).foregroundStyle(.secondary)
        Link("Get a free key at console.groq.com", destination: URL(string: "https://console.groq.com/keys")!).font(.buddy(12))
    }
}


/// Pair the Buddy Android app: address + 6-digit code, and the list of paired phones.
private struct PhoneSettings: View {
    @Environment(ScheduleStore.self) private var store

    var body: some View {
        @Bindable var remote = store.remote
        Form {
            Section("Buddy on your phone") {
                Toggle("Let my phone talk to Buddy", isOn: $remote.enabled)
                if let p = remote.problem { Text(p).foregroundStyle(.red) }
            }
            if remote.enabled {
                Section("Pair a phone") {
                    LabeledContent("Pairing code") {
                        Text(remote.pairingCode).font(.buddyBold(28).monospacedDigit()).textSelection(.enabled)
                    }
                    LabeledContent("Mac address") {
                        VStack(alignment: .trailing) {
                            ForEach(remote.addresses, id: \.self) { a in
                                Text(a + (a.hasPrefix("100.") ? "  (Tailscale, works anywhere)" : "  (home Wi-Fi)")).textSelection(.enabled)
                            }
                        }
                    }
                    Button("New code") { remote.newPairingCode() }
                    Text("In the Buddy app, type the address and this code. Each code works once.").foregroundStyle(.secondary)
                }
                Section("Paired phones") {
                    if remote.devices.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(remote.devices) { d in
                        HStack {
                            Text(d.name)
                            Spacer()
                            Text(d.lastSeen, style: .relative).foregroundStyle(.secondary)
                            Button("Remove") { remote.remove(d) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 420)
    }
}
