import XCTest

/// Not a test (no assertions): CI runs it to capture the swipe to call (contract stage 1, feature 2), which only a real
/// gesture can open. Saves F4-swipe.png and F4-swipe-fa.png into `SHOTS_DIR` (from `TEST_RUNNER_SHOTS_DIR`).
final class Shots: XCTestCase {
    func testSwipeToCall() throws {
        let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? NSTemporaryDirectory()
        for (lang, locale, name, rtl) in [("(en)", "en_US", "F4-swipe", false), ("(fa)", "fa_IR", "F4-swipe-fa", true)] {
            let app = XCUIApplication()
            app.launchArguments = ["-demo", "messages", "-AppleLanguages", lang, "-AppleLocale", locale]
            app.launch()
            let row = app.cells.firstMatch
            guard row.waitForExistence(timeout: 15) else { app.terminate(); continue }
            sleep(2)
            // The trailing edge is on the left in Persian.
            if rtl { row.swipeRight() } else { row.swipeLeft() }
            sleep(2)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            app.terminate()
        }
    }
}
