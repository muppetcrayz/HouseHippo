"""Run focused checks against the scheduler source with the installed Swift compiler."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "HouseHippo/HouseHippoApp.swift").read_text()
model = source[source.index("struct Reminder:"):source.index("final class NotificationDelegate")]
model += "\n" + (root / "HouseHippo/Recurrence.swift").read_text()
method = source[source.index("    private func upcoming"):source.index("\n}\n\n#if !HOUSEHIPPO_TESTING")].replace("private func upcoming", "func upcoming")
checks = 'let calendar = Calendar.current\nlet oldDate = calendar.date(byAdding: .year, value: -10, to: Date())!\nfor unit in Reminder.IntervalUnit.allCases {\n    let reminder = Reminder(title: "Test", message: "", date: oldDate, frequency: .custom, interval: 3, unit: unit)\n    let dates = upcoming(reminder, count: 20)\n    precondition(dates.count == 20)\n    precondition(dates.allSatisfy { $0 > Date() })\n    precondition(zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 })\n}\nlet future = Date().addingTimeInterval(3600)\nlet one = upcoming(Reminder(title: "Future", message: "", date: future, frequency: .custom), count: 1)\nprecondition(one == [future])\nlet january = calendar.date(from: DateComponents(year: 2030, month: 1, day: 31, hour: 9))!\nlet months = upcoming(Reminder(title: "Month end", message: "", date: january, frequency: .custom, unit: .months), count: 3)\nprecondition(months.map { calendar.component(.day, from: $0) } == [31, 28, 31])\nprint("Schedule checks passed: past anchors, all interval units, ordering, future starts, and month ends.")\n'
checks += r'''
do {
    var alert = Reminder(title: "Personal", message: "", date: Date(), frequency: .daily)
    alert.kind = .notification
    for owner in Reminder.Owner.allCases {
        alert.owner = owner
        for person in [Reminder.Owner.me, .husband] {
            precondition(alert.shouldNotify(on: person) == (owner == .shared || owner == person))
        }
    }
    alert.enabled = false
    precondition(!alert.shouldNotify(on: .me) && !alert.shouldNotify(on: .husband))
    alert.enabled = true
    alert.kind = .task
    alert.allDay = true
    precondition(!alert.shouldNotify(on: .me) && !alert.shouldNotify(on: .husband))
}
print("Recipient checks passed: personal alerts stay assigned; shared alerts reach both; tasks and paused alerts stay silent.")
'''
checks += r'''
do {
    let yesterday = calendar.date(byAdding: .day, value: -1, to: Date())!
    var dailyAlert = Reminder(title: "Daily alert", message: "", date: yesterday, frequency: .daily)
    dailyAlert.kind = .notification
    precondition(!dailyAlert.isOverdue())
    dailyAlert.enabled = false
    precondition(!dailyAlert.isOverdue())
    dailyAlert.kind = .task
    precondition(dailyAlert.isOverdue())
    dailyAlert.kind = .notification
    dailyAlert.frequency = .once
    precondition(dailyAlert.isOverdue())
}
print("Daily notification checks passed: past alerts stay neutral; task and one-off overdue behavior preserved.")
'''
checks += r'''
let jan = calendar.date(from: DateComponents(year: 2030, month: 1, day: 12))!
var flexible = Reminder(title: "Filter", message: "", date: jan, frequency: .flexible)
precondition(calendar.component(.month, from: flexible.dueMonth) == 1)
flexible.lastCompleted = jan
precondition(calendar.component(.month, from: flexible.dueMonth) == 2)
precondition(calendar.component(.day, from: flexible.dueMonth) == 1)
let feb28 = calendar.date(from: DateComponents(year: 2030, month: 2, day: 28, hour: 23))!
let mar1 = calendar.date(from: DateComponents(year: 2030, month: 3, day: 1))!
precondition(!flexible.isOverdue(at: feb28))
precondition(flexible.isOverdue(at: mar1))
flexible.interval = 3
precondition(calendar.component(.month, from: flexible.dueMonth) == 4)
flexible.lastCompleted = calendar.date(from: DateComponents(year: 2030, month: 12, day: 31))!
precondition(calendar.component(.month, from: flexible.dueMonth) == 3)
precondition(calendar.component(.year, from: flexible.dueMonth) == 2031)
let encoded = try JSONEncoder().encode(flexible)
let decoded = try JSONDecoder().decode(Reminder.self, from: encoded)
precondition(decoded.history == flexible.history && decoded.dueMonth == flexible.dueMonth)
print("Flexible month checks passed: due month, grace period, quarterly repeats, year rollover and persistence.")
'''
checks += r'''
var silent = Reminder(title: "Silent task", message: "", date: Date(), frequency: .daily)
silent.allDay = true
precondition(!silent.shouldNotify)
let legacyData = try JSONEncoder().encode(silent)
let legacy = try JSONDecoder().decode(Reminder.self, from: legacyData)
precondition(legacy.kind == nil && !legacy.shouldNotify)
silent.kind = .task
precondition(!silent.shouldNotify)
silent.kind = .notification
precondition(silent.shouldNotify)
silent.enabled = false
precondition(!silent.shouldNotify)
silent.enabled = true
silent.completed = true
precondition(!silent.shouldNotify)
silent.completed = false
silent.kind = .task
silent.allDay = false
precondition(silent.shouldNotify)
silent.hasDueDate = false
precondition(!silent.shouldNotify)
silent.hasDueDate = true
silent.frequency = .anytime
precondition(!silent.shouldNotify)
silent.frequency = .flexible
precondition(!silent.shouldNotify)
silent.frequency = .daily
silent.deletedAt = Date()
precondition(!silent.shouldNotify)
print("Notification eligibility checks passed: timed tasks alert; all-day, undated, flexible, completed and deleted tasks stay silent.")
'''
checks += r'''
let nov5 = calendar.date(from: DateComponents(year: 2030, month: 11, day: 5))!
let afternoon = calendar.date(byAdding: .hour, value: 15, to: nov5)!
let nov6 = calendar.date(byAdding: .day, value: 1, to: nov5)!
var allDayTask = Reminder(title: "All day", message: "", date: nov5, frequency: .once)
precondition(allDayTask.isAllDay) // Legacy midnight values stay compatible.
precondition(!allDayTask.isOverdue(at: afternoon))
precondition(allDayTask.isOverdue(at: nov6))
precondition(allDayTask.isDueToday(at: afternoon))
precondition(!allDayTask.isDueToday(at: nov6))
allDayTask.allDay = false // Legacy imports marked midnight as timed; it is still an all-day task.
precondition(allDayTask.isAllDay && !allDayTask.isOverdue(at: afternoon))
allDayTask.date = calendar.date(byAdding: .hour, value: 9, to: nov5)!
precondition(allDayTask.isOverdue(at: afternoon))
allDayTask.hasDueDate = false
precondition(!allDayTask.isDueToday(at: afternoon) && !allDayTask.isOverdue(at: afternoon))
var tomorrow = Reminder(title: "Tomorrow", message: "", date: nov6, frequency: .once)
precondition(!tomorrow.isDueToday(at: afternoon))
tomorrow.date = calendar.date(byAdding: .day, value: -1, to: nov5)!
precondition(!tomorrow.isDueToday(at: afternoon))
var monthlyTask = Reminder(title: "Monthly", message: "", date: nov5, frequency: .flexible)
precondition(!monthlyTask.isDueToday(at: afternoon))
precondition(monthlyTask.isAvailableFlexible(at: afternoon))
precondition(!monthlyTask.isDueToday(at: calendar.date(byAdding: .month, value: 1, to: afternoon)!))
monthlyTask.completed = true
precondition(!monthlyTask.isDueToday(at: afternoon))
precondition(!Reminder.shouldImport(completed: true, hasRecurrence: false))
precondition(Reminder.shouldImport(completed: true, hasRecurrence: true))
precondition(Reminder.shouldImport(completed: false, hasRecurrence: false))
precondition(Reminder.shouldImport(completed: false, hasRecurrence: true))
print("Today checks passed: all-day grace period, legacy midnight, timed deadlines, dashboard dates, undated tasks and completed import filtering.")
'''
checks += r'''
var undated = Reminder(title: "Whenever", message: "", date: .distantPast, frequency: .anytime)
undated.hasDueDate = false
precondition(undated.isUnscheduled)
precondition(undated.summary == "Flexible · no due date")
precondition(!undated.isDueToday(at: afternoon) && !undated.isOverdue(at: afternoon))
precondition(!undated.shouldNotify)
undated.frequency = .once // Older explicit undated imports use the same display and behavior.
precondition(undated.summary == "Flexible · no due date")
let undatedCopy = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(undated))
precondition(undatedCopy.hasDueDate == false && undatedCopy.isUnscheduled)
print("Undated checks passed: no invented deadline, flexible display, legacy imports, no alerts and persistence.")
'''
checks += r'''
let tiedA = Reminder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, title: "Same", message: "", date: nov5, frequency: .once)
let tiedB = Reminder(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, title: "Same", message: "", date: nov5, frequency: .once)
precondition([tiedB, tiedA].sorted(by: Reminder.orderedBefore) == [tiedA, tiedB])
precondition([tiedA, tiedB].sorted(by: Reminder.orderedBefore) == [tiedA, tiedB])
print("Stable ordering checks passed: equal-date and equal-title tasks keep their order across reloads.")
'''
checks += r'''
var personal = Reminder(title: "Daily", message: "", date: nov5, frequency: .daily)
personal.list = "Personal Recurring"
personal.applyHouseholdListRules()
precondition(personal.list == "Personal" && personal.owner == .me && personal.frequency == .daily)
let personalOnce = personal
personal.applyHouseholdListRules()
precondition(personal == personalOnce)
var dans = Reminder(title: "Dan's task", message: "", date: nov5, frequency: .weekly)
dans.list = "Personal Recurring"
dans.owner = .husband
dans.applyHouseholdListRules(personalOwner: .husband)
precondition(dans.list == "Personal" && dans.owner == .husband && dans.frequency == .weekly)
var chores = Reminder(title: "Weekly chore", message: "", date: nov5, frequency: .weekly)
chores.list = "General Recurring"
chores.owner = .me
chores.applyHouseholdListRules()
precondition(chores.list == "Chores" && chores.owner == .shared && chores.frequency == .weekly)
for list in ["Errands", "One-Off General Tasks", "One-Off Personal Tasks"] {
    var task = Reminder(title: "Flexible", message: "", date: afternoon, frequency: .once)
    task.list = list
    task.applyHouseholdListRules()
    precondition(task.isUnscheduled && !task.isDueToday(at: afternoon) && !task.isOverdue(at: nov6))
    precondition(task.owner == (list == "One-Off Personal Tasks" ? .me : .shared))
}
var lastTime = Reminder(title: "Quarterly", message: "", date: nov5, frequency: .flexible, interval: 3)
lastTime.list = "One-Off General Tasks"
lastTime.applyHouseholdListRules()
precondition(lastTime.frequency == .flexible && lastTime.interval == 3)
print("Household list checks passed: names, personal ownership, Dan's imports, shared chores, flexible lists, LastTime preservation and idempotent correction.")
'''
checks += r'''
for frequency in [Reminder.Frequency.once, .daily, .weekly, .monthly, .custom] {
    var task = Reminder(title: "All day", message: "", date: nov5, frequency: frequency)
    task.allDay = false // Repair the interpretation of earlier midnight imports without rewriting records.
    let midnight = nov5.formatted(date: .omitted, time: .shortened)
    precondition(task.isAllDay && !task.summary.contains(midnight))
    task.allDay = true
    task.date = afternoon
    precondition(!task.summary.contains(afternoon.formatted(date: .omitted, time: .shortened)))
}
var midnightAlert = Reminder(title: "Explicit alert", message: "", date: nov5, frequency: .daily)
midnightAlert.kind = .notification
precondition(!midnightAlert.isAllDay)
precondition(midnightAlert.summary.contains(nov5.formatted(date: .omitted, time: .shortened)))
print("All-day display checks passed: one-off, daily, weekly, monthly, custom, legacy midnight and separate timed alerts.")
'''
checks += r'''
let sunday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
let tuesday = calendar.date(byAdding: .day, value: 2, to: sunday)!
let thursday = calendar.date(byAdding: .day, value: 4, to: sunday)!
let nextSunday = calendar.date(byAdding: .day, value: 7, to: sunday)!
var litter = Reminder(title: "Litter boxes", message: "", date: sunday, frequency: .weekly)
litter.selectedWeekdays = [5, 1, 3, 3, 0, 8]
litter.allDay = true
precondition(litter.weekdays == [1, 3, 5])
precondition(litter.nextWeeklyAfterCompletion(at: sunday.addingTimeInterval(12 * 3600)) == tuesday)
litter.date = tuesday
precondition(litter.nextWeeklyAfterCompletion(at: tuesday.addingTimeInterval(12 * 3600)) == thursday)
litter.date = thursday
precondition(litter.nextWeeklyAfterCompletion(at: thursday.addingTimeInterval(12 * 3600)) == nextSunday)
litter.date = sunday
precondition(litter.isDueToday(at: tuesday.addingTimeInterval(12 * 3600)))
precondition(!litter.isOverdue(at: tuesday.addingTimeInterval(12 * 3600)))
precondition(!litter.isDueToday(at: calendar.date(byAdding: .day, value: 1, to: sunday)!))
litter.lastCompleted = tuesday
precondition(!litter.isDueToday(at: tuesday.addingTimeInterval(12 * 3600)))
let restoredLitter = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(litter))
precondition(restoredLitter.weekdays == [1, 3, 5])
precondition(!litter.summary.contains(sunday.formatted(date: .omitted, time: .shortened)))
var legacyWeekly = Reminder(title: "Old weekly", message: "", date: sunday, frequency: .weekly)
precondition(legacyWeekly.weekdays == [1])
var eastern = Calendar(identifier: .gregorian)
eastern.timeZone = TimeZone(identifier: "America/New_York")!
let beforeDST = eastern.date(from: DateComponents(year: 2026, month: 3, day: 5))!
let afterDST = eastern.date(from: DateComponents(year: 2026, month: 3, day: 8))!
litter.date = beforeDST
litter.lastCompleted = nil
precondition(litter.nextWeeklyAfterCompletion(at: beforeDST.addingTimeInterval(12 * 3600), calendar: eastern) == afterDST)
print("Weekday checks passed: Sun/Tue/Thu advancement, dashboard days, completion suppression, all-day display, persistence, legacy weekly and daylight saving.")
'''
checks += r'''
for months in [1, 3, 6] {
    var repeatTask = Reminder(title: "Flexible repeat", message: "", date: jan, frequency: .flexible, interval: months)
    precondition(repeatTask.isAvailableFlexible(at: jan))
    precondition(!repeatTask.isDueToday(at: jan))
    repeatTask.markCompleted(at: jan)
    precondition(!repeatTask.completed)
    precondition(!repeatTask.isAvailableFlexible(at: jan))
    let firstHistory = repeatTask.history
    repeatTask.markCompleted(at: calendar.date(byAdding: .day, value: 1, to: jan)!)
    precondition(repeatTask.history == firstHistory) // Once per calendar month, even if tapped twice.
    let due = months == 1 ? calendar.date(byAdding: .day, value: 28, to: jan)! : calendar.date(byAdding: .month, value: months, to: calendar.dateInterval(of: .month, for: jan)!.start)!
    precondition(repeatTask.flexibleAvailableDate == due)
    precondition(repeatTask.isAvailableFlexible(at: due))
    precondition(!repeatTask.isAvailableFlexible(at: due.addingTimeInterval(-1)))
    let late = calendar.date(byAdding: .month, value: 1, to: due)!
    precondition(repeatTask.isAvailableFlexible(at: late))
    precondition(repeatTask.isOverdue(at: late))
    precondition(!repeatTask.isOnTodayDashboard(at: late))
    precondition(!repeatTask.isEligibleForTodayRandom(at: late))
    repeatTask.markCompleted(at: late)
    let nextAvailable = months == 1 ? calendar.date(byAdding: .day, value: 28, to: late)! : calendar.date(byAdding: .month, value: months, to: calendar.dateInterval(of: .month, for: late)!.start)!
    precondition(repeatTask.flexibleAvailableDate == nextAvailable)
    precondition(!repeatTask.isAvailableFlexible(at: late) && !repeatTask.isOverdue(at: late))
}
// A monthly completion late in January must stay hidden across the month boundary.
var monthlyRest = Reminder(title: "Monthly rest", message: "", date: jan, frequency: .flexible)
let jan31 = calendar.date(from: DateComponents(year: 2030, month: 1, day: 31, hour: 15))!
monthlyRest.markCompleted(at: jan31)
let ready = calendar.date(byAdding: .day, value: 28, to: jan31)!
precondition(!monthlyRest.isAvailableFlexible(at: ready.addingTimeInterval(-1)))
precondition(!monthlyRest.isOnTodayDashboard(at: ready.addingTimeInterval(-1)))
precondition(monthlyRest.isAvailableFlexible(at: ready))
monthlyRest.markCompleted(at: ready)
precondition(monthlyRest.history == [jan31, ready])
let savedMonthly = try JSONEncoder().encode(monthlyRest)
let restoredMonthly = try JSONDecoder().decode(Reminder.self, from: savedMonthly)
precondition(restoredMonthly.flexibleAvailableDate == monthlyRest.flexibleAvailableDate)
var onceFlexible = Reminder(title: "One-off", message: "", date: .distantPast, frequency: .anytime)
precondition(onceFlexible.isAvailableFlexible(at: jan))
onceFlexible.markCompleted(at: jan)
precondition(onceFlexible.completed && !onceFlexible.isAvailableFlexible(at: jan))
var futureFlexible = Reminder(title: "Future", message: "", date: calendar.date(byAdding: .month, value: 1, to: jan)!, frequency: .flexible)
let dated = Reminder(title: "Today", message: "", date: jan, frequency: .once)
let unscheduled = Reminder(title: "Whenever", message: "", date: .distantPast, frequency: .anytime)
let pool = [dated, unscheduled, futureFlexible, onceFlexible]
let todays = pool.filter { $0.isDueToday(at: jan) }
let flexibles = pool.filter { $0.isAvailableFlexible(at: jan) }
precondition(todays.map(\.id) == [dated.id])
precondition(flexibles.map(\.id) == [unscheduled.id])
precondition(Set(todays.map(\.id)).isDisjoint(with: Set(flexibles.map(\.id))))
for _ in 0..<50 { precondition(todays.randomElement()?.id == dated.id && flexibles.randomElement()?.id == unscheduled.id) }
// Timed tasks stay visible today but enter random selection only at their due time.
let evening = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: jan)!
let justBefore = evening.addingTimeInterval(-1)
for frequency: Reminder.Frequency in [.once, .daily, .weekly, .monthly, .custom] {
    var timed = Reminder(title: "Timed", message: "", date: evening, frequency: frequency)
    timed.allDay = false
    precondition(timed.isDueToday(at: justBefore))
    precondition(!timed.isEligibleForTodayRandom(at: justBefore))
    precondition(timed.isEligibleForTodayRandom(at: evening))
    precondition(timed.isEligibleForTodayRandom(at: evening.addingTimeInterval(1)))
    if frequency != .once {
        timed.date = calendar.date(byAdding: .day, value: -7, to: evening)!
        if frequency == .monthly { timed.date = calendar.date(byAdding: .month, value: -1, to: evening)! }
        precondition(!timed.isEligibleForTodayRandom(at: justBefore))
        precondition(timed.isEligibleForTodayRandom(at: evening))
    }
}
var deferredTimed = Reminder(title: "Deferred", message: "", date: evening, frequency: .once)
deferredTimed.deferredUntil = evening
precondition(!deferredTimed.isEligibleForTodayRandom(at: justBefore))
precondition(deferredTimed.isEligibleForTodayRandom(at: evening))
var allDayRandom = Reminder(title: "All day", message: "", date: jan, frequency: .once)
allDayRandom.allDay = true
precondition(allDayRandom.isEligibleForTodayRandom(at: justBefore))
allDayRandom.completed = true
precondition(!allDayRandom.isEligibleForTodayRandom(at: justBefore))
precondition(!unscheduled.isEligibleForTodayRandom(at: justBefore))
print("Today's random checks passed: future times excluded, exact due-time boundary, recurring anchors, deferred times, all-day eligibility and completed exclusions.")
print("Flexible/random checks passed: disjoint pools, completed/future exclusions, one-offs, 1/3/6 month cycles, late completions and once-per-month completion.")
'''
checks += r'''
var undoCalendar = Calendar(identifier: .gregorian)
undoCalendar.timeZone = TimeZone(identifier: "America/New_York")!
let completionDay = undoCalendar.date(from: DateComponents(year: 2030, month: 11, day: 3, hour: 23, minute: 59))!
let followingDay = undoCalendar.date(byAdding: .minute, value: 2, to: completionDay)!
for frequency: Reminder.Frequency in [.once, .daily, .weekly, .monthly, .flexible] {
    var candidate = Reminder(title: "Undo", message: "", date: completionDay, frequency: frequency)
    let originalDate = candidate.date
    candidate.markCompleted(at: completionDay, calendar: undoCalendar)
    precondition(candidate.wasCompletedToday(at: completionDay, calendar: undoCalendar))
    precondition(!candidate.wasCompletedToday(at: followingDay, calendar: undoCalendar))
    let saved = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(candidate))
    candidate = saved
    candidate.undoTodayCompletion(at: completionDay, calendar: undoCalendar)
    precondition(!candidate.completed && candidate.lastCompleted == nil && candidate.history.isEmpty)
    precondition(candidate.date == originalDate)
    precondition(!candidate.wasCompletedToday(at: completionDay, calendar: undoCalendar))
}
print("Completed-today checks passed: calendar midnight, recurring and one-off undo, original due date and saved undo state.")
'''
checks += r'''
do {
func due(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}
let monday = due(2030, 11, 4)
let tuesday = due(2030, 11, 5)
var weeklyDeferred = Reminder(title: "Weekly", message: "", date: monday, frequency: .weekly)
let originalWeekly = weeklyDeferred
var restoredWeekly = weeklyDeferred
restoredWeekly.moveToTomorrow(at: monday)
precondition(restoredWeekly.isDelayed(at: monday))
precondition(!restoredWeekly.isDelayed(at: tuesday))
restoredWeekly.moveBackToToday(at: monday)
precondition(restoredWeekly.isDueToday(at: monday))
precondition(!restoredWeekly.isDelayed(at: monday))
precondition(restoredWeekly.date == weeklyDeferred.date && restoredWeekly.history == weeklyDeferred.history)
var restoredFlexible = Reminder(title: "Restore flexible", message: "", date: monday, frequency: .anytime)
restoredFlexible.moveToTomorrow(at: monday)
restoredFlexible.moveBackToToday(at: monday)
precondition(restoredFlexible.isDueToday(at: monday) && !restoredFlexible.completed)
weeklyDeferred.moveToTomorrow(at: monday)
precondition(weeklyDeferred.date == originalWeekly.date && weeklyDeferred.frequency == originalWeekly.frequency && weeklyDeferred.selectedWeekdays == originalWeekly.selectedWeekdays && weeklyDeferred.recurrenceAnchor == nil)
precondition(!weeklyDeferred.isDueToday(at: monday) && weeklyDeferred.isDueToday(at: tuesday))
precondition(!weeklyDeferred.isOverdue(at: monday))
weeklyDeferred = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(weeklyDeferred))
precondition(weeklyDeferred.deferredUntil == tuesday)
weeklyDeferred.markCompleted(at: tuesday)
precondition(weeklyDeferred.date == due(2030, 11, 11) && weeklyDeferred.deferredUntil == nil)
weeklyDeferred.undoTodayCompletion(at: tuesday)
precondition(weeklyDeferred.date == monday && weeklyDeferred.deferredUntil == tuesday)
var shower = Reminder(title: "Shower", message: "", date: due(2030, 11, 6), frequency: .weekly)
shower.moveToTomorrow(at: due(2030, 11, 6))
shower.moveToTomorrow(at: due(2030, 11, 7))
shower.moveToTomorrow(at: due(2030, 11, 8))
shower.markCompleted(at: due(2030, 11, 9))
precondition(shower.date == due(2030, 11, 13))
var rollingShower = shower.repeatingFromLastCompletion(calendar: calendar)!
precondition(rollingShower.date == due(2030, 11, 16))
precondition(rollingShower.history == shower.history && rollingShower.lastCompleted == shower.lastCompleted)
rollingShower = rollingShower.preparedForEditorSave(original: shower, calendar: calendar)
rollingShower.markCompleted(at: due(2030, 11, 17), calendar: calendar)
precondition(rollingShower.date == due(2030, 11, 24))
shower.selectedWeekdays = [4, 7]
precondition(shower.repeatingFromLastCompletion(calendar: calendar) == nil)
var month31 = Reminder(title: "31st", message: "", date: due(2030, 10, 31), frequency: .monthly)
month31.moveToTomorrow(at: due(2030, 10, 31))
month31.markCompleted(at: due(2030, 11, 1))
precondition(month31.date == due(2030, 12, 31))
var every3Days = Reminder(title: "Three days", message: "", date: due(2030, 1, 1), frequency: .custom, interval: 3, unit: .days)
every3Days.moveToTomorrow(at: due(2030, 1, 2))
every3Days.markCompleted(at: due(2030, 1, 3))
precondition(every3Days.date == due(2030, 1, 6))
precondition(every3Days.nextScheduledOccurrence(after: due(2030, 1, 6)) == due(2030, 1, 9))
every3Days.undoTodayCompletion(at: due(2030, 1, 3))
precondition(every3Days.date == due(2030, 1, 1) && every3Days.deferredUntil == due(2030, 1, 3))
for unit in Reminder.IntervalUnit.allCases {
    var task = Reminder(title: "Rolling interval", message: "", date: due(2030, 1, 1), frequency: .custom, interval: 7, unit: unit)
    task.allDay = false
    let completion = due(2030, 1, 3).addingTimeInterval(3600)
    let component: Calendar.Component = switch unit { case .hours: .hour; case .days: .day; case .weeks: .weekOfYear; case .months: .month }
    task.markCompleted(at: completion, calendar: calendar)
    precondition(task.date == calendar.date(byAdding: component, value: 7, to: completion)!)
    let restored = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(task))
    precondition(restored.date == task.date)
}
var ended = Reminder(title: "Ended", message: "", date: due(2030, 1, 1), frequency: .custom, interval: 7, unit: .days)
ended.recurrenceUntil = due(2030, 1, 9)
ended.markCompleted(at: due(2030, 1, 3))
precondition(ended.completed)
for frequency: Reminder.Frequency in [.once, .anytime, .flexible, .daily] {
    var moved = Reminder(title: "Deferred", message: "", date: monday, frequency: frequency)
    moved.moveToTomorrow(at: monday)
    precondition(moved.deferredUntil != nil && moved.isDueToday(at: tuesday) && !moved.isDueToday(at: monday))
    precondition(!moved.isAvailableFlexible(at: monday) && !moved.isAvailableFlexible(at: tuesday))
    precondition(moved.history.isEmpty && moved.lastCompleted == nil && moved.frequency == frequency && moved.date == monday)
    let oldOverride = moved.deferredUntil
    moved.moveToTomorrow(at: monday)
    precondition(moved.deferredUntil == oldOverride)
}
// Work delays skip Saturday and Sunday, including across the fall DST change.
for list in ["Work", " work "] {
    for (day, expectedDay) in [(1, 4), (2, 4), (3, 4), (4, 5)] {
        for frequency: Reminder.Frequency in [.once, .daily, .anytime, .flexible] {
            for allDay in [true, false] {
                var work = Reminder(title: "Work delay", message: "", date: due(2030, 11, day, 14), frequency: frequency)
                work.list = list
                work.allDay = allDay
                let original = work
                work.moveToTomorrow(at: due(2030, 11, day), calendar: calendar)
                let expected = due(2030, 11, expectedDay, work.isAllDay || work.isFlexibleTask ? 0 : 14)
                precondition(work.deferredUntil == expected)
                precondition(work.date == original.date && work.frequency == original.frequency && work.history.isEmpty)
                work = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(work))
                precondition(work.deferredUntil == expected)
                work.moveBackToToday(at: due(2030, 11, day), calendar: calendar)
                precondition(calendar.isDate(work.deferredUntil!, inSameDayAs: original.date))
            }
        }
    }
}
var homeFriday = Reminder(title: "Home", message: "", date: due(2030, 11, 1), frequency: .once)
homeFriday.moveToTomorrow(at: due(2030, 11, 1), calendar: calendar)
precondition(homeFriday.deferredUntil == due(2030, 11, 2))
print("Work delay checks passed: Friday/weekend to Monday, weekday delays, DST, due times, flexible/all-day tasks, persistence, restore and other lists unchanged.")
var dstTask = Reminder(title: "DST", message: "", date: due(2030, 11, 2), frequency: .daily)
dstTask.moveToTomorrow(at: due(2030, 11, 2))
precondition(dstTask.deferredUntil == due(2030, 11, 3))
print("Move-to-tomorrow checks passed: weekly cadence, monthly day 31, completion-based intervals, one-offs, flexible tasks, time preservation, DST, persistence, repeat clicks and completion undo.")
}
'''
checks += r'''
do {
    let today = calendar.date(from: DateComponents(year: 2030, month: 11, day: 8, hour: 12))!
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
    let older = calendar.date(byAdding: .day, value: -3, to: today)!
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
    let oldTask = Reminder(title: "Older", message: "", date: older, frequency: .once)
    let lateTask = Reminder(title: "Yesterday", message: "", date: yesterday, frequency: .once)
    let current = Reminder(title: "Today", message: "", date: today, frequency: .once)
    let future = Reminder(title: "Tomorrow", message: "", date: tomorrow, frequency: .once)
    var completed = lateTask
    completed.completed = true
    var deleted = lateTask
    deleted.deletedAt = today
    let tasks = [future, current, lateTask, oldTask, completed, deleted].sorted(by: Reminder.orderedBefore)
    let overdue = tasks.filter { $0.isOverdue(at: today) }
    let todayTasks = overdue + tasks.filter { $0.isDueToday(at: today) && !$0.isOverdue(at: today) }
    precondition(todayTasks.map(\.id) == [oldTask.id, lateTask.id, current.id])
    precondition(oldTask.isEligibleForTodayRandom(at: today))
    precondition(lateTask.isEligibleForTodayRandom(at: today))
    precondition(!future.isEligibleForTodayRandom(at: today))
    precondition(!completed.isEligibleForTodayRandom(at: today))
    precondition(!deleted.isEligibleForTodayRandom(at: today))
    var deferred = oldTask
    deferred.deferredUntil = tomorrow
    precondition(!deferred.isOverdue(at: today) && !deferred.isEligibleForTodayRandom(at: today))
    print("Dashboard overdue checks passed: oldest first, today inclusion, future/completed/deleted exclusions, random eligibility and deferral.")
}
'''
checks += r'''
var notification = Reminder(title: "Temperature", message: "", date: Date(), frequency: .daily)
notification.kind = .notification
notification.shortcutName = "  Open Fertility Friend & log + 🌡?  "
let shortcutURL = notification.shortcutURL!
let components = URLComponents(url: shortcutURL, resolvingAgainstBaseURL: false)!
precondition(components.scheme == "shortcuts" && components.host == "run-shortcut")
precondition(components.queryItems == [URLQueryItem(name: "name", value: "Open Fertility Friend & log + 🌡?")])
let savedNotification = try JSONDecoder().decode(Reminder.self, from: JSONEncoder().encode(notification))
precondition(savedNotification.shortcutName == notification.shortcutName)
var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(notification)) as! [String: Any]
legacyObject.removeValue(forKey: "shortcutName")
let legacyNotification = try JSONDecoder().decode(Reminder.self, from: JSONSerialization.data(withJSONObject: legacyObject))
precondition(legacyNotification.shortcutURL == nil)
notification.shortcutName = "  \n "
precondition(notification.shortcutURL == nil)
notification.shortcutName = "Open Fertility Friend"
notification.kind = .task
precondition(notification.shortcutURL == nil)
print("Shortcut checks passed: encoded names, persistence, older data, blank names and silent tasks.")
'''
checks += r'''
do {
    func task(_ title: String, _ list: String, _ hour: Int, allDay: Bool = false, day: Int = 8) -> Reminder {
        var item = Reminder(title: title, message: "", date: calendar.date(from: DateComponents(year: 2030, month: 11, day: day, hour: hour))!, frequency: .once)
        item.list = list
        item.allDay = allDay
        return item
    }
    let allZ = task("Zebra", "Home", 14, allDay: true)
    let allA = task("Apple", "Home", 16, allDay: true, day: 7)
    let allOther = task("Aardvark", "Work", 8, allDay: true)
    let early = task("Zebra", "Work", 8)
    let lateZ = task("Zebra", "Home", 9)
    let lateA = task("Apple", "Home", 9)
    let lateOther = task("Aardvark", "Work", 9, day: 6)
    let input = [lateOther, allOther, lateZ, allZ, early, allA, lateA]
    let expected = [allA, allZ, allOther, early, lateA, lateZ, lateOther].map(\.id)
    precondition(input.sorted(by: Reminder.dashboardOrderedBefore).map(\.id) == expected)
    precondition(input.reversed().sorted(by: Reminder.dashboardOrderedBefore).map(\.id) == expected)
    var deferred = lateZ
    deferred.deferredUntil = calendar.date(byAdding: .hour, value: -2, to: lateZ.date)
    precondition(Reminder.dashboardOrderedBefore(deferred, early))
    var flexibleA = task("Apple", "Home", 17)
    flexibleA.frequency = .anytime
    var flexibleZ = task("Zebra", "Home", 6)
    flexibleZ.frequency = .anytime
    precondition(Reminder.dashboardOrderedBefore(flexibleA, flexibleZ))
    var duplicate = allA
    duplicate.id = UUID()
    precondition(Reminder.dashboardOrderedBefore(allA, duplicate) != Reminder.dashboardOrderedBefore(duplicate, allA))
    print("Dashboard ordering checks passed: all-day first, clock time, list, title, overdue dates, deferrals, flexible tasks and stable ties.")
}
'''
checks += r'''
do {
    func due(_ year: Int, _ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }
    let monday = due(2030, 11, 4)
    var task = Reminder(title: "Skip weekly", message: "", date: monday, frequency: .weekly)
    task.allDay = true
    task.selectedWeekdays = [2]
    task.moveToNextRepeat(at: monday)
    precondition(task.deferredUntil == due(2030, 11, 11))
    precondition(task.date == monday && !task.completed && task.history.isEmpty && task.lastCompleted == nil)
    task.moveToNextRepeat(at: monday)
    precondition(task.deferredUntil == due(2030, 11, 18))
    task.recurrenceUntil = due(2030, 11, 18)
    precondition(task.nextRepeatDate(at: monday) == nil)
    let once = Reminder(title: "Once", message: "", date: monday, frequency: .once)
    precondition(once.nextRepeatDate(at: monday) == nil)
}
print("Next-repeat checks passed: skip without completion, repeated skips, and recurrence end.")
'''
checks += r'''
do {
    func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }
    let thursday = at(2030, 11, 7, 10)
    // Saving a default all-day task must survive the reload migration in every legacy list.
    for list in ["Home", "One-off Personal Tasks", "Errands", "One-off General Tasks", "Personal", "Chores"] {
        for flexible in [false, true] {
            var draft = Reminder(title: "New task", message: "", date: at(2030, 11, 7, 11), frequency: flexible ? .anytime : .once)
            draft.kind = .task; draft.allDay = true; draft.list = list; draft.owner = .me
            var saved = draft.preparedForEditorSave(original: nil)
            saved.applyHouseholdListRules()
            precondition(saved.isFlexibleTask == flexible && saved.owner == .me)
            precondition(saved.list == list && saved.listRulesVersion == 1)
            if !flexible {
                precondition(saved.date == at(2030, 11, 7) && saved.isDueToday(at: thursday))
            }
        }
    }

    // Saving an overdue weekly task without changing its date keeps it overdue.
    var weekly = Reminder(title: "Trash", message: "", date: at(2030, 11, 4), frequency: .weekly)
    weekly.kind = .task; weekly.allDay = true; weekly.selectedWeekdays = [2]
    precondition(weekly.isOverdue(at: thursday))
    var renamed = weekly; renamed.title = "Trash bins"
    renamed = renamed.preparedForEditorSave(original: weekly)
    precondition(renamed.date == at(2030, 11, 4) && renamed.isOverdue(at: thursday) && renamed.history.isEmpty)
    // A new weekly task still starts on the first selected day on or after its date.
    var newWeekly = Reminder(title: "New", message: "", date: at(2030, 11, 7, 11), frequency: .weekly)
    newWeekly.kind = .task; newWeekly.selectedWeekdays = [2]
    precondition(newWeekly.preparedForEditorSave(original: nil).date == at(2030, 11, 11, 11))
    // A new due date replaces a delay; other edits keep it.
    var delayed = Reminder(title: "Call", message: "", date: at(2030, 11, 7), frequency: .once)
    delayed.kind = .task; delayed.allDay = true; delayed.hasDueDate = true
    delayed.moveToTomorrow(at: thursday)
    var titleOnly = delayed; titleOnly.title = "Call back"
    precondition(titleOnly.preparedForEditorSave(original: delayed).deferredUntil == at(2030, 11, 8))
    var redated = delayed; redated.date = at(2030, 12, 4)
    redated = redated.preparedForEditorSave(original: delayed)
    precondition(redated.deferredUntil == nil && redated.effectiveDate == at(2030, 12, 4) && !redated.isDueToday(at: at(2030, 11, 8, 9)))
    // A new all-day monthly task is due on its first day, not a month later.
    var monthly = Reminder(title: "Rent", message: "", date: at(2030, 11, 7, 11, 22, 37), frequency: .monthly)
    monthly.kind = .task; monthly.allDay = true; monthly.hasDueDate = true
    let savedMonthly = monthly.preparedForEditorSave(original: nil)
    precondition(savedMonthly.date == at(2030, 11, 7) && savedMonthly.isDueToday(at: thursday) && !savedMonthly.isOverdue(at: thursday))
    // Older saved tasks with a clock time on an all-day anchor, or seconds on a timed anchor, are also due on day one.
    precondition(monthly.isDueToday(at: thursday))
    var timedMonthly = Reminder(title: "Timed", message: "", date: at(2030, 11, 7, 11, 22, 37), frequency: .monthly)
    timedMonthly.kind = .task
    precondition(timedMonthly.isDueToday(at: thursday) && timedMonthly.nextScheduledOccurrence(after: thursday) == at(2030, 11, 7, 11, 22))
    // Rolling notifications never fire before a future start date.
    let start = Date().addingTimeInterval(14 * 86400)
    var weeklyAlert = Reminder(title: "Later", message: "", date: start, frequency: .weekly)
    weeklyAlert.kind = .notification
    weeklyAlert.selectedWeekdays = [calendar.component(.weekday, from: start)]
    let alerts = upcoming(weeklyAlert, count: 3)
    precondition(alerts.count == 3 && alerts.allSatisfy { $0 >= calendar.date(bySetting: .second, value: 0, of: start)!.addingTimeInterval(-60) })
    precondition(calendar.isDate(alerts[0], inSameDayAs: start))
    var monthlyAlert = Reminder(title: "Later monthly", message: "", date: start, frequency: .monthly, monthlyEvery: 2)
    monthlyAlert.kind = .notification
    let monthlyAlerts = upcoming(monthlyAlert, count: 2)
    precondition(monthlyAlerts.count == 2 && calendar.isDate(monthlyAlerts[0], inSameDayAs: start))
}
print("Editor save checks passed: overdue weekly kept, new weekly alignment, delayed redates, all-day and timed monthly first occurrences, future notification starts.")
'''
with tempfile.TemporaryDirectory(prefix="NotifyMe-checks-") as directory:
    script = Path(directory) / "Checks.swift"
    script.write_text("import Foundation\n" + model + method + "\n" + checks)
    subprocess.run(["swift", "-module-cache-path", directory + "/cache", str(script)], check=True)
