import XCTest

// The caller supplies a fresh invitation via RE_E2E_SETUP_URI.
final class PairingE2EUITests: XCTestCase {
    func testJoinNodeAgainstLiveGateway() throws {
        guard let uri = ProcessInfo.processInfo.environment["RE_E2E_SETUP_URI"], !uri.isEmpty else {
            throw XCTSkip("RE_E2E_SETUP_URI not provided; skipping live gateway pairing test.")
        }
        let app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "Local network permission") { alert in
            for title in ["允许", "Allow"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        app.launch()

        let add = app.buttons["home.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 15), "the add-node button is not there")
        add.tap()

        let field = app.descendants(matching: .any)["pair.invitation"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the invitation field is not there")
        field.tap()
        field.typeText(uri)

        let join = app.buttons["pair.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 5), "the confirm card did not appear for the invitation")
        join.tap()
        // The local-network permission prompt can cover the app on first use.
        app.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for title in ["允许", "Allow"] {
            let button = springboard.buttons[title]
            if button.waitForExistence(timeout: 3) { button.tap(); break }
        }

        let deadline = Date().addingTimeInterval(20)
        var tree = ""
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            if !app.buttons["pair.join"].exists {
                break
            }
        }
        let home = app.navigationBars.firstMatch.exists
        let nodeName = ProcessInfo.processInfo.environment["RE_E2E_NODE_NAME"] ?? "macbook"
        let nodeRow = app.staticTexts[nodeName]
        if home && !app.buttons["pair.join"].exists && nodeRow.waitForExistence(timeout: 2) {
            return
        }
        tree = app.debugDescription
        XCTFail("pairing did not finish approved; the page is:\n\(tree)")
    }
}
