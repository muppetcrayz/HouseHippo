import XCTest

/// Run on macOS. Each test launches the real app with a fresh offline household.
final class HouseHippoUITests: XCTestCase {
    private var app: XCUIApplication!
    private var testID: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        testID = UUID().uuidString
        app = XCUIApplication()
        app.launchEnvironment["HOUSEHIPPO_UI_TEST_ID"] = testID
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["househippo-ui-test-household"].waitForExistence(timeout: 10),
                      "Refusing to interact unless the app confirms an isolated test household.")
    }

    override func tearDownWithError() throws {
        if let app {
            if (testRun?.failureCount ?? 0) > 0 {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "Failure screenshot"
                attachment.lifetime = .keepAlways
                add(attachment)
                let tree = XCTAttachment(string: app.debugDescription)
                tree.name = "Accessibility tree"
                tree.lifetime = .keepAlways
                add(tree)
            }
            app.terminate()
        }
    }

    private func navigate(_ title: String) {
        let row = app.outlines.staticTexts[title].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), title)
        row.click()
    }

    private func fill(_ label: String, with text: String) {
        let field = app.textFields[label].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), label)
        field.click()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    private func recordButton(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    func testDashboardCalendarSetupIsViewOnlyAndCloses() {
        navigate("Dashboard")
        XCTAssertTrue(app.staticTexts["Today's Calendars"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Calendars"].exists)
        XCTAssertFalse(app.buttons["Refresh"].exists)
        app.buttons["dashboard-connections"].click()
        app.buttons["Calendars"].click()
        XCTAssertTrue(app.buttons["Connect Apple Calendar"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "Choose one calendar for each person. Both appear on the Dashboard, regardless of the selected task profile. Events are view-only.")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "Calendar choices stay on this device and do not sync through iCloud. Choose the calendars by their names in Apple Calendar on this device.")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Share existing selections"].exists)
        XCTAssertFalse(app.buttons["Add event"].exists)
        XCTAssertFalse(app.buttons["Delete event"].exists)
        app.buttons["calendar-settings-done"].click()
        XCTAssertTrue(app.buttons["Calendars"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Refresh calendars"].exists)
        app.buttons["connections-done"].click()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Calendars"])
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["Today's Calendars"].exists)
    }

    func testMainSectionsOpenWithoutErrors() {
        for title in ["Tasks", "Waiting For", "Borrowing & Lending", "Last Time", "Inventory", "Finances", "Notes", "Meals", "Dashboard"] {
            navigate(title)
            XCTAssertFalse(app.alerts.firstMatch.exists, title)
        }
    }

    func testGroceryCanBeAddedCheckedAndPersistedAfterRelaunch() {
        navigate("Meals")
        fill("Add groceries", with: "UI test apples")
        app.buttons["Add"].firstMatch.click()
        let check = app.buttons["Check off UI test apples"]
        XCTAssertTrue(check.waitForExistence(timeout: 5))
        check.click()
        XCTAssertTrue(app.disclosureTriangles["Checked off (1)"].exists || app.buttons["Clear checked items (1)"].exists)
        app.terminate(); app.launch()
        navigate("Meals")
        XCTAssertTrue(app.buttons["Clear checked items (1)"].waitForExistence(timeout: 5))
    }

    func testWaitingForCreationAndCancel() {
        navigate("Waiting For")
        app.buttons["Add record"].click()
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        fill("Waiting for", with: "UI test repair quote")
        app.buttons["Save"].firstMatch.click()
        XCTAssertTrue(recordButton("UI test repair quote").waitForExistence(timeout: 5))
        app.buttons["Add record"].click()
        fill("Waiting for", with: "Cancelled record")
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertFalse(recordButton("Cancelled record").exists)
    }

    func testHouseholdSearchFindsAndOpensWaitingRecord() {
        navigate("Waiting For")
        app.buttons["Add record"].click()
        fill("Waiting for", with: "UI test gutter estimate")
        app.buttons["Save"].firstMatch.click()
        XCTAssertTrue(recordButton("UI test gutter estimate").waitForExistence(timeout: 5))
        app.buttons["Search household"].click()
        XCTAssertTrue(app.staticTexts["Search the whole household"].waitForExistence(timeout: 5))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("gutter ESTIMATE")
        let result = recordButton("UI test gutter estimate")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 match"].exists)
        result.click()
        XCTAssertTrue(app.buttons["Record options"].firstMatch.waitForExistence(timeout: 5) || app.staticTexts["UI test gutter estimate"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testNotebookNotePersistsAfterRelaunch() {
        navigate("Notes")
        app.buttons["New note"].click()
        fill("Title", with: "UI test house note")
        app.buttons["Save"].firstMatch.click()
        XCTAssertTrue(recordButton("UI test house note").waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        navigate("Notes")
        XCTAssertTrue(recordButton("UI test house note").waitForExistence(timeout: 5))
    }

    func testRandomNotePickingPreservesListUntilWholeNoteIsEdited() {
        navigate("Notes")
        app.buttons["New note"].click()
        fill("Title", with: "Drinks to choose")
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", "Edit", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue)).firstMatch.click()
        let editor = app.textViews["Markdown note"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeText("- Tea\n- Coffee")
        app.buttons["Save"].firstMatch.click()
        let pick = app.buttons["Pick a random item from Drinks to choose"]
        XCTAssertTrue(pick.waitForExistence(timeout: 5))
        pick.click()
        let selection = app.staticTexts["random-note-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 5))
        var picks: [String] = []
        for _ in 0..<2 {
            picks.append(selection.value as? String ?? selection.label)
            XCTAssertFalse(app.buttons["Remove"].exists)
            XCTAssertFalse(app.buttons["Delete"].exists)
            XCTAssertFalse(app.buttons["Mark done"].exists)
            app.buttons["Pick again"].click()
        }
        XCTAssertEqual(Set(picks), Set(["Tea", "Coffee"]))
        XCTAssertEqual(selection.value as? String ?? selection.label, "No more options")
        XCTAssertFalse(app.buttons["Pick again"].exists)
        XCTAssertTrue(app.buttons["Start over"].exists)
        app.buttons["Start over"].click()
        var restarted: [String] = []
        for _ in 0..<2 {
            restarted.append(selection.value as? String ?? selection.label)
            app.buttons["Pick again"].click()
        }
        XCTAssertEqual(Set(restarted), Set(["Tea", "Coffee"]))
        XCTAssertEqual(selection.value as? String ?? selection.label, "No more options")
        app.buttons["Done"].click()
        app.terminate(); app.launch()
        navigate("Notes")
        recordButton("Drinks to choose").click()
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)", "Edit", XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.radioButton.rawValue)).firstMatch.click()
        let reopened = app.textViews["Markdown note"].firstMatch
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        XCTAssertEqual(reopened.value as? String, "- Tea\n- Coffee")
        reopened.click()
        reopened.typeKey("a", modifierFlags: .command)
        reopened.typeText("A regular note")
        XCTAssertFalse(app.buttons["Random pick"].exists)
        app.buttons["Save"].firstMatch.click()
        XCTAssertFalse(app.buttons["Pick a random item from Drinks to choose"].exists)
    }

    func testInventoryCollectionCanBeCreated() {
        navigate("Inventory")
        app.menuButtons["Add collection"].click()
        app.menuItems["New collection"].click()
        XCTAssertFalse(app.buttons["Create"].firstMatch.isEnabled)
        fill("Collection name", with: "UI test records")
        app.buttons["Create"].firstMatch.click()
        XCTAssertTrue(recordButton("UI test records").waitForExistence(timeout: 5))
    }

    func testBorrowedItemCanBeCreatedAndReturned() {
        navigate("Borrowing & Lending")
        app.buttons["Add item"].click()
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        fill("Person", with: "UI test neighbor")
        fill("Item", with: "UI test ladder")
        app.buttons["Save"].firstMatch.click()
        let returned = app.buttons["Mark UI test ladder returned"]
        XCTAssertTrue(returned.waitForExistence(timeout: 5))
        returned.click()
        let notice = app.staticTexts["Everything has been returned. Choose Include returned to see the history."]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
    }

    func testLastTimeMarkerCanBeCreatedAndPersisted() {
        navigate("Last Time")
        app.buttons["Add marker"].click()
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        fill("Marker", with: "UI test filter replacement")
        app.buttons["Save"].firstMatch.click()
        XCTAssertTrue(recordButton("UI test filter replacement").waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        navigate("Last Time")
        XCTAssertTrue(recordButton("UI test filter replacement").waitForExistence(timeout: 5))
    }

    func testPaymentRequiresAnAmountAndPersists() {
        navigate("Finances")
        app.buttons["Add payment"].click()
        fill("Payment", with: "UI test lesson")
        XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
        fill("Amount ($)", with: "12.34")
        app.buttons["Save"].firstMatch.click()
        XCTAssertTrue(app.buttons["Mark UI test lesson paid"].waitForExistence(timeout: 5))
        XCTAssertTrue(recordButton("UI test lesson").label.contains("$12.34"))
        app.terminate(); app.launch()
        navigate("Finances")
        XCTAssertTrue(app.buttons["Mark UI test lesson paid"].waitForExistence(timeout: 5))
    }
}
