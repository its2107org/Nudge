import Foundation

/// How often a reminder comes round.
enum ReminderSchedule: Codable, Hashable {
    /// A fixed gap, e.g. every 84 hours (3½ days) for a twice-weekly injection.
    case every(hours: Double)
    /// Chosen days of the week at a set time. Weekdays use Calendar numbering (1 = Sunday).
    case weekdays(days: [Int], hour: Int, minute: Int)

    var summary: String {
        switch self {
        case .every(let hours):
            let text = ReminderSchedule.describe(hours: hours)
            return "Every \(text == "1 day" ? "day" : text)"
        case .weekdays(let days, let hour, let minute):
            let symbols = Calendar.current.shortWeekdaySymbols
            let names = days.sorted().compactMap { (1...7).contains($0) ? symbols[$0 - 1] : nil }
            var comps = DateComponents()
            comps.hour = hour
            comps.minute = minute
            let time = Calendar.current.date(from: comps).map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
            if names.count == 7 { return "Every day at \(time)" }
            return "\(names.joined(separator: ", ")) at \(time)"
        }
    }

    static func describe(hours: Double) -> String {
        let totalHours = Int(hours.rounded())
        let days = totalHours / 24
        let rest = totalHours % 24
        if days == 0 { return "\(rest) hour\(rest == 1 ? "" : "s")" }
        if rest == 0 { return days == 1 ? "1 day" : "\(days) days" }
        if rest == 12 { return "\(days)½ days" }
        return "\(days) day\(days == 1 ? "" : "s") \(rest) hour\(rest == 1 ? "" : "s")"
    }
}

struct Reminder: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var symbol: String = "bell.fill"
    var schedule: ReminderSchedule
    /// When this reminder is next due. Stays in the past (overdue) until it is marked done.
    var nextDue: Date
    /// How many minutes between repeat alerts until it is marked done.
    var nagMinutes: Int = 5
    /// Ring like a proper alarm (sounds even on silent).
    var useAlarm: Bool = true
    var isPaused: Bool = false

    // Injection site rotation
    var trackSites: Bool = false
    var sites: [String] = Reminder.defaultSites
    var lastSite: String?

    // Pen / supply tracking
    var trackSupply: Bool = false
    var dosesPerPen: Int = 4
    var dosesLeft: Int = 4

    /// Free text such as "5 mg", saved with each log entry.
    var doseNote: String = ""

    /// AlarmKit alarms currently scheduled for this reminder.
    var alarmIDs: [UUID] = []

    /// After the alarm's Stop: don't alert again before this time (for the occurrence in `snoozedFor`),
    /// so opening the app doesn't undo a snooze.
    var snoozedUntil: Date?
    var snoozedFor: Date?

    init(id: UUID = UUID(), title: String, symbol: String = "bell.fill", schedule: ReminderSchedule, nextDue: Date,
         nagMinutes: Int = 5, useAlarm: Bool = true, isPaused: Bool = false, trackSites: Bool = false,
         sites: [String] = Reminder.defaultSites, lastSite: String? = nil, trackSupply: Bool = false,
         dosesPerPen: Int = 4, dosesLeft: Int = 4, doseNote: String = "", alarmIDs: [UUID] = []) {
        self.id = id; self.title = title; self.symbol = symbol; self.schedule = schedule; self.nextDue = nextDue
        self.nagMinutes = nagMinutes; self.useAlarm = useAlarm; self.isPaused = isPaused; self.trackSites = trackSites
        self.sites = sites; self.lastSite = lastSite; self.trackSupply = trackSupply; self.dosesPerPen = dosesPerPen
        self.dosesLeft = dosesLeft; self.doseNote = doseNote; self.alarmIDs = alarmIDs
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, symbol, schedule, nextDue, nagMinutes, useAlarm, isPaused, trackSites, sites, lastSite
        case trackSupply, dosesPerPen, dosesLeft, doseNote, alarmIDs, snoozedUntil, snoozedFor
    }

    /// Reads saved reminders field by field, so a setting added in a later version (missing from older
    /// saves) takes its default instead of making the whole save unreadable.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        schedule = try c.decode(ReminderSchedule.self, forKey: .schedule)
        nextDue = try c.decode(Date.self, forKey: .nextDue)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "bell.fill"
        nagMinutes = try c.decodeIfPresent(Int.self, forKey: .nagMinutes) ?? 5
        useAlarm = try c.decodeIfPresent(Bool.self, forKey: .useAlarm) ?? true
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        trackSites = try c.decodeIfPresent(Bool.self, forKey: .trackSites) ?? false
        sites = try c.decodeIfPresent([String].self, forKey: .sites) ?? Reminder.defaultSites
        lastSite = try c.decodeIfPresent(String.self, forKey: .lastSite)
        trackSupply = try c.decodeIfPresent(Bool.self, forKey: .trackSupply) ?? false
        dosesPerPen = try c.decodeIfPresent(Int.self, forKey: .dosesPerPen) ?? 4
        dosesLeft = try c.decodeIfPresent(Int.self, forKey: .dosesLeft) ?? 4
        doseNote = try c.decodeIfPresent(String.self, forKey: .doseNote) ?? ""
        alarmIDs = try c.decodeIfPresent([UUID].self, forKey: .alarmIDs) ?? []
        snoozedUntil = try c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        snoozedFor = try c.decodeIfPresent(Date.self, forKey: .snoozedFor)
    }

    static let defaultSites = ["Tummy (left)", "Tummy (right)", "Left thigh", "Right thigh", "Left arm", "Right arm"]

    var isDue: Bool { !isPaused && nextDue <= Date() }

    var suggestedSite: String? {
        guard trackSites, !sites.isEmpty else { return nil }
        guard let last = lastSite, let index = sites.firstIndex(of: last) else { return sites.first }
        return sites[(index + 1) % sites.count]
    }

    var supplyWarning: String? {
        guard trackSupply else { return nil }
        if dosesLeft <= 0 { return "Pen empty: start a new pen" }
        if dosesLeft == 1 { return "Last dose in this pen: reorder soon" }
        return nil
    }

    /// The time `count` gaps after `nextDue`. Gaps of six hours or more are counted on the clock face, so 8am
    /// stays 8am and 8pm stays 8pm when the clocks change (the one gap across the change is an hour shorter or
    /// longer). Shorter gaps are counted exactly.
    private func slot(_ count: Int, every hours: Double) -> Date {
        let exact = nextDue.addingTimeInterval(Double(count) * max(hours, 0.25) * 3600)
        guard hours >= 6, count != 0 else { return exact }
        let zone = TimeZone.current
        // `exact` read as a clock with no changes, then set to the same clock time in the real time zone.
        let face = exact.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: nextDue)))
        var plain = Calendar(identifier: .gregorian)
        plain.timeZone = TimeZone(secondsFromGMT: 0)!
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        let parts = plain.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: face)
        return local.date(from: parts) ?? exact
    }

    /// The first due date after `date` that keeps the regular rhythm.
    func nextOccurrence(after date: Date) -> Date {
        switch schedule {
        case .every(let hours):
            if nextDue > date { return slot(1, every: hours) }
            // Straight to about the right step (a date far in the past mustn't mean a long loop), then the exact one.
            let step = max(hours, 0.25) * 3600
            var count = max(Int(date.timeIntervalSince(nextDue) / step) - 1, 0)
            while slot(count, every: hours) <= date { count += 1 }
            return slot(count, every: hours)
        case .weekdays(let days, let hour, let minute):
            let validDays = days.filter { (1...7).contains($0) }
            guard !validDays.isEmpty else { return date.addingTimeInterval(7 * 86400) }
            let calendar = Calendar.current
            let from = max(date, nextDue)
            var best: Date?
            for day in validDays {
                var comps = DateComponents()
                comps.weekday = day
                comps.hour = hour
                comps.minute = minute
                if let candidate = calendar.nextDate(after: from, matching: comps, matchingPolicy: .nextTime) {
                    if best == nil || candidate < best! { best = candidate }
                }
            }
            return best ?? date.addingTimeInterval(7 * 86400)
        }
    }

    /// For set days: the first matching day and time after `date` (ignoring when it's due now).
    func nextScheduledTime(after date: Date) -> Date? {
        guard case .weekdays(let days, _, _) = schedule, days.contains(where: { (1...7).contains($0) }) else { return nil }
        var probe = self
        probe.nextDue = date
        return probe.nextOccurrence(after: date)
    }

    /// The wait after back-up alert number `index` (from 0) of the `count` this reminder can have waiting: the
    /// repeat gap at first, then hourly, then spread out so they last about five days. iOS allows about 60 waiting
    /// alerts between all reminders, so the more reminders there are, the wider the later gaps.
    func backupGap(after index: Int, of count: Int) -> TimeInterval {
        let nag = TimeInterval(max(nagMinutes, 1) * 60)
        let hourly = max(nag, 3600)
        let close = min(11, count / 3)
        let middle = min(20, count / 4)
        if index < close { return nag }
        if index < close + middle { return hourly }
        let spent = Double(close) * nag + Double(middle) * hourly
        let left = Double(max(count - 1 - close - middle, 1))
        return max(nag, 4 * 3600, (5 * 86400 - spent) / left)
    }

    /// On set days: today's date (as `dayName`), if today's time had also come round when a dose due earlier was
    /// done, so that one dose covers today too. Kept with the dose as a plain date, so later changes to the
    /// reminder, or travelling, don't alter it.
    func usedUpDay(due: Date, doneAt now: Date) -> String? {
        guard case .weekdays = schedule else { return nil }
        let today = Calendar.current.startOfDay(for: now)
        guard let slot = nextScheduledTime(after: max(due, today.addingTimeInterval(-1))), slot <= now else { return nil }
        return Self.dayName(now)
    }

    /// A day as "2027-01-12", where you are now.
    static func dayName(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The latest scheduled time at or before `date` (for "every N hours": counted from `nextDue`).
    func previousScheduledTime(atOrBefore date: Date) -> Date? {
        switch schedule {
        case .every(let hours):
            guard nextDue <= date else { return nil }
            let step = max(hours, 0.25) * 3600
            var count = max(Int(date.timeIntervalSince(nextDue) / step) - 1, 0)
            while slot(count + 1, every: hours) <= date { count += 1 }
            return slot(count, every: hours)
        case .weekdays(let days, let hour, let minute):
            let calendar = Calendar.current
            for back in 0..<8 {
                guard let day = calendar.date(byAdding: .day, value: -back, to: date),
                      let slot = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
                if slot <= date, days.contains(calendar.component(.weekday, from: slot)) { return slot }
            }
            return nil
        }
    }

    /// Done for an overdue dose when the next one is close: within a quarter of the gap that leads up to
    /// it (the gap from the scheduled time before it). Like the usual advice for a missed dose when it's
    /// nearly time for the next, it counts as that next dose and the missed one is skipped, so two never
    /// end up close together. Returns the occurrence it counts as, or nil when it's simply a late dose.
    func catchUpOccurrence(doneAt now: Date) -> Date? {
        guard nextDue <= now else { return nil }
        let following = nextOccurrence(after: now)
        guard let before = previousScheduledTime(atOrBefore: now) else { return nil }
        let gap = following.timeIntervalSince(before)
        guard gap > 0, following.timeIntervalSince(now) < gap / 4 else { return nil }
        return following
    }

    static func injectionPreset() -> Reminder {
        // Default first dose: next Sunday at 8am, then every 3½ days (Sun 8am, Wed 8pm).
        var comps = DateComponents()
        comps.weekday = 1
        comps.hour = 8
        comps.minute = 0
        let first = Calendar.current.nextDate(after: Date(), matching: comps, matchingPolicy: .nextTime) ?? Date().addingTimeInterval(86400)
        return Reminder(
            title: "Injection",
            symbol: "syringe.fill",
            schedule: .every(hours: 84),
            nextDue: first,
            nagMinutes: 5,
            useAlarm: true,
            trackSites: true,
            trackSupply: true,
            dosesPerPen: 4,
            dosesLeft: 4
        )
    }
}

struct LogEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var reminderID: UUID
    var title: String
    var dueDate: Date
    var doneDate: Date
    var site: String?
    var doseNote: String?
    /// The spot was Nudge's suggestion, not chosen (Done from a banner, widget, alarm or Siri).
    var siteSuggestedOnly: Bool?
    /// An earlier dose that was missed and skipped because this one was nearer the next time.
    var skippedDue: Date?
    // How the reminder was before this Done, so it can be undone.
    var previousNextDue: Date?
    var previousLastSite: String?
    var previousDosesLeft: Int?
    var resultingNextDue: Date?
    var resultingDosesLeft: Int?
    var resultingLastSite: String?
    /// On set days: the day this dose covered as well as its own (see `Reminder.usedUpDay`).
    var usedUpDay: String?
}

extension Array where Element == LogEntry {
    /// For one reminder's log, on set days: the earliest a changed reminder may come round, so a new time or new
    /// days never bring back a day already done, or a dose soon after the last one. The distant past if nothing
    /// is in the way.
    func firstFreeTime(now: Date) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? .distantPast
        // Never within six hours of the last one taken.
        let spaced = map(\.doneDate).max()?.addingTimeInterval(6 * 3600) ?? .distantPast
        // A dose for today or later uses up its day (an old dose doesn't hold anything back).
        if let lastDay = map({ calendar.startOfDay(for: $0.dueDate) }).max(), lastDay >= today {
            return Swift.max(spaced, calendar.date(byAdding: .day, value: 1, to: lastDay) ?? .distantPast)
        }
        // An earlier dose taken late, after today's time had come round too: today is done as well.
        if contains(where: { $0.usedUpDay == Reminder.dayName(now) }) {
            return Swift.max(spaced, tomorrow)
        }
        return spaced > now ? spaced : .distantPast
    }
}

struct NudgeData: Codable {
    var reminders: [Reminder] = []
    var log: [LogEntry] = []
    /// When this copy was saved: the newer of the keychain and the back-up file wins.
    var savedAt: Date?
    /// The time zone the set-day due times were worked out in.
    var timeZone: String?

    init(reminders: [Reminder] = [], log: [LogEntry] = [], savedAt: Date? = nil) {
        self.reminders = reminders; self.log = log; self.savedAt = savedAt
    }

    private enum CodingKeys: String, CodingKey { case reminders, log, savedAt, timeZone }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Every save has had both lists: without them it's not a real save (never read as "no reminders").
        reminders = try c.decode([Reminder].self, forKey: .reminders)
        log = try c.decode([LogEntry].self, forKey: .log)
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
    }
}
