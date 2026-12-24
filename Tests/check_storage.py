"""Exercise the app's actual Core Data model, migration and durable writes in isolated stores."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[1]
app = (root / 'HouseHippo/HouseHippoApp.swift').read_text()
model = app[app.index('struct Reminder:'):app.index('final class NotificationDelegate')]
model += "\n" + (root / "HouseHippo/GroceryModel.swift").read_text()
model += "\n" + (root / "HouseHippo/Recurrence.swift").read_text()
model += "\n" + (root / "HouseHippo/InventoryModel.swift").read_text()
store = (root / 'HouseHippo/CloudStore.swift').read_text()
checks = r'''
@main struct StorageChecks {
    @MainActor static func main() async throws {
        let schemaError = NSError(domain: CKErrorDomain, code: CKError.invalidArguments.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Invalid Arguments", "ServerErrorDescription": "Cannot create new type cloudkit.share in production schema"])
        let partialError = NSError(domain: CKErrorDomain, code: CKError.partialFailure.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Failed to modify some records", CKPartialErrorsByItemIDKey: ["private-record-id": schemaError]])
        let sharingDetail = CloudStore.cloudErrorDescription(partialError)
        precondition(sharingDetail.contains("invitation links"))
        precondition(!sharingDetail.contains("private-record-id"))
        let underlying = NSError(domain: "Network", code: 1, userInfo: [NSLocalizedDescriptionKey: "Connection unavailable"])
        let wrapped = NSError(domain: "Wrapper", code: 2, userInfo: [NSUnderlyingErrorKey: underlying])
        precondition(CloudStore.cloudErrorDescription(wrapped).contains("Connection unavailable"))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "HouseHippo.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: base) }
        var original = Reminder(title: "Filter", message: "", date: Date(), frequency: .flexible)
        original.notes = "Long notes remain intact"
        defaults.set(try JSONEncoder().encode([original]), forKey: "reminders")
        defaults.set("My notes", forKey: "househippo.notes")
        let db = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        precondition(db.loadError == nil)
        func require(_ value: Bool) { precondition(value) }
        var followCalendar = Calendar(identifier: .gregorian)
        followCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let followDay = followCalendar.date(from: DateComponents(year: 2030, month: 11, day: 3))!
        do {
            let inboxDirectory = base.appendingPathComponent("inbox-features")
            let inboxDB = CloudStore(directory: inboxDirectory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            let longText = "Call plumber\nAsk about the kitchen leak"
            for destination in InboxCapture.Destination.allCases {
                let capture = InboxCapture(text: longText)
                try inboxDB.saveInboxCapture(capture)
                try inboxDB.convertInboxCapture(capture, text: longText, to: destination, owner: .husband)
                require(try inboxDB.inboxCaptures().allSatisfy { $0.id != capture.id })
                switch destination {
                case .task:
                    let converted = try inboxDB.tasks().first { $0.id == capture.id }!
                    precondition(converted.title == "Call plumber" && converted.taskNote == longText && converted.owner == .husband && converted.isFlexibleTask && !converted.isNotification)
                case .note:
                    let converted = try inboxDB.note(id: capture.id)!
                    precondition(converted.title == "Call plumber" && converted.body == longText)
                case .grocery:
                    let converted = try inboxDB.groceries().first { $0.id == capture.id }!
                    precondition(converted.name == longText && !converted.checked)
                case .waiting:
                    let converted = try inboxDB.waitingRecords().first { $0.id == capture.id }!
                    precondition(converted.title == "Call plumber")
                    require(try inboxDB.waitingUpdates(for: capture.id).first?.text == longText)
                }
                do { try inboxDB.convertInboxCapture(capture, text: "Duplicate", to: .note); preconditionFailure("Converted capture twice") } catch {}
                do { try inboxDB.saveInboxCapture(capture); preconditionFailure("Resurrected processed capture") } catch {}
            }
            let failing = InboxCapture(text: "Keep this text")
            try inboxDB.saveInboxCapture(failing)
            try inboxDB.saveNote(HouseNote(id: failing.id, title: "Deleted", body: "", deletedAt: Date()))
            do { try inboxDB.convertInboxCapture(failing, text: "Edited text", to: .note); preconditionFailure("Converted into deleted note") } catch {}
            require(try inboxDB.inboxCaptures().first { $0.id == failing.id } == failing)
            let lateFailure = InboxCapture(text: "Call office\nKeep this detail")
            try inboxDB.saveInboxCapture(lateFailure)
            let otherRecord = WaitingRecord(title: "Other record")
            try inboxDB.saveWaitingRecord(otherRecord)
            try inboxDB.saveWaitingUpdate(WaitingUpdate(id: lateFailure.id, recordID: otherRecord.id, text: "Removed update", deletedAt: Date()))
            do { try inboxDB.convertInboxCapture(lateFailure, text: lateFailure.text, to: .waiting); preconditionFailure("Conversion should roll back") } catch {}
            require(try inboxDB.waitingRecords().allSatisfy { $0.id != lateFailure.id })
            require(try inboxDB.inboxCaptures().first { $0.id == lateFailure.id } == lateFailure)
            var removedFailure = lateFailure; removedFailure.deletedAt = Date()
            try inboxDB.saveInboxCapture(removedFailure)
            let edited = InboxCapture(id: failing.id, text: "Changed", createdAt: failing.createdAt)
            try inboxDB.saveInboxCapture(edited)
            do { try inboxDB.convertInboxCapture(failing, text: "Stale", to: .grocery); preconditionFailure("Converted stale capture") } catch {}
            require(try inboxDB.groceries().allSatisfy { $0.id != failing.id })
            do { try inboxDB.saveInboxCapture(InboxCapture(text: "  \n")); preconditionFailure("Saved empty capture") } catch {}
            do { try inboxDB.convertInboxCapture(edited, text: " ", to: .task); preconditionFailure("Converted empty text") } catch {}
            var deletedCapture = edited; deletedCapture.deletedAt = Date()
            try inboxDB.saveInboxCapture(deletedCapture)
            do { try inboxDB.saveInboxCapture(edited); preconditionFailure("Resurrected deleted capture") } catch {}
            let pending = InboxCapture(text: "Sort tomorrow")
            try inboxDB.saveInboxCapture(pending)
            let inboxReopened = CloudStore(directory: inboxDirectory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            require(try inboxReopened.inboxCaptures() == [pending])
            let exported = try JSONDecoder().decode(CloudStore.Backup.self, from: inboxDB.exportBackup())
            precondition(exported.entries.contains { $0.key == "inbox.capture." + pending.id.uuidString })
            let nextMealDays = HouseholdReview.upcomingMealDays(from: followDay, calendar: followCalendar)
            precondition(nextMealDays.count == 7 && followCalendar.component(.weekday, from: nextMealDays[0]) == 2)
            precondition(followCalendar.component(.day, from: nextMealDays[0]) == 4 && followCalendar.component(.day, from: nextMealDays[6]) == 10)
            let end = HouseholdReview.end(from: followDay, calendar: followCalendar)
            precondition(followCalendar.component(.hour, from: end) == 0 && followCalendar.component(.day, from: end) == 10)
            let saturday = followCalendar.date(from: DateComponents(year: 2030, month: 12, day: 28))!
            let yearWeek = HouseholdReview.upcomingMealDays(from: saturday, calendar: followCalendar)
            precondition(followCalendar.component(.year, from: yearWeek[0]) == 2030 && followCalendar.component(.day, from: yearWeek[0]) == 29 && followCalendar.component(.year, from: yearWeek[6]) == 2031 && followCalendar.component(.day, from: yearWeek[6]) == 4)
            // Regression: Saturday Dec 5 must not jump to the Dec 12 meal week.
            let reviewSaturday = followCalendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 22))!
            let immediateMeals = HouseholdReview.upcomingMealDays(from: reviewSaturday, calendar: followCalendar)
            precondition(followCalendar.component(.day, from: immediateMeals[0]) == 6)
            precondition(followCalendar.component(.day, from: immediateMeals[6]) == 12)
            let springSaturday = followCalendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 22))!
            let springMeals = HouseholdReview.upcomingMealDays(from: springSaturday, calendar: followCalendar)
            precondition(springMeals.allSatisfy { followCalendar.component(.hour, from: $0) == 0 })
            precondition(springMeals[1].timeIntervalSince(springMeals[0]) == 23 * 3600)
            let quietDate = followCalendar.date(byAdding: .day, value: -7, to: followDay)!
            var quiet = WaitingRecord(title: "Quiet", createdAt: quietDate)
            precondition(HouseholdReview.needsAttention(quiet, updates: [], at: followDay, calendar: followCalendar))
            let recent = WaitingUpdate(recordID: quiet.id, text: "Update", date: followDay)
            precondition(!HouseholdReview.needsAttention(quiet, updates: [recent], at: followDay, calendar: followCalendar))
            quiet.followUpDate = followCalendar.date(byAdding: .day, value: 1, to: followDay)
            precondition(!HouseholdReview.needsAttention(quiet, updates: [], at: followDay, calendar: followCalendar))
            quiet.followUpDate = followDay
            precondition(HouseholdReview.needsAttention(quiet, updates: [recent], at: followDay, calendar: followCalendar))
            quiet.resolvedAt = followDay
            precondition(!HouseholdReview.needsAttention(quiet, updates: [], at: followDay, calendar: followCalendar))
            print("Inbox/review checks passed: all destinations, text preservation, assignment, duplicate/stale/empty/deleted protection, failed conversion preservation, durable reopen, backup inclusion, DST and year boundaries, quiet and scheduled follow-ups.")
        }

        var follow = WaitingRecord(title: "Refund", followUpDate: followDay)
        precondition(follow.needsFollowUp(at: followDay, calendar: followCalendar))
        precondition(!follow.needsFollowUp(at: followCalendar.date(byAdding: .day, value: -1, to: followDay)!, calendar: followCalendar))
        precondition(follow.needsFollowUp(at: followCalendar.date(byAdding: .hour, value: 24, to: followDay)!, calendar: followCalendar))
        try db.saveWaitingRecord(follow)
        require(try db.waitingRecords().first(where: { $0.id == follow.id })?.followUpDate == followDay)
        follow.resolvedAt = Date()
        precondition(!follow.needsFollowUp(at: followDay, calendar: followCalendar))
        follow.resolvedAt = nil; follow.deletedAt = Date()
        precondition(!follow.needsFollowUp(at: followDay, calendar: followCalendar))
        try db.saveWaitingRecord(follow)
        let legacyFollowUp = Data("{\"title\":\"Legacy\",\"id\":\"\(UUID().uuidString)\",\"createdAt\":0}".utf8)
        require(try JSONDecoder().decode(WaitingRecord.self, from: legacyFollowUp).followUpDate == nil)
        let template = HouseholdChecklist(title: "Packing", items: [ChecklistItem(title: "Passport"), ChecklistItem(title: "Charger")])
        try db.saveChecklist(template)
        let copy = template.start()
        let secondCopy = template.start()
        precondition(copy.id != secondCopy.id && copy.items[0].id != template.items[0].id && copy.items[0].id != secondCopy.items[0].id)
        try db.saveChecklist(copy)
        try db.setChecklistItem(copy.items[0].id, completed: true, checklistID: copy.id)
        let storedCopy = try db.checklists().first { $0.id == copy.id }!
        precondition(storedCopy.items[0].completed && !storedCopy.isComplete)
        require(try db.checklists().first { $0.id == template.id } == template)
        try db.setChecklistItem(copy.items[1].id, completed: true, checklistID: copy.id)
        require(try db.checklists().first { $0.id == copy.id }!.isComplete)
        try db.setChecklistItem(copy.items[0].id, completed: false, checklistID: copy.id)
        require(try db.checklists().first { $0.id == copy.id }!.isComplete == false)
        try db.setChecklistItem(copy.items[0].id, completed: true, checklistID: copy.id)
        var editedTemplate = template
        editedTemplate.title = "Updated packing"
        editedTemplate.items = [ChecklistItem(title: "New item")]
        try db.saveChecklist(editedTemplate)
        require(try db.checklists().first { $0.id == copy.id }!.items.map(\.title) == ["Passport", "Charger"])
        var removedTemplate = editedTemplate; removedTemplate.deletedAt = Date()
        try db.saveChecklist(removedTemplate)
        require(try db.checklists().contains { $0.id == copy.id })
        do { try db.saveChecklist(template); preconditionFailure("Deleted template resurrected") } catch {}

        print("Follow-up/checklist checks passed: due-day and DST boundaries, resolved/deleted exclusions, legacy decoding, independent copies, progress undo, template edits, deletion and stale-save protection.")
        var charge = MoneyEntry(person: "Friend", title: "Groceries", day: "2026-05-09", cents: 2430)
        let repayment = MoneyEntry(person: "Friend", title: "Repayment", day: "2026-05-10", cents: -1000)
        try db.saveMoneyEntry(charge)
        try db.saveMoneyEntry(repayment)
        let moneyReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        require(try moneyReload.checklists().first { $0.id == copy.id }!.isComplete)
        require(try moneyReload.checklists().allSatisfy { $0.id != template.id })
        let savedMoney = try moneyReload.moneyEntries()
        precondition(savedMoney.count == 2 && MoneyEntry.balance(savedMoney) == 1430)
        charge.cents = 2530
        try db.saveMoneyEntry(charge)
        let updatedMoney = try db.moneyEntries()
        precondition(MoneyEntry.balance(updatedMoney) == 1530)
        charge.deletedAt = Date()
        try db.saveMoneyEntry(charge)
        let remainingMoney = try db.moneyEntries()
        precondition(remainingMoney == [repayment])
        var recurring = RecurringBill(title: "Insurance", cents: 8000, day: "2026-11-27")
        recurring.sourceUID = "calendar-insurance"
        try db.saveRecurringBill(recurring)
        try db.savePaydayAnchor("2026-11-27")
        let recurringReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let reopenedBills = try recurringReload.recurringBills()
        let reopenedAnchor = try recurringReload.paydayAnchor()
        precondition(reopenedBills == [recurring] && reopenedAnchor == "2026-11-27")
        recurring.deletedAt = Date()
        try db.saveRecurringBill(recurring)
        let activeBills = try db.recurringBills()
        let allBills = try db.recurringBills(includeDeleted: true)
        precondition(activeBills.isEmpty && allBills.first?.sourceUID == "calendar-insurance")
        do { try db.saveRecurringBill(recurring); preconditionFailure("Resurrected recurring bill") } catch {}
        var expiredBill = RecurringBill(title: "Expired import", cents: 100, day: "2020-01-01")
        expiredBill.sourceUID = "expired-calendar-series"; expiredBill.until = "2026-10-31"
        try db.saveRecurringBill(expiredBill)
        let visibleRecurring = try db.recurringBills()
        precondition(visibleRecurring.contains { $0.id == expiredBill.id && $0.deletedAt == nil })
        let bulkBills = (0..<250).map { index -> RecurringBill in
            var bill = RecurringBill(title: "Bulk \(index)", cents: 1000 + index, day: "2020-01-01")
            bill.sourceUID = "bulk-calendar-\(index)"
            return bill
        }
        let beforeBulkRevision = db.revision
        let importedCount = try await db.importRecurringBills(bulkBills)
        precondition(importedCount == 250 && db.revision == beforeBulkRevision + 1)
        let duplicatedCount = try await db.importRecurringBills(bulkBills)
        precondition(duplicatedCount == 0 && db.revision == beforeBulkRevision + 1)
        let bulkReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let bulkSaved = try bulkReopen.recurringBills()
        precondition(bulkSaved.filter { $0.sourceUID?.hasPrefix("bulk-calendar-") == true }.count == 250)
        var rollbackFirst = RecurringBill(title: "Rollback", cents: 100, day: "2026-11-01")
        rollbackFirst.sourceUID = "rollback-bill"
        let invalidImport = RecurringBill(title: "Invalid", cents: 0, day: "2026-11-01")
        do { _ = try await db.importRecurringBills([rollbackFirst, invalidImport]); preconditionFailure("Invalid batch saved") } catch {}
        let afterRollback = try db.recurringBills(includeDeleted: true)
        precondition(!afterRollback.contains { $0.sourceUID == "rollback-bill" })
        print("Background bill import checks passed: atomic batch, one revision, duplicate protection, rollback and durable reopen.")
        var periodBudget = PayPeriodBudget(startDay: "2026-11-27", paychecks: [BudgetPaycheck(name: "Dan", actualAmount: "1000.25")])
        periodBudget.notes = "Saved for this period"
        periodBudget.carryoverCents = 1234
        try db.savePayPeriodBudget(periodBudget)
        let budgetReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let savedBudget = try budgetReload.payPeriodBudget(startDay: "2026-11-27")
        let noBudget = try budgetReload.payPeriodBudget(startDay: "2026-12-11")
        precondition(savedBudget == periodBudget && noBudget == nil)
        var nextBudget = PayPeriodBudget(startDay: "2026-12-11")
        nextBudget.investmentCents = 0
        try db.savePayPeriodBudget(nextBudget)
        let originalBudget = try db.payPeriodBudget(startDay: "2026-11-27")
        let savedNextBudget = try db.payPeriodBudget(startDay: "2026-12-11")
        precondition(originalBudget == periodBudget && savedNextBudget == nextBudget)
        var automaticBudget = try db.newPayPeriodBudget(startDay: "2026-12-25")
        automaticBudget.notes = "Saved with a manual debt allocation"
        automaticBudget.usesDefaultAdditionalDebt = false
        automaticBudget.additionalDebtCents = 1200
        try db.savePayPeriodBudget(automaticBudget)
        var newDefaults = try db.householdConfiguration()
        newDefaults.defaultInvestmentCents = 8250
        newDefaults.defaultSavingsCents = 4400
        newDefaults.defaultAdditionalDebtCents = 2200
        try db.saveHouseholdConfiguration(newDefaults)
        let updatedBudgets = try db.savedPayPeriodBudgets()
        let updatedAutomatic = try db.payPeriodBudget(startDay: automaticBudget.startDay)
        let freshBudget = try db.newPayPeriodBudget(startDay: "2027-01-08")
        precondition(updatedAutomatic?.investmentCents == 8250 && updatedAutomatic?.notes == automaticBudget.notes)
        precondition(updatedAutomatic?.savingsCents == 4400 && updatedAutomatic?.additionalDebtCents == 1200)
        precondition(updatedBudgets.first { $0.startDay == automaticBudget.startDay } == updatedAutomatic)
        precondition(updatedBudgets.first { $0.startDay == nextBudget.startDay } == nextBudget)
        precondition(freshBudget.investmentCents == 8250 && freshBudget.usesDefaultInvestment == true)
        precondition(freshBudget.savingsCents == 4400 && freshBudget.additionalDebtCents == 2200)
        var tuition = PaymentDue(title: "Tuition", cents: 12345, day: "2026-12-01")
        tuition.notes = "One-off payment"
        try db.savePaymentDue(tuition)
        let paymentReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let reopenedPayments = try paymentReload.paymentsDue()
        precondition(reopenedPayments == [tuition])
        tuition.paidAt = Date()
        try db.savePaymentDue(tuition)
        let paidPayments = try db.paymentsDue()
        precondition(paidPayments.first?.paidAt != nil)
        tuition.deletedAt = Date()
        try db.savePaymentDue(tuition)
        let remainingPayments = try db.paymentsDue()
        precondition(remainingPayments.isEmpty)
        do { try db.savePaymentDue(tuition); preconditionFailure("Resurrected payment") } catch {}
        let earlyPaymentStore = CloudStore(directory: base.appendingPathComponent("early-payments"), cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let wednesday = PayScheduleChange(startDay: "2026-12-23", days: 7)
        let fridayChange = PayScheduleChange(startDay: "2026-12-25", days: 7)
        try earlyPaymentStore.savePayScheduleChange(wednesday)
        try earlyPaymentStore.savePayScheduleChange(fridayChange)
        let fridayBudget = PayPeriodBudget(startDay: fridayChange.startDay, notes: "Saved budget")
        try earlyPaymentStore.savePayPeriodBudget(fridayBudget)
        try earlyPaymentStore.deletePayScheduleChange(startDay: fridayChange.startDay)
        let scheduleChanges = try earlyPaymentStore.payScheduleChanges()
        precondition(scheduleChanges == [wednesday])
        let wednesdayDate = MoneyEntry(person: "", title: "", day: wednesday.startDay, cents: 0).date
        let schedule = PaySchedule(anchor: wednesdayDate, days: 14, changes: scheduleChanges)
        precondition(MoneyEntry.dayString(schedule.end(after: wednesdayDate)) == "2026-12-30")
        let preservedFridayBudget = try earlyPaymentStore.payPeriodBudget(startDay: fridayChange.startDay)
        precondition(preservedFridayBudget == fridayBudget)
        let futureBill = RecurringBill(title: "Future bill", cents: 2500, day: "2099-01-05")
        let futureDate = MoneyEntry(person: "", title: "", day: futureBill.day, cents: 0).date
        try earlyPaymentStore.setRecurringBillUnpaid(futureBill, on: futureDate, unpaid: true)
        var earlyPayment = try earlyPaymentStore.paymentsDue()[0]
        earlyPayment.paidAt = Date()
        earlyPayment.paidBudgetStartDay = "2099-01-08"
        try earlyPaymentStore.savePaymentDue(earlyPayment)
        let paidEarly = try earlyPaymentStore.paymentsDue()
        precondition(paidEarly == [earlyPayment])
        precondition(paidEarly[0].paidAt.map { $0 < futureDate } == true)
        try earlyPaymentStore.setRecurringBillUnpaid(futureBill, on: futureDate, unpaid: true)
        let undone = try earlyPaymentStore.paymentsDue()
        precondition(undone.count == 1 && undone[0].id == paidEarly[0].id)
        precondition(undone[0].paidAt == nil && undone[0].paidBudgetStartDay == nil)
        do { try db.saveMoneyEntry(charge); preconditionFailure("Resurrected money entry") } catch {}
        precondition(try db.tasks().count == 1)
        precondition(try db.read("househippo.notes") == Data("My notes".utf8))
        original.title = "Changed offline"
        original.history = [Date()]
        try db.save(original)
        let unchangedRevision = db.revision
        try db.save(original)
        precondition(db.revision == unchangedRevision) // Saving an unchanged task must not enqueue another sync.
        let stableSnapshot = try db.tasks()
        for _ in 0..<20 {
            let reread = try db.tasks()
            precondition(reread == stableSnapshot)
        }
        precondition(!db.container.viewContext.hasChanges) // Reads must not rewrite imported data.
        let second = Reminder(title: "Other task", message: "", date: Date(), frequency: .once)
        try db.save(second)
        precondition(try db.tasks().count == 2)
        // Reopening the same SQLite files must preserve edits and avoid reimporting the old snapshot.
        let reopened = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let tasks = try reopened.tasks()
        precondition(tasks.count == 2)
        precondition(tasks.first { $0.id == original.id }?.title == "Changed offline")
        precondition(tasks.first { $0.id == original.id }?.notes == original.notes)
        try reopened.delete(original)
        let again = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        precondition(try again.tasks().count == 1) // Migration must not resurrect deleted tasks.
        precondition(defaults.data(forKey: "reminders") != nil) // Recovery copy kept.
        // Waiting For records persist independently of tasks; updates sort by editable dates.
        let waiting = WaitingRecord(title: "Dr. Luke to take my organ")
        try again.saveWaitingRecord(waiting)
        var firstUpdate = WaitingUpdate(recordID: waiting.id, text: "Got Doug’s number", date: Date(timeIntervalSince1970: 100))
        let secondUpdate = WaitingUpdate(recordID: waiting.id, text: "Texted Doug again", date: Date(timeIntervalSince1970: 200))
        try again.saveWaitingUpdate(firstUpdate)
        try again.saveWaitingUpdate(secondUpdate)
        let actionTask = secondUpdate.flexibleTask(recordTitle: waiting.title, owner: .me)
        precondition(actionTask.title == secondUpdate.text)
        precondition(actionTask.isFlexibleTask && actionTask.hasDueDate == false && !actionTask.syncsWithAppleReminders)
        precondition(actionTask.owner == .me && actionTask.list == "One-off personal tasks")
        precondition(actionTask.taskNote?.contains(waiting.title) == true)
        try again.save(actionTask)
        let savedAction = try again.tasks().first { $0.id == actionTask.id }
        precondition(savedAction?.isFlexibleTask == true && savedAction?.title == secondUpdate.text)
        let householdAction = secondUpdate.flexibleTask(recordTitle: waiting.title, owner: .shared)
        precondition(householdAction.list == "One-off general tasks" && householdAction.owner == .shared)

        firstUpdate.date = Date(timeIntervalSince1970: 300)
        try again.saveWaitingUpdate(firstUpdate)
        let waitingReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let savedWaiting = try waitingReload.waitingRecords()
        precondition(savedWaiting == [waiting])
        let savedUpdates = try waitingReload.waitingUpdates(for: waiting.id)
        precondition(savedUpdates == [firstUpdate, secondUpdate])
        // Legacy records decode as open; resolution survives reopen without losing history.
        let legacyWaiting = Data("{\"title\":\"Legacy\",\"id\":\"\(UUID().uuidString)\",\"createdAt\":0}".utf8)
        let legacyResolvedAt = try JSONDecoder().decode(WaitingRecord.self, from: legacyWaiting).resolvedAt
        precondition(legacyResolvedAt == nil)
        var resolvedWaiting = waiting
        resolvedWaiting.resolvedAt = Date()
        try waitingReload.saveWaitingRecord(resolvedWaiting)
        let resolvedReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let resolvedIsEmpty = try resolvedReload.waitingRecords().isEmpty
        precondition(resolvedIsEmpty)
        let allResolvedRecords = try resolvedReload.waitingRecords(includeResolved: true)
        precondition(allResolvedRecords == [resolvedWaiting])
        let resolvedHistory = try resolvedReload.waitingUpdates(for: waiting.id)
        precondition(resolvedHistory == savedUpdates)
        resolvedWaiting.resolvedAt = nil
        try resolvedReload.saveWaitingRecord(resolvedWaiting)
        let reopenedRecords = try resolvedReload.waitingRecords()
        precondition(reopenedRecords == [waiting])
        var deletedUpdate = firstUpdate; deletedUpdate.deletedAt = Date()
        try waitingReload.saveWaitingUpdate(deletedUpdate)
        do { try waitingReload.saveWaitingUpdate(firstUpdate); preconditionFailure("Resurrected update") } catch {}
        var deletedWaiting = waiting; deletedWaiting.deletedAt = Date()
        try waitingReload.saveWaitingRecord(deletedWaiting)
        let remainingWaiting = try waitingReload.waitingRecords()
        precondition(remainingWaiting.isEmpty)
        do { try waitingReload.saveWaitingRecord(waiting); preconditionFailure("Resurrected record") } catch {}
        do { try waitingReload.saveWaitingUpdate(secondUpdate); preconditionFailure("Updated deleted record") } catch {}
        // Borrowing/lending retains independent items, return history, and deletion tombstones.
        var borrowed = BorrowedItem(person: "Doug", item: "Ladder", direction: .borrowing)
        let lent = BorrowedItem(person: "Doug", item: "Book", direction: .lending)
        try again.saveBorrowedItem(borrowed)
        try again.saveBorrowedItem(lent)
        borrowed.returnedAt = Date(timeIntervalSince1970: 500)
        try again.saveBorrowedItem(borrowed)
        let loansReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let loans = try loansReload.borrowedItems()
        precondition(loans.count == 2)
        precondition(loans.first { $0.id == borrowed.id } == borrowed)
        precondition(loans.first { $0.id == lent.id } == lent)
        borrowed.returnedAt = nil
        try loansReload.saveBorrowedItem(borrowed)
        let undoneLoans = try loansReload.borrowedItems()
        precondition(undoneLoans.allSatisfy { $0.returnedAt == nil })
        var deletedLoan = borrowed; deletedLoan.deletedAt = Date()
        try loansReload.saveBorrowedItem(deletedLoan)
        do { try loansReload.saveBorrowedItem(borrowed); preconditionFailure("Resurrected loan") } catch {}
        let loansAfterDelete = try loansReload.borrowedItems()
        precondition(loansAfterDelete == [lent])
        let loanBackup = try JSONDecoder().decode(CloudStore.Backup.self, from: loansReload.exportBackup())
        precondition(loanBackup.entries.filter { $0.key.hasPrefix("borrowing.item.") }.count == 2)
        var markerCalendar = Calendar(identifier: .gregorian)
        markerCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let markerDate = markerCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        var marker = LastTimeEntry(title: "Cleaned the gutters", date: markerDate, calendar: markerCalendar)
        func markerDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
            markerCalendar.date(from: DateComponents(year: year, month: month, day: day))!
        }
        precondition(marker.elapsed(since: markerDate, calendar: markerCalendar) == "Today")
        precondition(marker.elapsed(since: markerDay(2026, 11, 2), calendar: markerCalendar) == "Yesterday")
        precondition(marker.elapsed(since: markerDay(2026, 11, 3), calendar: markerCalendar) == "2 days ago")
        precondition(marker.elapsed(since: markerDay(2026, 11, 8), calendar: markerCalendar) == "About a week ago")
        precondition(marker.elapsed(since: markerDay(2026, 12, 1), calendar: markerCalendar) == "About a month ago")
        precondition(marker.elapsed(since: markerDay(2027, 11, 1), calendar: markerCalendar) == "About a year ago")
        var travelCalendar = markerCalendar; travelCalendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let travelParts = travelCalendar.dateComponents([.year, .month, .day], from: marker.date(calendar: travelCalendar))
        precondition(travelParts.year == 2026 && travelParts.month == 11 && travelParts.day == 1)
        try again.saveLastTimeEntry(marker)
        marker.setDate(markerDay(2026, 11, 5), calendar: markerCalendar)
        try again.saveLastTimeEntry(marker)
        let markerReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let savedMarkers = try markerReload.lastTimeEntries()
        precondition(savedMarkers == [marker] && savedMarkers[0].day == 5)
        let markerBackup = try JSONDecoder().decode(CloudStore.Backup.self, from: markerReload.exportBackup())
        precondition(markerBackup.entries.contains { $0.key == "lasttime.entry." + marker.id.uuidString })
        var deletedMarker = marker; deletedMarker.deletedAt = Date()
        try markerReload.saveLastTimeEntry(deletedMarker)
        let markersAfterDelete = try markerReload.lastTimeEntries()
        precondition(markersAfterDelete.isEmpty)
        do { try markerReload.saveLastTimeEntry(marker); preconditionFailure("Resurrected marker") } catch {}
        // Collections have independent schemas, durable row edits, and atomic CSV imports.
        let recordCSV = try InventoryCSV("Title,Artist,Catalog\nA record,An artist,0012\nAnother record,Another artist,0003")
        let recordCollection = InventoryCollection(name: "Records", fields: recordCSV.fields)
        try again.createInventory(recordCollection, rows: recordCSV.rows)
        let animalCollection = InventoryCollection(name: "Stuffed animals", fields: ["Name", "Species"])
        try again.createInventory(animalCollection, rows: [["Hippo", "Hippopotamus"]])
        var inventoryRows = try again.inventoryRecords(for: recordCollection.id)
        precondition(inventoryRows.count == 2 && inventoryRows.contains { $0.values[2] == "0012" })
        let newRecord = InventoryRecord(collectionID: recordCollection.id, values: ["Third record", "Artist", "0004"])
        try again.saveInventoryRecord(newRecord)
        inventoryRows[0].values[1] = "Edited artist"
        try again.saveInventoryRecord(inventoryRows[0])
        let inventoryReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let reopenedInventory = try inventoryReload.inventoryRecords(for: recordCollection.id)
        precondition(reopenedInventory.count == 3 && reopenedInventory.contains(inventoryRows[0]))
        let animals = try inventoryReload.inventoryRecords(for: animalCollection.id)
        precondition(animals.count == 1 && animals[0].values == ["Hippo", "Hippopotamus"])
        let badCollection = InventoryCollection(name: "Bad import", fields: ["Name", "Notes"])
        do { try inventoryReload.createInventory(badCollection, rows: [["Valid", "Row"], ["Too", "many", "values"]]); preconditionFailure("Partial import succeeded") } catch {}
        let afterFailedImport = try inventoryReload.inventoryCollections()
        let failedRows = try inventoryReload.inventoryRecords(for: badCollection.id)
        precondition(!afterFailedImport.contains { $0.id == badCollection.id } && failedRows.isEmpty)
        var deletedInventoryRow = newRecord; deletedInventoryRow.deletedAt = Date()
        try inventoryReload.saveInventoryRecord(deletedInventoryRow)
        do { try inventoryReload.saveInventoryRecord(newRecord); preconditionFailure("Resurrected inventory record") } catch {}
        // Display titles are a collection preference, never a schema or row rewrite.
        var titledCollection = recordCollection; titledCollection.titleFieldIndex = 1
        try inventoryReload.saveInventoryCollection(titledCollection)
        let titleReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let titledCollections = try titleReload.inventoryCollections()
        precondition(titledCollections.first { $0.id == recordCollection.id }?.titleFieldIndex == 1)
        let titleSortedRows = try titleReload.inventoryRecords(for: recordCollection.id)
        precondition(titleSortedRows.count == 2 && titleSortedRows.contains(inventoryRows[0]))
        titledCollection.titleFieldIndex = -1
        try titleReload.saveInventoryCollection(titledCollection)
        let noTitleCollections = try titleReload.inventoryCollections()
        let savedNoTitle = noTitleCollections.first { $0.id == recordCollection.id }!
        precondition(savedNoTitle.titleFieldIndex == -1 && savedNoTitle.title(for: inventoryRows[0]) == nil)
        let unchangedRows = try titleReload.inventoryRecords(for: recordCollection.id)
        precondition(Set(unchangedRows.map(\.id)) == Set(titleSortedRows.map(\.id)))
        var invalidTitle = titledCollection; invalidTitle.titleFieldIndex = 99
        do { try titleReload.saveInventoryCollection(invalidTitle); preconditionFailure("Saved invalid title field") } catch {}
        var changedSchema = recordCollection; changedSchema.fields.append("Extra")
        do { try inventoryReload.saveInventoryCollection(changedSchema); preconditionFailure("Changed schema without migrating rows") } catch {}
        let inventoryBackup = try JSONDecoder().decode(CloudStore.Backup.self, from: inventoryReload.exportBackup())
        precondition(inventoryBackup.entries.contains { $0.key == "inventory.collection." + animalCollection.id.uuidString })
        precondition(inventoryBackup.entries.filter { $0.key.hasPrefix("inventory.record.") }.count == 4)
        var deletedCollection = recordCollection; deletedCollection.deletedAt = Date()
        try inventoryReload.saveInventoryCollection(deletedCollection)
        do { try inventoryReload.saveInventoryCollection(recordCollection); preconditionFailure("Resurrected collection") } catch {}
        do { try inventoryReload.saveInventoryRecord(inventoryRows[0]); preconditionFailure("Edited a deleted collection") } catch {}
        // Last Time ownership is a household filter, with Shared as the legacy default.
        var sageMarker = LastTimeEntry(title: "Sage marker")
        sageMarker.owner = .me
        var danMarker = LastTimeEntry(title: "Dan marker")
        danMarker.owner = .husband
        let sharedMarker = LastTimeEntry(title: "Shared marker")
        precondition(sharedMarker.assignedTo == .shared && sharedMarker.isVisible(to: .me) && sharedMarker.isVisible(to: .husband))
        precondition(sageMarker.isVisible(to: .me) && !sageMarker.isVisible(to: .husband))
        precondition(danMarker.isVisible(to: .husband) && !danMarker.isVisible(to: .me))
        let legacyMarker = try JSONDecoder().decode(LastTimeEntry.self, from: JSONEncoder().encode(sharedMarker))
        precondition(legacyMarker.owner == nil && legacyMarker.assignedTo == .shared)
        try again.saveLastTimeEntry(sageMarker)
        try again.saveLastTimeEntry(danMarker)
        try again.saveLastTimeEntry(sharedMarker)
        let ownershipReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let ownedMarkers = try ownershipReload.lastTimeEntries()
        precondition(ownedMarkers.contains(sageMarker) && ownedMarkers.contains(danMarker) && ownedMarkers.contains(sharedMarker))
        // Every new feature writes beneath the same shareable household root.
        let householdRows = try ownershipReload.container.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "HHEntry"))
        let lifePrefixes = ["waiting.record.", "waiting.update.", "borrowing.item.", "lasttime.entry.", "inventory.collection.", "inventory.record."]
        let lifeRows = householdRows.filter { row in
            guard let key = row.value(forKey: "key") as? String else { return false }
            return lifePrefixes.contains { key.hasPrefix($0) }
        }
        precondition(!lifeRows.isEmpty && lifeRows.allSatisfy { $0.value(forKey: "household") != nil })
        let homeIDs = Set(lifeRows.compactMap { ($0.value(forKey: "household") as? NSManagedObject)?.objectID })
        precondition(homeIDs.count == 1)
        let entities = CloudStore.model().entities
        precondition(entities.allSatisfy { $0.uniquenessConstraints.isEmpty })
        precondition(entities.flatMap { $0.attributesByName.values }.allSatisfy { $0.isOptional })
        var importedNoteTask = Reminder(title: "Prayer list", message: "", date: Date(), frequency: .once)
        importedNoteTask.notes = "Original note from Reminders"
        try again.migrateTaskNote(&importedNoteTask)
        precondition(importedNoteTask.taskNote == importedNoteTask.notes && importedNoteTask.linkedNoteID == nil)
        let noSeparateNote = try again.note(id: importedNoteTask.id)
        precondition(noSeparateNote == nil)
        let linkedEdit = HouseNote(title: "Old shared note", body: "Existing linked text\n🦛")
        try again.saveNote(linkedEdit)
        var linkedTaskToMigrate = Reminder(title: "Linked task", message: "", date: Date(), frequency: .once)
        linkedTaskToMigrate.linkedNoteID = linkedEdit.id
        linkedTaskToMigrate.notesMigrationVersion = 1
        try again.migrateTaskNote(&linkedTaskToMigrate)
        precondition(linkedTaskToMigrate.taskNote == linkedEdit.body && linkedTaskToMigrate.linkedNoteID == nil)
        var secondLinkedTask = Reminder(title: "Second task", message: "", date: Date(), frequency: .once)
        secondLinkedTask.linkedNoteID = linkedEdit.id
        try again.migrateTaskNote(&secondLinkedTask)
        linkedTaskToMigrate.taskNote = "Edited inside task"
        try again.save(linkedTaskToMigrate)
        let savedEmbeddedTasks = try again.tasks()
        precondition(savedEmbeddedTasks.contains { $0.id == linkedTaskToMigrate.id && $0.taskNote == "Edited inside task" })
        let independentSource = try again.note(id: linkedEdit.id)
        precondition(independentSource == linkedEdit && secondLinkedTask.taskNote == linkedEdit.body)
        linkedTaskToMigrate.taskNote = ""
        linkedTaskToMigrate.linkedNoteID = linkedEdit.id // Stale legacy link cannot refill cleared text.
        try again.migrateTaskNote(&linkedTaskToMigrate)
        precondition(linkedTaskToMigrate.taskNote == "" && linkedTaskToMigrate.linkedNoteID == nil)
        try again.save(linkedTaskToMigrate)
        let embeddedReload = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let persistedEmbeddedTasks = try embeddedReload.tasks()
        precondition(persistedEmbeddedTasks.contains { $0.id == linkedTaskToMigrate.id && $0.taskNote == "" && $0.linkedNoteID == nil })
        var pendingTask = Reminder(title: "Arrived before note", message: "", date: Date(), frequency: .once)
        let lateNote = HouseNote(title: "Later note", body: "Keep late-arriving text")
        pendingTask.linkedNoteID = lateNote.id
        try again.migrateTaskNote(&pendingTask)
        precondition(pendingTask.taskNote == nil && pendingTask.linkedNoteID == lateNote.id)
        try again.saveNote(lateNote)
        try again.migrateTaskNote(&pendingTask)
        precondition(pendingTask.taskNote == lateNote.body && pendingTask.linkedNoteID == nil)
        var unlinkedTask = Reminder(title: "Previously unlinked", message: "", date: Date(), frequency: .once)
        unlinkedTask.notes = "Recovery text must not reappear"
        unlinkedTask.notesMigrationVersion = 2
        try again.migrateTaskNote(&unlinkedTask)
        precondition(unlinkedTask.taskNote == "" && unlinkedTask.linkedNoteID == nil)
        var completedTask = Reminder(title: "Completed task", message: "", date: Date(), frequency: .once)
        completedTask.completed = true
        completedTask.linkedNoteID = linkedEdit.id
        try again.migrateTaskNote(&completedTask)
        precondition(completedTask.taskNote == linkedEdit.body && completedTask.linkedNoteID == nil)
        var generatedOnly = Reminder(title: "Repeat", message: "", date: Date(), frequency: .once)
        generatedOnly.notes = "\n\nImported repeating reminder. Review its repeat schedule in HouseHippo. Original rule: RRULE FREQ=DAILY;INTERVAL=1"
        generatedOnly.matchImportedRecurrence()
        try again.migrateTaskNote(&generatedOnly)
        precondition(generatedOnly.taskNote == "" && generatedOnly.linkedNoteID == nil)
        let noteToDelete = HouseNote(title: "Delete me", body: "Original content")
        try again.saveNote(noteToDelete)
        var linkedTask = Reminder(title: "Keep task", message: "", date: Date(), frequency: .once)
        linkedTask.linkedNoteID = noteToDelete.id
        try again.save(linkedTask)
        try again.deleteNote(id: noteToDelete.id)
        let afterDeletion = try again.tasks()
        precondition(afterDeletion.contains { $0.id == linkedTask.id && $0.linkedNoteID == nil })
        let afterDeleteNotes = try again.notes()
        precondition(!afterDeleteNotes.contains { $0.id == noteToDelete.id })
        let tombstone = try again.note(id: noteToDelete.id)
        precondition(tombstone?.deletedAt != nil)
        var staleDeletedLink = Reminder(title: "Deleted note", message: "", date: Date(), frequency: .once)
        staleDeletedLink.linkedNoteID = noteToDelete.id
        staleDeletedLink.notes = "Do not resurrect this text"
        try again.migrateTaskNote(&staleDeletedLink)
        precondition(staleDeletedLink.taskNote == "" && staleDeletedLink.linkedNoteID == nil)
        do { try again.saveNote(noteToDelete); fatalError("Stale editor resurrected deleted note") } catch {}
        try again.deleteNote(id: noteToDelete.id) // Idempotent.
        try again.deleteNote(id: linkedEdit.id)
        importedNoteTask.linkedNoteID = linkedEdit.id // Simulate a stale task arriving from another device.
        try again.migrateTaskNote(&importedNoteTask)
        precondition(importedNoteTask.linkedNoteID == nil)
        try again.migrateLegacyNotebook()
        try again.deleteNote(id: UUID(uuidString: "AA904DC3-3500-4B9D-B381-A454AF193F90")!)
        try again.migrateLegacyNotebook()
        let afterLegacyDelete = try again.notes()
        precondition(!afterLegacyDelete.contains { $0.id == UUID(uuidString: "AA904DC3-3500-4B9D-B381-A454AF193F90")! })
        var mealCalendar = Calendar(identifier: .gregorian)
        mealCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let oldSunday = mealCalendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let nextSaturday = mealCalendar.date(byAdding: .day, value: 6, to: oldSunday)!
        let oldPrefix = "househippo.dinner." + String(Int(oldSunday.timeIntervalSince1970)) + "."
        try again.put(Data("Sunday dinner".utf8), key: oldPrefix + "0")
        try again.put(Data("Saturday dinner".utf8), key: oldPrefix + "6")
        try again.migrateMealDates(calendar: mealCalendar)
        let sundayDinner = try again.read(MealWeek.storageKey(for: oldSunday, calendar: mealCalendar))
        let saturdayDinner = try again.read(MealWeek.storageKey(for: nextSaturday, calendar: mealCalendar))
        precondition(sundayDinner == Data("Sunday dinner".utf8) && saturdayDinner == Data("Saturday dinner".utf8))
        try again.put(Data(), key: MealWeek.storageKey(for: oldSunday, calendar: mealCalendar))
        try again.migrateMealDates(calendar: mealCalendar)
        let intentionallyCleared = try again.read(MealWeek.storageKey(for: oldSunday, calendar: mealCalendar))
        precondition(intentionallyCleared == Data()) // Migration must not resurrect a cleared dinner.
        let saturdayStart = MealWeek.start(containing: oldSunday, calendar: mealCalendar)
        precondition(mealCalendar.component(.weekday, from: saturdayStart) == 7)
        precondition(mealCalendar.component(.day, from: saturdayStart) == 31)
        precondition(MealWeek.start(containing: nextSaturday, calendar: mealCalendar) == nextSaturday)
        let friday = mealCalendar.date(byAdding: .day, value: -1, to: nextSaturday)!
        precondition(MealWeek.start(containing: friday, calendar: mealCalendar) == saturdayStart)
        let afterReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let reopenedDeleted = try afterReopen.note(id: noteToDelete.id)
        precondition(reopenedDeleted?.deletedAt != nil)
        let appleSource = AppleNoteImportRecord(id: "apple-shared-001", title: "Shared shopping", body: "Original text\nQuotes: \"keep\" · 🦛", html: "<div>Original text</div>", folder: "Shared folder", attachments: 0, locked: false)
        let appleAttachment = AppleNoteImportRecord(id: "apple-shared-002", title: "Shared scans", body: "Text only", html: "<div>Text only<img src='cid:scan'></div>", folder: "Shared folder", attachments: 1, locked: false)
        let appleLocked = AppleNoteImportRecord(id: "apple-shared-003", title: "Locked", body: "", html: "", folder: "Shared folder", attachments: 0, locked: true)
        let appleError = AppleNoteImportRecord(id: "apple-shared-004", title: "Unreadable", body: "", html: "", folder: "Shared folder", attachments: 0, locked: false, readError: "Not downloaded")
        let importedApple = try again.importAppleNotes([appleSource, appleAttachment, appleLocked, appleError])
        precondition(importedApple.imported == 2 && importedApple.unreadable == 2 && importedApple.withAttachments == 1)
        let stableAppleID = CloudStore.appleNoteID(sourceID: appleSource.id)
        let appleCopy = try again.note(id: stableAppleID)
        precondition(appleCopy?.body == appleSource.body && appleCopy?.title == appleSource.title)
        precondition(appleCopy?.appleNotesOriginalHTML == appleSource.html)
        var appleEdited = appleCopy!
        appleEdited.body = "Edited in HouseHippo"
        try again.saveNote(appleEdited)
        let duplicateApple = try again.importAppleNotes([appleSource, appleSource])
        precondition(duplicateApple.imported == 0 && duplicateApple.alreadyImported == 2)
        let stillEdited = try again.note(id: stableAppleID)
        precondition(stillEdited?.body == "Edited in HouseHippo")
        try again.deleteNote(id: stableAppleID)
        let deletedApple = try again.importAppleNotes([appleSource])
        precondition(deletedApple.imported == 0 && deletedApple.alreadyImported == 1)
        let sameTitle = AppleNoteImportRecord(id: "apple-shared-other", title: appleSource.title, body: "Different note", html: "", folder: "Other shared folder", attachments: 0, locked: false)
        let anotherApple = try again.importAppleNotes([sameTitle])
        precondition(anotherApple.imported == 1)
        precondition(CloudStore.appleNoteID(sourceID: sameTitle.id) != stableAppleID)
        let preservedTask = Reminder(title: "Keep task note", message: "", date: Date(), frequency: .flexible)
        var resetLinkedTask = preservedTask
        let linkedSource = HouseNote(title: "Task source", body: "Keep this task text")
        try again.saveNote(linkedSource)
        resetLinkedTask.linkedNoteID = linkedSource.id
        try again.save(resetLinkedTask)
        try again.resetNotebook()
        let clearedNotebook = try again.notes()
        precondition(clearedNotebook.isEmpty)
        let preservedTasks = try again.tasks()
        precondition(preservedTasks.first { $0.id == resetLinkedTask.id }?.taskNote == linkedSource.body)
        do { try again.saveNote(appleEdited); fatalError("Reset allowed a stale editor") } catch {}
        let freshImport = try again.importAppleNotes([appleSource])
        precondition(freshImport.imported == 1)
        let freshNotes = try again.notes()
        precondition(freshNotes.count == 1 && freshNotes[0].id != stableAppleID)
        let repeatedFreshImport = try again.importAppleNotes([appleSource])
        precondition(repeatedFreshImport.alreadyImported == 1)
        let freshReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let reopenedFreshImport = try freshReopen.importAppleNotes([appleSource])
        precondition(reopenedFreshImport.alreadyImported == 1)
        print("Notebook reset checks passed: clears notes, preserves task text, blocks stale saves, allows fresh import, deduplicates and survives reopen.")
        let foodCases: [(String, GroceryCategory)] = [
            ("2 lb apples", .produce), ("MILK", .dairy), ("Almond milk", .dairy),
            ("eggplant", .produce), ("peanut butter", .pantry), ("chicken broth", .pantry),
            ("frozen peas", .frozen), ("canned tomatoes", .pantry), ("bell pepper", .produce),
            ("black pepper", .pantry), ("cat litter", .household), ("whole wheat bread", .bakery),
            ("salmon", .meat), ("coffee", .drinks), ("mystery item", .other)
        ]
        for (name, expected) in foodCases { precondition(GroceryCategory.suggest(for: name) == expected, name) }
        var food = GroceryItem(name: "milk")
        food.categoryOverride = .pantry
        precondition(food.category == .pantry)
        food.name = "apples"
        precondition(food.category == .pantry)
        food.categoryOverride = nil
        precondition(food.category == .produce)
        try again.put(Data("- [ ] Milk\n- [x] Bread\n\n• 2 lb apples".utf8), key: "househippo.groceries")
        try again.migrateGroceryText()
        let groceries = try again.groceries()
        precondition(groceries.count == 3)
        precondition(groceries.first { $0.name == "Bread" }?.checked == true)
        var milk = groceries.first { $0.name == "Milk" }!
        milk.checked = true
        try again.saveGrocery(milk)
        var apples = groceries.first { $0.name == "2 lb apples" }!
        apples.name = "3 lb apples"
        try again.saveGrocery(apples)
        let independentItems = try again.groceries()
        precondition(independentItems.first { $0.id == milk.id }?.checked == true)
        precondition(independentItems.first { $0.id == apples.id }?.name == "3 lb apples")
        try again.deleteGrocery(milk)
        try again.deleteGrocery(milk)
        try again.migrateGroceryText()
        let afterGroceryDelete = try again.groceries()
        precondition(afterGroceryDelete.count == 2 && !afterGroceryDelete.contains { $0.id == milk.id })
        do { try again.saveGrocery(milk); fatalError("Stale grocery editor resurrected deletion") } catch {}
        let groceryReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let restoredGroceries = try groceryReopen.groceries()
        precondition(restoredGroceries == afterGroceryDelete)
        let oldGroceryText = try groceryReopen.read("househippo.groceries")
        precondition(oldGroceryText != nil)
        try groceryReopen.saveGrocery(GroceryItem(name: "Checked A", checked: true))
        try groceryReopen.saveGrocery(GroceryItem(name: "Checked B", checked: true))
        let keepGrocery = GroceryItem(name: "Keep unchecked")
        try groceryReopen.saveGrocery(keepGrocery)
        let beforeClear = try groceryReopen.groceries()
        let expectedUnchanged = beforeClear.filter { !$0.checked }
        try groceryReopen.clearCheckedGroceries()
        let afterClear = try groceryReopen.groceries()
        precondition(afterClear == expectedUnchanged)
        precondition(afterClear.contains { $0.id == keepGrocery.id })
        let afterClearRevision = groceryReopen.revision
        try groceryReopen.clearCheckedGroceries()
        precondition(groceryReopen.revision == afterClearRevision)
        try groceryReopen.migrateGroceryText()
        let noRecreatedGroceries = try groceryReopen.groceries()
        precondition(noRecreatedGroceries == expectedUnchanged)
        let clearReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let durableClear = try clearReopen.groceries()
        precondition(durableClear == expectedUnchanged)
        var retiredTask = Reminder(title: "Synced completion", message: "", date: Date(), frequency: .once)
        retiredTask.kind = .task
        try clearReopen.save(retiredTask)
        try clearReopen.retireCompletedTask(retiredTask)
        let stillActive = try clearReopen.tasks()
        precondition(stillActive.contains { $0.id == retiredTask.id })
        retiredTask.completed = true
        retiredTask.lastCompleted = Date()
        try clearReopen.save(retiredTask)
        try clearReopen.retireCompletedTask(retiredTask)
        let todayPreserved = try clearReopen.tasks()
        precondition(todayPreserved.contains { $0.id == retiredTask.id })
        retiredTask.lastCompleted = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        try clearReopen.save(retiredTask)
        try clearReopen.retireCompletedTask(retiredTask)
        let removedPayload = try clearReopen.read("task." + retiredTask.id.uuidString)
        precondition(removedPayload == nil)
        var staleEdit = retiredTask
        staleEdit.completed = false
        try clearReopen.save(staleEdit)
        let retiredReopen = CloudStore(directory: base, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        let afterRetirement = try retiredReopen.tasks(includeDeleted: true)
        precondition(!afterRetirement.contains { $0.id == retiredTask.id })
        print("Retirement checks passed: active tasks retained, completed payload removed, stale saves blocked and durable reopen.")
        print("Bulk grocery clear checks passed: all checked removed, unchecked unchanged, empty clear is a no-op, no reimport resurrection and durable reopen.")
        print("Grocery checks passed: deterministic categories, phrase/token precedence, manual overrides, checkbox-text migration, independent item edits, deletion, no resurrection and reopen.")
        print("Apple Notes checks passed: exact text preservation, original HTML metadata, bulk import, unreadable/locked skips, source-ID deduplication, edited copy preservation, deleted copy protection and distinct same-title notes.")
        print("Deletion/meal checks passed: note removal, task unlinking, stale-editor protection, no resurrection, reopen, Saturday week boundaries, DST-safe dinner migration and preserved cleared dinners.")
        print("Task note checks passed: inline migration, independent task text, source preservation, cleared text stays empty, durable reopen, late CloudKit delivery and completed tasks.")
        let transferSuite = "HouseHippo.transfer." + UUID().uuidString
        let transferDefaults = UserDefaults(suiteName: transferSuite)!
        let transferBase = base.appendingPathComponent("transfer")
        defer { transferDefaults.removePersistentDomain(forName: transferSuite) }
        let transfer = CloudStore(directory: transferBase, cloudEnabled: false, defaults: transferDefaults, legacyDefaults: nil)
        let snapshot = try retiredReopen.exportBackup()
        let sourceBackup = try JSONDecoder().decode(CloudStore.Backup.self, from: snapshot)
        let imported = try transfer.importBackup(snapshot)
        precondition(imported > 0)
        for entry in sourceBackup.entries {
            if entry.key.hasPrefix("task."), sourceBackup.entries.contains(where: { $0.key == "retired." + entry.key }) { continue }
            let actual = try transfer.read(entry.key)
            precondition(actual == entry.data)
        }
        try transfer.put(Data("newer destination edit".utf8), key: "househippo.notes")
        let repeated = try transfer.importBackup(snapshot)
        precondition(repeated == 0)
        let transferPreservedEdit = try transfer.read("househippo.notes")
        precondition(transferPreservedEdit == Data("newer destination edit".utf8))
        let reopenedTransfer = CloudStore(directory: transferBase, cloudEnabled: false, defaults: transferDefaults, legacyDefaults: nil)
        let durableEdit = try reopenedTransfer.read("househippo.notes")
        precondition(durableEdit == transferPreservedEdit)
        var rejected = false
        let invalid = CloudStore.Backup(format: "Other app", version: 1, entries: [])
        do { _ = try transfer.importBackup(JSONEncoder().encode(invalid)) } catch { rejected = true }
        precondition(rejected)
        if let path = ProcessInfo.processInfo.environment["HOUSEHIPPO_TRANSFER_FILE"] {
            let fileData = try Data(contentsOf: URL(fileURLWithPath: path))
            let fileBackup = try JSONDecoder().decode(CloudStore.Backup.self, from: fileData)
            let fileSuite = "HouseHippo.file-transfer." + UUID().uuidString
            let fileDefaults = UserDefaults(suiteName: fileSuite)!
            defer { fileDefaults.removePersistentDomain(forName: fileSuite) }
            let destination = CloudStore(directory: base.appendingPathComponent("file-transfer"), cloudEnabled: false, defaults: fileDefaults, legacyDefaults: nil)
            let fileCount = try destination.importBackup(fileData)
            precondition(fileCount == fileBackup.entries.count)
            for entry in fileBackup.entries {
                let actual = try destination.read(entry.key)
                precondition(actual == entry.data)
            }
            print("Verified transfer file: \(fileCount) records imported with identical payloads.")
        }
        print("Backup transfer checks passed: payloads preserved, idempotent import, destination edits kept, retirement markers retained, invalid format rejected and durable reopen.")
        var conversionTask = Reminder(title: "Await reply", message: "", date: Date(), frequency: .anytime)
        conversionTask.hasDueDate = false
        conversionTask.taskNote = "Sent the paperwork"
        try transfer.save(conversionTask)
        try transfer.convertToWaitingFor(conversionTask)
        let conversionReopen = CloudStore(directory: transferBase, cloudEnabled: false, defaults: transferDefaults, legacyDefaults: nil)
        let convertedRecords = try conversionReopen.waitingRecords()
        precondition(convertedRecords.contains { $0.id == conversionTask.id && $0.title == conversionTask.title })
        let convertedUpdates = try conversionReopen.waitingUpdates(for: conversionTask.id)
        precondition(convertedUpdates.count == 1 && convertedUpdates[0].text == conversionTask.taskNote)
        let convertedTasks = try conversionReopen.tasks()
        precondition(!convertedTasks.contains { $0.id == conversionTask.id })
        do { try transfer.convertToWaitingFor(conversionTask); preconditionFailure("Converted twice") } catch {}
        var scheduledConversion = conversionTask
        scheduledConversion.id = UUID(); scheduledConversion.frequency = .once; scheduledConversion.hasDueDate = true
        try transfer.save(scheduledConversion)
        do { try transfer.convertToWaitingFor(scheduledConversion); preconditionFailure("Converted scheduled task") } catch {}
        print("Waiting For conversion checks passed: title, notes, task removal, duplicate and eligibility protection.")
        print("Storage checks passed: migration, offline writes, independent tasks, reopen, deletion, recovery copy and CloudKit-compatible schema.")
    }
}
'''
# Swift precondition uses a nonthrowing autoclosure.
checks = checks.replace('precondition(try db.tasks().count == 1)', 'let initial = try db.tasks(); precondition(initial.count == 1)').replace('precondition(try db.read("househippo.notes") == Data("My notes".utf8))', 'let note = try db.read("househippo.notes"); precondition(note == Data("My notes".utf8))').replace('precondition(try db.tasks().count == 2)', 'let saved = try db.tasks(); precondition(saved.count == 2)').replace('precondition(try again.tasks().count == 1)', 'let remaining = try again.tasks(); precondition(remaining.count == 1)')
with tempfile.TemporaryDirectory(prefix='HouseHippo-storage-checks-') as directory:
    path = Path(directory)
    (path/'Checks.swift').write_text('import Foundation\n' + model + store.replace('import Foundation', '') + checks)
    subprocess.run(['swiftc', '-parse-as-library', '-module-cache-path', str(path/'cache'), str(path/'Checks.swift'), '-o', str(path/'checks')], check=True)
    subprocess.run([str(path/'checks')], check=True)
