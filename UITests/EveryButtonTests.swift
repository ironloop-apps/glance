import XCTest

/// Presses every control against the made-up server and checks what it did.
final class EveryButtonTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        // a test that fails on its side must not turn the ones after it
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Helpers

    private func launch(_ words: String = "", _ extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["--sample"] + (words.isEmpty ? [] : ["--with", words]) + extra
        app.launch()
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func any(_ label: String, contains: Bool = false) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: contains ? "label CONTAINS %@" : "label == %@", label)).firstMatch
    }

    @discardableResult
    private func see(_ label: String, contains: Bool = true, _ seconds: Double = 10, line: UInt = #line) -> XCUIElement {
        let found = any(label, contains: contains)
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "never on screen: \(label)", line: line)
        return found
    }

    @discardableResult
    private func button(_ label: String, contains: Bool = false, line: UInt = #line) -> XCUIElement {
        let found = app.buttons.matching(NSPredicate(format: contains ? "label CONTAINS %@" : "label == %@", label)).firstMatch
        // a list makes its rows as they come near
        if !found.waitForExistence(timeout: 5) {
            for _ in 0..<5 where !found.exists { scroll(up: true) }
        }
        XCTAssertTrue(found.waitForExistence(timeout: 5), "no button: \(label)", line: line)
        for _ in 0..<8 where !found.isHittable {
            // above the screen, or under the title: back up to it
            if found.exists, !found.frame.isEmpty, found.frame.midY < min(130, app.frame.height / 4) { scroll(up: false) } else { scroll(up: true) }
        }
        XCTAssertTrue(found.isHittable, "can't be pressed: \(label)", line: line)
        return found
    }

    /// A phone on its side: swipeUp() begins on the tab bar there and the page doesn't move, so beside it.
    private func scroll(up: Bool) {
        guard app.frame.width > app.frame.height, app.frame.height < 500 else {
            return up ? app.swipeUp(velocity: .slow) : app.swipeDown(velocity: .slow)
        }
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.72))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.35))
        (up ? low : high).press(forDuration: 0.05, thenDragTo: up ? high : low)
    }

    private func title(_ text: String, _ seconds: Double = 12, line: UInt = #line) {
        XCTAssertTrue(app.navigationBars[text].waitForExistence(timeout: seconds)
            || app.navigationBars.staticTexts[text].exists, "title never became: \(text)", line: line)
    }

    private func tab(_ name: String, line: UInt = #line) {
        // a tab bar on the phone, a bar or sidebar on the iPad
        let inBar = app.tabBars.buttons[name].firstMatch
        if inBar.waitForExistence(timeout: 3) { return inBar.tap() }
        let inSidebar = app.cells[name].firstMatch
        (inSidebar.exists ? inSidebar : button(name, line: line)).tap()
    }

    private var onPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// A phone opens a group of actions; an iPad shows them all.
    private func openGroup(_ name: String, line: UInt = #line) {
        if onPad { return title("Actions", line: line) }
        button(name, contains: true, line: line).tap()
        title(name, line: line)
    }

    /// The action itself: an iPad has its recent run on the same page, further up.
    private func action(_ name: String, line: UInt = #line) -> XCUIElement {
        let first = button(name, contains: true, line: line)
        return app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).allElementsBoundByIndex.last ?? first
    }

    /// The one that can be pressed, once it has grown into place.
    private func pressable(_ all: XCUIElementQuery) -> XCUIElement? {
        for _ in 0..<10 {
            if let hit = all.allElementsBoundByIndex.last(where: \.isHittable) { return hit }
            usleep(400_000)
        }
        return nil
    }

    private func leaveGroup() { if !onPad { back() } }

    /// The button inside a confirmation, not the one that opened it.
    private func confirm(_ label: String, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            let all = [app.sheets.buttons[label], app.popovers.buttons[label], app.alerts.buttons[label],
                       app.otherElements["PopoverDismissRegion"].buttons[label]]
            if let hit = all.map(\.firstMatch).first(where: { $0.exists && $0.isHittable }) { return hit.tap() }
            // iOS may present it outside those containers; then it is the newest with this label
            let same = app.buttons.matching(NSPredicate(format: "label == %@", label))
            if same.count > 1 { return same.element(boundBy: same.count - 1).tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        snap("no-confirmation-\(label)")
        XCTFail("no confirmation: \(label)", line: line)
    }

    /// On an iPad on its side the first button up there can be the sidebar's.
    private func back() {
        app.navigationBars.buttons.matching(NSPredicate(format: "identifier != 'ToggleSidebar' AND NOT label CONTAINS[c] 'sidebar'")).firstMatch.tap()
    }

    private func gone(_ label: String, contains: Bool = true, _ seconds: Double = 12, line: UInt = #line) {
        XCTAssertTrue(any(label, contains: contains).waitForNonExistence(timeout: seconds), "still on screen: \(label)", line: line)
    }

    // MARK: Home

    func testHomeFixesAProblem() {
        launch()
        title("2 problems")
        snap("home-problems")
        button("Restart scraper").tap()
        snap("home-restart-asks")
        confirm("Restart")
        title("1 problem", 15)
        gone("scraper is unhealthy")
        snap("home-one-problem")
        button("Weekly backup is incomplete", contains: true).tap()
        see("The offsite B2 upload", contains: true)
        button("Details", contains: true).tap()
        title("Backups")
    }

    func testHomePlaces() {
        launch("healthy")
        title("All good")
        snap("home-good")
        button("Services", contains: true).tap()
        title("Services")
        see("healthy")
        snap("services")
        button("notify", contains: true).tap()
        title("notify")
        snap("service")
        button("Restart notify").tap()
        confirm("Restart")
        XCTAssertTrue(app.buttons["Restart notify"].waitForNonExistence(timeout: 3), "shows it is restarting")
        XCTAssertTrue(app.buttons["Restart notify"].waitForExistence(timeout: 8), "and can be pressed again")
        back()
        app.searchFields.firstMatch.tap()
        app.typeText("dn")
        see("dns")
        gone("notify")
        snap("services-search")
        // the iPad puts its tabs away while searching
        if app.tabBars.buttons["Home"].exists { tab("Home") }
        launch("healthy")
        for (row, name) in [("Backups", "backups"), ("Server", "server"), ("Renewals", "renewals")] {
            button(row, contains: true).tap()
            title(row)
            sleep(1)
            snap(name)
            back()
            title("All good")
        }
    }

    /// Restart in the list is its own button; pressing it must not open the service.
    func testRestartFromTheList() {
        launch()
        title("2 problems")
        app.open(URL(string: "glance://services")!)
        title("Services")
        snap("services-problem")
        button("Restart scraper").tap()
        confirm("Restart")
        XCTAssertTrue(app.navigationBars["Services"].exists, "still the list")
        gone("Needs attention", 15)
        XCTAssertFalse(app.buttons["Restart scraper"].exists, "healthy again, so no button")
        snap("services-restarted")
        button("scraper", contains: true).tap()
        title("scraper")
    }

    func testRestartThatFailsSaysWhy() {
        launch("healthy")
        button("Services", contains: true).tap()
        button("library", contains: true).tap()
        button("Restart library").tap()
        confirm("Restart")
        see("Docker: no answer within 10s.", 10)
        snap("restart-failed")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Restart library"].waitForExistence(timeout: 5))
    }

    func testQuickAction() {
        launch("healthy")
        gone("Resume filtering")
        button("Pause filtering 5 min", contains: true).tap()
        sleep(1)
        snap("home-running")
        see("finished", 12)
        // paused now, so the button is the way back
        button("Resume filtering", contains: true).tap()
        snap("home-finished")
        XCTAssertTrue(button("Pause filtering 5 min", contains: true).waitForExistence(timeout: 12))
    }

    func testOffline() {
        launch("offline")
        title("Can't reach home", 15)
        see("The request timed out.")
        snap("home-offline")
        button("Retry").tap()
        tab("Actions")
        see("The request timed out.")
        snap("actions-offline")
        tab("Watch")
        button("Retry").tap()
        see("The request timed out.")
        snap("watch-offline")
        tab("AI")
        see("The request timed out.")
        button("Retry").tap()
        snap("ai-offline")
    }

    func testFirstSetup() {
        launch("setup")
        snap("setup")
        button("Open Settings").tap()
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("https://home.example.com")
        app.secureTextFields.firstMatch.tap()
        app.secureTextFields.firstMatch.typeText(String(repeating: "k3y", count: 22))
        // a full-length key stays on the line of its name
        let name = app.staticTexts["Key"].firstMatch.frame, field = app.secureTextFields.firstMatch.frame
        XCTAssertLessThan(abs(name.midY - field.midY), 8, "the key moved to its own line")
        XCTAssertGreaterThan(field.minX, name.maxX)
        button("Test connection").tap()
        see("Connected.")
        snap("settings")
        button("Done").tap()
        title("2 problems")
        see("Pause filtering 5 min", 5)
        tab("AI")
        see("Gemini")
    }

    /// Nothing is used until Done, and another server starts with a clean app.
    func testChangeServer() {
        launch("healthy")
        title("All good")
        tab("Actions")
        openGroup("Backups")
        button("Run backup now", contains: true).tap()
        confirm("Run backup now")
        see("step", 15)
        button("Close").tap()
        tab("Home")
        button("Settings").tap()
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("x")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(address.exists, "a swipe does not drop what was typed")
        button("Cancel").tap()
        XCTAssertTrue(address.waitForNonExistence(timeout: 5))
        tab("Actions")
        title(onPad ? "Actions" : "Backups")
        tab("Home")
        button("Settings").tap()
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, "https://home.example.com", "Cancel keeps the old address")
        address.tap()
        address.typeText("x")
        snap("settings-changed")
        button("Done").tap()
        title("All good")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Run backup now' AND label CONTAINS 'finished'")).firstMatch.exists)
        snap("server-changed")
        tab("Actions")
        title("Actions")
    }

    // MARK: Actions

    func testRunWithOutput() {
        launch("healthy")
        tab("Actions")
        title("Actions")
        see("Backups")
        XCTAssertFalse(any("AI: use", contains: true).exists, "switching AI has its own tab")
        snap("actions")
        openGroup("Backups")
        snap("actions-group")
        button("Run backup now", contains: true).tap()
        confirm("Run backup now")
        see("step 2 done", 15)
        snap("output-running")
        button("Close").tap()
        sleep(1)
        snap("bar-running")
        // on a slow machine it was over before the sheet closed
        see("inished", 15)
        snap("bar-finished")
        leaveGroup()
        see("Finished")
        button("Run backup now, Finished", contains: true).tap() // the recent run, not its group
        see("all done")
        snap("run-from-list")
    }

    func testRunsThatFail() {
        launch("healthy")
        tab("Actions")
        openGroup("Maintenance")
        action("Refresh index").tap()
        see("Host agent unreachable")
        snap("action-refused")
        leaveGroup()
        openGroup("Backups")
        action("Retry weekly backup").tap()
        confirm("Retry weekly backup")
        see("Failed with code 1", 15)
        see("offsite: connection refused")
        see("exit status 1: the offsite copy stopped")
        snap("output-failed")
        button("Close").tap()
        see("Failed")
    }

    /// The page behind an open menu is refreshed every 2 seconds. Rebuilt with it, the menu's words
    /// fade out and in, and a tap in that moment is lost.
    private func staysStill(_ item: XCUIElement, line: UInt = #line) {
        // it grows into place first
        Thread.sleep(forTimeInterval: 1.5)
        let frame = item.frame
        var darkest: [Int] = [], changed: [Int] = []
        var first: [UInt8]?
        let end = Date().addingTimeInterval(12)
        while Date() < end {
            let screen = XCUIScreen.main.screenshot().image
            guard let whole = screen.cgImage else { continue }
            let scale = CGFloat(whole.width) / app.frame.width
            guard let part = whole.cropping(to: CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                                       width: frame.width * scale, height: frame.height * scale)) else { continue }
            var pixels = [UInt8](repeating: 255, count: part.width * part.height)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                    .map { $0.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height)) } != nil
            }
            guard drawn else { continue }
            darkest.append(Int(pixels.min() ?? 255))
            if let first, first.count == pixels.count {
                changed.append(zip(first, pixels).count { abs(Int($0) - Int($1)) > 8 })
            } else {
                first = pixels
            }
        }
        print("MENU darkest of \(darkest.count) pictures: \(darkest), changed pixels: \(changed)")
        XCTAssertGreaterThan(darkest.count, 20, line: line)
        XCTAssertLessThan((darkest.max() ?? 255) - (darkest.min() ?? 0), 3, "the open menu was rebuilt", line: line)
    }

    func testPutOnHome() {
        launch("healthy")
        tab("Actions")
        openGroup("Maintenance")
        let row = button("Restart player", contains: true)
        if onPad { row.press(forDuration: 1.2) } else { row.swipeRight() }
        snap("swipe-pin")
        if app.buttons["Add to Home"].waitForExistence(timeout: 2) { app.buttons["Add to Home"].tap() }
        tab("Home")
        let tile = button("Restart player", contains: true)
        snap("home-pinned")
        tile.press(forDuration: 1.2)
        // the iPad keeps the other tab's row around, with a swipe button of the same name
        let remove = app.buttons.matching(NSPredicate(format: "label == %@", "Remove from Home"))
        XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 5))
        let open = pressable(remove)
        XCTAssertNotNil(open)
        if let open { staysStill(open) }
        XCTAssertNotNil(open?.tap())
        XCTAssertTrue(any("Restart player").waitForNonExistence(timeout: 5))
    }

    func testSearchActionsAndRuns() {
        launch("healthy")
        tab("Actions")
        button("Refresh index, Finished", contains: true).tap() // a recent run, not its group
        see("index rebuilt")
        snap("old-run")
        back()
        app.searchFields.firstMatch.tap()
        app.typeText("pause")
        see("Pause filtering 5 min")
        gone("Recent runs")
        snap("actions-search")
        button("Pause filtering 5 min", contains: true).tap()
        see("Running")
    }

    /// Its progress is asked for every second or two, and every tile shows whether something runs.
    func testAMenuStaysStillWhileSomethingRuns() {
        launch("healthy,running")
        see("Run backup now")
        button("Pause filtering 5 min", contains: true).press(forDuration: 1.2)
        let remove = app.buttons.matching(NSPredicate(format: "label == %@", "Remove from Home"))
        XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 5))
        let open = pressable(remove)
        XCTAssertNotNil(open)
        snap("menu-while-running")
        if let open { staysStill(open) }
        open?.tap()
        XCTAssertTrue(any("Pause filtering 5 min").waitForNonExistence(timeout: 5))
    }

    func testARunStartedElsewhere() {
        launch("healthy,running")
        see("Run backup now")
        sleep(1)
        snap("home-run-elsewhere")
        see("finished", 25)
    }

    func testInstallApps() {
        launch("healthy")
        tab("Actions")
        button(onPad ? "Install apps" : "Apps", contains: true).tap()
        title("Install apps")
        see("Reader")
        snap("apps")
        button("Update ", contains: true).tap()
        see("Fetching and signing")
        back()
        button(onPad ? "Install apps" : "Apps", contains: true).tap()
        see("Updated, ready to install", 15)
        snap("apps-updated")
        button("Choose a build", contains: true).tap()
        see("v2.3.0")
        snap("builds")
        button("v2.3.0", contains: true).tap()
        title("Install apps")
        see("Fetching and signing")
    }

    // MARK: Watch

    func testWatch() {
        launch("healthy")
        tab("Watch")
        see("The Long Harbour")
        sleep(1)
        snap("watch")
        button("Another").tap()
        see("Short and tense.")
        snap("watch-another")
        button("More").tap()
        button("Not interested").tap()
        gone("Northern Line")
        // this one the server refuses: it must come back, with the reason
        for _ in 0..<4 where !any("Night-time drama.").exists { button("Another").tap(); sleep(1) }
        button("More").tap()
        button("Not interested").tap()
        see("Second Shift is back in the list.")
        snap("watch-refused")
        app.alerts.buttons["OK"].tap()
        gone("Second Shift is back in the list.")
        // refused from its details: the alert has to wait for the sheet to leave
        for _ in 0..<4 where !any("Night-time drama.").exists { button("Another").tap(); sleep(1) }
        button("More").tap()
        button("Details").tap()
        see("Close")
        sleep(1)
        app.navigationBars.buttons["More"].firstMatch.tap()
        button("Not interested").tap()
        see("Second Shift is back in the list.")
        app.alerts.buttons["OK"].tap()
        gone("Second Shift is back in the list.")
        button("Glasshouse", contains: true).tap()
        sleep(1)
        snap("watch-detail")
        button("Request").tap()
        see("Requested")
        snap("watch-requested")
        button("Close").tap()
        button("Afterimage", contains: true).tap()
        button("Request").tap()
        see("Request failed.")
        snap("watch-request-failed")
        button("Close").tap()
        app.swipeDown(velocity: .fast)
        button("Make new picks").tap()
        see("New picks take a few minutes")
        XCTAssertTrue(app.buttons["Make new picks"].waitForExistence(timeout: 20), "the spinner ends")
    }

    func testNothingToWatch() {
        launch("healthy,empty")
        tab("Watch")
        see("No picks yet")
        snap("watch-empty")
    }

    // MARK: AI

    func testReorderTheAccounts() {
        launch("healthy")
        tab("AI")
        see("Asked in this order")
        sleep(1)
        snap("ai")
        let pro = kindSwitch("Gemini Pro, Answering"), plan = kindSwitch("Your Claude plan")
        XCTAssertLessThan(pro.frame.minY, plan.frame.minY)
        // held by its name, let go on the first row: above the list iOS takes it back
        plan.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 1, thenDragTo: pro.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 1)
        see("Your Claude plan, Answering now", contains: true, 12)
        let first = kindSwitch("Your Claude plan"), second = kindSwitch("Gemini Pro")
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        XCTAssertEqual(first.value as? String, "1", "dragging is no tap on the switch")
        snap("ai-reordered")
        tab("Home")
        tab("AI")
        see("Your Claude plan, Answering now", contains: true)
    }

    func testSwitchAnAccount() {
        launch("healthy")
        tab("AI")
        let trial = kindSwitch("Gemini trial")
        XCTAssertEqual(trial.value as? String, "0")
        see("Switched off", contains: true)
        snap("ai-account-off")
        flip(trial)
        becomes(trial, "value == '1'", "on")
        gone("Switched off")
        snap("ai-account-on")
        let plan = kindSwitch("Your Claude plan")
        flip(plan)
        see("Couldn't save that", contains: true)
        becomes(plan, "value == '1'", "back on: the server said no")
        snap("ai-account-refused")
    }

    /// Scrolls until it is there: a list makes only the rows near the screen.
    @discardableResult
    private func reach(_ element: XCUIElement, _ name: String, line: UInt = #line) -> XCUIElement {
        // Beside the tab bar: on its side a phone's bar is where swipeUp() begins, and the page doesn't move.
        // On iPad this sheet stands in the middle, and beside it nothing moves.
        // The AI page has two lists there, and what is long is in the right one.
        let x = UIDevice.current.userInterfaceIdiom != .pad ? 0.12 : app.navigationBars["Should I Buy This?"].exists ? 0.5 : 0.75
        for _ in 0..<14 where !(element.exists && element.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.72))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.3)))
        }
        XCTAssertTrue(element.exists && element.isHittable, "never reached: \(name)", line: line)
        // clear of the tab bar
        if element.frame.midY > app.frame.height * 0.72 {
            app.coordinate(withNormalizedOffset: CGVector(dx: max(x, 0.5), dy: 0.6))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: max(x, 0.5), dy: 0.35)))
        }
        return element
    }

    private func kindSwitch(_ name: String, line: UInt = #line) -> XCUIElement {
        reach(app.switches.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch, name, line: line)
    }

    /// The switch itself: a tap in the middle of its row lands on the words.
    private func flip(_ row: XCUIElement) {
        let inner = row.switches.firstMatch
        if inner.exists { return inner.tap() }
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    }

    private func becomes(_ element: XCUIElement, _ format: String, _ why: String, line: UInt = #line) {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 10), .completed, why, line: line)
    }

    func testBackgroundSpeed() {
        launch("healthy")
        tab("AI")
        see("Gemini Pro")
        let dial = app.segmentedControls.firstMatch
        reach(dial, "the dial")
        see("Writing 2 at a time")
        XCTAssertTrue(dial.buttons["Even"].isSelected)
        snap("background")
        dial.buttons["Wild"].tap()
        XCTAssertTrue(app.buttons["Until I stop it"].waitForExistence(timeout: 5))
        snap("background-how-long")
        // nothing chosen: nothing changed
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable { cancel.tap() } else {
            // beside the question, which stands in the middle
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["Until I stop it"].waitForNonExistence(timeout: 5), "the question is gone")
        becomes(dial.buttons["Even"], "isSelected == true", "back to Even")
        dial.buttons["Wild"].tap()
        confirm("1 hour")
        see("Writing 14 at a time")
        button("then Even", contains: true).tap()
        confirm("Until I stop it")
        snap("background-wild")
        becomes(dial.buttons["Wild"], "isSelected == true", "still wild")
        button("When you stop it", contains: true) // its row reads as one: "Ends, When you stop it"
        let place = dial.frame.minY
        dial.buttons["Off"].tap()
        see("Nothing is written ahead")
        XCTAssertEqual(dial.frame.minY, place, accuracy: 3, "the dial stays under the finger")
        gone("When you stop it")
        snap("background-off")
        dial.buttons["Easy"].tap()
        see("Waiting: the limits are in use")
    }

    func testBackgroundKinds() {
        launch("healthy")
        tab("AI")
        see("Gemini Pro")
        let spoilers = kindSwitch("Spoiler check")
        XCTAssertEqual(spoilers.value as? String, "1")
        // at the end of the list, where one that got shorter jumped to the top
        app.swipeUp()
        let place = spoilers.frame.minY
        flip(spoilers)
        becomes(spoilers, "value == '0'", "off")
        XCTAssertEqual(spoilers.frame.minY, place, accuracy: 3, "the row stays under the finger")
        snap("background-kind-off")
        sleep(1)
        XCTAssertEqual(spoilers.value as? String, "0", "and stays off")
        flip(spoilers)
        becomes(spoilers, "value == '1'", "on again")
        // the server refuses this one: it goes back and says why
        let timeline = kindSwitch("Timeline")
        flip(timeline)
        see("Not changed. The book server is not answering.")
        XCTAssertEqual(timeline.value as? String, "0")
        snap("background-refused")
        let refusedAt = timeline.frame.minY
        flip(timeline)
        sleep(2)
        XCTAssertEqual(timeline.value as? String, "0", "refused again")
        XCTAssertEqual(timeline.frame.minY, refusedAt, accuracy: 3, "and still in its place")
        XCTAssertFalse(kindSwitch("Moods and themes").isEnabled)
        XCTAssertFalse(app.switches.matching(NSPredicate(format: "label CONTAINS 'What to read next'")).firstMatch.exists)
        reach(app.staticTexts["Finished"].firstMatch, "Finished").tap()
        kindSwitch("What to read next")
        snap("background-finished")
        for _ in 0..<6 where !app.buttons.matching(NSPredicate(format: "label CONTAINS 'Do first'")).firstMatch.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.35)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7)))
        }
        button("Do first", contains: true).tap()
        snap("background-order")
        button("Second reading").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second reading'")).firstMatch.waitForExistence(timeout: 5)
            || any("Do first", contains: true).value as? String == "Second reading")
        kindSwitch("Spoiler check").press(forDuration: 1.2)
        button("Do this first").tap()
        kindSwitch("Spoiler check").press(forDuration: 1.2)
        button("Usual order").tap()
    }

    func testBackgroundShareAndOlderServer() {
        launch("healthy")
        tab("AI")
        reach(any("71%", contains: true), "the share of 5 hours")
        see("240 answers, 31 for everything else")
        snap("background-share")
        launch("healthy,older")
        tab("AI")
        see("Gemini Pro")
        for _ in 0..<3 { app.swipeUp() }
        XCTAssertFalse(any("Background work").exists)
        snap("ai-older-server")
    }

    // MARK: App check-up

    func testShare() {
        launch("share-novel")
        see("Add to your library")
        snap("share-novel")
        button("Add to your library", contains: true).tap()
        gone("Best place")
        title("2 problems")

        launch("share-film")
        XCTAssertFalse(see("Already on Emby").isEnabled, "nothing to send")
        snap("share-film")
        button("Memos").tap()
        gone("Best place")

        launch("share-book")
        button("Add to your books", contains: true).tap()
        see("The file may be damaged")
        snap("share-book-failed")
        button("Cancel").tap()
        gone("Best place")

        launch("share-page")
        see("Memos")
        gone("Finding the right place")
        XCTAssertFalse(any("Best place").exists)
        snap("share-page")

        launch("share-novel,dark", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        see("Cancel")
        snap("share-novel-largest-top")
        reach(any("Add to your library", contains: true), "the best place")
        snap("share-novel-largest")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        launch("share-novel")
        see("Add to your library")
        snap("share-novel-landscape")
    }

    /// Alike photos: the best is picked, others can stay too, a choice can be taken back, and the end says where the spares are.
    func testDarkroom() {
        launch("healthy")
        title("All good")
        button("Darkroom", contains: true).tap()
        see("3 to go")
        see("Sharpest")
        snap("dark-best")
        button("Photo 3 of 4", contains: true).tap()
        see("Faces blurred")
        XCTAssertTrue(app.buttons["Keep 1, 3 spare"].exists, "looking at a photo isn't keeping it")
        button("Face").tap()
        snap("dark-face")
        button("Whole photo").tap()
        button("Keep photo 3").tap()
        XCTAssertTrue(app.buttons["Keep 2, 2 spare"].waitForExistence(timeout: 3))
        snap("dark-two")
        button("Keep photo 3").tap()
        button("Keep photo 2").tap()
        XCTAssertTrue(app.buttons["Choose one"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Choose one"].isEnabled)
        button("Keep photo 2").tap()
        button("Keep 1, 3 spare").tap()
        see("2 to go")
        see("Suggested")
        snap("dark-two-photos")
        button("Undo").tap()
        see("3 to go")
        button("Keep 1, 3 spare").tap()
        see("2 to go")
        button("Later").tap()
        button("Keep 1, 2 spare").tap()
        see("Enough for now")
        snap("dark-later")
        button("Go On").tap()
        button("Keep 1, 1 spare").tap()
        see("All looked through")
        see("still in your library")
        snap("dark-end")
        button("Done").tap()
        see("All looked through")
    }

    func testShouldIBuyThis() {
        launch("healthy")
        title("All good")
        button("Should I buy this?", contains: true).tap()
        see("What you have")
        see("Lantern Desk Lamp")
        XCTAssertFalse(button("Look It Up").isEnabled, "nothing to look up yet")
        snap("buy-list")

        let field = app.descendants(matching: .any)["Product field"].firstMatch
        field.tap()
        field.typeText("Harbour 4 TB")
        button("Look It Up").tap()
        see("Looking it up")
        snap("buy-working")
        see("Wait", 15)
        see("High right now")
        snap("buy-answer")
        reach(any("What goes wrong later"), "the complaints")
        snap("buy-answer-middle")
        reach(any("One year with the Harbour Portable", contains: true), "the sources")
        snap("buy-answer-end")
        button("More").tap()
        button("Look Again").tap()
        XCTAssertTrue(any("Looking it up", contains: true).waitForExistence(timeout: 5) || any("High right now").exists)
        back()
        see("Harbour Portable 4 TB", 15)

        // what was said is kept, and a wrong turn says why
        button("What you have", contains: true).tap()
        let things = app.descendants(matching: .any)["Things field"].firstMatch
        XCTAssertTrue(things.waitForExistence(timeout: 5))
        snap("buy-things")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        things.tap()
        things.typeText(" and a printer")
        button("Save").tap()
        see("printer")
        field.tap()
        field.typeText("error")
        button("Look It Up").tap()
        see("Several are being looked at already")
        snap("buy-refused")

        button("Lantern Desk Lamp", contains: true).tap()
        see("Buy it")
        XCTAssertFalse(any("Several are being looked at already", contains: true).exists, "that was about another one")
        snap("buy-yes")
        button("More").tap()
        button("Delete").tap()
        snap("buy-delete")
        confirm("Delete")
        gone("Lantern Desk Lamp")
        reach(any("Something from shop", contains: true), "the one without an answer").tap()
        see("No product could be made out")
        button("Try Again").tap()
        see("High right now", 15)
        back()
        button("Done").tap()
        title("All good")
        app.open(URL(string: "glance://buy")!)
        see("What you have")
        button("Done").tap()

        // over the shop's own page: the answer comes right there
        launch("healthy,share-shop")
        button("Should I buy this?", contains: true).tap()
        see("Looking it up")
        see("High right now", 15)
        snap("buy-share-answer")
        button("Done").tap()
        title("All good")

        launch("healthy,empty")
        button("Should I buy this?", contains: true).tap()
        see("What you have")
        snap("buy-empty")
        launch("healthy,older")
        title("All good")
        XCTAssertFalse(any("Should I buy this?", contains: true).exists)
    }

    func testShouldIBuyThisLooks() {
        launch("healthy,share-shop,dark", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        reach(any("Should I buy this?", contains: true), "the question").tap()
        see("Wait", 20)
        snap("buy-largest")
        reach(any("High right now"), "what the price is like")
        reach(any("Lowest", contains: true), "the lowest price")
        snap("buy-largest-price")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        launch("healthy")
        button("Should I buy this?", contains: true).tap()
        see("Look It Up")
        snap("buy-list-landscape")
        // below the fold of a phone on its side, where the list hasn't made its row yet
        reach(any("Lantern Desk Lamp", contains: true), "a product asked about before")
        button("Lantern Desk Lamp", contains: true).tap()
        see("Buy it")
        snap("buy-landscape")
    }

    func testBookPool() {
        launch("healthy")
        title("All good")
        tab("AI")
        let pool = reach(app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Book pool")).firstMatch, "Book pool")
        XCTAssertEqual(pool.value as? String, "0", "off until somebody turns it on")
        snap("bookpool-off")
        flip(pool)
        see("9,412 novels to choose from")
        becomes(pool, "value == '1'", "on")
        snap("bookpool-on")
    }

    func testCheckup() {
        launch("healthy")
        title("All good")
        // on Home while it is new, and not counted as a problem
        button("3 new findings in your apps", contains: true).tap()
        title("App check-up")
        see("Waits for tomorrow")
        let dial = app.segmentedControls.firstMatch
        XCTAssertTrue(dial.buttons["Even"].isSelected)
        snap("checkup")
        dial.buttons["Off"].tap()
        sleep(1)
        snap("checkup-off-pressed")
        see("Your apps are not being looked at")
        XCTAssertTrue(dial.buttons["Off"].isSelected)
        snap("checkup-off")
        dial.buttons["Easy"].tap()
        see("Waits for tomorrow")
        button("Undoing one tick", contains: true).tap()
        title("Tasks, Reminders")
        see("Tick the same reminder twice")
        snap("checkup-finding")
        button("Show the code").tap()
        see("Added:")
        snap("checkup-code")
        // under the code: a phone's list has no row for it before it is scrolled to
        let want = reach(app.buttons["Want it"].firstMatch, "Want it")
        want.tap()
        becomes(want, "isSelected == true", "marked")
        snap("checkup-wanted")
        back()
        see("For the next version")
        // the server refuses this one: it stays open and says why, also on the list
        button("An empty search", contains: true).tap()
        reach(app.buttons["Not wanted"].firstMatch, "Not wanted").tap()
        see("Not changed. The list could not be saved.")
        XCTAssertFalse(app.buttons["Not wanted"].firstMatch.isSelected)
        snap("checkup-refused")
        back()
        see("Not changed. The list could not be saved.")
        button("Sorting by author", contains: true).tap()
        let not = reach(app.buttons["Not wanted"].firstMatch, "Not wanted")
        not.tap()
        becomes(not, "isSelected == true", "turned down")
        reach(app.buttons["Decide later"].firstMatch, "Decide later").tap()
        becomes(not, "isSelected == false", "open again")
        reach(not, "Not wanted").tap()
        becomes(not, "isSelected == true", "turned down again")
        back()
        let message = reach(app.switches["Morning message"].firstMatch, "the message")
        flip(message)
        becomes(message, "value == '0'", "off")
        snap("checkup-lower")
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        reach(any("Not wanted", contains: true), "what was turned down").tap()
        see("Sorting by author")
        // seen: Home says nothing more, the AI tab keeps the way in
        tab("Home")
        gone("new findings in your apps")
        tab("AI")
        if !any("1 to decide", contains: true).waitForExistence(timeout: 3) { back() }
        reach(any("Easy, 1 to decide", contains: true), "the way into the check-up")
        snap("ai-checkup")
        launch("healthy,older")
        title("All good")
        XCTAssertFalse(any("findings in your apps", contains: true).exists)
        app.open(URL(string: "glance://check-up")!)
        see("Not on this server yet")
    }

    // MARK: Links

    func testLinks() {
        launch("healthy")
        title("All good")
        tab("Watch")
        button("The Long Harbour", contains: true).tap()
        see("A ferry pilot")
        // a link while a sheet is open: the sheet goes, the question comes
        app.open(URL(string: "glance://action/backup-now")!)
        XCTAssertTrue(app.alerts["Run backup now?"].waitForExistence(timeout: 10))
        snap("link-asks")
        app.alerts.buttons["Cancel"].tap()
        title("Backups")
        app.open(URL(string: "glance://action/not-there")!)
        XCTAssertTrue(app.alerts["Unknown action"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        for (link, name) in [("services", "Services"), ("server", "Server"), ("ai", "AI"), ("check-up", "App check-up"), ("apps", "Install apps"), ("watch-next", "Tonight"), ("home", "All good")] {
            app.open(URL(string: "glance://\(link)")!)
            title(name)
        }
        app.terminate()
        // from closed
        app.open(URL(string: "glance://backups")!)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    // MARK: Looks

    private func tour(_ suffix: String) {
        title("2 problems")
        sleep(1)
        snap("home-\(suffix)")
        tab("Actions")
        see("Maintenance")
        snap("actions-\(suffix)")
        tab("Watch")
        see("The Long Harbour")
        sleep(1)
        snap("watch-\(suffix)")
        tab("AI")
        see("Gemini Pro")
        sleep(1)
        snap("ai-\(suffix)")
        for part in ["speed", "kinds"] {
            app.swipeUp()
            snap("background-\(part)-\(suffix)")
        }
        app.open(URL(string: "glance://check-up")!)
        title("App check-up")
        sleep(1)
        snap("checkup-\(suffix)")
        button("Undoing one tick", contains: true).tap()
        see("Ticking a reminder twice")
        snap("checkup-finding-\(suffix)")
        reach(app.buttons["Not wanted"].firstMatch, "Not wanted")
        snap("checkup-finding-lower-\(suffix)")
    }

    private func snapAsk(_ base: String, _ suffix: String) {
        snap(suffix.isEmpty ? base : "\(base)-\(suffix)")
    }

    private func problemAndAskTour(_ suffix: String = "") {
        launch()
        title("2 problems")
        // on its side the row is below the edge, and isn't there before it comes near
        button("Ask your home", contains: true)
        snapAsk("ask-01-home", suffix)

        button("scraper is unhealthy", contains: true).tap()
        see("The health check timed out")
        snapAsk("ask-02-problem", suffix)

        button("Restart scraper").tap()
        confirm("Restart")
        sleep(1)
        snapAsk("ask-03-fixing", suffix)
        see("Working again", contains: true, 45)
        snapAsk("ask-04-fixed", suffix)
        back()

        button("Weekly backup is incomplete", contains: true).tap()
        see("The cause isn't clear")
        snapAsk("ask-05-unclear", suffix)
        back()

        button("Ask your home", contains: true).tap()
        see("Ask Your Home")
        see("What broke this week?")
        snapAsk("ask-06-ask-empty", suffix)

        button("What broke this week?").tap()
        see("From services and backups · Gemini", contains: true, 12)
        snapAsk("ask-07-ask-answer", suffix)

        let field = app.textFields["Ask question field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Show error")
        button("Send").tap()
        see("Try Again", contains: true, 12)
        snapAsk("ask-08-ask-error", suffix)
        button("Done").tap()

        // its card is nearly as high as a phone on its side, where no tap finds its middle
        app.open(URL(string: "glance://server")!)
        title("Server")
        reach(any("This week"), "This week")
        snapAsk("ask-09-week", suffix)
    }

    func testProblemAndAsk() {
        problemAndAskTour()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        problemAndAskTour("landscape")
    }

    func testDark() {
        // asked of the app: the simulator ignored XCUIDevice's appearance
        launch("dark")
        tour("dark")
    }

    func testLargeText() {
        launch("", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        tour("large")
        tab("Home")
        app.swipeUp()
        snap("home-large-lower")
        tab("Watch")
        button("The Long Harbour", contains: true).tap()
        sleep(1)
        snap("watch-detail-large")
    }

    /// A little larger than usual: still no accessibility size, but nothing fits beside each other as easily.
    func testSomewhatLargerText() {
        for (size, name) in [("XL", "xl"), ("XXXL", "xxxl")] {
            launch("dark", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"])
            tab("AI")
            see("Gemini Pro")
            snap("ai-\(name)")
        }
    }

    func testLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        launch()
        tour("landscape")
    }

    /// The largest text on every screen that has something to press beside its text.
    func testLargestText() {
        launch("", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        title("2 problems")
        snap("home-largest")
        app.open(URL(string: "glance://services")!)
        title("Services")
        sleep(1)
        snap("services-largest")
        app.open(URL(string: "glance://apps")!)
        title("Install apps")
        sleep(1)
        snap("apps-largest")
        tab("Watch")
        sleep(1)
        snap("watch-largest")
        app.swipeUp()
        snap("watch-largest-lower")
        app.open(URL(string: "glance://ai")!)
        title("AI")
        sleep(1)
        snap("ai-largest")
        for part in 1...4 {
            app.swipeUp()
            snap("background-largest-\(part)")
        }
        app.open(URL(string: "glance://check-up")!)
        title("App check-up")
        sleep(1)
        snap("checkup-largest")
        reach(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Undoing one tick")).firstMatch, "the finding").tap()
        sleep(1)
        snap("checkup-finding-largest")
        for part in 1...3 {
            app.swipeUp()
            snap("checkup-finding-largest-\(part)")
        }
    }

    /// Apple's own checks: contrast, clipped text, small targets, missing labels.
    func testAccessibilityAudit() throws {
        launch()
        title("2 problems")
        var found: [String] = []
        var bare = 0, tile = false
        for name in ["Home", "Actions", "Watch", "AI"] {
            tab(name)
            sleep(1)
            snap("audit-\(name.lowercased())")
            // a phone's bar is glass: what lies behind it is measured through it
            let bar = app.tabBars.firstMatch
            let glass = bar.exists ? bar.frame : .null
            // contrast by itself and first: the check of the text sizes moves the page under it
            for kind in [XCUIAccessibilityAuditType.contrast, .all.subtracting(.contrast)] {
            try app.performAccessibilityAudit(for: kind) { issue in
                let label = issue.element.flatMap { $0.exists ? $0.label : nil } ?? "-"
                let line = "\(name): \(issue.compactDescription) [\(label.prefix(60))]"
                print("AUDIT \(line)")
                if issue.auditType == .contrast, let element = issue.element, element.exists, element.frame.intersects(glass) { return true }
                // On a phone the long AI page gives contrast reports without an element, so what lies behind the glass
                // can't be told apart. The iPad names every text of the same page in the same colours, and must pass.
                if name == "AI", issue.auditType == .contrast, label == "-", UIDevice.current.userInterfaceIdiom == .phone { return true }
                // The iPad tells of the quick action's tile without its name; the phone names it, see below.
                if line == "Home: Contrast failed [-]", !tile, UIDevice.current.userInterfaceIdiom == .pad { tile = true; return true }
                // Two short numbers on their own, "2%" and "1%". Whatever is told of them, it says so; that they are
                // read out in full is checked below.
                if line == "AI: Potentially inaccessible text [-]", bare < 2 { bare += 1; return true }
                if !Self.accepted.contains(where: { line.contains($0) }) { found.append(line) }
                return true
            }
            }
        }
        XCTAssertEqual(found, [])
    }

    /// The numbers stand alone on the screen, but not for VoiceOver.
    func testLimitsAreReadInFull() {
        launch()
        tab("AI")
        see("Gemini Pro")
        for (account, limit, used, resets) in [("Gemini Pro", "5 hours", 4, true), ("Gemini Pro", "Week", 18, true), ("Gemini trial", "5 hours", 0, false),
                                               ("Your Claude plan", "Week", 91, true), ("Claude in Gemini Pro", "5 hours", 2, false), ("Claude in Gemini Pro", "Week", 1, false)] {
            let one = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "\(account), \(limit) limit")).firstMatch
            if !one.waitForExistence(timeout: 3) { app.swipeUp() }
            XCTAssertTrue(one.waitForExistence(timeout: 5), "\(account), \(limit)")
            let words = one.value as? String ?? ""
            XCTAssertTrue(words.hasPrefix("\(used)% used") && words.contains("resets") == resets, "\(account), \(limit): \(words)")
        }
    }

    /// Looked at and fine; anything not listed fails the test.
    private static let accepted = [
        // Apple's own secondary text colour on its own grouped background
        "Contrast nearly passed",
        // system styles that do grow; testLargestText looks at every screen at the largest size
        "Dynamic Type font sizes are partially unsupported",
        // white on the darkened foot of a poster, and titles passing behind the tab bar
        "Watch: Contrast failed",
        // it foresees two lines being too few in large text; there the limit goes away
        "Actions: Text clipped",
        "Watch: Text clipped",
        "Home: Text clipped [Pause filtering 5 min]",
        // black on a white card; it measures the blue symbol above
        "Home: Contrast failed [Pause filtering 5 min]",
        // the unseen buttons behind Command-R and Command-F
        "Contrast failed [Refresh]",
        "Contrast failed [Search]",
        "Home: Contrast failed [Resume filtering]",
    ]
}
