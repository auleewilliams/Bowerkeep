import XCTest

final class CollectionFlowTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        // Each flow depends on the preceding action. Report its first failure
        // instead of waiting for every subsequent control on the wrong screen.
        continueAfterFailure = false
        executionTimeAllowance = 240
    }

    @MainActor
    private func launch(populated: Bool = false, arguments: [String] = [], zone: String? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        if let zone { app.launchEnvironment["TZ"] = zone }
        app.launchArguments += arguments
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU",
            populated ? "-BowerkeepExampleCollection" : "-BowerkeepExampleDeck"
        ]
        InventoryTestApp.launch(app, in: self)
        let tab = app.buttons["tab.collection"]
        let collection = try XCTUnwrap(tab.waitForExistence(timeout: 10) ? tab : nil, "Missing Collection tab")
        XCTAssertEqual(collection.label, "Collection")
        collection.tap()
        return app
    }

    @MainActor
    func testLargestTextKeepsCollectionActionsAndRowLabelsAvailable() throws {
        let app = try launch(populated: true, arguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        expect(app.staticTexts["collection.total"], contains: "15 physical copies")
        for identifier in ["collection.settings", "collection.add", "collection.filters"] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.isHittable, identifier)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, identifier)
        }
        let field = app.textFields["collection.search"]
        tap(field)
        field.typeText("river\n")
        // The filtered count appears when the list has processed the search.
        // Check the whole accessible row from that result in a single snapshot.
        XCTAssertTrue(app.staticTexts["2 matching"].waitForExistence(timeout: 10))
        let results = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection.row.'"))
        let river = results.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS[c] %@", "collection.row.TST.42", "River Gate"
        )).firstMatch
        XCTAssertTrue(river.waitForExistence(timeout: 6))
        XCTAssertEqual(results.count, 1)
        let label = try river.snapshot().label
        XCTAssertTrue(label.contains("River Gate"))
        XCTAssertTrue(label.contains("2 copies"))
        XCTAssertTrue(label.contains("TST · 42"))
        XCTAssertTrue(label.contains("Near Mint"))
        XCTAssertTrue(label.contains("Non-foil"))
        XCTAssertTrue(label.contains("Collection"))
        capture(app, "Collection large text")
        tap(app.buttons["collection.settings"])
        XCTAssertTrue(app.buttons["tab.collection"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testManualEntryMoveAndUndoKeepTheSameTwoCopies() throws {
        let app = try launch()
        tap(app.buttons["collection.add"])
        let field = app.textFields["search.query"]
        tap(field)
        field.typeText("River Gate")
        tap(app.buttons["search.submit"])
        tap(app.buttons["search.choose.TST.42"])
        tap(app.buttons["entry.increase"])
        let add = app.buttons["entry.save"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertEqual(add.label, "Add 2 copies")
        capture(app, "Manual add")
        tap(add)
        // Resolve the row and quantity together, then check the remaining
        // fields on that same accessibility snapshot.
        let rows = app.buttons.matching(identifier: "collection.row.TST.42")
        @MainActor func verifyRow(quantity: String, location: String) throws -> XCUIElement {
            let row = rows.matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", quantity, location
            )).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 6))
            let label = try row.snapshot().label
            XCTAssertTrue(label.contains("River Gate, \(quantity), TST · 42"), label)
            XCTAssertTrue(label.contains("Non-foil, Near Mint, \(location)"), label)
            XCTAssertEqual(rows.count, 1)
            return row
        }
        let row = try verifyRow(quantity: "2 copies", location: "Collection")
        let tabs = app.buttons["tab.collection"]
        XCTAssertTrue(tabs.isSelected)
        let bottom = tabs.frame.maxY
        tap(row)
        let copies = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'detail.copy.'"))
        XCTAssertTrue(copies.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(copies.count, 2)
        let second = copies.element(boundBy: 1)
        let identity = second.identifier
        XCTAssertNotEqual(copies.firstMatch.identifier, identity)
        tap(second)
        XCTAssertTrue(second.isSelected)
        capture(app, "Exact printing")
        // Detail owns the full safe area. Neither action can overlap a tab
        // or extend below the safe edge measured when the tab bar was visible.
        XCTAssertTrue(tabs.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).count, 0)
        for identifier in ["detail.move", "detail.delete"] {
            let action = app.buttons[identifier]
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertLessThanOrEqual(action.frame.maxY, bottom)
        }
        tap(app.buttons["detail.move"])
        let deck = app.buttons["move.Morning mist"]
        XCTAssertTrue(deck.waitForExistence(timeout: 5))
        capture(app, "Move one copy")
        tap(deck)
        @MainActor func verifyCopy(in location: String) throws {
            let moved = copies.matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@", identity, location
            )).firstMatch
            XCTAssertTrue(moved.waitForExistence(timeout: 6))
            let copy = try moved.snapshot()
            XCTAssertEqual(copy.identifier, identity)
            XCTAssertTrue(copy.label.contains("Non-foil, Near Mint, \(location)"), copy.label)
            XCTAssertTrue(copy.isSelected)
        }
        try verifyCopy(in: "Morning mist")
        XCTAssertEqual(copies.count, 2)
        tap(app.buttons["move.undo"])
        try verifyCopy(in: "Collection")
        XCTAssertEqual(copies.count, 2)

        tap(app.buttons["detail.move"])
        tap(deck)
        try verifyCopy(in: "Morning mist")
        tap(app.buttons["detail.back"])
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        XCTAssertTrue(tabs.isSelected)
        tap(app.buttons["collection.inDecks"])
        _ = try verifyRow(quantity: "1 copy", location: "Morning mist")
        expect(app.staticTexts["collection.total"], contains: "2 physical copies")

        // Visiting the camera and returning must reopen the same library.
        tap(app.buttons["tab.scan"])
        let shutter = app.buttons["camera.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 5))
        XCTAssertTrue(shutter.isHittable)
        tap(app.buttons["tab.collection"])
        XCTAssertTrue(shutter.waitForNonExistence(timeout: 5))
        expect(app.staticTexts["collection.total"], contains: "2 physical copies")
        tap(app.buttons["collection.inDecks"])
        _ = try verifyRow(quantity: "1 copy", location: "Morning mist")
    }

    @MainActor
    func testManualAdditionDistinguishesPrintingsSharingACollectorNumber() throws {
        let app = try launch(arguments: ["-BowerkeepSimilarPrintings"])
        tap(app.buttons["collection.add"])
        let field = app.textFields["search.query"]
        tap(field)
        field.typeText("Quiet Arch")
        tap(app.buttons["search.submit"])
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.choose.WLD.74'"))
        XCTAssertTrue(choices.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(choices.count, 2)
        capture(app, "Similar printings")
        let first = choices.element(boundBy: 0)
        let second = choices.element(boundBy: 1)
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertNotEqual(first.label, second.label)
        let old = first.label.contains("1999") ? first : second
        let new = first.label.contains("1999") ? second : first
        XCTAssertTrue(old.label.contains("1999"))
        XCTAssertTrue(old.label.contains("Frame 1997"))
        XCTAssertTrue(old.label.contains("Non-foil"))
        XCTAssertTrue(new.label.contains("2026"))
        XCTAssertTrue(new.label.contains("Frame 2015"))
        XCTAssertTrue(new.label.contains("Foil"))
        tap(new)
        expect(app.buttons["entry.finish"], contains: "Foil")
        expect(app.staticTexts["entry.edition"], contains: "2026")
        expect(app.staticTexts["entry.edition"], contains: "Frame 2015")
        tap(app.buttons["entry.save"])
        let row = app.buttons["collection.row.WLD.74"]
        expect(row, contains: "1 copy")
        XCTAssertTrue(row.label.contains("Foil"))
        XCTAssertFalse(row.label.contains("Non-foil"))
    }

    @MainActor
    func testFirstAddKeepsTheChosenIDWhenEveryOtherPrintingDetailMatches() throws {
        let app = try launch(arguments: ["-BowerkeepSimilarPrintings", "-BowerkeepIdenticalEditions"])
        tap(app.buttons["collection.add"])
        let field = app.textFields["search.query"]
        tap(field)
        field.typeText("Quiet Arch")
        tap(app.buttons["search.submit"])
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.choose.WLD.74.'"))
        let chosen = choices.element(boundBy: 1)
        XCTAssertTrue(chosen.waitForExistence(timeout: 10))
        XCTAssertEqual(choices.count, 2)
        let first = choices.element(boundBy: 0)
        let id = try XCTUnwrap(chosen.identifier.split(separator: ".").last)
        let shortID = "ID \(id.prefix(8))"
        for result in [first, chosen] {
            XCTAssertTrue(result.label.contains("1999"))
            XCTAssertTrue(result.label.contains("Frame 1997"))
            XCTAssertTrue(result.label.contains("Non-foil"))
        }
        XCTAssertTrue(chosen.label.contains(shortID))
        XCTAssertFalse(first.label.contains(shortID))
        tap(chosen)
        let entry = app.staticTexts["entry.edition"]
        expect(entry, contains: shortID)
        let confirmed = try entry.snapshot().label
        XCTAssertEqual(confirmed, "1999 · Frame 1997 · \(shortID)")
        tap(app.buttons["entry.save"])
        let row = app.buttons["collection.row.WLD.74"]
        expect(row, contains: "1 copy")
        tap(row)

        // Wait for navigation before querying the edition. Resolve the
        // identifier and complete label in one accessibility tree traversal.
        XCTAssertTrue(app.buttons["detail.back"].waitForExistence(timeout: 10))
        let edition = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "detail.edition", confirmed
        )).firstMatch
        XCTAssertTrue(edition.waitForExistence(timeout: 6))
        let saved = try edition.snapshot()
        XCTAssertTrue(saved.label.localizedCaseInsensitiveContains(shortID))
        XCTAssertEqual(saved.label, confirmed)
    }

    @MainActor
    func testSameFinishVariantsRemainDistinctInTheOfflineListAndDetails() throws {
        let app = try launch(arguments: ["-BowerkeepSimilarPrintings", "-BowerkeepMatchingFinishes"])
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection.row.WLD.74'"))
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        let a = try rows.element(boundBy: 0).snapshot()
        let b = try rows.element(boundBy: 1).snapshot()
        capture(app, "Similar copies")
        XCTAssertNotEqual(a.label, b.label)
        XCTAssertNotEqual(a.identifier, b.identifier)
        // The list is rebuilt after dismissing detail. Resolve each printing
        // by its original ID, independent of its position in the new list.
        let aIsOld = a.label.contains("1999")
        let old = (aIsOld ? a : b).identifier
        let new = (aIsOld ? b : a).identifier
        for (identifier, year, frame) in [(old, "1999", "Frame 1997"), (new, "2026", "Frame 2015")] {
            let row = app.buttons[identifier]
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            let item = try row.snapshot()
            XCTAssertEqual(item.identifier, identifier)
            let label = item.label
            XCTAssertTrue(label.contains(year))
            XCTAssertTrue(label.contains(frame))
            XCTAssertTrue(label.contains("Non-foil"))
            XCTAssertTrue(label.contains("1 copy"))
            let id = try XCTUnwrap(identifier.split(separator: ".").last)
            let shortID = "ID \(id.prefix(8))"
            XCTAssertTrue(label.contains(shortID))
            XCTAssertTrue(item.isEnabled || row.wait(for: \.isEnabled, toEqual: true, timeout: 10))
            row.tap()
            let edition = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@", "detail.edition", shortID
            )).firstMatch
            XCTAssertTrue(edition.waitForExistence(timeout: 6))
            let selected = try edition.snapshot().label
            XCTAssertTrue(selected.contains(year))
            XCTAssertTrue(selected.contains(frame))
            XCTAssertTrue(selected.contains(shortID))
            let move = app.buttons["detail.move"]
            let ready = expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: move)
            wait(for: [ready], timeout: 10)
            XCTAssertTrue(move.isHittable)
            tap(app.buttons["detail.back"])
            XCTAssertTrue(app.buttons["tab.collection"].waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["tab.collection"].isSelected)
            XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 10))
            XCTAssertEqual(rows.count, 2)
        }
        expect(app.staticTexts["collection.total"], contains: "2 physical copies")
    }

    @MainActor
    func testEditAndDeleteAffectOnlyTheSelectedPhysicalCopy() throws {
        let app = try launch(populated: true)
        let rows = app.buttons.matching(identifier: "collection.row.TST.42")
        let pair = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", "2 copies")).firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 6))
        let initial = try riverGateRow(in: app, totalCopies: 15)
        XCTAssertTrue(initial.label.localizedCaseInsensitiveContains("2 copies"))
        XCTAssertTrue(initial.label.contains("Near Mint"))
        XCTAssertTrue(initial.isEnabled || pair.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        pair.tap()
        let copies = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'detail.copy.'"))
        let second = copies.element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 5))

        // Resolve both identities in one accessibility snapshot. Asking the
        // simulator to find the first and second button separately can span
        // different navigation frames and trigger a long firstMatch retry.
        var pending = [try app.snapshot()]
        var identifiers: [String] = []
        while let node = pending.popLast() {
            if node.elementType == .button, node.identifier.hasPrefix("detail.copy.") {
                identifiers.append(node.identifier)
                XCTAssertTrue(node.label.contains("Near Mint"))
            }
            pending.append(contentsOf: node.children.reversed())
        }
        XCTAssertEqual(identifiers.count, 2)
        let firstID = try XCTUnwrap(identifiers.first)
        let secondID = try XCTUnwrap(identifiers.last)
        XCTAssertNotEqual(firstID, secondID)
        let retained = app.buttons[firstID]
        let selected = app.buttons[secondID]
        tap(selected)
        tap(app.buttons["detail.edit"])
        tap(app.buttons["edit.condition"])
        tap(app.buttons["Played"])
        tap(app.buttons["edit.save"])
        expect(selected, contains: "Played")
        expect(retained, contains: "Near Mint")
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(selected.isSelected)
        tap(app.buttons["detail.delete"])
        tap(app.buttons["Cancel"])
        XCTAssertTrue(selected.exists)
        XCTAssertEqual(copies.count, 2)
        tap(app.buttons["detail.delete"])
        tap(app.buttons["Delete copy"])
        XCTAssertTrue(selected.waitForNonExistence(timeout: 5))
        expect(retained, contains: "Near Mint")
        XCTAssertEqual(copies.count, 1)
        XCTAssertFalse(retained.isSelected)
        XCTAssertFalse(app.buttons["detail.edit"].isEnabled)
        XCTAssertFalse(app.buttons["detail.move"].exists)
        XCTAssertFalse(app.buttons["detail.delete"].exists)
        tap(retained)
        XCTAssertTrue(retained.isSelected)
        XCTAssertTrue(app.buttons["detail.edit"].isEnabled)
        XCTAssertTrue(app.buttons["detail.move"].exists)
        XCTAssertTrue(app.buttons["detail.delete"].exists)
        tap(app.buttons["detail.back"])
        let single = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", "1 copy")).firstMatch
        XCTAssertTrue(single.exists || single.waitForExistence(timeout: 6))
        let remaining = try riverGateRow(in: app, totalCopies: 14)
        XCTAssertTrue(
            remaining.label.hasPrefix("River Gate, 1 copy, TST · 42, Non-foil, Near Mint, Collection, "),
            remaining.label
        )
        capture(app, "Collection after deletion")
    }

    // Read the total and every matching row from one screen state. A separate
    // label predicate can time out while XCTest fetches another accessibility tree.
    @MainActor
    private func riverGateRow(in app: XCUIApplication, totalCopies: Int) throws -> any XCUIElementSnapshot {
        var pending = [try app.snapshot()]
        var rows: [any XCUIElementSnapshot] = []
        var totals: [String] = []
        while let node = pending.popLast() {
            if node.elementType == .button, node.identifier == "collection.row.TST.42" {
                rows.append(node)
            }
            if node.elementType == .staticText, node.identifier == "collection.total" {
                totals.append(node.label)
            }
            pending.append(contentsOf: node.children)
        }
        XCTAssertEqual(totals, ["\(totalCopies) physical copies, 8 printings"])
        XCTAssertEqual(rows.count, 1)
        return try XCTUnwrap(rows.first)
    }

    @MainActor
    func testSearchQuickChipsAndAdvancedFiltersWorkTogether() throws {
        let app = try launch(populated: true)
        let row = app.buttons["collection.row.TST.42"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        capture(app, "Collection")
        tap(app.buttons["collection.foil"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        tap(app.buttons["collection.all"])
        let search = app.textFields["collection.search"]
        tap(search)
        search.typeText("river\n")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        tap(app.buttons["collection.filters"])
        tap(app.buttons["filter.set"])
        tap(app.buttons["TST"])
        tap(app.buttons["filter.condition"])
        tap(app.buttons["Near Mint"])
        tap(app.buttons["filter.finish"])
        tap(app.buttons["Non-foil"])
        tap(app.buttons["filter.location"])
        // Both the tab and the open menu have a button labelled Collection.
        tap(app.collectionViews.buttons["Collection"])
        // Match the updated menu in one query. Reading existence and label
        // separately can span the menu dismissal and a second accessibility pass.
        let selected = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "filter.location", "Location, Collection"
        )).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 6))
        var pending = [try app.snapshot()]
        var choices: [String: [String]] = [:]
        while let item = pending.popLast() {
            if item.elementType == .button, item.identifier.hasPrefix("filter.") {
                choices[item.identifier, default: []].append(item.label)
            }
            pending.append(contentsOf: item.children)
        }
        XCTAssertEqual(choices["filter.set"], ["Set, TST"])
        XCTAssertEqual(choices["filter.condition"], ["Condition, Near Mint"])
        XCTAssertEqual(choices["filter.finish"], ["Finish, Non-foil"])
        XCTAssertEqual(choices["filter.location"], ["Location, Collection"])
        capture(app, "Collection filters")
        tap(app.buttons["filter.apply"])
        let filtered = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "collection.row.TST.42", "Collection"
        )).firstMatch
        XCTAssertTrue(filtered.waitForExistence(timeout: 6))
        let result = try filtered.snapshot().label
        XCTAssertTrue(result.contains("River Gate, 2 copies, TST · 42"))
        XCTAssertTrue(result.contains("Non-foil, Near Mint, Collection"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'collection.row.'")).count, 1)
        tap(app.buttons["collection.inDecks"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        tap(app.buttons["collection.reset"])
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCollectionCoversTheTabsWhileShowingDetailOrSettings() throws {
        let app = try launch(populated: true)
        let collection = app.buttons["tab.collection"]
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'"))
        XCTAssertEqual(tabs.count, 4)
        let selectedTab = try collection.snapshot()
        XCTAssertTrue(selectedTab.isSelected)
        let bottom = selectedTab.frame.maxY
        tap(app.buttons["collection.row.TST.42"].firstMatch)
        let back = app.buttons["detail.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(collection.waitForNonExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 0)
        for identifier in ["detail.move", "detail.delete"] {
            let action = app.buttons[identifier]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            XCTAssertTrue(action.isHittable)
            let frame = action.frame
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertLessThanOrEqual(frame.maxY, bottom)
        }
        tap(back)
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        XCTAssertEqual(tabs.count, 4)
        XCTAssertTrue(collection.isSelected)

        tap(app.buttons["collection.settings"])
        let done = app.buttons["settings.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertTrue(collection.waitForNonExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 0)
        tap(done)
        XCTAssertTrue(collection.waitForExistence(timeout: 10))
        XCTAssertEqual(tabs.count, 4)
        XCTAssertTrue(collection.isSelected)
    }

    @MainActor
    func testSettingsDisplayTheFixedGateAndRememberTheDefault() throws {
        let app = try launch()
        tap(app.buttons["collection.settings"])
        let gate = app.staticTexts["settings.confidence"]
        expect(gate, contains: "0.85")
        XCTAssertFalse(app.sliders["settings.confidence"].exists)
        XCTAssertFalse(app.buttons["settings.confidence"].exists)
        capture(app, "Scanning preferences")
        tap(app.buttons["settings.condition"])
        tap(app.buttons["Played"])
        expect(app.buttons["settings.condition"], contains: "Played")
        tap(app.buttons["settings.done"])
        tap(app.buttons["collection.settings"])
        expect(app.buttons["settings.condition"], contains: "Played")
        expect(gate, contains: "0.85")
    }

    @MainActor
    func testAnUnreadableStoreDoesNotPresentAnEmptyCollectionOrAZeroCount() throws {
        let app = try launch(populated: true, arguments: ["-BowerkeepUnreadableExample"])
        let retry = app.buttons["Reload collection"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["Your collection is empty"].exists)
        XCTAssertFalse(app.staticTexts["collection.total"].exists)
        XCTAssertFalse(app.buttons["collection.filters"].exists)
        XCTAssertFalse(app.buttons["collection.all"].exists)
        XCTAssertFalse(app.buttons["collection.add"].isEnabled)
        capture(app, "Collection unavailable")
    }

    @MainActor
    func testRejectedMoveStaysVisibleAboveActionsEvenWhenThereAreFiftyCopies() throws {
        let app = try launch(populated: true, arguments: ["-BowerkeepRejectMove"])
        // Resolve the identifier and count in the same accessibility query.
        // A second lookup of firstMatch can span different navigation frames.
        let rows = app.buttons.matching(identifier: "collection.row.TST.42")
        let row = rows.matching(NSPredicate(format: "label CONTAINS[c] %@", "50 copies")).firstMatch
        @MainActor func verifyGroup() throws {
            XCTAssertTrue(row.waitForExistence(timeout: 6))
            let label = try row.snapshot().label
            XCTAssertTrue(label.localizedCaseInsensitiveContains("50 copies"))
            XCTAssertTrue(label.contains("River Gate, 50 copies,"))
            XCTAssertTrue(label.contains("Collection"))
            XCTAssertEqual(rows.count, 1)
        }
        try verifyGroup()
        tap(row)
        tap(app.buttons["detail.move"])
        tap(app.buttons["move.Morning mist"])
        let warning = app.staticTexts["detail.notice"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.isHittable)
        XCTAssertTrue(warning.label.contains("Couldn’t save"))
        XCTAssertLessThanOrEqual(warning.frame.maxY, app.buttons["detail.move"].frame.minY)
        XCTAssertFalse(app.buttons["move.undo"].exists)
        capture(app, "Move interrupted")
        tap(app.buttons["detail.back"])
        // Wait for the list to be back in the accessibility tree, then verify
        // both the collection total and the exact group after the rejected move.
        let total = app.staticTexts["collection.total"]
        XCTAssertTrue(total.waitForExistence(timeout: 15))
        expect(total, contains: "63 physical copies")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        try verifyGroup()
    }

    @MainActor
    func testExchangeRateObservationUsesTheSameDayEastAndWestOfUTC() throws {
        for zone in ["America/Los_Angeles", "Australia/Brisbane"] {
            let app = try launch(populated: true, arguments: ["-BowerkeepFixedRateDay"], zone: zone)
            tap(app.buttons["collection.row.TST.42"].firstMatch)
            expect(app.staticTexts["detail.rate"], contains: "2024-01-02")
            InventoryTestApp.close(app)
        }
    }

    @MainActor
    func testSettingsDriveNewScansAndSwitchingTabsKeepsTheSamePhysicalCopyAndSession() throws {
        let app = try launch()
        // The Settings button appears before the first local collection read
        // finishes. Wait for the resulting empty inventory before navigating.
        XCTAssertTrue(app.staticTexts["Your collection is empty"].waitForExistence(timeout: 10))
        XCTAssertEqual(try app.staticTexts["collection.total"].snapshot().label, "0 physical copies, 0 printings")
        XCTAssertEqual(try app.buttons["collection.highValue"].snapshot().label, "A$20+")
        try openConditionMenu(in: app, expecting: "Near Mint")
        tap(app.buttons["Played"])
        expect(app.buttons["settings.condition"], contains: "Played")
        tap(app.buttons["settings.done"])
        tap(app.buttons["tab.scan"])
        let tally = app.buttons["scan.configure"]
        let played = expectation(for: NSPredicate(format: "value CONTAINS 'Played'"), evaluatedWith: tally)
        wait(for: [played], timeout: 10)
        tap(app.buttons["camera.shutter"])
        let added = expectation(for: NSPredicate(format: "value CONTAINS '1 card filed'"), evaluatedWith: tally)
        wait(for: [added], timeout: 10)
        tap(app.buttons["tab.collection"])
        let river = app.buttons["collection.row.TST.42"].firstMatch
        XCTAssertTrue(river.waitForExistence(timeout: 10))
        let filed = try river.snapshot().label
        XCTAssertTrue(filed.contains("Played"))
        XCTAssertTrue(filed.contains("1 copy"))
        try openConditionMenu(in: app, expecting: "Played")
        tap(app.buttons["Damaged"])
        expect(app.buttons["settings.condition"], contains: "Damaged")
        tap(app.buttons["settings.done"])
        tap(app.buttons["tab.scan"])
        XCTAssertTrue(tally.waitForExistence(timeout: 10))
        XCTAssertTrue((tally.value as? String)?.contains("Played") == true)
        tap(app.buttons["scan.undo"])
        let reversed = expectation(for: NSPredicate(format: "value CONTAINS '0 cards filed'"), evaluatedWith: tally)
        wait(for: [reversed], timeout: 10)
        tap(app.buttons["scan.done"])
        expect(app.staticTexts["summary.destination"], contains: "Played")
        XCTAssertTrue(app.buttons["tab.scan"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab.'")).count, 0)
        tap(app.buttons["summary.again"])
        XCTAssertTrue(app.buttons["tab.scan"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["tab.scan"].isSelected)
        let damaged = expectation(for: NSPredicate(format: "value CONTAINS 'Damaged'"), evaluatedWith: tally)
        wait(for: [damaged], timeout: 10)
        tap(app.buttons["tab.collection"])
        XCTAssertTrue(app.staticTexts["Your collection is empty"].waitForExistence(timeout: 10))
        XCTAssertFalse(river.exists)
    }

    @MainActor
    func testManualCollectionSearchRequiresAChoiceAfterExpandingOlderPrintings() throws {
        let app = try launch()
        tap(app.buttons["collection.add"])
        let field = app.textFields["search.query"]
        tap(field)
        field.typeText("Frost Harbour")
        tap(app.buttons["search.submit"])
        let latest = app.buttons["search.choose.MST.12"]
        let older = app.buttons["search.choose.ASH.108"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertFalse(older.exists)
        tap(app.buttons["search.viewAll.MST.12"])
        XCTAssertTrue(older.waitForExistence(timeout: 10))
        XCTAssertTrue(older.label.contains("Ash and Snow"))
        XCTAssertFalse(app.buttons["entry.save"].exists)
        if !older.isHittable { app.swipeUp() }
        tap(older)
        expect(app.staticTexts["entry.edition"], contains: "1996")
        XCTAssertTrue(app.staticTexts["Ash and Snow"].exists)
        tap(app.buttons["entry.save"])
        let selected = app.buttons["collection.row.ASH.108"]
        expect(selected, contains: "1 copy")
        XCTAssertTrue(selected.label.contains("Frost Harbour"))
        XCTAssertFalse(app.buttons["collection.row.MST.12"].exists)
        tap(selected)
        expect(app.staticTexts["detail.edition"], contains: "1996")
        XCTAssertTrue(app.staticTexts["Ash and Snow"].exists)
    }

    @MainActor
    private func openConditionMenu(in app: XCUIApplication, expecting condition: String) throws {
        tap(app.buttons["collection.settings"])
        let menu = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "settings.condition", condition
        )).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        let control = try menu.snapshot()
        XCTAssertTrue(control.label.contains(condition))
        XCTAssertTrue(control.isEnabled || menu.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        menu.tap()
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard element.exists || element.waitForExistence(timeout: 10) else {
            capture(XCUIApplication(), "Missing control at line \(line)")
            XCTFail("Expected control did not appear at line \(line)", file: file, line: line)
            return
        }
        // The collection and manual entry controls appear before their local
        // data loads. Offscreen controls can still scroll into view on tap.
        XCTAssertTrue(
            element.isEnabled || element.wait(for: \.isEnabled, toEqual: true, timeout: 10),
            file: file, line: line
        )
        element.tap()
    }

    @MainActor
    private func expect(
        _ element: XCUIElement, contains text: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        // Resolve a newly presented element before inspecting its label. A
        // synchronous lookup on an absent element can consume the whole wait.
        guard element.exists || element.waitForExistence(timeout: 10) else {
            XCTFail("Missing element for expected label: \(text)", file: file, line: line)
            return
        }
        let change = expectation(for: NSPredicate(format: "label CONTAINS[c] %@", text), evaluatedWith: element)
        wait(for: [change], timeout: 6)
        XCTAssertTrue(element.label.localizedCaseInsensitiveContains(text), file: file, line: line)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        #if targetEnvironment(simulator)
        let screenshot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }
}
