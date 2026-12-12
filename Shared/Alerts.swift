import Foundation
import AlarmKit
import ActivityKit
import SwiftUI
import UserNotifications

/// Small piece of data attached to each alarm so the alarm screens know which reminder it is.
struct NudgeAlarmMetadata: AlarmMetadata {
    var reminderID: UUID
    var title: String
    var symbol: String
}

enum NudgeNotification {
    static let category = "NUDGE_REMINDER"
    static let doneAction = "NUDGE_DONE"
    static let reminderKey = "reminderID"
    /// The due time (seconds since 1970) of the occurrence a banner is about.
    static let dueKey = "dueAt"
}

/// Sets up the alarm and the repeating notifications for every reminder.
/// Each reminder gets:
///  - a proper alarm at the due time (rings even on silent). If it's stopped without
///    being marked done, it rings again after the nag gap.
///  - a run of notifications every few minutes after that, as a back-up,
///    until it's marked done.
@MainActor
enum AlertScheduler {
    static let maxPendingNotifications = 60

    static func requestPermissions() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        if AlarmManager.shared.authorizationState == .notDetermined {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
    }

    static func registerCategories() {
        let done = UNNotificationAction(identifier: NudgeNotification.doneAction, title: "Done ✓", options: [])
        let category = UNNotificationCategory(identifier: NudgeNotification.category, actions: [done], intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    private static var rebuilding: Task<Void, Never>?
    private static var rebuildAgain = false

    /// Rebuilds every alert from scratch so they always match the saved reminders. One rebuild at a time:
    /// a call while one is running makes it run once more afterwards (two at once could leave double alarms).
    static func rescheduleAll() async {
        if let running = rebuilding {
            rebuildAgain = true
            await running.value
            return
        }
        let task = Task { @MainActor in
            repeat {
                rebuildAgain = false
                await rebuild()
            } while rebuildAgain
            rebuilding = nil
        }
        rebuilding = task
        await task.value
    }

    private static func rebuild() async {
        let store = ReminderStore.shared
        store.reload()
        let reminders = store.data.reminders
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        await clearDeliveredBanners()

        // iOS keeps at most 64 pending notifications. Share the budget by time: the soonest alerts across
        // all reminders win, so one due in five minutes is never starved by one due next month.
        let activeReminders = reminders.filter { !$0.isPaused }
        let budget = notificationBudget(for: activeReminders)

        // Remove alarms that no longer belong to a reminder.
        let knownIDs = Set(reminders.flatMap(\.alarmIDs))
        if let existing = try? AlarmManager.shared.alarms {
            for alarm in existing where !knownIDs.contains(alarm.id) {
                try? AlarmManager.shared.cancel(id: alarm.id)
            }
        }

        for reminder in reminders {
            await schedule(reminder, notificationCount: budget[reminder.id] ?? 0, activeReminders: activeReminders)
        }
        try? await center.setBadgeCount(reminders.filter(\.isDue).count)
    }

    /// Takes banners out of Notification Center once their reminder is done (or deleted or paused), so
    /// an old "Still to do" can't be tapped later.
    static func clearDeliveredBanners() async {
        let store = ReminderStore.shared
        store.reload()
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let stale = delivered.filter { note in
            let info = note.request.content.userInfo
            guard let text = info[NudgeNotification.reminderKey] as? String, let id = UUID(uuidString: text) else { return false }
            guard let reminder = store.reminder(id), reminder.isDue else { return true }
            // Keep only banners for the occurrence that is due now.
            if let due = info[NudgeNotification.dueKey] as? Double {
                return abs(reminder.nextDue.timeIntervalSince1970 - due) > 60
            }
            return note.date < reminder.nextDue.addingTimeInterval(-60)
        }
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale.map(\.request.identifier)) }
    }

    /// How many back-up notifications each reminder gets, soonest first, within the overall limit.
    static func notificationBudget(for reminders: [Reminder], now: Date = Date()) -> [UUID: Int] {
        let alarms = AlarmManager.shared.authorizationState == .authorized
        var lists: [UUID: [Date]] = [:]
        for reminder in reminders {
            let nag = TimeInterval(max(reminder.nagMinutes, 1) * 60)
            let firstAlert = reminder.nextDue > now ? reminder.nextDue : now.addingTimeInterval(30)
            let start = reminder.useAlarm && alarms ? firstAlert.addingTimeInterval(nag) : firstAlert
            lists[reminder.id] = (0..<maxPendingNotifications).map { start.addingTimeInterval(nag * Double($0)) }
        }
        var budget: [UUID: Int] = [:]
        // Every reminder first gets its own first alert (soonest reminders first), so none is ever left with none.
        let firsts = lists.compactMap { id, dates in dates.first.map { (id, $0) } }.sorted { $0.1 < $1.1 }
        for (id, _) in firsts.prefix(maxPendingNotifications) { budget[id] = 1 }
        // The rest of the slots go to the soonest remaining alerts across all reminders.
        let left = maxPendingNotifications - budget.count
        if left > 0 {
            let rest = lists.flatMap { id, dates in budget[id] == nil ? [] : dates.dropFirst().map { (id, $0) } }
            for (id, _) in rest.sorted(by: { $0.1 < $1.1 }).prefix(left) { budget[id, default: 0] += 1 }
        }
        return budget
    }

    static func schedule(_ reminder: Reminder, notificationCount: Int, activeReminders: [Reminder] = []) async {
        for id in reminder.alarmIDs { try? AlarmManager.shared.cancel(id: id) }
        var newAlarmIDs: [UUID] = []
        guard !reminder.isPaused else {
            ReminderStore.shared.setAlarmIDs([], for: reminder.id)
            return
        }

        let now = Date()
        let nag = TimeInterval(max(reminder.nagMinutes, 1) * 60)
        // If it's already overdue, start alerting again shortly.
        let firstAlert = reminder.nextDue > now ? reminder.nextDue : now.addingTimeInterval(30)

        var alarmScheduled = false
        if reminder.useAlarm, AlarmManager.shared.authorizationState == .authorized {
            if let id = await scheduleAlarm(for: reminder, at: firstAlert) {
                newAlarmIDs.append(id)
                alarmScheduled = true
            }
        }
        ReminderStore.shared.setAlarmIDs(newAlarmIDs, for: reminder.id)

        // Back-up notifications. With an alarm, they start one gap after it.
        let center = UNUserNotificationCenter.current()
        let start = alarmScheduled ? firstAlert.addingTimeInterval(nag) : firstAlert
        for index in 0..<notificationCount {
            let fireDate = start.addingTimeInterval(nag * Double(index))
            let dueAtFire = activeReminders.filter { $0.nextDue <= fireDate }.count
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = index == 0 && !alarmScheduled ? "Time for your \(reminder.title)." : "Still to do: \(reminder.title). Tap Done once it's done."
            if let site = reminder.suggestedSite { content.body += " Suggested spot: \(site)." }
            content.sound = .default
            content.badge = NSNumber(value: max(dueAtFire, 1))
            content.interruptionLevel = .timeSensitive
            content.categoryIdentifier = NudgeNotification.category
            content.userInfo = [NudgeNotification.reminderKey: reminder.id.uuidString,
                                NudgeNotification.dueKey: reminder.nextDue.timeIntervalSince1970]
            content.threadIdentifier = reminder.id.uuidString
            let interval = max(fireDate.timeIntervalSinceNow, 1)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: "\(reminder.id.uuidString)-\(index)", content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    /// Schedules one alarm. Called again by the alarm's Stop button if the reminder still isn't done.
    @discardableResult
    static func scheduleAlarm(for reminder: Reminder, at date: Date) async -> UUID? {
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: reminder.title),
            secondaryButton: AlarmButton(text: "Done", textColor: .white, systemImageName: "checkmark.circle.fill"),
            secondaryButtonBehavior: .custom
        )
        let attributes = AlarmAttributes<NudgeAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: NudgeAlarmMetadata(reminderID: reminder.id, title: reminder.title, symbol: reminder.symbol),
            tintColor: .orange
        )
        let id = UUID()
        let configuration = AlarmManager.AlarmConfiguration<NudgeAlarmMetadata>.alarm(
            schedule: .fixed(date),
            attributes: attributes,
            stopIntent: AlarmStoppedIntent(reminderID: reminder.id.uuidString),
            secondaryIntent: MarkDoneIntent(reminderID: reminder.id.uuidString, dueAt: reminder.nextDue.timeIntervalSince1970),
            sound: .default
        )
        do {
            _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
            return id
        } catch {
            return nil
        }
    }
}
