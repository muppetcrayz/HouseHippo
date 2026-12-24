"""Compile the actual bill models and check import and pay-period boundaries."""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
app = (root / 'HouseHippo/HouseHippoApp.swift').read_text()
model = 'import Foundation\n' + app[app.index('struct MoneyEntry:'):app.index('struct LastTimeEntry:')]
checks = r'''
@main struct Checks {
    @MainActor static func main() async throws {
        var dan = BudgetPaycheck.estimate(for: "Dan")
        dan.hours = "20.75"
        var sage = BudgetPaycheck.estimate(for: "Sage")
        sage.hours = "33.25"
        precondition(BudgetPaycheck.roundedCents(dan.netAmount!) == 87134)
        precondition(BudgetPaycheck.roundedCents(sage.netAmount!) == 139679)
        var budget = PayPeriodBudget(startDay: "2026-11-27", paychecks: [dan, sage])
        precondition(budget.incomeCents == 226814) // Numbers totals unrounded estimates.
        precondition(budget.freeSpendingCents(billsCents: 200000) == 24314)
        budget.additionalDebtCents = 10000; budget.savingsCents = 5000; budget.carryoverCents = 20000
        precondition(budget.freeSpendingCents(billsCents: 200000) == -10686)
        precondition(budget.freeSpendingCents(billsCents: 200000, priorCarryoverCents: 30000) == 19314)
        budget.includePriorCarryover = false
        precondition(budget.freeSpendingCents(billsCents: 200000, priorCarryoverCents: 30000) == -10686)
        budget.includePriorCarryover = true
        budget.carryoverCents = -20000
        precondition(budget.freeSpendingCents(billsCents: 200000) == 29314)
        var actual = BudgetPaycheck(name: "Paycheck", actualAmount: "0.00")
        budget.paychecks = [actual]
        precondition(budget.incomeCents == 0)
        actual.actualAmount = "1534.36"; budget.paychecks = [actual]
        precondition(budget.incomeCents == 153436)
        actual.actualAmount = ""; budget.paychecks = [actual]
        precondition(budget.incomeCents == nil && budget.freeSpendingCents(billsCents: 0) == nil)
        budget.paychecks = []
        precondition(budget.incomeCents == nil)
        dan.hours = "-1"; precondition(dan.netAmount == nil)
        dan.hours = "20.75"; dan.takeHomePercent = "101"; precondition(dan.netAmount == nil)
        dan.takeHomePercent = "89.574445"; dan.hourlyRate = "46.888"; precondition(dan.netAmount == nil)
        budget.paychecks = [BudgetPaycheck(name: "One", actualAmount: "400"), BudgetPaycheck(name: "Two", actualAmount: "400"), BudgetPaycheck(name: "Three", actualAmount: "1534.36"), BudgetPaycheck(name: "Four", actualAmount: "833.95")]
        budget.additionalDebtCents = 0; budget.savingsCents = 0; budget.carryoverCents = 0
        precondition(budget.incomeCents == 316831 && budget.freeSpendingCents(billsCents: 0) == 314331)
        let budgetDecoded = try JSONDecoder().decode(PayPeriodBudget.self, from: JSONEncoder().encode(budget))
        precondition(budgetDecoded == budget)
        let calendar = Calendar(identifier: .gregorian)
        func date(_ day: String) -> Date { MoneyEntry(person: "", title: "", day: day, cents: 0).date }
        let anchor = date("2026-11-27")
        precondition(RecurringBill.periodStart(containing: date("2026-11-26"), anchor: anchor) == date("2026-11-13"))
        precondition(RecurringBill.periodStart(containing: date("2026-12-10"), anchor: anchor) == anchor)
        precondition(RecurringBill.periodStart(containing: date("2026-12-11"), anchor: anchor) == date("2026-12-11"))
        var bill = RecurringBill(title: "Rent", cents: 10000, day: "2020-12-01")
        precondition(bill.occurrences(from: anchor, to: date("2026-12-11")) == [date("2026-12-01")])
        bill.day = "2026-11-27"
        precondition(bill.occurrences(from: anchor, to: date("2026-12-11")) == [anchor])
        bill.day = "2026-12-11"
        precondition(bill.occurrences(from: anchor, to: date("2026-12-11")).isEmpty)
        bill.day = "2024-02-29"; bill.yearly = true
        precondition(bill.occurrences(from: date("2025-01-01"), to: date("2029-01-01")) == [date("2028-02-29")])
        bill.yearly = false; bill.day = "2026-01-31"; bill.count = 2
        precondition(bill.occurrences(from: date("2026-01-01"), to: date("2026-05-01")) == [date("2026-01-31"), date("2026-02-28")])
        let monthEnd = RecurringBill(title: "Month end", cents: 5000, day: "2026-12-31")
        precondition(monthEnd.occurrences(from: date("2026-12-01"), to: date("2027-04-01")) == [date("2026-12-31"), date("2027-01-31"), date("2027-02-28"), date("2027-03-31")])
        let leapEnd = RecurringBill(title: "Leap end", cents: 5000, day: "2028-01-31")
        precondition(leapEnd.occurrences(from: date("2028-02-01"), to: date("2028-03-01")) == [date("2028-02-29")])
        var fixedDay = monthEnd; fixedDay.monthEnd = false
        precondition(fixedDay.occurrences(from: date("2027-02-01"), to: date("2027-03-01")).isEmpty)
        precondition(RecurringBill.periodStart(containing: date("2026-12-10"), anchor: anchor, intervalDays: 7) == date("2026-12-04"))
        precondition(RecurringBill.periodStart(containing: date("2026-11-26"), anchor: anchor, intervalDays: 7) == date("2026-11-20"))
        precondition(RecurringBill.periodStart(containing: date("2026-12-11"), anchor: anchor, intervalDays: 10) == date("2026-12-07"))
        var unpaid = PaymentDue(title: "Overdue", cents: 10000, day: "2026-11-01")
        precondition(unpaid.isBudgeted(before: date("2026-12-11")) && unpaid.isBudgeted(before: date("2027-01-01")))
        unpaid.paidAt = Date(); precondition(!unpaid.isBudgeted(before: date("2027-01-01")))
        unpaid.paidAt = nil; unpaid.deletedAt = Date(); precondition(!unpaid.isBudgeted(before: date("2027-01-01")))
        let boundary = PaymentDue(title: "Next period", cents: 100, day: "2026-12-11")
        precondition(!boundary.isBudgeted(before: date("2026-12-11")))
        budget.paychecks = [BudgetPaycheck(name: "Income", actualAmount: "1000")]
        budget.investmentCents = 0; budget.overdraftCents = 15000
        precondition(budget.freeSpendingCents(billsCents: 20000) == 65000)
        budget.carryoverCents = 5000
        precondition(budget.freeSpendingCents(billsCents: 20000, priorCarryoverCents: 10000) == 70000)
        let legacyData = try JSONSerialization.data(withJSONObject: ["startDay": "2026-11-27", "paychecks": [], "additionalDebtCents": 0, "investmentCents": 2500, "savingsCents": 0, "carryoverCents": 5000, "includePriorCarryover": true, "notes": ""])
        let legacy = try JSONDecoder().decode(PayPeriodBudget.self, from: legacyData)
        precondition(legacy.overdraftCents == nil && legacy.carryoverCents == 5000)
        precondition(legacy.extraSpendingCents == nil && legacy.deferredBillKeys == nil)
        var allocationDefaults = HouseholdConfiguration()
        allocationDefaults.defaultInvestmentCents = 6000
        allocationDefaults.defaultSavingsCents = 4500
        allocationDefaults.defaultAdditionalDebtCents = 1500
        precondition(legacy.applyingAllocationDefaults(allocationDefaults) == legacy)
        var automaticInvestment = PayPeriodBudget(startDay: "2026-12-11", investmentCents: 2500, usesDefaultInvestment: true)
        automaticInvestment.deferredBillKeys = ["bill"]
        let savedAutomatic = try JSONDecoder().decode(PayPeriodBudget.self, from: JSONEncoder().encode(automaticInvestment))
        let refreshed = savedAutomatic.applyingAllocationDefaults(allocationDefaults)
        precondition(refreshed.investmentCents == 6000 && refreshed.deferredBillKeys == ["bill"])
        var manualInvestment = refreshed
        manualInvestment.usesDefaultInvestment = false
        manualInvestment.investmentCents = 0
        precondition(manualInvestment.applyingAllocationDefaults(allocationDefaults).investmentCents == 0)
        var short = PayPeriodBudget(startDay: "2026-12-11", paychecks: [BudgetPaycheck(name: "Income", actualAmount: "100")], investmentCents: 0)
        precondition(short.freeSpendingCents(billsCents: 15000) == -5000)
        precondition(short.nextOverdraftCents(billsCents: 15000) == 5000)
        short.extraSpendingCents = 7500
        precondition(short.freeSpendingCents(billsCents: 15000) == 7500)
        precondition(short.nextOverdraftCents(billsCents: 15000) == 12500)
        precondition(short.freeSpendingCents(billsCents: 5000) == 12500)
        precondition(short.nextOverdraftCents(billsCents: 5000) == 7500)
        short.overdraftCents = 12500
        precondition(short.nextOverdraftCents(billsCents: 0) == 10000)
        short.paychecks = []
        precondition(short.freeSpendingCents(billsCents: 0) == 7500)
        precondition(short.nextOverdraftCents(billsCents: 0) == 20000)
        short.deferredBillKeys = ["bill:2026-12-11"]
        short.billsSnapshotCents = 15000
        let shortDecoded = try JSONDecoder().decode(PayPeriodBudget.self, from: JSONEncoder().encode(short))
        precondition(shortDecoded == short)
        let schedule = PaySchedule(anchor: anchor, days: 14, changes: [PayScheduleChange(startDay: "2026-12-25", days: 7)])
        precondition(schedule.start(containing: date("2026-12-24")) == date("2026-12-11"))
        precondition(schedule.end(after: date("2026-12-11")) == date("2026-12-25"))
        precondition(schedule.start(containing: date("2027-01-02")) == date("2027-01-01"))
        precondition(schedule.previous(before: date("2026-12-25")) == date("2026-12-11"))
        let split = PaySchedule(anchor: anchor, days: 14, changes: [PayScheduleChange(startDay: "2026-12-20", days: 7)])
        precondition(split.end(after: date("2026-12-11")) == date("2026-12-20"))
        precondition(split.previous(before: date("2026-12-20")) == date("2026-12-11"))
        precondition(split.start(containing: date("2026-12-20")) == date("2026-12-20"))
        let lateBill = RecurringBill(title: "Late bill", cents: 15000, day: "2026-12-12")
        let latePayment = PaymentDue(recurringBillID: lateBill.id, title: lateBill.title, cents: lateBill.cents, day: lateBill.day)
        var first = PayPeriodBudget(startDay: "2026-12-11", paychecks: [BudgetPaycheck(name: "Income", actualAmount: "100")], investmentCents: 0)
        let firstStart = date("2026-12-11"), nextStart = date("2026-12-25")
        precondition(first.billTotal(from: firstStart, to: nextStart, bills: [lateBill], payments: [latePayment]) == 15000)
        first.deferredBillKeys = [PayPeriodBudget.billKey(lateBill, on: date(lateBill.day))]
        precondition(first.billTotal(from: firstStart, to: nextStart, bills: [lateBill], payments: [latePayment]) == 0)
        let second = PayPeriodBudget(startDay: "2026-12-25", paychecks: [BudgetPaycheck(name: "Income", actualAmount: "100")], investmentCents: 0)
        precondition(second.billTotal(from: nextStart, to: date("2027-01-01"), bills: [lateBill], payments: [latePayment]) == 15000)
        var deferredAgain = second
        deferredAgain.deferredBillKeys = [PayPeriodBudget.paymentKey(latePayment)]
        precondition(deferredAgain.billTotal(from: nextStart, to: date("2027-01-01"), bills: [lateBill], payments: [latePayment]) == 0)
        var paidEarly = latePayment
        paidEarly.paidAt = date("2026-12-24")
        paidEarly.paidBudgetStartDay = second.startDay
        precondition(first.billTotal(from: firstStart, to: nextStart, bills: [lateBill], payments: [paidEarly]) == 0)
        precondition(second.billTotal(from: nextStart, to: date("2027-01-01"), bills: [lateBill], payments: [paidEarly]) == 15000)
        let following = PayPeriodBudget(startDay: "2027-01-01")
        precondition(following.billTotal(from: date("2027-01-01"), to: date("2027-01-08"), bills: [lateBill], payments: [paidEarly]) == 0)
        var build56Payment = paidEarly
        build56Payment.paidBudgetStartDay = nil
        build56Payment.explicitlyPaid = true
        precondition(build56Payment.restoringPaidAllocation(schedule: schedule, deferredPeriods: []).paidBudgetStartDay == nil)
        precondition(build56Payment.restoringPaidAllocation(schedule: schedule, deferredPeriods: [first.startDay]).paidBudgetStartDay == second.startDay)
        precondition(build56Payment.restoringPaidAllocation(schedule: schedule, deferredPeriods: [first.startDay, second.startDay]).paidBudgetStartDay == following.startDay)
        var earlyOneOff = PaymentDue(title: "One-off", cents: 3000, day: "2026-12-27")
        earlyOneOff.paidAt = paidEarly.paidAt
        earlyOneOff = earlyOneOff.restoringPaidAllocation(schedule: schedule, deferredPeriods: [])
        precondition(second.billTotal(from: nextStart, to: date("2027-01-01"), bills: [], payments: [earlyOneOff]) == 3000)
        first.deferredBillKeys = nil; first.extraSpendingCents = 7500
        var amounts = PayPeriodBudget.priorAmounts(before: nextStart, schedule: schedule, saved: [first], bills: [lateBill], payments: [])
        precondition(amounts.overdraft == 12500)
        amounts = PayPeriodBudget.priorAmounts(before: date("2027-01-01"), schedule: schedule, saved: [first, second], bills: [lateBill], payments: [])
        precondition(amounts.overdraft == 2500)
        var adjusted = second; adjusted.overdraftCents = 0
        amounts = PayPeriodBudget.priorAmounts(before: date("2027-01-01"), schedule: schedule, saved: [first, adjusted], bills: [lateBill], payments: [])
        precondition(amounts.overdraft == 0)
        first.billsSnapshotCents = 15000
        amounts = PayPeriodBudget.priorAmounts(before: nextStart, schedule: schedule, saved: [first], bills: [], payments: [])
        precondition(amounts.overdraft == 12500) // Historical costs survive later bill edits/payment.
        var dad = MoneyEntry(person: "Dad", title: "Payment", day: "2026-12-11", cents: 20000, budgetDay: "2026-12-11")
        let boss = MoneyEntry(person: "Boss", title: "Payment", day: "2026-12-25", cents: 2000, budgetDay: "2026-12-25")
        precondition(dad.isPlannedPayment)
        precondition(MoneyEntry.budgetedPayments([dad, boss], from: firstStart, to: nextStart) == 20000)
        dad.paidAt = firstStart
        dad.day = "2026-12-12"
        precondition(!dad.isPlannedPayment)
        precondition(MoneyEntry.budgetedPayments([dad, boss], from: firstStart, to: nextStart) == 20000)
        precondition(MoneyEntry.budgetedPayments([dad, boss], from: nextStart, to: date("2027-01-01")) == 2000)
        let funds = PayPeriodBudget.priorAmounts(before: nextStart, schedule: schedule, saved: [first], bills: [], payments: [], owedPayments: [dad, boss])
        precondition(funds.overdraft == 32500)
        let importDefaults = HouseholdConfiguration.legacy
        var expired = RecurringBill(title: "Old", cents: 100, day: "2020-01-01")
        expired.until = "2026-10-31"
        precondition(expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty)
        expired.until = "2026-11-01"
        precondition(!expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty) // Lower boundary included.
        expired.until = nil; expired.count = 2
        precondition(expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty)
        expired.count = nil; expired.day = "2027-11-01"
        precondition(expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty) // Upper boundary excluded.
        expired.day = "2027-10-31"
        precondition(!expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty)
        expired.day = "2020-06-01"; expired.yearly = true
        precondition(!expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty) // Old DTSTART alone does not mean expired.
        expired.excluded = ["2027-06-01"]
        precondition(expired.occurrences(from: importDefaults.budgetStart, to: importDefaults.budgetEnd).isEmpty)
        let source = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:rent
        DTSTART;VALUE=DATE:20200101
        SUMMARY:Rent $1,200.50
        RRULE:FREQ=MONTHLY;BYMONTHDAY=1
        EXDATE;VALUE=DATE:20261201
        END:VEVENT
        BEGIN:VEVENT
        UID:annual
        DTSTART;TZID=America/New_York:20260610T090000
        SUMMARY:Annual bill
         continued
        RRULE:FREQ=YEARLY;UNTIL=20280610T130000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:unsupported
        DTSTART:20261101
        SUMMARY:Weekly
        RRULE:FREQ=WEEKLY
        END:VEVENT
        END:VCALENDAR
        """
        let inactiveSource = source.replacingOccurrences(of: "END:VCALENDAR", with: "BEGIN:VEVENT\nUID:expired\nDTSTART:20200101\nSUMMARY:Expired\nRRULE:FREQ=MONTHLY;UNTIL=20261031\nEND:VEVENT\nBEGIN:VEVENT\nUID:future\nDTSTART:20271101\nSUMMARY:Future\nRRULE:FREQ=YEARLY\nEND:VEVENT\nEND:VCALENDAR")
        let inactivePreview = try BillCalendarImport.parse(inactiveSource)
        precondition(inactivePreview.bills.count == 2 && inactivePreview.inactiveCount == 2)
        var customWindow = importDefaults
        customWindow.budgetStartDay = "2027-11-01"
        customWindow.budgetEndDay = "2027-11-02"
        let customPreview = try BillCalendarImport.parse(inactiveSource, configuration: customWindow)
        precondition(Set(customPreview.bills.map(\.title)) == ["Rent $1,200.50", "Future"])
        let preview = try BillCalendarImport.parse(source)
        precondition(preview.bills.count == 2 && preview.warnings.count == 1)
        precondition(preview.bills[0].cents == 120050)
        precondition(preview.bills[0].occurrences(from: anchor, to: date("2026-12-11")).isEmpty)
        precondition(preview.bills[1].title == "Annual billcontinued" && preview.bills[1].cents == 0)
        precondition(preview.bills[1].occurrences(from: date("2029-01-01"), to: date("2030-01-01")).isEmpty)
        let exception = source.replacingOccurrences(of: "END:VCALENDAR", with: "BEGIN:VEVENT\nUID:rent\nRECURRENCE-ID:20261201\nDTSTART:20261202\nEND:VEVENT\nEND:VCALENDAR")
        let changedPreview = try BillCalendarImport.parse(exception)
        precondition(changedPreview.bills.count == 1)
        let roundtrip = try JSONDecoder().decode(RecurringBill.self, from: JSONEncoder().encode(preview.bills[0]))
        precondition(roundtrip == preview.bills[0])
        let spring = RecurringBill.periodStart(containing: date("2027-03-18"), anchor: anchor, calendar: calendar)
        precondition(calendar.component(.weekday, from: spring) == 6)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ics")
        defer { try? FileManager.default.removeItem(at: url) }
        let manyEvents = (0..<1000).map { "BEGIN:VEVENT\nUID:stress-\($0)\nDTSTART:20000101\nSUMMARY:Bill $10\nRRULE:FREQ=MONTHLY\nEND:VEVENT" }.joined(separator: "\n")
        try ("BEGIN:VCALENDAR\n" + manyEvents + "\nEND:VCALENDAR").write(to: url, atomically: true, encoding: .utf8)
        var ticks = 0
        let ticker = Task { @MainActor in
            while !Task.isCancelled { ticks += 1; try? await Task.sleep(for: .milliseconds(1)) }
        }
        let clock = ContinuousClock(); let began = clock.now
        let loaded = try await BillCalendarImport.load(url)
        ticker.cancel()
        precondition(loaded.bills.count == 1000 && ticks > 0)
        let cancelled = Task { try await BillCalendarImport.load(url) }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancelled import succeeded") } catch is CancellationError {}
        print("Background parsing: 1000 old series in \(began.duration(to: clock.now)), main actor serviced \(ticks) ticks; cancellation passed.")
        func amountSource(_ description: String) -> String {
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:amount-check\nSUMMARY:Water bill\nDTSTART;VALUE=DATE:20261205\nRRULE:FREQ=MONTHLY\nDESCRIPTION:\(description)\nEND:VEVENT\nEND:VCALENDAR\n"
        }
        for (description, cents) in [("Pay $50", 5000), ("Pay $50.", 5000), ("Amount: $1,234.56.", 123456), ("Autopay $42.10, card on file", 4210),
                                     ("$85 (approx)", 8500), ("Total $1,234", 123400), ("About $12.345", 0), ("Odd $1,2345", 0), ("Pay $5 or $6", 0)] {
            let proposed = try BillCalendarImport.parse(amountSource(description)).bills.first?.cents
            precondition(proposed == cents, "Amount for " + description)
        }
        print("Calendar amount checks passed: sentence-ending periods and commas, thousands separators, malformed and ambiguous values.")
        print("Budget and recurring checks passed: source paycheck/formula matches, unrounded totals, actual/estimated income, missing/zero inputs, signed allocations, imports, exclusions, bounds, leap years, month ends, payday boundaries, DST, encoding.")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='HouseHippo-recurring-') as directory:
    path = Path(directory)
    (path / 'Checks.swift').write_text(model + checks)
    subprocess.run(['swiftc', '-parse-as-library', '-module-cache-path', str(path / 'cache'), str(path / 'Checks.swift'), '-o', str(path / 'checks')], check=True)
    subprocess.run([str(path / 'checks')], check=True)
