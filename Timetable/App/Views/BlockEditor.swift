import SwiftUI

struct BlockEditor: View {
    let original: Block
    @State private var draft: Block
    @Environment(ScheduleStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    init(original: Block) {
        self.original = original
        _draft = State(initialValue: original)
    }

    private var isNew: Bool { store.block(id: original.id) == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Title", text: $draft.title)
                Picker("Day", selection: $draft.weekday) {
                    ForEach(Weekday.displayOrder, id: \.self) { Text(Weekday.name($0)).tag($0) }
                }
                Picker("Category", selection: $draft.category) {
                    ForEach(Category.allCases) { c in
                        Label(c.displayName, systemImage: c.symbol).tag(c)
                    }
                }
                Toggle("All-day marker (time TBC)", isOn: $draft.isAllDay)
                if !draft.isAllDay {
                    MinutePicker(label: "Start", minutes: $draft.start)
                    MinutePicker(label: "End", minutes: $draft.end)
                    Toggle("Alert", isOn: Binding(get: { draft.alertMinutesBefore != nil },
                                                  set: { draft.alertMinutesBefore = $0 ? 5 : nil }))
                    if let lead = draft.alertMinutesBefore {
                        Stepper("\(lead) min before", value: Binding(get: { lead }, set: { draft.alertMinutesBefore = $0 }), in: 0...240, step: 5)
                    }
                }
                OptionalDatePicker(label: "Active from", date: $draft.activeFrom)
                OptionalDatePicker(label: "Active until", date: $draft.activeUntil)
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 4) {
                if let err = store.validationError(for: draft) {
                    Label(err, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
                if let warn = store.overlapWarning(for: draft) {
                    Label(warn, systemImage: "exclamationmark.triangle.fill").foregroundStyle(PlannerStyle.warn)
                }
            }
            .font(.buddy(15)).padding(.horizontal)

            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { store.delete(id: original.id); dismiss() }
                    Button("Duplicate") { store.duplicate(id: original.id); dismiss() }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { if store.upsert(draft) { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.validationError(for: draft) != nil)
            }
            .padding()
        }
        .frame(width: 440)
    }
}

/// Hour/minute picker in local time, bound to minutes-from-midnight.
struct MinutePicker: View {
    let label: String
    @Binding var minutes: Int

    var body: some View {
        DatePicker(label, selection: Binding(
            get: { TimeZoneConfig.calendar.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes * 60)) },
            set: {
                let c = TimeZoneConfig.calendar.dateComponents([.hour, .minute], from: $0)
                minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }), displayedComponents: .hourAndMinute)
        .environment(\.timeZone, TimeZoneConfig.timeZone)
    }
}

struct OptionalDatePicker: View {
    let label: String
    @Binding var date: Date?

    var body: some View {
        Toggle(label, isOn: Binding(get: { date != nil },
                                    set: { date = $0 ? TimeZoneConfig.calendar.startOfDay(for: Date()) : nil }))
        if let d = date {
            DatePicker("", selection: Binding(get: { d }, set: { date = TimeZoneConfig.calendar.startOfDay(for: $0) }),
                       displayedComponents: .date)
                .environment(\.timeZone, TimeZoneConfig.timeZone)
        }
    }
}

struct CopyDaySheet: View {
    @Environment(ScheduleStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var source = 2
    @State private var targets: Set<Int> = []
    @State private var replace = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Copy a day's schedule").font(.buddy(15))
            Picker("From", selection: $source) {
                ForEach(Weekday.displayOrder, id: \.self) { Text(Weekday.name($0)).tag($0) }
            }
            Text("To").font(.buddy(14))
            HStack {
                ForEach(Weekday.displayOrder.filter { $0 != source }, id: \.self) { wd in
                    Toggle(Weekday.shortName(wd), isOn: Binding(get: { targets.contains(wd) },
                                                                set: { if $0 { targets.insert(wd) } else { targets.remove(wd) } }))
                        .toggleStyle(.button)
                }
            }
            Toggle("Replace existing blocks on those days", isOn: $replace)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy") { store.copyDay(from: source, to: targets, replaceExisting: replace); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(targets.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
