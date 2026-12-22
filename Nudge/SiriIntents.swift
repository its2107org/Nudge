import AppIntents
import Foundation

// MARK: - Reminder as something Siri and Shortcuts can talk about

struct ReminderEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Reminder"
    static var defaultQuery = ReminderQuery()

    var id: UUID
    var title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct ReminderQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [ReminderEntity] {
        ReminderStore.shared.reload()
        return ReminderStore.shared.reminders
            .filter { identifiers.contains($0.id) }
            .map { ReminderEntity(id: $0.id, title: $0.title) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ReminderEntity] {
        ReminderStore.shared.reload()
        return ReminderStore.shared.reminders.map { ReminderEntity(id: $0.id, title: $0.title) }
    }
}

// MARK: - Siri and Shortcuts

extension ReminderStore {
    /// Reads the reminders afresh and, after travelling, puts their times right (and the alerts with them).
    func refreshAfterTravel() async {
        reload()
        let before = data.reminders.map(\.nextDue)
        realignToTimeZone()
        if data.reminders.map(\.nextDue) != before { await AlertScheduler.rescheduleAll() }
    }
}

struct MarkNextDoneIntent: AppIntent {
    static var title: LocalizedStringResource = "Mark Done"
    static var description = IntentDescription("Ticks off a reminder that's due. If you don't say which, it ticks off the one that's due now.")

    @Parameter(title: "Reminder")
    var reminder: ReminderEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = ReminderStore.shared
        await store.refreshAfterTravel()
        if store.unreadable {
            return .result(dialog: "Nudge can't read your reminders until you unlock your iPhone. Nothing was ticked off.")
        }
        guard !store.reminders.isEmpty else {
            return .result(dialog: "You don't have any reminders set up yet.")
        }
        let target: Reminder
        if let reminder {
            guard let named = store.reminder(reminder.id) else {
                return .result(dialog: "I couldn't find that reminder. Nothing was ticked off.")
            }
            target = named
        } else {
            // Only ever one that's due now: Siri never ticks off a dose that isn't due yet.
            let due = store.dueNow
            guard let first = due.first else {
                var message = "Nothing is due right now, so nothing was ticked off."
                if let next = store.mostUrgent {
                    message += " \(next.title) is next, \(next.nextDue.formatted(date: .abbreviated, time: .shortened))."
                }
                return .result(dialog: IntentDialog(stringLiteral: message))
            }
            if due.count > 1 {
                let names = due.map(\.title).joined(separator: " and ")
                return .result(dialog: IntentDialog(stringLiteral: "\(names) are both due. Say which one you've done, for example \"Mark \(first.title) done in Nudge\". Nothing was ticked off."))
            }
            target = first
        }
        if target.isPaused {
            return .result(dialog: IntentDialog(stringLiteral: "\(target.title) is paused, so nothing was ticked off."))
        }
        guard target.isDue else {
            return .result(dialog: IntentDialog(stringLiteral: "\(target.title) isn't due until \(target.nextDue.formatted(date: .abbreviated, time: .shortened)). To mark it done early, open Nudge. Nothing was ticked off."))
        }
        guard let updated = store.markDoneIfDue(target.id, dueAt: target.nextDue) else {
            return .result(dialog: IntentDialog(stringLiteral: "\(target.title) wasn't ticked off: it may already have been done. Check Nudge."))
        }
        await AlertScheduler.rescheduleAll()
        var message = "Done. \(target.title) is ticked off."
        if let entry = store.log.first(where: { $0.reminderID == target.id }) {
            if let skipped = entry.skippedDue {
                message += " The missed \(skipped.formatted(date: .abbreviated, time: .shortened)) dose was skipped, because the next one was nearly due."
            }
            if let site = entry.site {
                message += entry.siteSuggestedOnly == true ? " Suggested spot: \(site) (logged as a suggestion)." : " Spot: \(site)."
            }
        }
        message += " Next one is \(updated.nextDue.formatted(.relative(presentation: .named)))."
        if let warning = updated.supplyWarning { message += " \(warning)." }
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

struct NextReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "When's My Next Reminder"
    static var description = IntentDescription("Tells you when your next reminder is due.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = ReminderStore.shared
        await store.refreshAfterTravel()
        if store.unreadable {
            return .result(dialog: "Nudge can't read your reminders until you unlock your iPhone.")
        }
        guard let next = store.mostUrgent else {
            return .result(dialog: "You don't have any reminders set up yet.")
        }
        let message: String
        if next.isDue {
            message = "\(next.title) is due now."
        } else {
            message = "\(next.title) is next, \(next.nextDue.formatted(date: .abbreviated, time: .shortened))."
        }
        var full = message
        if let site = next.suggestedSite { full += " Suggested spot: \(site)." }
        return .result(dialog: IntentDialog(stringLiteral: full))
    }
}

struct NudgeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: MarkNextDoneIntent(),
            phrases: [
                "Mark \(.applicationName) done",
                "Tick off \(.applicationName)",
                "Mark \(\.$reminder) done in \(.applicationName)",
                "I've done my \(\.$reminder) in \(.applicationName)",
            ],
            shortTitle: "Mark Done",
            systemImageName: "checkmark.circle.fill"
        )
        AppShortcut(
            intent: NextReminderIntent(),
            phrases: [
                "When's my next \(.applicationName)",
                "What's next in \(.applicationName)",
            ],
            shortTitle: "What's Next",
            systemImageName: "calendar.badge.clock"
        )
    }
}
