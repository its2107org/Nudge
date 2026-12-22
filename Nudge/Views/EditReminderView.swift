import SwiftUI

struct EditReminderView: View {
    @EnvironmentObject private var store: ReminderStore
    @Environment(\.dismiss) private var dismiss

    @State var reminder: Reminder
    let isNew: Bool

    @State private var scheduleKind: Kind = .every
    @State private var everyDays = 3
    @State private var everyHours = 12
    @State private var weekdays: Set<Int> = [2]
    @State private var weekdayTime = Date()
    @State private var sitesText = ""
    @State private var confirmDelete = false
    @State private var notSaved = false
    /// The reminder as it was when this screen opened, to tell what was edited here.
    @State private var opened: Reminder?

    enum Kind: String, CaseIterable, Identifiable {
        case every = "Every few days"
        case weekdays = "On set days"
        var id: String { rawValue }
    }

    static let symbols = ["syringe.fill", "pills.fill", "cross.vial.fill", "heart.fill", "drop.fill",
                          "bell.fill", "calendar", "trash.fill", "leaf.fill", "pawprint.fill",
                          "creditcard.fill", "house.fill"]
    static let nagChoices = [1, 2, 5, 10, 15, 30]

    var body: some View {
        NavigationStack {
            Form {
                Section("What is it?") {
                    TextField("Name, e.g. Injection", text: $reminder.title)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(Self.symbols, id: \.self) { symbol in
                                Button {
                                    reminder.symbol = symbol
                                } label: {
                                    Image(systemName: symbol)
                                        .font(.title3)
                                        .frame(width: 44, height: 44)
                                        .foregroundStyle(reminder.symbol == symbol ? .white : .primary)
                                        .background(reminder.symbol == symbol ? Color.orange : Color.gray.opacity(0.15),
                                                    in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                                .accessibilityAddTraits(reminder.symbol == symbol ? .isSelected : [])
                            }
                        }
                    }
                }

                Section {
                    Picker("Repeats", selection: $scheduleKind) {
                        ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if scheduleKind == .every {
                        Stepper("Every \(everyDays) day\(everyDays == 1 ? "" : "s")", value: $everyDays, in: 0...60)
                        Stepper("and \(everyHours) hour\(everyHours == 1 ? "" : "s")", value: $everyHours, in: 0...23)
                        DatePicker("Next one due", selection: $reminder.nextDue,
                                   in: Date().addingTimeInterval(-7 * 86400)...Date().addingTimeInterval(366 * 86400))
                        if everyDays == 0 && everyHours == 0 {
                            Text("Choose how often: at least 1 hour.").font(.footnote).foregroundStyle(.red)
                        }
                    } else {
                        WeekdayPicker(selection: $weekdays)
                        if weekdays.isEmpty {
                            Text("Choose at least one day.").font(.footnote).foregroundStyle(.red)
                        }
                        DatePicker("Time", selection: $weekdayTime, displayedComponents: .hourAndMinute)
                    }
                } header: {
                    Text("When?")
                } footer: {
                    if scheduleKind == .every {
                        Text("For twice a week, choose 3 days and 12 hours. Set when the next one is due, and Nudge keeps that rhythm, for example Sunday 8am, then Wednesday 8pm.")
                    }
                }

                Section {
                    Toggle("Ring like an alarm", isOn: $reminder.useAlarm)
                    Picker("Remind again every", selection: $reminder.nagMinutes) {
                        ForEach(Self.nagChoices, id: \.self) { Text("\($0) min").tag($0) }
                    }
                } header: {
                    Text("Alerts")
                } footer: {
                    Text("The alarm sounds even when your phone is on silent. Nudge keeps reminding you until you tap Done.")
                }

                Section {
                    Toggle("Suggest where to inject", isOn: $reminder.trackSites)
                    if reminder.trackSites {
                        TextField("Spots, one per line", text: $sitesText, axis: .vertical)
                            .lineLimit(3...8)
                    }
                    Toggle("Count doses left in pen", isOn: $reminder.trackSupply)
                    if reminder.trackSupply {
                        Stepper("Doses per pen: \(reminder.dosesPerPen)", value: $reminder.dosesPerPen, in: 1...20)
                        Stepper("Doses left now: \(reminder.dosesLeft)", value: $reminder.dosesLeft, in: 0...reminder.dosesPerPen)
                    }
                    TextField("Current dose, e.g. 5 mg (optional)", text: $reminder.doseNote)
                } header: {
                    Text("Injection extras")
                }

                Section {
                    Toggle("Pause this reminder", isOn: $reminder.isPaused)
                    if !isNew {
                        Button("Delete reminder", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New reminder" : "Edit reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .bold()
                        .disabled(reminder.title.trimmingCharacters(in: .whitespaces).isEmpty
                                  || (scheduleKind == .every && everyDays == 0 && everyHours == 0)
                                  || (scheduleKind == .weekdays && weekdays.isEmpty))
                }
            }
            .confirmationDialog("Delete \(reminder.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    guard store.delete(reminder.id) else {
                        notSaved = true
                        return
                    }
                    Task { await AlertScheduler.rescheduleAll() }
                    dismiss()
                }
            }
            .alert("Not saved", isPresented: $notSaved) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nudge couldn't save this just now, so nothing has changed. Try again in a moment.")
            }
            .onAppear(perform: load)
            .onChange(of: reminder.dosesPerPen) { _, perPen in
                if reminder.dosesLeft > perPen { reminder.dosesLeft = perPen }
            }
        }
    }

    private func load() {
        if opened == nil { opened = reminder }
        sitesText = reminder.sites.joined(separator: "\n")
        switch reminder.schedule {
        case .every(let hours):
            scheduleKind = .every
            let total = Int(hours.rounded())
            everyDays = total / 24
            everyHours = total % 24
        case .weekdays(let days, let hour, let minute):
            scheduleKind = .weekdays
            weekdays = Set(days)
            var comps = DateComponents()
            comps.hour = hour
            comps.minute = minute
            weekdayTime = Calendar.current.date(from: comps) ?? Date()
        }
    }

    private func save() {
        // Worked out on a copy: if it can't be saved, the screen stays as you left it, so trying again
        // doesn't take a time worked out here for one you chose.
        var reminder = self.reminder
        reminder.title = reminder.title.trimmingCharacters(in: .whitespaces)
        var seen = Set<String>()
        let sites = sitesText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        reminder.sites = sites.isEmpty ? Reminder.defaultSites : sites
        if reminder.dosesLeft > reminder.dosesPerPen { reminder.dosesLeft = reminder.dosesPerPen }

        switch scheduleKind {
        case .every:
            let hours = Double(max(everyDays * 24 + everyHours, 1))
            reminder.schedule = .every(hours: hours)
        case .weekdays:
            let comps = Calendar.current.dateComponents([.hour, .minute], from: weekdayTime)
            let days = weekdays.isEmpty ? [2] : Array(weekdays).sorted()
            reminder.schedule = .weekdays(days: days, hour: comps.hour ?? 9, minute: comps.minute ?? 0)
        }
        store.reload()
        let saved = store.reminder(reminder.id)
        if let saved {
            // Not edited on this screen, and may have changed while it was open (a dose marked done).
            reminder.lastSite = saved.lastSite
            reminder.alarmIDs = saved.alarmIDs
            reminder.snoozedUntil = saved.snoozedUntil
            reminder.snoozedFor = saved.snoozedFor
            if reminder.dosesLeft == opened?.dosesLeft { reminder.dosesLeft = saved.dosesLeft }
            if reminder.dosesLeft > reminder.dosesPerPen { reminder.dosesLeft = reminder.dosesPerPen }
        }
        let now = Date()
        let wasDue = saved.map { !$0.isPaused && $0.nextDue <= now } ?? false
        if case .weekdays = reminder.schedule, isNew || saved?.schedule != reminder.schedule {
            if wasDue, let saved {
                // A dose that's due now stays due (changing the days or time doesn't quietly skip it).
                reminder.nextDue = saved.nextDue
            } else {
                // New or rescheduled: the next matching day from now, but never a day already done (a dose
                // marked done today or early for a later day must not come back because the time changed).
                // (One second before the day starts, so a midnight time on that day still counts.)
                let from = max(now, store.firstFreeTime(for: reminder.id, now: now).addingTimeInterval(-1))
                reminder.nextDue = reminder.nextScheduledTime(after: from) ?? reminder.nextDue
            }
        } else if let saved, case .weekdays = reminder.schedule {
            // Same days and time: keep when it's due (the date picker only applies to "every few days").
            reminder.nextDue = saved.nextDue
        } else if let saved, reminder.nextDue == opened?.nextDue {
            // "Next one due" wasn't touched: keep when it's due (an overdue dose stays overdue, one done
            // early stays done), even if it was marked done while this screen was open.
            reminder.nextDue = saved.nextDue
        }
        // Coming back from a pause: an old missed time isn't revived (it would ring straight away); it
        // continues from the next one on its usual rhythm.
        if let saved, saved.isPaused, !reminder.isPaused, reminder.nextDue <= now {
            reminder.nextDue = reminder.nextOccurrence(after: now)
        }
        guard store.upsert(reminder) else {
            notSaved = true
            return
        }
        Task { await AlertScheduler.rescheduleAll() }
        dismiss()
    }
}

struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    var body: some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        HStack {
            ForEach(1...7, id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    if isOn { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(symbols[day - 1])
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(isOn ? .white : .primary)
                        .background(isOn ? Color.orange : Color.gray.opacity(0.15), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}
