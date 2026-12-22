import SwiftUI
import AlarmKit
import UserNotifications

struct ContentView: View {
    var body: some View {
        TabView {
            RemindersView()
                .tabItem { Label("Reminders", systemImage: "bell.fill") }
            HistoryView()
                .tabItem { Label("History", systemImage: "list.bullet.rectangle") }
        }
        .tint(.orange)
    }
}

struct RemindersView: View {
    @EnvironmentObject private var store: ReminderStore
    @State private var editing: Reminder?
    @State private var completing: Reminder?

    /// Done on a card. The extra sheet only opens when there's something to ask (injection site, a late
    /// "every few days" dose, or marking one done early); otherwise it's logged straight away.
    /// After a quick Done the cards re-sort, so a second tap a moment later could land on a different
    /// reminder. Taps on Done are ignored for a second after one.
    @State private var lastQuickDone = Date.distantPast
    @State private var quickNotSaved = false

    private func done(_ reminder: Reminder) {
        guard Date().timeIntervalSince(lastQuickDone) > 1 else { return }
        let late = Int(Date().timeIntervalSince(reminder.nextDue) / 60) > 60   // same test as the sheet
        let everyN: Bool = { if case .every = reminder.schedule { return true } else { return false } }()
        let catchUp = reminder.catchUpOccurrence(doneAt: Date()) != nil
        if reminder.trackSites || (everyN && late) || !reminder.isDue || catchUp {
            completing = reminder
        } else {
            // Only if it's still the same due dose (a double tap, or done from a banner a moment ago).
            guard store.markDoneIfDue(reminder.id, dueAt: reminder.nextDue) != nil else {
                // Still due but not saved: say so (if it was already done elsewhere, nothing to say).
                if store.reminder(reminder.id)?.nextDue == reminder.nextDue { quickNotSaved = true }
                return
            }
            lastQuickDone = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Task { await AlertScheduler.rescheduleAll() }
        }
    }
    @State private var addingNew = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if store.unreadable {
                        Label("Nudge can't read your reminders until you unlock your iPhone. Your alerts are still set; nothing has been lost.",
                              systemImage: "lock.fill")
                            .font(.subheadline)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.yellow.opacity(0.25), in: RoundedRectangle(cornerRadius: 16))
                    }
                    PermissionBanner()
                    if store.reminders.isEmpty && !store.unreadable {
                        EmptyStateView(
                            addInjection: { editing = Reminder.injectionPreset() },
                            addOther: { addingNew = true }
                        )
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        VStack(spacing: 16) {
                            ForEach(store.reminders) { reminder in
                                ReminderCard(reminder: reminder,
                                             onDone: { done(reminder) },
                                             onEdit: { editing = reminder })
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Nudge")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { addingNew = true } label: { Image(systemName: "plus") }
                        .disabled(store.unreadable)
                        .accessibilityLabel("Add reminder")
                }
            }
            .sheet(item: $editing) { reminder in
                EditReminderView(reminder: reminder, isNew: store.reminder(reminder.id) == nil)
            }
            .sheet(isPresented: $addingNew) {
                EditReminderView(reminder: Reminder(title: "", schedule: .weekdays(days: [2], hour: 9, minute: 0),
                                                    nextDue: Date().addingTimeInterval(3600)),
                                 isNew: true)
            }
            .alert("Not recorded", isPresented: $quickNotSaved) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nudge couldn't save this just now, so it isn't marked done. Try again in a moment.")
            }
            .sheet(item: $completing) { reminder in
                DoneSheet(reminder: reminder)
                    .presentationDetents([.medium, .large])
            }
            .refreshable { store.reload() }
        }
    }
}

struct EmptyStateView: View {
    var addInjection: () -> Void
    var addOther: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 54))
                .foregroundStyle(.orange)
            Text("No reminders yet")
                .font(.title2.bold())
            Text("Nudge rings like an alarm and keeps reminding you until you tap Done.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(action: addInjection) {
                Label("Add Injection (twice a week)", systemImage: "syringe.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Add a different reminder", action: addOther)
        }
        .padding(24)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct ReminderCard: View {
    @EnvironmentObject private var store: ReminderStore
    let reminder: Reminder
    var onDone: () -> Void
    var onEdit: () -> Void
    @State private var notSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: reminder.symbol)
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(reminder.isDue ? Color.red : Color.orange, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 2) {
                    Text(reminder.title).font(.headline)
                    Text(reminder.schedule.summary).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onEdit) {
                    Image(systemName: "pencil.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
                .accessibilityLabel("Edit \(reminder.title)")
            }

            if reminder.isPaused {
                Label("Paused", systemImage: "pause.circle").foregroundStyle(.secondary)
            } else if reminder.isDue {
                Label("Due now (since \(Calendar.current.isDateInToday(reminder.nextDue) ? reminder.nextDue.formatted(date: .omitted, time: .shortened) : reminder.nextDue.formatted(.dateTime.weekday(.wide).day().month().hour().minute())))", systemImage: "exclamationmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next: \(reminder.nextDue.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))")
                        .font(.subheadline.weight(.semibold))
                    Text(reminder.nextDue, style: .relative)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let site = reminder.suggestedSite {
                Label("Next spot: \(site)", systemImage: "figure.stand")
                    .font(.subheadline)
            }
            if reminder.trackSupply {
                Label("\(max(reminder.dosesLeft, 0)) of \(reminder.dosesPerPen) doses left in this pen", systemImage: "cross.vial.fill")
                    .font(.subheadline)
                if let warning = reminder.supplyWarning {
                    Text(warning).font(.subheadline.bold()).foregroundStyle(.orange)
                }
                if reminder.dosesLeft <= 0 {
                    Button("Start a new pen") { if !store.startNewPen(reminder.id) { notSaved = true } }
                        .font(.subheadline.bold())
                        .buttonStyle(.bordered)
                }
            }

            if !reminder.isPaused {
                Button(action: onDone) {
                    Label(reminder.isDue ? "Done" : "Done early", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(reminder.isDue ? .green : .gray)
                .controlSize(.large)
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20))
        .alert("Not saved", isPresented: $notSaved) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Nudge couldn't save the new pen just now, so nothing has changed. Try again in a moment.")
        }
    }
}

struct DoneSheet: View {
    @EnvironmentObject private var store: ReminderStore
    @Environment(\.dismiss) private var dismiss
    let reminder: Reminder
    @State private var site: String = ""
    @State private var restartFromNow = false
    /// For a missed dose with the next one nearly due: count this as that next one (skipping the missed one).
    @State private var countAsNext = true
    @State private var notSaved = false

    /// Worked out once, when the sheet opens: the choice shown is the choice made, even if the clock moves
    /// on while it's open.
    @State private var catchUp: Date?
    @State private var choiceChanged = false

    init(reminder: Reminder) {
        self.reminder = reminder
        _catchUp = State(initialValue: reminder.catchUpOccurrence(doneAt: Date()))
    }

    private var minutesLate: Int {
        Int(Date().timeIntervalSince(reminder.nextDue) / 60)
    }

    private var isEveryN: Bool {
        if case .every = reminder.schedule { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            Form {
                if reminder.trackSites {
                    Section("Where did you inject?") {
                        Picker("Spot", selection: $site) {
                            ForEach(reminder.sites, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
                if let next = catchUp {
                    Section {
                        Toggle("Count this as the \(next.formatted(date: .omitted, time: .shortened)) dose", isOn: $countAsNext)
                    } footer: {
                        Text(countAsNext
                             ? "The \(reminder.nextDue.formatted(.dateTime.weekday(.wide).hour().minute())) dose was missed and the next one is nearly due, so this counts as the next one and the missed one is skipped. You won't be reminded again at \(next.formatted(date: .omitted, time: .shortened))."
                             : "This is logged as the missed \(reminder.nextDue.formatted(.dateTime.weekday(.wide).hour().minute())) dose, and you'll still be reminded at \(next.formatted(date: .omitted, time: .shortened)), soon after this one.")
                    }
                }
                if isEveryN && minutesLate > 60 && !(catchUp != nil && countAsNext) {
                    Section {
                        Toggle("Count the next gap from now", isOn: $restartFromNow)
                    } footer: {
                        Text("You're \(ReminderSchedule.describe(hours: Double(minutesLate) / 60)) late. Turn this on to keep a full gap before the next one, or leave it off to stay on your usual days and times.")
                    }
                }
                if !reminder.isDue {
                    Section {
                        Text("This isn't due yet. Marking it done now moves you on to the next one.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(reminder.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        // If it was already marked done elsewhere while this sheet was open, don't log it twice.
                        store.reload()
                        // Left open a while and the timing has changed (the next dose is now close, or
                        // the one offered has passed): show the choice as it is now and ask again.
                        let clock = Date()
                        let now = reminder.catchUpOccurrence(doneAt: clock)
                        // The offered dose's own time has just come: it is still the right one to record.
                        let offeredArrived = countAsNext && now == nil && catchUp.map { offered in
                            offered <= clock && reminder.previousScheduledTime(atOrBefore: clock)
                                .map { abs($0.timeIntervalSince(offered)) < 1 } == true
                        } == true
                        if now != catchUp && !offeredArrived {
                            catchUp = now
                            countAsNext = true
                            choiceChanged = true
                            return
                        }
                        if store.reminder(reminder.id)?.nextDue == reminder.nextDue {
                            let counting = countAsNext ? catchUp : nil
                            let saved = store.markDone(reminder.id, site: reminder.trackSites ? site : nil,
                                                       restartFromNow: restartFromNow && counting == nil,
                                                       catchUp: false, countAs: counting)
                            guard saved != nil else {
                                // Not recorded: say so, and stay here (so it isn't taken for done).
                                notSaved = true
                                return
                            }
                        }
                        Task { await AlertScheduler.rescheduleAll() }
                        dismiss()
                    }
                    .bold()
                }
            }
            .onAppear { site = reminder.suggestedSite ?? reminder.sites.first ?? "" }
            .alert("Please check again", isPresented: $choiceChanged) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Time has moved on while this was open, so the choice for the next dose has changed. Check it, then tap Done again.")
            }
            .alert("Not recorded", isPresented: $notSaved) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nudge couldn't save this just now, so it isn't marked done. Try Done again in a moment; if it keeps happening, restart your iPhone.")
            }
        }
    }
}

struct PermissionBanner: View {
    @State private var alarmsAllowed = true
    @State private var alarmsUndecided = false
    @State private var notificationsAllowed = true
    @State private var notificationWarnings: [String] = []
    @Environment(\.scenePhase) private var scenePhase

    private var hasIssue: Bool {
        !alarmsAllowed || alarmsUndecided || !notificationsAllowed || !notificationWarnings.isEmpty
    }

    private var headline: String {
        (!alarmsAllowed || alarmsUndecided || !notificationsAllowed)
            ? "Nudge can't ring properly yet"
            : "Check Nudge notification settings"
    }

    var body: some View {
        Group {
            if hasIssue {
                VStack(alignment: .leading, spacing: 8) {
                    Label(headline, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                    if !alarmsAllowed || !notificationsAllowed {
                        Text("Tap below, then turn on \(missing) for Nudge.")
                            .font(.subheadline)
                    }
                    ForEach(notificationWarnings, id: \.self) { warning in
                        Text(warning)
                            .font(.subheadline)
                    }
                    if alarmsUndecided {
                        Text("Nudge hasn't been allowed to ring like an alarm yet.")
                            .font(.subheadline)
                        Button("Allow alarms") {
                            Task {
                                _ = try? await AlarmManager.shared.requestAuthorization()
                                await refresh()
                                await AlertScheduler.rescheduleAll()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if !alarmsAllowed || !notificationsAllowed || !notificationWarnings.isEmpty {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.25), in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, _ in Task { await refresh() } }
    }

    private var missing: String {
        switch (alarmsAllowed, notificationsAllowed) {
        case (false, false): return "Alarms and Notifications"
        case (false, true): return "Alarms"
        default: return "Notifications"
        }
    }

    private func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAllowed = settings.authorizationStatus == .authorized
        alarmsAllowed = AlarmManager.shared.authorizationState != .denied
        alarmsUndecided = AlarmManager.shared.authorizationState == .notDetermined

        var warnings: [String] = []
        if notificationsAllowed {
            if settings.scheduledDeliverySetting == .enabled {
                warnings.append("Nudge is in Scheduled Summary, so reminders arrive late. In Settings, choose Immediate Delivery.")
            }
            if settings.alertSetting == .disabled {
                warnings.append("Nudge's banners are turned off. In Settings, turn on Lock Screen and Banners.")
            }
            if settings.soundSetting == .disabled {
                warnings.append("Nudge's sounds are off, so reminders are silent. In Settings, turn on Sounds.")
            }
            if settings.timeSensitiveSetting == .disabled {
                warnings.append("Time Sensitive is off, so a Focus can hide reminders. In Settings, turn on Time Sensitive Notifications.")
            }
            if settings.lockScreenSetting == .disabled {
                warnings.append("Nudge's alerts are hidden on the Lock Screen. In Settings, turn on Lock Screen.")
            }
        }
        if AlertScheduler.schedulingFailed {
            warnings.append("iOS didn't accept some of Nudge's alerts. Open Nudge again in a moment; if this stays, restart your iPhone.")
        }
        notificationWarnings = warnings
    }
}
