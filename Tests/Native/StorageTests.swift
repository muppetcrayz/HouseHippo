import XCTest
import CoreData

/// Each test owns a fresh SQLite directory and preferences domain; CloudKit is off.
@MainActor final class StorageTests: XCTestCase {
    private func withStore(_ body: (CloudStore, URL, UserDefaults) throws -> Void) throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HouseHippo-XCTest-" + id)
        let suite = "HouseHippo.XCTest." + id
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
        defer {
            for persistentStore in store.container.persistentStoreCoordinator.persistentStores {
                try? store.container.persistentStoreCoordinator.remove(persistentStore)
            }
        }
        XCTAssertNil(store.loadError)
        try body(store, directory, defaults)
    }

    func testHouseholdSettingsPersistWithoutReassigningExistingContent() throws {
        try withStore { cloud, directory, defaults in
            let fresh = try cloud.householdConfiguration()
            XCTAssertEqual(fresh.ownerName, "Household owner")
            XCTAssertEqual(fresh.defaultInvestmentCents, 0)
            XCTAssertFalse(fresh.applyLegacyListRules)
            var task = Reminder(title: "Assigned", message: "", date: Date(), frequency: .once)
            task.owner = .husband
            try cloud.save(task)
            var settings = fresh
            settings.ownerName = "Alex"; settings.partnerName = "Sam"
            settings.partnerHourlyRate = "25"; settings.partnerTakeHomePercent = "80"
            settings.defaultInvestmentCents = 5000
            settings.budgetStartDay = "2030-01-01"; settings.budgetEndDay = "2031-01-01"
            try cloud.saveHouseholdConfiguration(settings)
            let reopened = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            XCTAssertEqual(try reopened.householdConfiguration(), settings)
            XCTAssertEqual(try reopened.tasks().first?.owner, .husband)
            XCTAssertEqual(try reopened.newPayPeriodBudget(startDay: "2030-01-04").investmentCents, 5000)
            XCTAssertEqual(HouseholdConfiguration.cached(in: defaults).partnerName, "Sam")
            var paycheck = settings.estimatedPaycheck(partner: true); paycheck.hours = "40"
            XCTAssertEqual(paycheck.netAmount, 800)
            var invalid = settings; invalid.nonWorkingWeekdays = Array(1...7)
            XCTAssertThrowsError(try cloud.saveHouseholdConfiguration(invalid))
            invalid = settings; invalid.partnerName = "Alex"
            XCTAssertThrowsError(try cloud.saveHouseholdConfiguration(invalid))
            invalid = settings; invalid.budgetStartDay = "not-a-date"
            XCTAssertThrowsError(try cloud.saveHouseholdConfiguration(invalid))
            XCTAssertEqual(try cloud.householdConfiguration(), settings)
            let backup = try JSONDecoder().decode(CloudStore.Backup.self, from: cloud.exportBackup())
            XCTAssertTrue(backup.entries.contains { $0.key == HouseholdConfiguration.key })
        }
    }

    func testExistingHouseholdGetsLegacyConfigurationOnlyOnce() throws {
        try withStore { cloud, directory, defaults in
            // Simulate a pre-settings installation with existing task data.
            let task = Reminder(title: "Existing", message: "", date: Date(), frequency: .once)
            try cloud.save(task)
            let context = cloud.container.viewContext
            let request = NSFetchRequest<NSManagedObject>(entityName: "HHEntry")
            request.predicate = NSPredicate(format: "key == %@ OR key == %@", HouseholdConfiguration.key, "payment.payday")
            for row in try context.fetch(request) { context.delete(row) }
            try context.save()
            let migrated = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            XCTAssertEqual(try migrated.householdConfiguration(), .legacy)
            XCTAssertEqual(try migrated.paydayAnchor(), "2026-11-27")
            var customized = try migrated.householdConfiguration(); customized.partnerName = "Custom partner"
            try migrated.saveHouseholdConfiguration(customized)
            let reopened = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            XCTAssertEqual(try reopened.householdConfiguration().partnerName, "Custom partner")
        }
    }

    func testMissedRecurringOccurrenceCarriesUntilPaidWithoutChangingSeries() throws {
        try withStore { cloud, _, _ in
            let bill = RecurringBill(title: "YouTube Premium", cents: 1399, day: "2026-12-05")
            try cloud.saveRecurringBill(bill)
            let due = bill.date
            try cloud.setRecurringBillUnpaid(bill, on: due, unpaid: true)
            try cloud.setRecurringBillUnpaid(bill, on: due, unpaid: true)
            var payments = try cloud.paymentsDue()
            XCTAssertEqual(payments.count, 1)
            let next = MoneyEntry(person: "", title: "", day: "2026-12-11", cents: 0).date
            let later = MoneyEntry(person: "", title: "", day: "2027-01-08", cents: 0).date
            XCTAssertFalse(payments[0].isCarriedRecurringBill(inPeriodStarting: due))
            XCTAssertTrue(payments[0].isCarriedRecurringBill(inPeriodStarting: next))
            XCTAssertTrue(payments[0].isCarriedRecurringBill(inPeriodStarting: later))
            XCTAssertEqual(try cloud.recurringBills(), [bill])
            try cloud.setRecurringBillUnpaid(bill, on: due, unpaid: false)
            payments = try cloud.paymentsDue()
            XCTAssertFalse(payments[0].isCarriedRecurringBill(inPeriodStarting: next))
            try cloud.setRecurringBillUnpaid(bill, on: due, unpaid: true)
            let january = MoneyEntry(person: "", title: "", day: "2027-01-05", cents: 0).date
            try cloud.setRecurringBillUnpaid(bill, on: january, unpaid: true)
            payments = try cloud.paymentsDue()
            XCTAssertEqual(payments.count, 2)
            XCTAssertEqual(payments.filter { $0.isCarriedRecurringBill(inPeriodStarting: later) }.reduce(0) { $0 + $1.cents }, 2798)
        }
    }

    func testBudgetedPaymentPostsToExistingOwedBalanceAndCanBeUndone() throws {
        try withStore { cloud, _, _ in
            let debt = MoneyEntry(person: "Dad", title: "Loan", day: "2026-12-01", cents: -300000)
            try cloud.saveMoneyEntry(debt)
            let planned = MoneyEntry(person: "Dad", title: "Payment", day: "2026-12-11", cents: 20000, budgetDay: "2026-12-11")
            try cloud.saveBudgetedMoneyPayment(planned)
            XCTAssertEqual(try cloud.moneyEntries(), [debt])
            XCTAssertEqual(try cloud.budgetedMoneyPayments(), [planned])
            let tooMuch = MoneyEntry(person: "Dad", title: "Payment", day: "2026-12-25", cents: 280001, budgetDay: "2026-12-25")
            XCTAssertThrowsError(try cloud.saveBudgetedMoneyPayment(tooMuch))
            var paid = planned
            paid.paidAt = Date()
            try cloud.saveBudgetedMoneyPayment(paid, replacing: planned)
            XCTAssertEqual(MoneyEntry.balance(try cloud.moneyEntries()), -280000)
            XCTAssertThrowsError(try cloud.saveBudgetedMoneyPayment(paid, replacing: planned))
            try cloud.saveBudgetedMoneyPayment(planned, replacing: paid)
            XCTAssertEqual(try cloud.moneyEntries(), [debt])
            XCTAssertEqual(try cloud.budgetedMoneyPayments(), [planned])
        }
    }

    func testPayPeriodSettingsAndOverdraftPersist() throws {
        try withStore { cloud, directory, defaults in
            XCTAssertEqual(try cloud.payPeriodDays(), 14)
            try cloud.savePayPeriodDays(7)
            try cloud.savePaydayAnchor("2026-12-09")
            var budget = PayPeriodBudget(startDay: "2026-12-09")
            budget.overdraftCents = 15000; budget.carryoverCents = 5000
            budget.extraSpendingCents = 7500
            budget.deferredBillKeys = ["bill:2026-12-09"]
            budget.billsSnapshotCents = 20000
            let change = PayScheduleChange(startDay: "2026-12-23", days: 7)
            try cloud.savePayScheduleChange(PayScheduleChange(startDay: change.startDay, days: 14))
            try cloud.savePayScheduleChange(change)
            try cloud.savePayPeriodBudget(budget)
            let reopened = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            XCTAssertEqual(try reopened.payPeriodDays(), 7)
            XCTAssertEqual(try reopened.paydayAnchor(), "2026-12-09")
            XCTAssertEqual(try reopened.payPeriodBudget(startDay: budget.startDay), budget)
            XCTAssertEqual(try reopened.savedPayPeriodBudgets(), [budget])
            XCTAssertEqual(try reopened.payScheduleChanges(), [change])
            XCTAssertThrowsError(try cloud.savePayScheduleChange(PayScheduleChange(startDay: change.startDay, days: 0)))
            budget.overdraftCents = nil
            try reopened.savePayPeriodBudget(budget)
            XCTAssertNil(try reopened.payPeriodBudget(startDay: budget.startDay)?.overdraftCents)
            XCTAssertThrowsError(try cloud.savePayPeriodDays(0))
            XCTAssertEqual(try cloud.payPeriodDays(), 7)
        }
    }

    func testDebtHistoryPersistsAndRejectsStaleBalance() throws {
        try withStore { cloud, _, _ in
            var debt = Debt(title: "Loan")
            debt.updateBalance(10000, note: "Opening")
            try cloud.saveDebt(debt)
            var stale = debt
            debt.updateBalance(8000, note: "Payment")
            try cloud.saveDebt(debt)
            stale.updateBalance(9000, note: "Stale payment")
            XCTAssertThrowsError(try cloud.saveDebt(stale))
            XCTAssertEqual(try cloud.debts(), [debt])
            debt.updateBalance(0, note: "Final payment", paidOff: true)
            try cloud.saveDebt(debt)
            let loaded = try XCTUnwrap(cloud.debts().first)
            XCTAssertTrue(loaded.isPaidOff)
            XCTAssertEqual(loaded.balance, 0)
            XCTAssertEqual(loaded.history.map(\.cents), [10000, 8000, 0])
        }
    }

    func testCalendarChoicesIgnoreLegacySharedEntriesAndStayOutOfHouseholdStorage() throws {
        try withStore { cloud, _, defaults in
            let legacy = Data(#"{"label":"Other account calendar"}"#.utf8)
            try cloud.put(legacy, key: "dashboard.calendar.sage")
            let calendar = DashboardCalendarStore(defaults: defaults, reader: FakeDashboardCalendarReader())
            calendar.refresh()
            XCTAssertEqual(calendar.sageID, "")
            calendar.sageID = "apple"; calendar.danID = "google"
            XCTAssertEqual(try cloud.read("dashboard.calendar.sage"), legacy)
            XCTAssertNil(try cloud.read("dashboard.calendar.dan"))
            let reopened = DashboardCalendarStore(defaults: defaults, reader: FakeDashboardCalendarReader())
            XCTAssertEqual(reopened.sageID, "apple"); XCTAssertEqual(reopened.danID, "google")
        }
    }

    func testHouseholdContentDoesNotChangeWithSelectedPerson() throws {
        try withStore { cloud, _, defaults in
            let note = HouseNote(title: "Household note", body: "Shared text")
            let item = BorrowedItem(person: "Neighbor", item: "Ladder", direction: .lending)
            let bill = PaymentDue(title: "Utilities", cents: 12000, day: "2030-01-01")
            let debt = Debt(title: "Household loan")
            try cloud.saveNote(note)
            try cloud.saveBorrowedItem(item)
            try cloud.savePaymentDue(bill)
            try cloud.saveDebt(debt)
            for person in [Reminder.Owner.me, .husband, .shared] {
                defaults.set(person.rawValue, forKey: "househippo.person")
                XCTAssertEqual(try cloud.notes(), [note])
                XCTAssertEqual(try cloud.borrowedItems(), [item])
                XCTAssertEqual(try cloud.paymentsDue(), [bill])
                XCTAssertEqual(try cloud.debts(), [debt])
            }
        }
    }

    func testFreshStoreHasNoHouseholdDataOrCloudConnections() throws {
        try withStore { store, _, _ in
            XCTAssertFalse(store.cloudEnabled)
            XCTAssertTrue(try store.tasks().isEmpty)
            XCTAssertTrue(try store.groceries().isEmpty)
            XCTAssertTrue(try store.notes().isEmpty)
            XCTAssertTrue(try store.inventoryCollections().isEmpty)
            XCTAssertTrue(try store.waitingRecords().isEmpty)
            XCTAssertTrue(store.container.persistentStoreDescriptions.allSatisfy { $0.cloudKitContainerOptions == nil })
        }
    }

    func testGroceryCategoryMemorySurvivesClearingAndReopen() throws {
        try withStore { store, directory, defaults in
            var item = GroceryItem(name: "Special greens")
            try store.saveGrocery(item)
            item.categoryOverride = .produce
            try store.saveGrocery(item)
            item.checked = true
            try store.saveGrocery(item)
            try store.clearCheckedGroceries()
            let reopened = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            let next = GroceryItem(name: "  SPECIAL   GREENS  ")
            try reopened.saveGrocery(next)
            var loaded = try XCTUnwrap(reopened.groceries().first)
            XCTAssertEqual(loaded.category, .produce)
            loaded.categoryOverride = nil
            try reopened.saveGrocery(loaded)
            try reopened.saveGrocery(GroceryItem(name: "special greens"))
            XCTAssertTrue(try reopened.groceries().allSatisfy { $0.category == .other })
        }
    }

    func testGroceryEditsPersistAcrossReopen() throws {
        try withStore { store, directory, defaults in
            var item = GroceryItem(name: "Milk")
            try store.saveGrocery(item)
            item.checked = true; item.categoryOverride = .other
            try store.saveGrocery(item)
            let reopened = CloudStore(directory: directory, cloudEnabled: false, defaults: defaults, legacyDefaults: nil)
            XCTAssertNil(reopened.loadError)
            XCTAssertEqual(try reopened.groceries(), [item])
        }
    }

    func testClearingCheckedGroceriesPreservesUncheckedAndRejectsStaleSaves() throws {
        try withStore { store, _, _ in
            let checked = GroceryItem(name: "Milk", checked: true)
            let unchecked = GroceryItem(name: "Apples")
            try store.saveGrocery(checked); try store.saveGrocery(unchecked)
            try store.clearCheckedGroceries()
            XCTAssertEqual(try store.groceries(), [unchecked])
            XCTAssertThrowsError(try store.saveGrocery(checked))
            XCTAssertNoThrow(try store.clearCheckedGroceries())
            XCTAssertEqual(try store.groceries(), [unchecked])
        }
    }

    func testGroceryDeletionIsIdempotent() throws {
        try withStore { store, _, _ in
            let item = GroceryItem(name: "Bread")
            try store.saveGrocery(item)
            try store.deleteGrocery(item); try store.deleteGrocery(item)
            XCTAssertTrue(try store.groceries().isEmpty)
            XCTAssertThrowsError(try store.saveGrocery(item))
        }
    }

    func testGroceryMigrationIsIdempotentAndKeepsLaterEdits() throws {
        try withStore { store, _, _ in
            try store.put(Data("- [x] Milk\n- [ ] Apples\n\n".utf8), key: "househippo.groceries")
            try store.migrateGroceryText()
            var items = try store.groceries()
            XCTAssertEqual(items.count, 2)
            XCTAssertEqual(items.first(where: { $0.name == "Milk" })?.checked, true)
            items[0].name = "Edited"
            try store.saveGrocery(items[0])
            try store.migrateGroceryText()
            XCTAssertEqual(try store.groceries().count, 2)
            XCTAssertTrue(try store.groceries().contains { $0.name == "Edited" })
        }
    }

    func testInventoryImportRollsBackAllRowsOnValidationFailure() throws {
        try withStore { store, _, _ in
            let collection = InventoryCollection(name: "Records", fields: ["Title", "Catalog"])
            XCTAssertThrowsError(try store.createInventory(collection, rows: [["Valid", "0012"], ["Invalid"]]))
            XCTAssertTrue(try store.inventoryCollections().isEmpty)
            XCTAssertTrue(try store.inventoryRecords(for: collection.id).isEmpty)
            try store.createInventory(collection, rows: [["Valid", "0012"]])
            XCTAssertEqual(try store.inventoryCollections().count, 1)
            XCTAssertEqual(try store.inventoryRecords(for: collection.id).first?.values, ["Valid", "0012"])
        }
    }

    func testInventoryRejectsDuplicateFieldsAndStaleSchemaChanges() throws {
        try withStore { store, _, _ in
            XCTAssertThrowsError(try store.saveInventoryCollection(InventoryCollection(name: "Bad", fields: ["Name", "name"])))
            var collection = InventoryCollection(name: "Records", fields: ["Title"])
            try store.createInventory(collection, rows: [["One"]])
            collection.fields = ["Renamed"]
            XCTAssertThrowsError(try store.saveInventoryCollection(collection))
            XCTAssertThrowsError(try store.saveInventoryRecord(InventoryRecord(collectionID: UUID(), values: ["Orphan"])))
        }
    }

    func testWaitingForConversionIsAtomicAndCannotRepeat() throws {
        try withStore { store, _, _ in
            var task = Reminder(title: "  Repair quote  ", message: "", date: Date(), frequency: .anytime)
            task.kind = .task; task.hasDueDate = false; task.taskNote = "Ask about labor"
            try store.save(task)
            try store.convertToWaitingFor(task)
            XCTAssertTrue(try store.tasks().isEmpty)
            let record = try XCTUnwrap(store.waitingRecords().first)
            XCTAssertEqual(record.title, "Repair quote")
            XCTAssertEqual(try store.waitingUpdates(for: record.id).first?.text, "Ask about labor")
            XCTAssertThrowsError(try store.convertToWaitingFor(task))
            XCTAssertEqual(try store.waitingRecords().count, 1)
        }
    }

    func testBackupRoundTripAndRepeatedImportPreserveIndependentRecords() throws {
        try withStore { source, _, _ in
            try source.saveGrocery(GroceryItem(name: "Apples"))
            let note = HouseNote(title: "House", body: "# Repairs\nCall plumber")
            try source.saveNote(note)
            try source.createInventory(InventoryCollection(name: "Records", fields: ["Title"]), rows: [["One"]])
            let backup = try source.exportBackup()
            try withStore { destination, _, _ in
                let existing = GroceryItem(name: "Keep me")
                try destination.saveGrocery(existing)
                _ = try destination.importBackup(backup)
                _ = try destination.importBackup(backup)
                XCTAssertEqual(try destination.groceries().count, 2)
                XCTAssertTrue(try destination.groceries().contains(existing))
                XCTAssertEqual(try destination.note(id: note.id)?.body, note.body)
                XCTAssertEqual(try destination.inventoryCollections().count, 1)
            }
        }
    }

    func testInvalidBackupDoesNotChangeExistingData() throws {
        try withStore { store, _, _ in
            let item = GroceryItem(name: "Keep me")
            try store.saveGrocery(item)
            for invalid in [Data(), Data("{}".utf8), Data("not json".utf8)] {
                XCTAssertThrowsError(try store.importBackup(invalid))
                XCTAssertEqual(try store.groceries(), [item])
            }
        }
    }

    func testNotebookDeletionKeepsTaskNotesIndependent() throws {
        try withStore { store, _, _ in
            var task = Reminder(title: "Repair", message: "", date: Date(), frequency: .anytime)
            task.taskNote = "Task instructions"
            try store.save(task)
            let note = HouseNote(title: "Notebook", body: "Reference")
            try store.saveNote(note)
            try store.resetNotebook()
            XCTAssertTrue(try store.notes().isEmpty)
            let saved = try XCTUnwrap(store.tasks().first)
            XCTAssertEqual(saved.title, task.title)
            XCTAssertEqual(saved.taskNote, "Task instructions")
        }
    }

    func testSearchSourcesReadAcrossRecordsAndDinnerDays() throws {
        try withStore { cloud, _, _ in
            let calendar = Calendar(identifier: .gregorian)
            let first = WaitingRecord(title: "Roof quote"), second = WaitingRecord(title: "Passport renewal")
            try cloud.saveWaitingRecord(first); try cloud.saveWaitingRecord(second)
            try cloud.saveWaitingUpdate(WaitingUpdate(recordID: first.id, text: "Called roofer"))
            try cloud.saveWaitingUpdate(WaitingUpdate(recordID: second.id, text: "Mailed form"))
            XCTAssertEqual(Set(try cloud.allWaitingUpdates().map(\.text)), ["Called roofer", "Mailed form"])

            let wine = InventoryCollection(name: "Wine", fields: ["Name"]), tools = InventoryCollection(name: "Tools", fields: ["Name"])
            try cloud.createInventory(wine, rows: [["Rioja"]])
            try cloud.createInventory(tools, rows: [["Drill"], ["Saw"]])
            XCTAssertEqual(Set(try cloud.allInventoryRecords().flatMap(\.values)), ["Rioja", "Drill", "Saw"])

            let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7)))
            let tuesday = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: monday))
            try cloud.put(Data("Tacos".utf8), key: MealWeek.storageKey(for: tuesday, calendar: calendar))
            try cloud.put(Data("Soup".utf8), key: MealWeek.storageKey(for: monday, calendar: calendar))
            try cloud.put(Data("".utf8), key: MealWeek.storageKey(for: tuesday.addingTimeInterval(86_400), calendar: calendar))
            let dinners = try cloud.plannedDinners(calendar: calendar)
            XCTAssertEqual(dinners.map(\.text), ["Soup", "Tacos"])
            XCTAssertEqual(dinners.map(\.date), [monday, tuesday])
        }
    }
}
