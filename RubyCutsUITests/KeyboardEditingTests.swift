#if os(iOS)
    import XCTest

    /// Types into the editor with the on-screen keyboard and the key row, and checks where the text lands and what happens to the console.
    ///
    /// Skipped unless the runner's environment has `KEYBOARD_EDITING=1` (`mise run test:keyboard`), because it needs the on-screen keyboard. The simulator hides that one by default, and the mise task turns the hiding off.
    final class KeyboardEditingTests: XCTestCase {
        private var app: XCUIApplication!

        override func setUpWithError() throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["KEYBOARD_EDITING"] == "1",
                "Set TEST_RUNNER_KEYBOARD_EDITING=1 to run the keyboard editing tests.")
            continueAfterFailure = false
        }

        @MainActor
        func testKeysTypeAtTheCursor() throws {
            let source = openScript("Hello Shortcuts")
            source.tap()
            XCTAssertTrue(app.buttons["Pipe"].waitForExistence(timeout: 10))
            capture("Keyboard, no console")
            let original = try XCTUnwrap(source.value as? String)

            app.typeText("x")
            let cursor = try XCTUnwrap(source.value as? String).commonPrefix(with: original).count
            let head = String(original.prefix(cursor))
            let tail = String(original.dropFirst(cursor))
            XCTAssertFalse(tail.isEmpty, "The cursor is at the end, where a jump wouldn't show")

            app.buttons["Braces"].tap()
            app.buttons["Pipe"].tap()
            app.typeText("a")
            app.buttons["Pipe"].tap()
            app.typeText(" \"b\" -- c")
            XCTAssertEqual(source.value as? String, head + "x{|a| \"b\" -- c}" + tail)
        }

        /// Undo has to get past a tapped key, and redo has to bring it back.
        @MainActor
        func testKeysCanBeUndone() throws {
            let source = openScript("Hello Shortcuts")
            source.tap()
            XCTAssertTrue(app.buttons["Pipe"].waitForExistence(timeout: 10))
            let original = try XCTUnwrap(source.value as? String)
            // By symbol name, because the iPad keyboard has its own buttons labeled Undo and Redo. The row leaves these out there.
            let isPad = UIDevice.current.userInterfaceIdiom == .pad
            let undo = app.buttons[isPad ? "assistantUndo" : "arrow.uturn.backward"]
            let redo = app.buttons[isPad ? "assistantRedo" : "arrow.uturn.forward"]
            XCTAssertFalse(undo.isEnabled)
            if isPad {
                XCTAssertFalse(app.buttons["arrow.uturn.backward"].exists)
                XCTAssertFalse(app.buttons["keyboard.chevron.compact.down"].exists)
                XCTAssertFalse(app.buttons["Hide Keyboard"].exists)
            } else {
                XCTAssertFalse(redo.exists)
            }

            app.typeText("x")
            app.buttons["Pipe"].tap()
            app.buttons["Braces"].tap()
            let edited = try XCTUnwrap(source.value as? String)
            XCTAssertNotEqual(edited, original)

            for _ in 0..<5 where source.value as? String != original {
                undo.tap()
            }
            XCTAssertEqual(source.value as? String, original)
            capture("Redo available")
            XCTAssertFalse(undo.isEnabled)

            for _ in 0..<5 where source.value as? String != edited {
                redo.tap()
            }
            XCTAssertEqual(source.value as? String, edited)
            if !isPad {
                XCTAssertTrue(redo.waitForNonExistence(timeout: 5))
            }
        }

        /// Ruby can't read the curly quotes and long dashes the system substitutes. Taps the real keys, because `typeText` skips that substitution.
        @MainActor
        func testQuotesAndDashesStayPlain() throws {
            let source = openScript("Hello Shortcuts")
            source.tap()
            XCTAssertTrue(app.buttons["Double Quote"].waitForExistence(timeout: 10))
            let original = try XCTUnwrap(source.value as? String)

            app.buttons["Double Quote"].tap()
            app.buttons["Single Quote"].tap()
            app.keyboards.keys["more"].firstMatch.tap()
            for key in ["\"", "1", "\"", "-", "-", "1"] {
                app.keyboards.keys[key].tap()
            }
            capture("Quotes and dashes")

            let edited = try XCTUnwrap(source.value as? String)
            XCTAssertTrue(edited.contains("\"'\"1\"--1"), edited)
            for character in "“”‘’–—" {
                XCTAssertEqual(
                    edited.filter { $0 == character }.count,
                    original.filter { $0 == character }.count, "Typed \(character)")
            }
        }

        @MainActor
        func testConsoleCollapsesWhileTyping() throws {
            let source = openScript("Hello Shortcuts")
            app.buttons["Run"].tap()
            let output = app.staticTexts["Output"]
            XCTAssertTrue(output.waitForExistence(timeout: 30))
            let expandedHeight = source.frame.height

            source.tap()
            XCTAssertTrue(app.buttons["Hide Keyboard"].waitForExistence(timeout: 10))
            XCTAssertTrue(output.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Copy All"].isHittable)
            // Nothing may cover the console's header or the code above it.
            XCTAssertLessThanOrEqual(
                app.buttons["Copy All"].frame.maxY, app.buttons["Pipe"].frame.minY)
            XCTAssertLessThanOrEqual(
                app.buttons["Pipe"].frame.maxY, app.keyboards.firstMatch.frame.minY)
            capture("Keyboard and collapsed console")

            app.buttons["Hide Keyboard"].tap()
            XCTAssertTrue(output.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertEqual(source.frame.height, expandedHeight, accuracy: 1)

            source.tap()
            XCTAssertTrue(output.waitForNonExistence(timeout: 5))
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Console"))
                .firstMatch.tap()
            XCTAssertTrue(output.waitForExistence(timeout: 5))

            source.tap()
            XCTAssertTrue(output.waitForNonExistence(timeout: 5))
            app.buttons["Run"].tap()
            XCTAssertTrue(output.waitForExistence(timeout: 30))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }

        // MARK: - Steps

        /// Launches the app over a fresh fixture library, opens a script and returns its text view.
        @MainActor
        private func openScript(_ name: String) -> XCUIElement {
            app = XCUIApplication()
            app.launchArguments = ["-UIScreenshots"]
            app.launch()
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", "\(name), modified"))
                .firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            let source = app.textViews["Script Source"]
            XCTAssertTrue(source.waitForExistence(timeout: 10))
            expectation(
                for: NSPredicate(format: "value CONTAINS %@", "# \(name)"), evaluatedWith: source)
            waitForExpectations(timeout: 10)
            return source
        }

        @MainActor
        private func capture(_ name: String) {
            Thread.sleep(forTimeInterval: 1)
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
#endif
