import SwiftUI

let birthdayGradient = [Color(hex: "#9C6B7E"), Color(hex: "#7E5A6C")]

/// Full page: upcoming birthdays as cards, soonest first.
struct BirthdaysView: View {
    @Environment(ScheduleStore.self) private var store
    @Environment(MainUIState.self) private var ui

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Birthdays").font(.buddy(32))
                    Spacer()
                    Button { ui.editingBirthday = Birthday(name: "", month: currentMonth, day: currentDay) } label: {
                        Label("Add Birthday", systemImage: "gift.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(Color(hex: "#9C6B7E"))
                }
                ForEach(store.birthdaysToday) { o in TodayBirthdayBanner(occurrence: o) }

                if store.upcomingBirthdays.isEmpty {
                    ContentUnavailableView("No birthdays yet", systemImage: "birthday.cake",
                                           description: Text("Add the people you care about and get a reminder the day before and on the day."))
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                        ForEach(store.upcomingBirthdays) { o in
                            BirthdayCard(occurrence: o)
                                .onTapGesture { ui.editingBirthday = o.birthday }
                                .contextMenu {
                                    Button("Edit…") { ui.editingBirthday = o.birthday }
                                    Button("Delete", role: .destructive) { store.deleteBirthday(id: o.birthday.id) }
                                }
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private var currentMonth: Int { TimeZoneConfig.calendar.component(.month, from: store.now) }
    private var currentDay: Int { TimeZoneConfig.calendar.component(.day, from: store.now) }
}

struct BirthdayCard: View {
    let occurrence: BirthdayOccurrence
    @State private var hover = false

    var body: some View {
        let soon = occurrence.daysAway <= 7
        HStack(spacing: 14) {
            VStack(spacing: 0) {
                Text(occurrence.date, format: .dateTime.month(.abbreviated))
                    .font(.buddyBold(12)).textCase(.uppercase)
                    .frame(maxWidth: .infinity).padding(.vertical, 2)
                    .background(soon ? Color(hex: "#9C6B7E") : Color.secondary)
                    .foregroundStyle(.white)
                Text(occurrence.date, format: .dateTime.day())
                    .font(.buddy(26))
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 54, height: 60)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(occurrence.birthday.name).font(.buddy(15)).lineLimit(1)
                if let t = occurrence.turning {
                    Text("Turning \(t)").font(.buddy(14)).foregroundStyle(.secondary)
                }
                Text(occurrence.label)
                    .font(.buddyBold(12))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(soon ? AnyShapeStyle(LinearGradient(colors: birthdayGradient, startPoint: .leading, endPoint: .trailing))
                                     : AnyShapeStyle(Color.secondary.opacity(0.2)), in: Capsule())
                    .foregroundStyle(soon ? .white : .primary)
                if !occurrence.birthday.note.isEmpty {
                    Text(occurrence.birthday.note).font(.buddy(12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(occurrence.daysAway == 0 ? "🎂" : "🎁").font(.buddy(27))
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(LinearGradient(colors: soon ? birthdayGradient : [.clear], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5))
        .scaleEffect(hover ? 1.02 : 1)
        .shadow(color: .black.opacity(hover ? 0.18 : 0.06), radius: hover ? 10 : 4, y: 2)
        .onHover { h in withAnimation(.snappy(duration: 0.18)) { hover = h } }
    }
}

struct TodayBirthdayBanner: View {
    let occurrence: BirthdayOccurrence
    var compact = false
    @State private var bounce = false

    var body: some View {
        HStack(spacing: 10) {
            Text("🎂").font(compact ? .title2 : .system(size: 40))
                .rotationEffect(.degrees(bounce ? -8 : 8))
                .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: bounce)
                .onAppear { bounce = true }
            VStack(alignment: .leading, spacing: 1) {
                Text("It's \(occurrence.birthday.person)'s birthday!")
                    .font(.buddy(compact ? 14 : 20))
                if let t = occurrence.turning {
                    Text("Turning \(t) today 🎉").font(compact ? .caption : .subheadline).opacity(0.9)
                }
            }
            Spacer(minLength: 0)
            if !compact { Text("🎈🎉🎁").font(.buddy(27)) }
        }
        .foregroundStyle(.white)
        .padding(compact ? 10 : 16)
        .background(LinearGradient(colors: birthdayGradient, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}

struct BirthdayEditor: View {
    let original: Birthday
    @State private var draft: Birthday
    @Environment(ScheduleStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    init(original: Birthday) {
        self.original = original
        _draft = State(initialValue: original)
    }

    private var isNew: Bool { !store.schedule.birthdays.contains { $0.id == original.id } }
    private let months = Calendar(identifier: .gregorian).monthSymbols

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $draft.name)
                Picker("Month", selection: $draft.month) {
                    ForEach(1...12, id: \.self) { Text(months[$0 - 1]).tag($0) }
                }
                Picker("Day", selection: $draft.day) {
                    ForEach(1...31, id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("I know the birth year", isOn: Binding(get: { draft.year != nil },
                                                              set: { draft.year = $0 ? 2000 : nil }))
                if let y = draft.year {
                    Stepper("Born in \(String(y))", value: Binding(get: { y }, set: { draft.year = $0 }), in: 1900...2100)
                }
                Picker("Remind me", selection: Binding(get: { draft.remindDaysBefore ?? 0 }, set: { draft.remindDaysBefore = $0 == 0 ? nil : $0 })) {
                    Text("On the day only").tag(0)
                    Text("1 day before too").tag(1)
                    Text("3 days before too").tag(3)
                    Text("1 week before too").tag(7)
                }
                TextField("Note (gift idea, etc.)", text: $draft.note)
            }
            .formStyle(.grouped)

            if let err = store.birthdayValidationError(draft), !draft.name.isEmpty {
                Label(err, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.buddy(15))
            }
            HStack {
                if !isNew {
                    Button("Delete", role: .destructive) { store.deleteBirthday(id: original.id); dismiss() }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { if store.upsertBirthday(draft) { dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.birthdayValidationError(draft) != nil)
            }
            .padding()
        }
        .frame(width: 400)
    }
}
