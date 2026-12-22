import Foundation

// Checks of when reminders come round, run on the build machine in New York time (see check.yml).

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "ok  " : "FAIL") \(name)\(ok || detail.isEmpty ? "" : " (\(detail))")")
    if !ok { failures += 1 }
}
func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}
func reminder(every hours: Double, due: Date) -> Reminder {
    var r = Reminder.injectionPreset()
    r.schedule = .every(hours: hours)
    r.nextDue = due
    return r
}

check("running in New York time", TimeZone.current.identifier == "America/New_York", TimeZone.current.identifier)

// Twice a week, ordinary weeks: Wednesday 8pm, Sunday 8am, each 84 hours apart.
let ordinary = reminder(every: 84, due: date(2027, 1, 3, 8))
check("Sun 8am then Wed 8pm", ordinary.nextOccurrence(after: date(2027, 1, 3, 8, 5)) == date(2027, 1, 6, 20))
check("exactly 84 hours apart", ordinary.nextOccurrence(after: date(2027, 1, 3, 8)).timeIntervalSince(ordinary.nextDue) == 84 * 3600)
check("done early moves on one gap", ordinary.nextOccurrence(after: date(2027, 1, 2, 20)) == date(2027, 1, 6, 20))
check("two weeks late keeps the rhythm", ordinary.nextOccurrence(after: date(2027, 1, 18, 9)) == date(2027, 1, 20, 20))

// The clocks go forward on Sunday 14 March 2027 and back on Sunday 7 November 2027, both at 2am.
let spring = reminder(every: 84, due: date(2027, 3, 10, 20))
check("8am stays 8am in March", spring.nextOccurrence(after: date(2027, 3, 10, 20, 5)) == date(2027, 3, 14, 8))
check("8pm stays 8pm after March", spring.nextOccurrence(after: date(2027, 3, 14, 8, 5)) == date(2027, 3, 17, 20))
let autumn = reminder(every: 84, due: date(2027, 11, 3, 20))
check("8am stays 8am in November", autumn.nextOccurrence(after: date(2027, 11, 3, 20, 5)) == date(2027, 11, 7, 8))
check("a year on, still on time", spring.nextOccurrence(after: date(2028, 3, 8, 9)) == date(2028, 3, 8, 20))

// The latest time at or before now, across the change.
check("latest one is the March 8am", spring.previousScheduledTime(atOrBefore: date(2027, 3, 14, 8)) == date(2027, 3, 14, 8))
check("a minute before, it's the one before", spring.previousScheduledTime(atOrBefore: date(2027, 3, 14, 7, 59)) == date(2027, 3, 10, 20))
check("nothing before the first", spring.previousScheduledTime(atOrBefore: date(2027, 3, 10, 19)) == nil)

// A late dose: near the next one it counts as that one, otherwise it's just late.
check("an hour late is just late", spring.catchUpOccurrence(doneAt: date(2027, 3, 10, 21)) == nil)
check("close to the next counts as the next", spring.catchUpOccurrence(doneAt: date(2027, 3, 14, 1)) == date(2027, 3, 14, 8))

// Every step along the way, over two years: always forward, always 8am or 8pm, never far from 84 hours.
var walk = ordinary
var steady = true
for _ in 0..<210 {
    let next = walk.nextOccurrence(after: walk.nextDue)
    let hour = Calendar.current.component(.hour, from: next)
    let gap = next.timeIntervalSince(walk.nextDue) / 3600
    if !(hour == 8 || hour == 20) || gap < 83 || gap > 85 || walk.previousScheduledTime(atOrBefore: next) != next { steady = false }
    walk.nextDue = next
}
check("two years of 8am and 8pm", steady)

// Short gaps are counted exactly, also across a change.
let short = reminder(every: 2, due: date(2027, 3, 14, 1))
check("every 2 hours stays 2 hours", short.nextOccurrence(after: date(2027, 3, 14, 1)).timeIntervalSince(short.nextDue) == 7200)

// Set days.
var days = ordinary
days.schedule = .weekdays(days: [2, 5], hour: 9, minute: 0)
days.nextDue = date(2027, 3, 11, 9)
check("Mon and Thu 9am across March", days.nextOccurrence(after: date(2027, 3, 11, 9, 5)) == date(2027, 3, 15, 9))

// Changing the time of a daily reminder never brings back a day already done.
func dose(due: Date, done: Date) -> LogEntry { LogEntry(reminderID: ordinary.id, title: "", dueDate: due, doneDate: done) }
let tuesday = date(2027, 1, 12, 8, 10)
check("Monday's taken late on Tuesday uses up Tuesday",
      [dose(due: date(2027, 1, 11, 8), done: date(2027, 1, 12, 8, 5))]
        .firstFreeDay(nextDue: date(2027, 1, 13, 8), now: tuesday) == date(2027, 1, 13))
check("taken just after midnight leaves Tuesday's",
      [dose(due: date(2027, 1, 11, 23), done: date(2027, 1, 12, 0, 30))]
        .firstFreeDay(nextDue: date(2027, 1, 12, 23), now: tuesday) == .distantPast)
check("Tuesday's own dose uses up Tuesday",
      [dose(due: date(2027, 1, 12, 8), done: date(2027, 1, 12, 8, 5))]
        .firstFreeDay(nextDue: date(2027, 1, 13, 8), now: tuesday) == date(2027, 1, 13))
check("Wednesday's done early uses up Wednesday",
      [dose(due: date(2027, 1, 13, 8), done: date(2027, 1, 12, 8, 5))]
        .firstFreeDay(nextDue: date(2027, 1, 14, 8), now: tuesday) == date(2027, 1, 14))
check("yesterday's dose holds nothing back",
      [dose(due: date(2027, 1, 11, 8), done: date(2027, 1, 11, 8, 5))]
        .firstFreeDay(nextDue: date(2027, 1, 13, 8), now: tuesday) == .distantPast)

print(failures == 0 ? "All reminder-time checks passed" : "\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
