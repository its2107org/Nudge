import Foundation
import Security
import WidgetKit

/// Saves everything in a keychain item shared by the app and its widget.
/// A shared keychain group needs no extra setup in the Apple developer portal,
/// unlike an App Group.
enum SharedStorage {
    private static let service = "Nudge"
    private static let account = "data"

    private static var accessGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "NudgeKeychainGroup") as? String
    }

    private static var fallbackURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("nudge.json")
    }

    private static func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = accessGroup, !group.isEmpty, !group.contains("$(") {
            query[kSecAttrAccessGroup as String] = group
        }
        return query
    }

    /// What reading the saved data found.
    enum LoadResult {
        case found(NudgeData)
        /// Nothing saved yet (a fresh install).
        case empty
        /// Saved data exists but can't be read just now (iPhone not unlocked since restart) or is damaged.
        /// Nothing may be saved over it, and alerts mustn't be rebuilt from it.
        case unreadable
    }

    static func load() -> NudgeData {
        if case .found(let data) = loadChecked() { return data }
        return NudgeData()
    }

    static func loadChecked() -> LoadResult {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        var keychain: NudgeData?
        var keychainBroken = false
        if status == errSecSuccess, let data = result as? Data {
            if let decoded = try? JSONDecoder().decode(NudgeData.self, from: data) { keychain = decoded } else { keychainBroken = true }
        } else if status != errSecItemNotFound {
            keychainBroken = true
        }
        var file: NudgeData?
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            // A back-up file that's there but can't be read or understood: never treat it as "nothing saved".
            guard let bytes = try? Data(contentsOf: fallbackURL),
                  let decoded = try? JSONDecoder().decode(NudgeData.self, from: bytes) else { return .unreadable }
            file = decoded
        }
        // A save that couldn't reach the keychain went to the back-up file: whichever was saved later wins,
        // so an older keychain copy can't bring back a dose already marked done.
        switch (keychain, file) {
        case let (k?, f?): return .found((f.savedAt ?? .distantPast) > (k.savedAt ?? .distantPast) ? f : k)
        case let (k?, nil): return .found(k)
        case let (nil, f?): return keychainBroken ? .unreadable : .found(f)
        case (nil, nil): return keychainBroken ? .unreadable : .empty
        }
    }

    /// Returns false if it couldn't be saved anywhere.
    @discardableResult
    static func save(_ value: NudgeData) -> Bool {
        var value = value
        value.savedAt = Date()
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let query = baseQuery()
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add.merge(attributes) { _, new in new }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status == errSecSuccess {
            // The keychain has the newest copy now; an older back-up file must not win later.
            try? FileManager.default.removeItem(at: fallbackURL)
            return true
        }
        return (try? data.write(to: fallbackURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }
}

/// The one place that reads and changes reminders. Used by the app, widget buttons, Siri and alarms.
@MainActor
final class ReminderStore: ObservableObject {
    static let shared = ReminderStore()

    @Published private(set) var data: NudgeData
    /// The saved data couldn't be read (iPhone locked since restart, or damaged): nothing is saved over it
    /// and alerts are left as they are until it can be read.
    @Published private(set) var unreadable = false

    /// What was last read or saved, to go back to when a change can't be saved.
    private var lastSaved = NudgeData()

    private init() {
        data = NudgeData()
        reload()
    }

    var reminders: [Reminder] {
        data.reminders.sorted { a, b in
            if a.isPaused != b.isPaused { return !a.isPaused }
            return a.nextDue < b.nextDue
        }
    }

    var log: [LogEntry] { data.log.sorted { $0.doneDate > $1.doneDate } }

    func reload() {
        switch SharedStorage.loadChecked() {
        case .found(let loaded): data = loaded; lastSaved = loaded; unreadable = false
        case .empty: data = NudgeData(); lastSaved = data; unreadable = false
        case .unreadable: unreadable = true   // keep what's in memory
        }
    }

    func reminder(_ id: UUID) -> Reminder? {
        data.reminders.first { $0.id == id }
    }

    /// The reminder that most needs doing: the most overdue, else the next one coming up.
    var mostUrgent: Reminder? {
        reminders.first { !$0.isPaused }
    }

    /// Reminders due now (not paused), most overdue first.
    var dueNow: [Reminder] {
        reminders.filter(\.isDue)
    }

    @discardableResult
    func upsert(_ reminder: Reminder) -> Bool {
        guard !unreadable else { return false }
        let shouldReloadWidgets: Bool
        if let index = data.reminders.firstIndex(where: { $0.id == reminder.id }) {
            shouldReloadWidgets = Self.widgetStateChanged(from: data.reminders[index], to: reminder)
            data.reminders[index] = reminder
        } else {
            shouldReloadWidgets = true
            data.reminders.append(reminder)
        }
        return persist(reloadWidgets: shouldReloadWidgets)
    }

    /// Returns false if it couldn't be saved (then nothing is deleted).
    @discardableResult
    func delete(_ id: UUID) -> Bool {
        reload()
        guard !unreadable else { return false }
        let countBefore = data.reminders.count
        data.reminders.removeAll { $0.id == id }
        return persist(reloadWidgets: data.reminders.count != countBefore)
    }

    /// Returns false if it couldn't be saved (then nothing is deleted).
    @discardableResult
    func deleteLog(_ id: UUID) -> Bool {
        reload()
        guard !unreadable else { return false }
        data.log.removeAll { $0.id == id }
        return persist(reloadWidgets: false)
    }

    /// Marks a reminder as done. `restartFromNow` moves the rhythm so the next one is a full gap from now.
    /// `chosenSite`: the spot was picked by the person (not just Nudge's suggestion).
    /// `catchUp`: for an overdue dose done nearer the next one, count it as that next one (the missed dose is
    /// skipped, so two doses never end up close together). Defaults to on; the Done sheet lets you choose.
    @discardableResult
    /// `countAs`: the upcoming dose the Done sheet offered to count this as (checked again here: it must still
    /// be later than the missed one and no later than the next one now).
    func markDone(_ id: UUID, site: String? = nil, restartFromNow: Bool = false, catchUp: Bool = true,
                  countAs: Date? = nil, at now: Date = Date()) -> Reminder? {
        guard realignToTimeZone() else { return nil }
        reload()
        guard !unreadable, var reminder = reminder(id) else { return nil }
        let before = reminder
        let usedSite = site ?? reminder.suggestedSite
        var dueDate = reminder.nextDue
        var skipped: Date?
        var counted: Date?
        if !restartFromNow {
            if let countAs {
                // Still the dose it should count as now: the next one, or (if its time has just come) the
                // latest one. Anything else is out of date: nothing is recorded, so it can be chosen again.
                let upcoming = reminder.nextOccurrence(after: now)
                let latest = reminder.previousScheduledTime(atOrBefore: now)
                let current = countAs > now ? abs(countAs.timeIntervalSince(upcoming)) < 1
                                            : latest.map { abs(countAs.timeIntervalSince($0)) < 1 } ?? false
                guard reminder.nextDue <= now, countAs > reminder.nextDue, current else { return nil }
                counted = countAs
            } else if catchUp {
                counted = reminder.catchUpOccurrence(doneAt: now)
            }
        }
        if let counted {
            skipped = reminder.nextDue
            dueDate = counted
            reminder.nextDue = counted
        }
        if let usedSite { reminder.lastSite = usedSite }
        if reminder.trackSupply {
            // Never below empty, and never a new pen assumed: "Start a new pen" says when one is started.
            reminder.dosesLeft = max(reminder.dosesLeft - 1, 0)
        }
        if restartFromNow, case .every(let hours) = reminder.schedule {
            reminder.nextDue = now.addingTimeInterval(hours * 3600)
        } else {
            reminder.nextDue = reminder.nextOccurrence(after: now)
        }
        reminder.snoozedUntil = nil
        reminder.snoozedFor = nil
        data.log.append(LogEntry(
            reminderID: reminder.id,
            title: reminder.title,
            dueDate: dueDate,
            doneDate: now,
            site: usedSite,
            doseNote: reminder.doseNote.isEmpty ? nil : reminder.doseNote,
            siteSuggestedOnly: usedSite != nil && site == nil ? true : nil,
            skippedDue: skipped,
            previousNextDue: before.nextDue,
            previousLastSite: before.lastSite,
            previousDosesLeft: before.trackSupply ? before.dosesLeft : nil,
            resultingNextDue: reminder.nextDue,
            resultingDosesLeft: reminder.trackSupply ? reminder.dosesLeft : nil,
            resultingLastSite: reminder.lastSite,
            usedUpDay: before.usedUpDay(due: dueDate, doneAt: now)
        ))
        if data.log.count > 1000 {
            data.log.sort { $0.doneDate < $1.doneDate }
            data.log.removeFirst(data.log.count - 1000)
        }
        // Only report it done if it was really saved.
        guard upsert(reminder) else { return nil }
        return reminder
    }

    /// "Done" from a notification, the alarm screen, the widget or Siri. These only ever count a dose that is
    /// due, so if it isn't due any more (already done in the app, or from another banner), nothing is logged:
    /// an old banner can never record a second dose or skip the next one. `dueAt` is the due time the
    /// banner, alarm or widget was showing, when known: it must be exactly the occurrence due now.
    @discardableResult
    func markDoneIfDue(_ id: UUID, dueAt: Date? = nil, at now: Date = Date()) -> Reminder? {
        guard realignToTimeZone() else { return nil }
        reload()
        guard let reminder = reminder(id), !reminder.isPaused else { return nil }
        if let dueAt {
            // Exactly this occurrence (saved times round-trip to well under a second), and it must be due.
            guard abs(reminder.nextDue.timeIntervalSince(dueAt)) < 1, reminder.nextDue <= now.addingTimeInterval(1) else { return nil }
        } else {
            guard reminder.nextDue <= now.addingTimeInterval(1) else { return nil }
        }
        return markDone(id, at: now)
    }

    /// The most recent Done for this reminder can be undone while nothing has changed since.
    func canUndo(_ entry: LogEntry) -> Bool {
        guard let resulting = entry.resultingNextDue, entry.previousNextDue != nil,
              let reminder = reminder(entry.reminderID), reminder.nextDue == resulting,
              // Nothing else changed since (a new pen, a different spot): Undo would put those back wrongly.
              entry.resultingDosesLeft == (reminder.trackSupply ? reminder.dosesLeft : nil),
              entry.resultingLastSite == reminder.lastSite,
              entry.previousDosesLeft.map({ $0 <= reminder.dosesPerPen }) ?? true else { return false }
        let latest = data.log.filter { $0.reminderID == entry.reminderID }.max { $0.doneDate < $1.doneDate }
        return latest?.id == entry.id
    }

    /// Puts the reminder back as it was before this Done (when it's due, spot, pen count) and removes the entry.
    @discardableResult
    func undo(_ entryID: UUID) -> Bool {
        reload()
        guard !unreadable, let entry = data.log.first(where: { $0.id == entryID }), canUndo(entry),
              var reminder = reminder(entry.reminderID), let previous = entry.previousNextDue else { return false }
        reminder.nextDue = previous
        reminder.lastSite = entry.previousLastSite
        if let doses = entry.previousDosesLeft { reminder.dosesLeft = doses }
        data.log.removeAll { $0.id == entryID }
        return upsert(reminder)
    }

    /// The alarm's Stop: alert again for this occurrence only after the repeat gap.
    func snooze(_ id: UUID, until date: Date) {
        reload()
        guard !unreadable, var reminder = reminder(id), reminder.isDue else { return }
        reminder.snoozedUntil = date
        reminder.snoozedFor = reminder.nextDue
        if let index = data.reminders.firstIndex(where: { $0.id == id }) { data.reminders[index] = reminder }
        persist(reloadWidgets: false)
    }

    /// After a time-zone change (travel), reminders on set days keep their day and move to that time where
    /// you are now (8 AM stays 8 AM local). If that time has already passed here, the dose is due now rather
    /// than quietly skipped.
    /// Returns false if the reminders couldn't be read or the change couldn't be saved (then nothing that
    /// depends on it should go ahead).
    @discardableResult
    func realignToTimeZone() -> Bool {
        reload()
        guard !unreadable else { return false }
        // The time zone the due times were worked out in is kept with the reminders themselves, so the app,
        // the widget and Siri all agree on it. (Earlier versions kept it in the app's own settings.)
        let current = TimeZone.current
        let previousID = data.timeZone ?? UserDefaults.standard.string(forKey: "NudgeLastTimeZone")
        guard let previousID, previousID != current.identifier, let previous = TimeZone(identifier: previousID) else {
            if data.timeZone == nil {
                data.timeZone = current.identifier
                if !data.reminders.isEmpty { return persist(reloadWidgets: false) }
            }
            return true
        }
        let now = Date()
        var oldCalendar = Calendar.current
        oldCalendar.timeZone = previous
        var newCalendar = Calendar.current
        newCalendar.timeZone = current
        for index in data.reminders.indices {
            var reminder = data.reminders[index]
            guard case .weekdays(_, let hour, let minute) = reminder.schedule, !reminder.isPaused,
                  reminder.nextDue > now else { continue }
            // The day it was due on, as it was where you were, at the same clock time where you are now.
            var parts = oldCalendar.dateComponents([.year, .month, .day], from: reminder.nextDue)
            parts.hour = hour
            parts.minute = minute
            parts.second = 0
            if let realigned = newCalendar.date(from: parts) {
                reminder.nextDue = realigned
                data.reminders[index] = reminder
            }
        }
        data.timeZone = current.identifier
        return persist(reloadWidgets: true)
    }

    /// For set days (one dose a day): the earliest a changed reminder may come round, so changing the days or time
    /// never brings back a day already done.
    func firstFreeTime(for id: UUID, now: Date = Date()) -> Date {
        data.log.filter { $0.reminderID == id }.firstFreeTime(now: now)
    }

    /// Returns false if it couldn't be saved.
    @discardableResult
    func startNewPen(_ id: UUID) -> Bool {
        reload()
        guard var reminder = reminder(id) else { return false }
        reminder.dosesLeft = reminder.dosesPerPen
        return upsert(reminder)
    }

    func setAlarmIDs(_ ids: [UUID], for id: UUID) {
        reload()
        guard !unreadable, var reminder = reminder(id) else { return }
        reminder.alarmIDs = ids
        if let index = data.reminders.firstIndex(where: { $0.id == id }) {
            data.reminders[index] = reminder
        }
        persist(reloadWidgets: false)
    }

    /// Returns false if it couldn't be saved; what's shown then goes back to what is really saved.
    @discardableResult
    private func persist(reloadWidgets: Bool) -> Bool {
        // Never save over data that couldn't be read (that would wipe it).
        guard !unreadable else { return false }
        // The first reminder ever saved notes where you are, so the first trip after it is noticed.
        if data.timeZone == nil, UserDefaults.standard.string(forKey: "NudgeLastTimeZone") == nil {
            data.timeZone = TimeZone.current.identifier
        }
        guard SharedStorage.save(data) else {
            data = lastSaved
            reload()
            return false
        }
        lastSaved = data
        if reloadWidgets {
            WidgetCenter.shared.reloadTimelines(ofKind: "NextReminder")
        }
        return true
    }

    private static func widgetStateChanged(from old: Reminder, to new: Reminder) -> Bool {
        old.title != new.title
            || old.symbol != new.symbol
            || old.nextDue != new.nextDue
            || old.isPaused != new.isPaused
            || old.suggestedSite != new.suggestedSite
            || old.supplyWarning != new.supplyWarning
            || old.sites != new.sites
    }
}
