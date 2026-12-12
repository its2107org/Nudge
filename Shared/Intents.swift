import AppIntents
import Foundation
import WidgetKit
import AlarmKit

// MARK: - Buttons on the widget and the alarm

/// "Done" from the widget, the alarm screen or a notification.
/// It's a LiveActivityIntent so it always runs inside the app, which owns the alarms.
struct MarkDoneIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Mark Reminder Done"
    static var isDiscoverable = false

    @Parameter(title: "Reminder ID")
    var reminderID: String

    init() {}

    /// The due time (seconds since 1970) of the occurrence an alarm rang for; 0 from the widget.
    @Parameter(title: "Due at")
    var dueAt: Double

    init(reminderID: String, dueAt: Double = 0) {
        self.reminderID = reminderID
        self.dueAt = dueAt
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: reminderID) {
            // Only counts if it's still due: a widget or alarm can be a moment out of date.
            let due = dueAt > 0 ? Date(timeIntervalSince1970: dueAt) : nil
            if ReminderStore.shared.markDoneIfDue(id, dueAt: due) != nil {
                await AlertScheduler.rescheduleAll()
            } else {
                await AlertScheduler.clearDeliveredBanners()
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// Runs when the alarm's Stop button is pressed. If the reminder still isn't done,
/// the alarm is set to ring again after the nag gap.
struct AlarmStoppedIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Alarm Stopped"
    static var isDiscoverable = false

    @Parameter(title: "Reminder ID")
    var reminderID: String

    init() {}

    init(reminderID: String) {
        self.reminderID = reminderID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let store = ReminderStore.shared
        store.reload()
        if let id = UUID(uuidString: reminderID), let reminder = store.reminder(id), reminder.isDue {
            let next = Date().addingTimeInterval(TimeInterval(max(reminder.nagMinutes, 1) * 60))
            if let alarmID = await AlertScheduler.scheduleAlarm(for: reminder, at: next) {
                store.setAlarmIDs(reminder.alarmIDs + [alarmID], for: id)
            }
        }
        return .result()
    }
}

