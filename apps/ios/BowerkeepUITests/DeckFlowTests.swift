import XCTest

final class DeckFlowTests: XCTestCase {
    @MainActor
    private func launch(_ fixture: String, extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = XCUIApplication()
        app.launchEnvironment["BOWERKEEP_UI_TEST"] = "1"
        app.launchArguments += [
            "-BowerkeepSimulatedScanner", "-BowerkeepTestCatalogue", fixture,
            "-AppleLanguages", "(en)", "-AppleLocale", "en_AU"
        ] + extra
        InventoryTestApp.launch(app, in: self)
        return app
    }

    @MainActor
    func testScanToNamedDeckThenMoveThatPhysicalCopyBack() {
        let app = launch("-BowerkeepExampleDeck")
        let tally = app.buttons["scan.configure"]
        tap(tally)
        tap(app.buttons["scan.destination.Morning mist"])
        tap(app.buttons["scan.condition.played"])
        tap(app.buttons["scan.apply"])
        check(tally, value: "Morning mist")
        tap(app.buttons["camera.shutter"])
        check(tally, value: "1 card filed")
        tap(app.buttons["tab.decks"])
        let row = app.buttons["deck.open.Morning mist"]
        check(row, label: "1 physical card")
        tap(row)
        let card = app.buttons["deck.card.TST.42"]
        check(card, label: "River Gate")
        check(card, label: "Played")
        check(app.staticTexts["deck.warning"], label: "99 short of 100")
        tap(card)
        tap(app.buttons["deck.return"])
        check(app.staticTexts["deck.count"], label: "0 physical cards")
        XCTAssertFalse(card.exists)
        tap(app.buttons["tab.collection"])
        check(app.staticTexts["collection.total"], label: "1 physical copy")
    }

    @MainActor
    func testMoveSpecificCopiesAndMarkMultipleCommandersDespiteWarningsThenDelete() throws {
        let app = launch("-BowerkeepExampleCollection")
        tap(app.buttons["tab.decks"])
        let deck = app.buttons["deck.open.Morning mist"]
        check(deck, label: "2 physical cards")
        capture(app, "Decks")
        tap(deck)
        check(app.staticTexts["deck.value"], label: "A$56.70")
        tap(app.buttons["deck.card.MST.69"])
        let mark = app.buttons["deck.commander"]
        check(mark, label: "Mark as commander")
        XCTAssertTrue(mark.isHittable)
        capture(app, "Deck copy")
        tap(mark)
        check(app.staticTexts["deck.commanders"], label: "1 commander")
        tap(app.buttons["deck.card.MST.38"])
        tap(app.buttons["deck.commander"])
        check(app.staticTexts["deck.commanders"], label: "2 commanders")
        var allocated = Set<String>()
        for index in 0..<2 {
            tap(app.buttons["deck.allocate"])
            // The sheet and its lazy rows arrive separately. Resolve the row by
            // position once the sheet is visible, then read one immutable label.
            XCTAssertTrue(app.textFields["deck.search"].waitForExistence(timeout: 15))
            let loose = app.buttons.matching(identifier: "deck.loose.TST.42")
            XCTAssertTrue(loose.element(boundBy: 1 - index).waitForExistence(timeout: 15))
            XCTAssertEqual(loose.count, 2 - index)
            if index == 0 { capture(app, "Choose a physical copy") }
            let selected = loose.element(boundBy: 0)
            let row = try selected.snapshot()
            let identity = row.label
            XCTAssertTrue(identity.contains("River Gate"))
            XCTAssertTrue(identity.contains("Non-foil"))
            XCTAssertTrue(identity.contains("Near Mint"))
            XCTAssertTrue(identity.contains("Copy "))
            XCTAssertTrue(allocated.insert(identity).inserted)
            XCTAssertTrue(row.isEnabled || selected.wait(for: \.isEnabled, toEqual: true, timeout: 10))
            selected.tap()
            tap(app.buttons["deck.confirmMove"])
            // A move updates the physical rows before the cached prices arrive.
            // Await the exact total, then reconcile the whole deck in that state.
            let amount = index == 0 ? "A$64.80" : "A$72.90"
            let labels = try pricedDeck(in: app, amount: amount)
            XCTAssertEqual(labels.stats["deck.count"], ["\(index + 3) physical cards"])
            XCTAssertEqual(labels.stats["deck.commanders"], ["2 commanders"])
            let moved = labels.cards["deck.card.TST.42"] ?? []
            XCTAssertEqual(moved.count, index + 1)
            XCTAssertEqual(Set(moved), allocated)
            for id in ["deck.card.MST.69", "deck.card.MST.38"] {
                let commanders = try XCTUnwrap(labels.cards[id])
                XCTAssertEqual(commanders.count, 1)
                XCTAssertTrue(try XCTUnwrap(commanders.first).hasPrefix("Commander, "))
            }
            let warnings = try XCTUnwrap(labels.stats["deck.warning"])
            XCTAssertEqual(warnings.count, 1)
            let warning = try XCTUnwrap(warnings.first)
            XCTAssertTrue(warning.contains("\(97 - index) short of 100"))
            XCTAssertEqual(warning.contains("River Gate ×2"), index == 1)
            if index == 1 {
                XCTAssertEqual(moved.count, 2)
                XCTAssertNotEqual(moved.first, moved.last)
            }
        }
        capture(app, "Commander deck")
        tap(app.buttons["deck.card.MST.69"])
        tap(app.buttons["deck.commander"])
        check(app.staticTexts["deck.commanders"], label: "1 commander")
        tap(app.buttons["deck.delete"])
        check(app.buttons["deck.confirmDelete"], label: "Delete deck")
        capture(app, "Delete deck")
        tap(app.buttons["deck.confirmDelete"])
        check(app.staticTexts["deck.empty"], label: "No decks")
        XCTAssertFalse(deck.exists)
        tap(app.buttons["tab.collection"])
        check(app.staticTexts["collection.total"], label: "15 physical copies")
    }

    @MainActor
    func testCreateAndRenameDeckAndFindItByNewNameInScan() {
        let app = launch("-BowerkeepExampleDeck")
        tap(app.buttons["tab.decks"])
        tap(app.buttons["deck.new"])
        let name = app.textFields["deck.name"]
        tap(name)
        name.typeText("River")
        tap(app.buttons["deck.save"])
        check(app.staticTexts["deck.title"], label: "River")
        tap(app.buttons["deck.rename"])
        tap(name)
        name.typeText(" Song")
        tap(app.buttons["deck.save"])
        check(app.staticTexts["deck.title"], label: "River Song")
        tap(app.buttons["deck.back"])
        check(app.buttons["deck.open.River Song"], label: "0 physical cards")
        tap(app.buttons["tab.scan"])
        tap(app.buttons["scan.configure"])
        check(app.buttons["scan.destination.River Song"], label: "River Song")
        XCTAssertFalse(app.buttons["scan.destination.River"].exists)
    }

    @MainActor
    func testLargestTextKeepsDeckNamesStatsAndIndividualCopiesReadable() throws {
        let app = launch("-BowerkeepExampleCollection", extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ])
        tap(app.buttons["tab.decks"])
        let deck = app.buttons["deck.open.Morning mist"]
        XCTAssertTrue(deck.waitForExistence(timeout: 15))
        let row = try deck.snapshot()
        XCTAssertTrue(row.label.contains("Morning mist"))
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        XCTAssertTrue(row.isEnabled || deck.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        deck.tap()

        let labels = try pricedDeck(in: app, amount: "A$56.70").stats
        XCTAssertEqual(labels["deck.count"], ["2 physical cards"])
        XCTAssertEqual(labels["deck.commanders"], ["0 commanders"])
        XCTAssertEqual(labels["deck.value"], ["Indicative value A$56.70"])

        app.swipeUp()
        let card = app.buttons["deck.card.MST.38"]
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let copy = try card.snapshot()
        XCTAssertTrue(copy.label.contains("Cloudfall"))
        XCTAssertTrue(copy.label.contains("Foil"))
        XCTAssertTrue(copy.label.contains("Played"))
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
    }

    @MainActor
    private func pricedDeck(
        in app: XCUIApplication, amount: String
    ) throws -> (stats: [String: [String]], cards: [String: [String]]) {
        let value = "Indicative value \(amount)"
        let priced = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "deck.value", value
        )).firstMatch
        XCTAssertTrue(priced.waitForExistence(timeout: 15))
        var pending = [try app.snapshot()]
        var stats: [String: [String]] = [:]
        var cards: [String: [String]] = [:]
        while let node = pending.popLast() {
            if node.elementType == .staticText {
                stats[node.identifier, default: []].append(node.label)
            } else if node.elementType == .button, node.identifier.hasPrefix("deck.card.") {
                cards[node.identifier, default: []].append(node.label)
            }
            pending.append(contentsOf: node.children)
        }
        XCTAssertEqual(stats["deck.value"], [value])
        return (stats, cards)
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard element.waitForExistence(timeout: 15) else {
            capture(XCUIApplication(), "Control missing at line \(line)")
            XCTFail("Expected control at line \(line)", file: file, line: line)
            return
        }
        XCTAssertTrue(element.isEnabled || element.wait(for: \.isEnabled, toEqual: true, timeout: 10),
                      file: file, line: line)
        element.tap()
    }

    @MainActor
    private func check(_ element: XCUIElement, label: String) {
        let match = expectation(for: NSPredicate(format: "exists == true AND label CONTAINS %@", label),
                                evaluatedWith: element)
        wait(for: [match], timeout: 15)
    }

    @MainActor
    private func check(_ element: XCUIElement, value: String) {
        let match = expectation(for: NSPredicate(format: "exists == true AND value CONTAINS %@", value),
                                evaluatedWith: element)
        wait(for: [match], timeout: 15)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ title: String) {
        #if targetEnvironment(simulator)
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
        #endif
    }
}
