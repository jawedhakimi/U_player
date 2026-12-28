import XCTest
final class NavigationTests:XCTestCase {
    @MainActor func testAccount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-fixtures"]
        app.launch()
        let account = app.buttons["Google sign-in and playlist sync"]
        XCTAssertTrue(account.waitForExistence(timeout:8))
        account.tap()
        XCTAssertTrue(app.navigationBars["YouTube sync"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Sign in with Google"].exists)
        let mode = app.switches["Two-way playlist sync"].firstMatch
        XCTAssertTrue(mode.exists)
        app.buttons["How to get a Google client ID and sync"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Sync guide"].waitForExistence(timeout:4))
        app.swipeUp()
        let copy = app.buttons["Copy bundle ID"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout:4))
        XCTAssertEqual(copy.value as? String,"com.example.UPlayerReviewTests")
        app.navigationBars["Sync guide"].buttons.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
    }

    @MainActor func testNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-fixtures"]
        app.launch()
        func tap(_ name:String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:8),name)
            button.tap()
        }
        tap("Home")
        tap("Downloads")
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout:5))
        tap("Silent fixture 1")
        tap("Done")
        tap("Pause")
        tap("Play")
        tap("Next track")
        XCTAssertTrue(app.buttons["Silent fixture 2"].waitForExistence(timeout:4))
        tap("Previous track")
        tap("Add to favorites")
        tap("Remove favorite")
        tap("Silent fixture 1")
        tap("Shuffle")
        tap("Shuffle")
        tap("Repeat")
        tap("Up Next")
        XCTAssertTrue(app.navigationBars["Up Next"].waitForExistence(timeout:4))
        tap("Done")
        tap("Minimize player")
        tap("Options")
        tap("Local playlists")
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout:5))
        tap("Done")
        tap("Options")
        tap("Classic interface")
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout:5))
        tap("Settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout:4))
        app.swipeUp()
        tap("Playback diagnostics")
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout:4))
        app.navigationBars["Diagnostics"].buttons.firstMatch.tap()
        tap("Done")
        tap("Library")
        tap("YouTube Music interface")
        XCTAssertTrue(app.buttons["Options"].waitForExistence(timeout:5))
    }
}
