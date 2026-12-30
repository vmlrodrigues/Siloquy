import XCTest

@MainActor
final class SetupTests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(large: Bool = false, ready: Bool = true, live: Bool = true, engine: String? = nil) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Only run this walkthrough in a simulator.")
        #endif
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "NO", "-backgroundUsed", "NO", "-SiloquyUITests"]
        if ready { app.launchArguments += ["-SyntheticSpeech"] }
        if let engine {
            app.launchArguments += ["-trialEngine", engine, "-speechLanguage", "hi-IN", "-nanoLanguage", "auto"]
        }
        if !live { app.launchArguments += ["-NoLiveActivities"] }
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.launch()
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func checkHomeMark() {
        let mark = app.images["homeMark"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 3))
        XCTAssertEqual(mark.label, "Siloquy")
        // Accessibility reports the tilted bars' bounds inside the 30 pt slot.
        XCTAssertTrue((26...30).contains(mark.frame.width))
        XCTAssertTrue((26...30).contains(mark.frame.height))
        XCTAssertFalse(app.navigationBars.staticTexts["Siloquy"].exists)
    }

    private func guide() {
        let later = app.buttons["Later"].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        capture("Welcome")
        later.tap()
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dictate in other apps'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 4))
        if !guide.isHittable { app.swipeUp() }
        guide.tap()
        XCTAssertTrue(app.buttons["Get shortcut"].waitForExistence(timeout: 4))
        capture("Action Button")
    }

    func testSetupWithLargerText() throws {
        try launch(large: true)
        guide()
        let explanation = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'saves to History without copying'")).firstMatch
        for _ in 0..<5 where !explanation.isHittable { app.swipeUp() }
        XCTAssertTrue(explanation.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Save only'")).firstMatch.exists)
        let manual = app.buttons["Build it manually instead"]
        for _ in 0..<5 where !manual.isHittable { app.swipeUp() }
        manual.tap()
        app.swipeUp()
        XCTAssertTrue(app.links["Open Shortcuts"].waitForExistence(timeout: 3) || app.buttons["Open Shortcuts"].exists)
        app.swipeUp()
        capture("Manual setup")
    }

    func testShortcutPreview() throws {
        try launch()
        guide()
        app.buttons["Get shortcut"].tap()
        let shortcuts = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Shortcuts'")).firstMatch
        guard shortcuts.waitForExistence(timeout: 6) else {
            capture("Share sheet")
            throw XCTSkip("This simulator does not offer Shortcuts in the share sheet.")
        }
        capture("Share sheet")
        shortcuts.tap()
        let target = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        _ = target.wait(for: .runningForeground, timeout: 5)
        let add = target.buttons["Add Shortcut"]
        let preview = add.waitForExistence(timeout: 4) || app.buttons["Add Shortcut"].exists
        capture("Shortcut preview")
        XCTAssertTrue(preview)
        // Leave the library unchanged and avoid a stale sheet on the next run.
        if target.buttons["Cancel"].exists { target.buttons["Cancel"].tap() }
    }
}

extension SetupTests {
    #if targetEnvironment(simulator)
    func testPrivacyAndLicencesAccessibleOffline() throws {
        try launch(large: true, ready: false)
        func reveal(_ name: String) {
            let button = app.buttons[name].firstMatch
            for _ in 0..<6 where !button.exists || !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, "Cannot reach \(name)")
            button.tap()
        }
        XCTAssertTrue(app.buttons["Allow microphone"].waitForExistence(timeout: 5))
        reveal("Privacy policy")
        XCTAssertTrue(app.staticTexts["Dictation runs on your iPhone"].waitForExistence(timeout: 4))
        capture("Privacy before microphone access")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Allow microphone"].waitForExistence(timeout: 3))
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech"]
        app.launch()
        app.buttons["Settings"].tap()
        reveal("Privacy policy")
        XCTAssertTrue(app.staticTexts["Dictation runs on your iPhone"].waitForExistence(timeout: 3))
        capture("Privacy policy")
        app.navigationBars.buttons.firstMatch.tap()
        reveal("Open-source licences")
        XCTAssertTrue(app.buttons["iPhone licence"].waitForExistence(timeout: 3))
        capture("Licences")
        for name in ["iPhone licence", "GNU GPL v3", "Apache License 2.0"] {
            reveal(name)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 4))
            XCTAssertFalse(app.staticTexts["Document unavailable"].exists)
            if name == "iPhone licence" {
                XCTAssertTrue(app.staticTexts["Open-source licence"].waitForExistence(timeout: 3))
                XCTAssertTrue(app.staticTexts["Official TestFlight builds"].exists)
            }
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testRecoveryCardKeepsCurrentLanguageAndClipboard() throws {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-trialDictationLanguage", "pt", "-PendingSpeechRecovery"]
        app.launch()
        let retry = app.buttons["Download and retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Discard audio"].exists)
        capture("Recovery card")
        retry.tap()
        XCTAssertTrue(app.staticTexts["Recovered example"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.images["copyConfirmed"].exists)
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(app.buttons["speechLanguage"].value as? String, "Portuguese")
        capture("Recovered")
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let discard = app.buttons["Discard audio"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture("Recovery card large")
        discard.tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Recovered example"].exists)
    }

    func testUnavailableChoiceAndMandarinSearch() throws {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-trialDictationLanguage", "ta-IN", "-MissingSpeechFiles",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let control = app.buttons["speechLanguage"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.tap()
        let tamil = app.buttons["language-ta-IN"]
        XCTAssertTrue(tamil.waitForExistence(timeout: 4))
        XCTAssertFalse(tamil.isSelected)
        XCTAssertTrue(tamil.label.contains("Download required"))
        capture("Missing speech files")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Mandarin")
        XCTAssertTrue(app.buttons["language-zh"].waitForExistence(timeout: 4))
        capture("Mandarin")
    }

    func testActionButtonGuideUsesChosenLanguage() throws {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-trialDictationLanguage", "hi-IN", "-LightPreview"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Fixed for the microphone and Action Button"].waitForExistence(timeout: 6))
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dictate in other apps'")).firstMatch
        button.tap()
        let instruction = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'a short sentence in Hindi'")).firstMatch
        XCTAssertTrue(instruction.waitForExistence(timeout: 5))
        app.swipeUp()
        capture("Hindi guide")
    }

    func testHomeLanguageOverride() throws {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-speechLanguage", "pt-PT", "-trialEngine", "TinyASR", "-nanoLanguage", "auto"]
        app.launch()
        let control = app.buttons["speechLanguage"]
        XCTAssertTrue(control.waitForExistence(timeout: 6))
        XCTAssertEqual(control.value as? String, "Auto-detect")
        XCTAssertTrue(app.staticTexts["14 languages · Includes the Action Button"].exists)
        XCTAssertFalse(app.segmentedControls.firstMatch.exists)
        capture("Auto")
        control.tap()
        XCTAssertTrue(app.buttons["language-auto"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Works with Auto-detect"].exists)
        XCTAssertTrue(app.staticTexts["Recognise any of 14 languages each time you dictate."].exists)
        capture("Nano languages")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("Deutsch")
        let german = app.buttons["language-de"]
        XCTAssertTrue(german.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["language-fr"].exists)
        capture("German search")
        german.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertEqual(control.value as? String, "German")
        app.buttons["record"].tap()
        XCTAssertTrue(app.buttons["Cancel recording"].waitForExistence(timeout: 3))
        XCTAssertFalse(control.isEnabled)
        app.buttons["record"].tap()
        XCTAssertTrue(app.images["copyConfirmed"].waitForExistence(timeout: 3))
        XCTAssertEqual(control.value as? String, "German")
        control.tap()
        XCTAssertTrue(german.waitForExistence(timeout: 3))
        XCTAssertTrue(german.isSelected)
        XCTAssertEqual(app.buttons.matching(identifier: "language-de").count, 1)
        capture("Recent languages")
        app.buttons["language-auto"].tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertEqual(control.value as? String, "Auto-detect")
        app.buttons["Settings"].tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Speech model"].exists)
        control.tap()
        XCTAssertTrue(german.waitForExistence(timeout: 3))
        german.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertEqual(control.value as? String, "German")
    }

    func testAppleRegionDownloadAndCancel() throws {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-trialEngine", "Apple Speech", "-speechLanguage", "pt-PT"]
        app.launch()
        let control = app.buttons["speechLanguage"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertEqual(control.value as? String, "Portuguese")
        XCTAssertTrue(app.staticTexts["Fixed for the microphone and Action Button"].exists)
        func find(_ search: String, _ code: String) -> XCUIElement {
            control.tap()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 3))
            field.tap()
            field.typeText(search)
            let button = app.buttons["language-" + code]
            XCTAssertTrue(button.waitForExistence(timeout: 4))
            return button
        }
        let portuguese = find("Portugal", "pt")
        XCTAssertFalse(app.buttons["language-pt-PT"].exists)
        portuguese.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        let hindi = find("Hindi", "hi-IN")
        XCTAssertTrue(app.staticTexts["Other languages"].exists)
        capture("Apple search")
        hindi.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Fixed for the microphone and Action Button"].exists)
        XCTAssertEqual(control.value as? String, "Hindi (India)")
        capture("Apple Home")
        find("Tamil", "ta-IN").tap()
        let confirm = app.alerts.buttons["Download and use"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        capture("Download")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["language-ta-IN"].waitForExistence(timeout: 3))
        app.buttons["language-ta-IN"].tap()
        confirm.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 4))
        XCTAssertEqual(control.value as? String, "Tamil (India)")
        control.tap()
        let auto = app.buttons["language-auto"]
        XCTAssertTrue(auto.waitForExistence(timeout: 3))
        XCTAssertFalse(auto.isSelected)
        XCTAssertTrue(app.buttons["language-ta-IN"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["language-ta-IN"].isSelected)
        XCTAssertFalse(app.buttons["language-ta-IN"].label.contains("Download required"))
        XCTAssertTrue(app.buttons["language-hi-IN"].exists)
        XCTAssertTrue(app.buttons["language-pt"].exists)
        capture("Mixed recents")
        app.buttons["language-ta-IN"].tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertFalse(confirm.exists)
        control.tap()
        XCTAssertTrue(auto.waitForExistence(timeout: 3))
        auto.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 3))
        XCTAssertEqual(control.value as? String, "Auto-detect")
        XCTAssertTrue(app.staticTexts["14 languages · Includes the Action Button"].exists)
    }
    #endif

    private func speechLaunch(silent: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "NO", "-SiloquyUITests", "-SyntheticSpeech", "-outputMode", "Original"]
        if silent { app.launchArguments += ["-SilentInput", "-LightPreview"] }
        app.launch()
    }

    func testPracticeAndHistory() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator only")
        #endif
        speechLaunch()
        let begin = app.buttons["Try dictation"]
        XCTAssertTrue(begin.waitForExistence(timeout: 5))
        begin.tap()
        let mic = app.buttons["practice"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        capture("Practice")
        mic.tap()
        XCTAssertTrue(app.buttons["Cancel recording"].firstMatch.waitForExistence(timeout: 2))
        mic.tap()
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 4))
        XCTAssertFalse(app.images["copyConfirmed"].exists)
        next.tap()
        app.buttons["Start using Siloquy"].tap()
        let history = app.buttons["History"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 4))
        checkHomeMark()
        capture("Ready")
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Microphone"].waitForExistence(timeout: 3) ||
                      app.buttons["Replay setup"].exists)
        let replay = app.buttons["Replay setup"]
        XCTAssertTrue(replay.waitForExistence(timeout: 3))
        capture("Settings")
        app.navigationBars.buttons.firstMatch.tap()
        history.tap()
        XCTAssertTrue(app.staticTexts["No dictations yet"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        let control = app.buttons["record"]
        let position = control.frame.midY
        control.tap()
        XCTAssertTrue(app.buttons["Cancel recording"].waitForExistence(timeout: 3))
        XCTAssertEqual(control.frame.midY, position, accuracy: 3)
        checkHomeMark()
        capture("Recording")
        app.buttons["record"].tap()
        XCTAssertTrue(app.staticTexts["Latest dictation"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.images["copyConfirmed"].waitForExistence(timeout: 3))
        capture("Result")
        history.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'merge request'")).firstMatch.waitForExistence(timeout: 3)
                      || app.buttons.matching(NSPredicate(format: "label CONTAINS 'merge request'")).firstMatch.exists)
    }

    func testCancelAndSilence() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator only")
        #endif
        speechLaunch(silent: true)
        app.buttons["Later"].tap()
        let mic = app.buttons["record"].firstMatch
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        app.buttons["Cancel recording"].tap()
        mic.tap()
        mic.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No speech detected'")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Latest dictation"].exists)
        XCTAssertFalse(app.images["copyConfirmed"].exists)
        capture("Light")
    }
}

extension SetupTests {
    func testLaterDoesNotOfferAnUnusableShortcut() throws {
        try launch(ready: false)
        app.buttons["Later"].tap()
        let resume = app.buttons["Continue setup"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dictate in other apps'")).firstMatch.exists)
        capture("Before readiness")
        app.buttons["Settings"].tap()
        let setup = app.buttons["Finish dictation setup"]
        XCTAssertTrue(setup.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Action Button"].exists)
        setup.tap()
        XCTAssertTrue(app.buttons["Later"].waitForExistence(timeout: 4))
    }

    func testLiveActivitiesRequiredBeforeImport() throws {
        try launch(live: false)
        app.buttons["Later"].tap()
        let guide = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dictate in other apps'")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 4))
        guide.tap()
        XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Get shortcut"].exists)
        capture("Live Activities")
    }

    func testLargestTextCanCopyResult() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator only")
        #endif
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let record = app.buttons["record"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        checkHomeMark()
        capture("Large Home mark")
        record.tap()
        XCTAssertTrue(app.buttons["Cancel recording"].waitForExistence(timeout: 3))
        record.tap()
        let copy = app.buttons["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 4))
        app.swipeUp()
        let title = app.staticTexts["Latest dictation"]
        XCTAssertGreaterThanOrEqual(copy.frame.minY, title.frame.maxY)
        XCTAssertTrue(copy.isHittable)
        capture("Largest text result")
    }
}

extension SetupTests {
    private func openTimings(large: Bool = false, severalGroups: Bool = false) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator only")
        #endif
        continueAfterFailure = false
        app.launchArguments = ["-hasSeenOnboarding", "YES", "-SiloquyUITests", "-SyntheticSpeech", "-SeedTimings"]
        if severalGroups { app.launchArguments.append("-SeveralGroups") }
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL", "-LightPreview"] }
        app.launch()
        app.buttons["Settings"].tap()
        let timings = app.buttons["Diagnostics"].firstMatch
        for _ in 0..<5 where !timings.exists || !timings.isHittable { app.swipeUp() }
        timings.tap()
        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 3))
    }

    func testDiagnostics() throws {
        try openTimings()
        XCTAssertTrue(app.staticTexts["420 ms"].waitForExistence(timeout: 3))
        capture("Diagnostics")
        app.segmentedControls.buttons["Copied"].tap()
        XCTAssertTrue(app.staticTexts["570 ms"].waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Model load'")).firstMatch.tap()
        app.buttons["Reused"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["780 ms"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["570 ms"].exists)
        capture("Reused")
        let latest = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'attempt-'")).firstMatch
        if !latest.isHittable { app.swipeUp() }
        latest.tap()
        XCTAssertTrue(app.navigationBars["Dictation details"].waitForExistence(timeout: 4))
        capture("Timing details")
        app.swipeUp()
        capture("Timing stages")
        app.navigationBars.buttons.firstMatch.tap()
        let clear = app.buttons["Clear diagnostics"]
        for _ in 0..<4 where !clear.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Share timings"].exists)
        clear.tap()
        app.buttons["Clear timings and events"].tap()
        XCTAssertTrue(app.staticTexts["No timings yet"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Share timings"].exists)
        capture("Diagnostics empty")
    }

    func testDiagnosticsLargeText() throws {
        try openTimings(large: true)
        XCTAssertTrue(app.staticTexts["420 ms"].waitForExistence(timeout: 3))
        capture("Diagnostics large")
        app.segmentedControls.buttons["Copied"].tap()
        XCTAssertTrue(app.staticTexts["570 ms"].waitForExistence(timeout: 3))
    }

    func testDiagnosticGroupsAndSharing() throws {
        try openTimings(severalGroups: true)
        app.buttons["comparisonGroup"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'en-GB'")).firstMatch.tap()
        app.segmentedControls.buttons["Refined"].tap()
        XCTAssertTrue(app.staticTexts["800 ms"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["420 ms"].exists)
        capture("Refinement")
        let share = app.buttons["Share timings"]
        for _ in 0..<5 where !share.exists || !share.isHittable { app.swipeUp() }
        share.tap()
        let sheet = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Save to Files' OR label CONTAINS[c] 'Siloquy timings' OR label CONTAINS[c] 'Siloquy-timings'")).firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 6))
        capture("Timing share sheet")
        // No destination is selected.
    }

    func testHistoryTimings() throws {
        try openHistoryTimings(engine: "Apple Speech")
        XCTAssertTrue(app.staticTexts["Finalise live speech"].exists)
        XCTAssertFalse(app.staticTexts["Wait for model"].exists)
    }

    #if targetEnvironment(simulator)
    func testNanoHistoryTimingsShowOverlappedLoad() throws {
        try openHistoryTimings(engine: "Cohere Nano")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Load model, 500 ms"].exists)
        capture("Nano model wait")
        XCTAssertTrue(app.staticTexts["Wait for model, None"].exists)
        XCTAssertTrue(app.staticTexts["Transcription, 200 ms"].exists)
        XCTAssertFalse(app.staticTexts["Finalise live speech"].exists)
    }
    #endif

    private func openHistoryTimings(engine: String) throws {
        try launch(engine: engine)
        app.buttons["Later"].tap()
        let mic = app.buttons["record"]
        mic.tap()
        XCTAssertTrue(app.buttons["Cancel recording"].waitForExistence(timeout: 3))
        mic.tap()
        XCTAssertTrue(app.staticTexts["Latest dictation"].waitForExistence(timeout: 4))
        app.buttons["History"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'merge request'")).firstMatch.tap()
        let link = app.buttons["historyTimings"]
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        capture("History timings")
        link.tap()
        XCTAssertTrue(app.navigationBars["Dictation details"].waitForExistence(timeout: 3))
    }
}
