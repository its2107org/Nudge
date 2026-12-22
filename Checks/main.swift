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

// Changing a set-days reminder never brings back a day already done, or a dose soon after the last one, and
// never hides one still to take.
func next(due: Date, done: Date, leftDue: Date? = nil, nextDue: Date, now: Date, days: [Int] = [1, 2, 3, 4, 5, 6, 7], hour: Int) -> Date? {
    var entry = LogEntry(reminderID: ordinary.id, title: "", dueDate: due, doneDate: done)
    entry.resultingNextDue = leftDue
    let log = [entry]
    var changed = ordinary
    changed.schedule = .weekdays(days: days, hour: hour, minute: 0)
    // As the edit screen does it.
    return changed.nextScheduledTime(after: max(now, log.firstFreeTime(nextDue: nextDue, now: now).addingTimeInterval(-1)))
}
// January 2027: Monday 11, Tuesday 12, Wednesday 13.
let mon8 = date(2027, 1, 11, 8), tue805 = date(2027, 1, 12, 8, 5), tue810 = date(2027, 1, 12, 8, 10)
check("taken a day late, moved to 9am: tomorrow",
      next(due: mon8, done: tue805, nextDue: date(2027, 1, 13, 8), now: tue810, hour: 9) == date(2027, 1, 13, 9))
check("then moved again to 7pm: still tomorrow",
      next(due: mon8, done: tue805, nextDue: date(2027, 1, 13, 9), now: tue810, hour: 19) == date(2027, 1, 13, 19))
check("today's taken: tomorrow",
      next(due: date(2027, 1, 12, 8), done: tue805, nextDue: date(2027, 1, 13, 8), now: tue810, hour: 9) == date(2027, 1, 13, 9))
check("tomorrow's taken early: the day after",
      next(due: date(2027, 1, 13, 8), done: tue805, nextDue: date(2027, 1, 14, 8), now: tue810, hour: 9) == date(2027, 1, 14, 9))
check("yesterday's taken on time: today",
      next(due: mon8, done: date(2027, 1, 11, 8, 5), nextDue: date(2027, 1, 13, 8), now: tue810, hour: 9) == date(2027, 1, 12, 9))
let mon23 = date(2027, 1, 11, 23), halfPast = date(2027, 1, 12, 0, 30), tue10 = date(2027, 1, 12, 10)
check("just after midnight, moved to 9pm: tonight",
      next(due: mon23, done: halfPast, nextDue: date(2027, 1, 12, 23), now: tue10, hour: 21) == date(2027, 1, 12, 21))
check("the same after a mistaken change: still tonight",
      next(due: mon23, done: halfPast, nextDue: date(2027, 1, 13, 9), now: tue10, hour: 21) == date(2027, 1, 12, 21))
check("just after midnight, today's day added: tonight",
      next(due: mon23, done: halfPast, nextDue: date(2027, 1, 13, 23), now: tue10, days: [3, 5, 7], hour: 23) == date(2027, 1, 12, 23))
check("last night's taken at 7:50am, moved to 9am: tomorrow",
      next(due: date(2027, 1, 11, 20), done: date(2027, 1, 12, 7, 50), nextDue: date(2027, 1, 12, 20), now: tue810, hour: 9)
        == date(2027, 1, 13, 9))

check("last night's 8pm taken at 8:05am, moved to 10am and back: tonight",
      next(due: date(2027, 1, 11, 20), done: tue805, leftDue: date(2027, 1, 12, 20), nextDue: date(2027, 1, 13, 10),
           now: tue810, hour: 20) == date(2027, 1, 12, 20))
check("a day late, moved twice: still tomorrow",
      next(due: mon8, done: tue805, leftDue: date(2027, 1, 13, 8), nextDue: date(2027, 1, 13, 9), now: tue810, hour: 19)
        == date(2027, 1, 13, 19))

// Done after its time was changed while it was due.
var daily = ordinary
daily.schedule = .weekdays(days: [1, 2, 3, 4, 5, 6, 7], hour: 15, minute: 0)
daily.nextDue = date(2027, 1, 12, 8)
check("due at 8am, moved to 3pm, then done: tomorrow at 3pm",
      daily.nextOccurrence(afterDoneAt: tue810, due: daily.nextDue) == date(2027, 1, 13, 15))
daily.schedule = .weekdays(days: [1, 2, 3, 4, 5, 6, 7], hour: 23, minute: 0)
daily.nextDue = mon23
check("just after midnight: tonight",
      daily.nextOccurrence(afterDoneAt: halfPast, due: mon23) == date(2027, 1, 12, 23))
daily.nextDue = date(2027, 1, 12, 23)
check("done early: the day after",
      daily.nextOccurrence(afterDoneAt: tue810, due: daily.nextDue) == date(2027, 1, 13, 23))

print(failures == 0 ? "All reminder-time checks passed" : "\(failures) checks failed")
exit(failures == 0 ? 0 : 1)
