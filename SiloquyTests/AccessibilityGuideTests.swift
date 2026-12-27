import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI
import Testing
@testable import Siloquy

/// Synthetic Settings windows and an in-memory drag only. Never open a pane
/// or request, reset or inspect the user's privacy permissions in these tests.
@MainActor
struct AccessibilityGuideTests {
    private let screen = CGRect(x: 0, y: 65, width: 1440, height: 806)
    private let window = CGRect(x: 320, y: 215, width: 800, height: 640)
    private let size = CGSize(width: 398, height: 109)
    private var anchor: AccessibilityGuide.SettingsWindow { .init(id: 37, frame: window) }

    private let missing = DictationAccess(pane: .protectionOverride, trusted: false, canPost: false)
    private let limited = DictationAccess(pane: .protectionOverride, trusted: true, canPost: false)
    private let granted = DictationAccess(pane: .protectionOverride, trusted: true, canPost: true)
    private let pending = DictationAccess(pane: .protectionOverride, trusted: true, canPost: false, allApps: true)

    @Test func lookupReadsAnExportedAXStringAndHandlesOlderSDKs() {
        #expect(DictationAccess.axConstant("kAXTrustedCheckOptionPrompt") ==
                (kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String))
        #expect(DictationAccess.axConstant("SiloquyNonexistentAXOption") == nil)
    }

    @Test func explicitOverrideAndKeystrokeReadinessAreIndependent() {
        for generic in [false, true] {
            for full in [false, true] {
                for keys in [false, true] {
                    let access = DictationAccess.read(pane: .protectionOverride, trust: { generic },
                                                      post: { keys }, allApps: { full })
                    #expect(access.approved == full)
                    #expect(access.allowed == (full && keys))
                    #expect(access.awaitingKeystrokes == (full && !keys))
                    #expect(access.limited == (generic && !full))
                    #expect(SetupProgress.access.showsNextButton(microphone: .authorized, access: access) == full)
                    #expect(!SetupProgress.access.showsNextButton(microphone: .denied, access: access))
                }
            }
        }
        #expect(SetupProgress.access.shouldContinueAfterGrant(from: limited.approved, to: pending.approved,
                                                            microphone: .authorized))
        #expect(!SetupProgress.access.shouldContinueAfterGrant(from: pending.approved, to: granted.approved,
                                                             microphone: .authorized))
        #expect(!permissions(.authorized, pending).offersManualCopy)
        #expect(!pending.needsOverrideChoice && pending.detail.contains("Copy"))
        #expect(!pending.detail.localizedCaseInsensitiveContains("reopen"))
        #expect(permissions(.authorized, pending).pasteDetail.contains("choose your language"))
        #expect(!AccessibilityGuide.openPane(for: pending, requestListing: {
            Issue.record("Unexpected listing request")
        }, using: { _ in Issue.record("Unexpected Settings launch"); return true }))
    }

    @Test func pendingPermissionNeverPreparesClipboardOrSignalsReady() async {
        var state = limited
        let binding = Binding(get: { state }, set: { state = $0 })
        let center = NotificationCenter()
        let token = center.addObserver(forName: .siloquyAccessibilityGranted, object: nil, queue: nil) { _ in
            Issue.record("Keyboard events are still unavailable")
        }
        defer { center.removeObserver(token) }
        AccessibilityGuide.update(binding, with: pending, center: center)
        #expect(state.approved)
        let result = await CursorPaster.withPasteAccess(state, denied: { _ in .commandNotPosted }) {
            Issue.record("Unexpected clipboard change")
            return .commandPosted
        }
        #expect(!result.didPostPasteCommand)
    }

    @Test func paneTracksRunningOSIncludingPatchUpdates() {
        func pane(_ major: Int, _ minor: Int, _ patch: Int = 0) -> DictationAccess.Pane {
            .forVersion(.init(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        #expect(pane(15, 7) == .accessibility)
        #expect(pane(26, 6) == .accessibility)
        #expect(pane(27, 0) == .deviceControl)
        #expect(pane(27, 2, 1) == .deviceControl)
        #expect(pane(27, 3) == .protectionOverride)
        #expect(pane(27, 3, 1) == .protectionOverride)
        #expect(pane(28, 0) == .protectionOverride)
    }

    @Test func previousSystemsKeepTheOriginalGrantCheckAndDragFlow() {
        for pane in [DictationAccess.Pane.accessibility, .deviceControl] {
            for trusted in [true, false] {
                let access = DictationAccess.read(pane: pane, trust: { trusted }, post: {
                    Issue.record("Unexpected event preflight before macOS 27.3")
                    return false
                }, allApps: {
                    Issue.record("Unexpected override check before macOS 27.3")
                    return true
                })
                #expect(access.allowed == trusted)
                #expect(!access.limited)
                #expect(access.manualSteps.contains(pane.title))
                #expect(pane.supportsDrag)
            }
        }
    }

    @Test func appControlAloneCannotEnableGlobalKeyboardActions() {
        for trusted in [false, true] {
            for canPost in [false, true] {
                let access = DictationAccess.read(pane: .protectionOverride, trust: { trusted }, post: { canPost })
                #expect(access.allowed == (trusted && canPost))
                #expect(access.limited == (trusted && !canPost))
            }
        }
        #expect(!missing.pane.supportsDrag)
        #expect(missing.manualSteps.contains("Choose App"))
        #expect(!missing.pane.instructions(for: "Siloquy").contains("Drag"))
        #expect(limited.detail.contains("Limited access"))
        #expect(limited.detail.contains("Copy"))
        #expect(!limited.manualSteps.contains("+"))
    }

    @Test func missingAndLimitedAccessOfferCopyBeforePreparingTheClipboard() async {
        var preparations = 0
        var offers = [String]()
        for access in [missing, limited, granted] {
            let result = await CursorPaster.withPasteAccess(access, denied: {
                offers.append($0)
                return .commandNotPosted
            }) {
                preparations += 1
                return .commandPosted
            }
            #expect(result.didPostPasteCommand == access.allowed)
            #expect(preparations == (access.allowed ? 1 : 0))
        }
        #expect(offers.count == 2)
        #expect(offers.last?.contains("Limited access") == true)
    }

    #if SILOQUY_REDESIGN
    @Test func freshSetupOffersRestartBeforeTheFirstRetryOnlyIfNeeded() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = DevShortcutHints(access: missing, defaults: defaults)
        hints.update(access: pending, listenerActive: false, suspended: true) {
            Issue.record("Setup owns the keyboard")
        }
        #expect(!hints.canRestart)
        #expect(hints.recovery == nil)

        defaults.set(true, forKey: SetupProgress.completionKey)
        hints.update(access: pending, listenerActive: false) { Issue.record("Stale retry") }
        let task = try #require(hints.recovery)
        #expect(hints.canRestart)
        #expect(!hints.needsPermissionReview)
        #expect(!hints.available)

        // The listener may need a second attempt after keystrokes become available.
        hints.update(access: granted, listenerActive: false) { Issue.record("Stale listener retry") }
        #expect(hints.canRestart)
        #expect(task.isCancelled)
        let listener = try #require(hints.recovery)
        hints.update(access: granted, listenerActive: true)
        await listener.value
        #expect(listener.isCancelled)
        #expect(!hints.canRestart)
        #expect(hints.available)
    }

    @Test func approvalCanSettleAfterLeavingSetupWithoutReopeningTheApp() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for result in [granted, limited, missing, pending] {
            let hints = DevShortcutHints(access: pending, defaults: defaults, delays: [.zero, .zero, .zero])
            var checks = 0
            hints.update(access: pending, listenerActive: false) {
                checks += 1
                let access = checks == 1 ? self.pending : result
                hints.update(access: access, listenerActive: access.allowed)
            }
            #expect(hints.problem == .keystrokes)
            #expect(hints.homeTitle == "Shortcuts unavailable.")
            #expect(hints.canRestart)
            await hints.recovery?.value
            #expect(checks == (result == pending ? 3 : 2))
            #expect(hints.canRestart == (result == pending))
            #expect(hints.available == result.allowed)
            #expect(hints.recovery == nil)
        }
    }

    @Test func activationDoesNotPostponeRecoveryOrRestartAfterALateGrant() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = DevShortcutHints(access: pending, defaults: defaults, delays: [.zero, .zero])
        var checks = 0
        for problem in [pending, granted] {
            hints.update(access: problem, listenerActive: false) {
                checks += 1
                hints.update(access: problem, listenerActive: false) { Issue.record("Nested retry") }
            }
            #expect(hints.problem == (problem.allowed ? .listener : .keystrokes))
            #expect(hints.canRestart)
            #expect(hints.homeTitle == "Shortcuts unavailable.")
            await hints.recovery?.value
            #expect(hints.canRestart)
            hints.update(access: problem, listenerActive: false) { Issue.record("Restarted the clock") }
            #expect(hints.canRestart)
            #expect(hints.recovery == nil)
        }
        #expect(checks == 4)
        hints.update(access: granted, listenerActive: true)
        #expect(hints.available)
        #expect(hints.problem == nil)
        #expect(!hints.canRestart)
        #expect(hints.homeTitle == "Ready to dictate.")
    }

    @Test func suspendingOrClearingARecordingShortcutCancelsListenerRecovery() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = DevShortcutHints(access: granted, defaults: defaults, delays: [.seconds(1)])
        for suspended in [true, false] {
            hints.update(access: granted, listenerActive: false) { Issue.record("Retried while suspended") }
            let task = try #require(hints.recovery)
            hints.update(access: granted, listenerActive: false, configured: suspended, suspended: suspended)
            await task.value
            #expect(task.isCancelled)
            #expect(!hints.canRestart)
            #expect(hints.problem == nil)
            #expect(hints.homeTitle == "Ready to dictate.")
        }
    }

    @Test func diagnosticsRespectTheOSAndDoNotInferPermissionFromAnotherListener() {
        for pane in [DictationAccess.Pane.deviceControl, .accessibility] {
            let older = DictationAccess(pane: pane, trusted: true, canPost: nil)
            let status = ShortcutDiagnostics(access: older, listenerActive: false, preflight: { false })
            #expect(status.allApps == "Not applicable")
            #expect(!status.canPost)
            #expect(!status.listenerActive)
            #expect(older.allowed)
        }
        for value in [missing, limited, pending, granted] {
            let status = ShortcutDiagnostics(access: value, listenerActive: false) {
                Issue.record("Use the preflight that determined readiness")
                return true
            }
            #expect(status.canPost == value.canPost)
            #expect(status.allApps == (value == pending ? "Yes" : "Unknown"))
        }
    }

    @Test func menuBarDistinguishesRevocationFromChoosingManualCopy() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = DevShortcutHints(access: missing, defaults: defaults)
        #expect(!hints.needsAccessReview)
        defaults.set(true, forKey: SetupProgress.completionKey)
        defaults.set(["microphone", "language.pt"], forKey: "setup.deferred")
        hints.update(access: granted, listenerActive: true)
        #expect(!hints.needsAccessReview)
        hints.update(access: limited, listenerActive: true)
        #expect(hints.needsAccessReview)
        #expect(SetupProgress.isComplete(in: defaults))
        let login = DevShortcutHints(access: missing, defaults: defaults)
        #expect(login.needsAccessReview)
        #expect(login.homeTitle == "Shortcuts unavailable.")
        login.keepManualCopy()
        #expect(!login.needsAccessReview)
        #expect(login.homeTitle == "Ready to dictate.")
        let relaunched = DevShortcutHints(access: limited, defaults: defaults)
        #expect(!relaunched.needsAccessReview)
        relaunched.update(access: granted, listenerActive: true)
        #expect(Set(defaults.stringArray(forKey: "setup.deferred") ?? []) == ["microphone", "language.pt"])
        relaunched.update(access: missing, listenerActive: false)
        #expect(relaunched.needsAccessReview)
        defaults.set(SetupProgress.access.rawValue, forKey: SetupProgress.stepKey)
        relaunched.update(access: missing, listenerActive: false)
        #expect(!relaunched.needsAccessReview)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        relaunched.update(access: .init(pane: .deviceControl, trusted: false, canPost: nil), listenerActive: false)
        #expect(!relaunched.needsAccessReview)
        #expect(relaunched.needsPermissionReview)
        #expect(relaunched.homeTitle == "Shortcuts unavailable.")
        #expect(!relaunched.canRestart)
        SetupProgress.Readiness.setManualCopy(true, in: defaults)
        relaunched.update(access: relaunched.access, listenerActive: false)
        #expect(relaunched.homeTitle == "Ready to dictate.")
    }

    @Test func shortcutHintsRequireBothPermissionAndAnActiveListener() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hints = DevShortcutHints(access: missing, defaults: defaults)
        let configured = hints.label(for: .toggleEnhancement)
        for access in [missing, limited, pending, granted] {
            for active in [false, true] {
                hints.update(access: access, listenerActive: active)
                if access.approved { #expect(!hints.needsAccessReview) }
                let usable = access == granted && active
                #expect(hints.available == usable)
                #expect(hints.canRestart == (access.approved && !usable))
                #expect(hints.label(for: .toggleEnhancement) == configured)
                #expect(hints.availableLabel(for: .toggleEnhancement) == (usable ? configured : nil))
                if !usable {
                    #expect(hints.availableLabel(for: .writingPrompt(PredefinedPrompts.defaultPromptId)) == nil)
                }
            }
        }
    }

    @Test func manualCopySurvivesRelaunchAndRevokingTheOverrideDoesNotRestartSetup() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func readiness(_ access: DictationAccess) -> SetupProgress.Readiness {
            .init(microphone: .authorized, accessibility: access.allowed, languageReady: true, pane: access.pane)
        }
        defaults.set(SetupProgress.language.rawValue, forKey: SetupProgress.stepKey)
        readiness(limited).prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        readiness(limited).recordAccessChoice(in: defaults)
        defaults.set(SetupProgress.language.rawValue, forKey: SetupProgress.stepKey)
        readiness(limited).prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .language)
        defaults.set(true, forKey: SetupProgress.completionKey)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        readiness(limited).prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
        #expect(!DevShortcutHints(access: limited, defaults: defaults).needsAccessReview)
        readiness(granted).prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
        for access in [limited, missing] {
            readiness(access).prepareForLaunch(in: defaults)
            #expect(SetupProgress.isComplete(in: defaults))
        }
    }

    @Test func optionalOverrideDoesNotHideMissingSpeechOrMicrophone() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SetupProgress.completionKey)
        let speech = SetupProgress.Readiness(microphone: .authorized, accessibility: false,
                                            languageReady: false, pane: .protectionOverride)
        speech.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .language)
        #expect(!speech.requiresAccess(in: defaults, at: .language))
        let microphone = SetupProgress.Readiness(microphone: .denied, accessibility: false,
                                                languageReady: true, pane: .protectionOverride)
        microphone.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
    }
    #endif

    @Test func onlyMissingOrLimitedOverrideShowsTheChoice() {
        #expect(missing.needsOverrideChoice && limited.needsOverrideChoice)
        #expect(!granted.needsOverrideChoice)
        for pane in [DictationAccess.Pane.accessibility, .deviceControl] {
            #expect(!DictationAccess(pane: pane, trusted: false, canPost: nil).needsOverrideChoice)
        }
        let guidance = permissions(.authorized, granted, requested: true).readyGuidance
        #expect(guidance?.contains("TextEdit") == true)
        #expect(guidance?.contains("Choose App") == false)
    }

    @Test func appPathRequiresAnExplicitCopyAndSurvivesPanelDismissal() {
        let guide = AccessibilityGuide()
        let url = URL(fileURLWithPath: "/Users/Test/.dist/Renamed Siloquy Dev.app", isDirectory: true)
        var writes = [String]()
        #expect(guide.picker.message == nil)
        guide.picker.copyPath(url) { writes.append($0); return true }
        guide.hideGuide()
        #expect(writes == [url.path])
        #expect(guide.picker.message?.contains("⇧⌘G") == true)
        #expect(guide.picker.message?.contains("Return") == true)
        guide.picker.copyPath(url) { _ in false }
        #expect(guide.picker.message?.contains("failed") == true)
        #expect(guide.picker.message?.contains("⇧⌘G") == false)
        guide.picker.copyPath(URL(fileURLWithPath: "/tmp/file.txt")) { writes.append($0); return true }
        #expect(writes == [url.path])
    }

    @Test func pathTipsExpireWhenTheClipboardChangesOrTheGuideReopens() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let picker = AppPickerHelp(changeCount: { board.changeCount })
        let url = URL(fileURLWithPath: "/Applications/Siloquy.app")
        picker.copyPath(url) { board.setString($0, forType: .string) }
        picker.refresh()
        #expect(picker.message?.contains("⇧⌘G") == true)
        board.clearContents()
        _ = board.setString("Unrelated", forType: .string)
        picker.refresh()
        #expect(picker.message == nil)
        #expect(board.string(forType: .string) == "Unrelated")

        let guide = AccessibilityGuide()
        guide.preview()
        guide.picker.copyPath(url) { _ in true }
        guide.prepareHandoff()
        #expect(guide.picker.message?.contains("⇧⌘G") == true)
        guide.prepareHandoff()
        #expect(guide.picker.message == nil)
        guide.picker.copyPath(url) { _ in true }
        guide.dismiss()
        #expect(guide.picker.message == nil)
        guide.picker.copyPath(url) { _ in false }
        guide.preview()
        #expect(guide.picker.message == nil)
    }

    @Test func walkthroughComesBeforeTheFirstSuccessfulSettingsHandoff() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let guide = AccessibilityGuide(defaults: defaults)
        for pane in [DictationAccess.Pane.deviceControl, .accessibility] {
            #expect(!guide.needsWalkthrough(for: .init(pane: pane, trusted: false, canPost: nil)))
        }
        #expect(!guide.needsWalkthrough(for: granted))
        for access in [missing, limited] {
            #expect(guide.needsWalkthrough(for: access))
            guide.begin(.constant(access))
            #expect(guide.showingSteps && !guide.requested)
            guide.recordHandoff(opened: false)
            #expect(guide.settingsUnavailable && !guide.showingSteps)
            guide.dismiss()
            #expect(!guide.previewed)
        }
        guide.preview()
        guide.picker.copyPath(URL(fileURLWithPath: "/Applications/Siloquy.app")) { _ in true }
        guide.prepareHandoff()
        guide.recordHandoff(opened: true)
        guide.walkthroughClosed()
        #expect(!guide.settingsUnavailable)
        #expect(guide.picker.message?.contains("⇧⌘G") == true)
        #expect(!guide.showingSteps && guide.requested)
        let reopened = AccessibilityGuide(defaults: defaults)
        #expect(!reopened.needsWalkthrough(for: missing))
        reopened.preview()
        #expect(reopened.showingSteps && !reopened.requested)
        reopened.prepareHandoff()
        reopened.recordHandoff(opened: true)
        #expect(!reopened.showingSteps && reopened.requested)
        #expect(limited.manualSteps.contains("Info"))
        #expect(limited.manualSteps.contains("Done"))
        #expect(!limited.manualSteps.contains("Choose App…"))
    }

    @Test func rereadingStepsPreservesTheRequestAndRetryState() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let guide = AccessibilityGuide(defaults: defaults)
        for opened in [false, true] {
            guide.preview()
            guide.prepareHandoff()
            guide.recordHandoff(opened: opened, pane: .protectionOverride)
            guide.walkthroughClosed()
            guide.preview()
            #expect(guide.showingSteps && guide.requested)
            guide.showingSteps = false
            guide.walkthroughClosed()
            #expect(guide.requested && !guide.needsWalkthrough(for: missing))
            #expect(guide.settingsUnavailable == !opened)
            var calls = [String]()
            var page = permissions(.authorized, missing, requested: guide.requested) { calls.append($0) }
            page.settingsUnavailable = guide.settingsUnavailable
            #expect(try pressReturn(in: page))
            #expect(calls == [opened ? "check" : "settings"])
            if !opened {
                guide.prepareHandoff()
                guide.recordHandoff(opened: true, pane: .protectionOverride)
                #expect(guide.previewed && !guide.settingsUnavailable)
            }
            guide.dismiss()
            #expect(!guide.requested)
        }
    }

    @Test func overrideBarFitsBelowTheListWithOnlyALittleClearance() throws {
        let frame = CGRect(x: 320, y: 148, width: 800, height: 640)
        let bar = CGSize(width: 538, height: 56)
        let target = try #require(AccessibilityGuide.placement(for: frame, screens: [screen], size: bar,
                                                              alignWithList: true))
        #expect(target.maxY == frame.minY - 10)
        #expect(target.maxX == frame.maxX)
        #expect(screen.contains(target))
        #expect(!frame.intersects(target))
        #expect(AccessibilityGuide.placement(for: screen, screens: [screen], size: bar, alignWithList: true) == nil)
    }

    @Test func continuingWithoutAutomaticPasteRequiresAnExplicitChoice() {
        for pane in [DictationAccess.Pane.accessibility, .deviceControl, .protectionOverride] {
            for trusted in [false, true] {
                for post in [false, true] {
                    let access = DictationAccess.read(pane: pane, trust: { trusted }, post: { post })
                    for mic in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
                        let next = SetupProgress.access.showsNextButton(microphone: mic, access: access)
                        #expect(next == (mic == .authorized && access.allowed))
                        #expect(SetupProgress.welcome.showsNextButton(microphone: mic, access: access))
                        #expect(SetupProgress.language.showsNextButton(microphone: mic, access: access))
                    }
                }
            }
        }
    }

    private func permissions(_ microphone: AVAuthorizationStatus, _ access: DictationAccess,
                             requested: Bool = false, inputName: String? = "Test microphone",
                             record: @escaping (String) -> Void = { _ in }) -> SetupPermissionList {
        SetupPermissionList(microphone: microphone, access: access, shortcutName: "Right Command",
                            inputName: inputName, requested: requested,
                            previewFirst: access.needsOverrideChoice && !requested,
                            requestMicrophone: { record("mic") }, showSteps: { record("preview") },
                            beginSetup: { record("settings") }, continueManually: { record("manual") },
                            checkAgain: { record("check") })
    }

    // Deliver key equivalents only to the offscreen view. No global events,
    // open windows, real permission requests or System Settings interactions.
    private func pressReturn<V: View>(in view: V) throws -> Bool {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 792, height: 580),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: "\r", charactersIgnoringModifiers: "\r",
                                               isARepeat: false, keyCode: 36))
        return window.performKeyEquivalent(with: key)
    }

    @Test func microphoneComesFirstThenPasteThenRecheck() throws {
        let older = [DictationAccess.Pane.accessibility, .deviceControl].map {
            DictationAccess(pane: $0, trusted: false, canPost: nil)
        }
        for mic in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
            for access in older + [missing, limited] {
                var calls = [String]()
                let page = permissions(mic, access) { calls.append($0) }
                let pasteAction = access.needsOverrideChoice ? "preview" : "settings"
                let advanced = try pressReturn(in: page)
                #expect(advanced == (mic != .restricted))
                #expect(calls == (mic == .restricted ? [] : [mic == .authorized ? pasteAction : "mic"]))
                #expect(page.readyGuidance == nil)
                calls.removeAll()
                let pending = permissions(mic, access, requested: true) { calls.append($0) }
                let checked = try pressReturn(in: pending)
                #expect(checked == (mic != .restricted))
                #expect(calls == (mic == .restricted ? [] : [mic == .authorized ? "check" : "mic"]))
            }
        }
    }

    @Test func missingInputIsDistinctFromMissingPermission() throws {
        for name in [nil, "", "   "] as [String?] {
            let page = permissions(.authorized, granted, inputName: name)
            #expect(page.missingInput && page.readyGuidance == nil)
            #expect(page.microphoneDetail.contains("Sound → Input"))
            #expect(permissions(.authorized, missing, inputName: name).offersManualCopy)
            #expect(!permissions(.denied, missing, inputName: name).missingInput)
        }
    }

    @Test func failedSettingsLaunchAndLimitedAccessPrioritiseRecovery() throws {
        for access in [missing, limited, .init(pane: .deviceControl, trusted: false, canPost: nil)] {
            var calls = [String]()
            var page = permissions(.authorized, access, requested: true) { calls.append($0) }
            page.settingsUnavailable = true
            #expect(page.pasteDetail.contains("Couldn’t open Settings"))
            #expect(try pressReturn(in: page))
            page.checkAgain()
            page.checkedAgain = true
            #expect(page.pasteDetail.contains(access.limited ? "still blocked" : "still unconfirmed"))
            #expect(page.pasteDetail.contains(access.pane.title))
            #expect(page.offersManualCopy)
            #expect(calls == ["settings", "check"])
            #expect(!page.canContinuePending)
        }
    }

    @Test func unsuccessfulOverrideCheckNeverMakesContinuingTheDefault() throws {
        for access in [missing, limited, DictationAccess(pane: .protectionOverride, trusted: true,
                                                       canPost: false, allApps: false)] {
            var calls = [String]()
            var page = permissions(.authorized, access, requested: true) { calls.append($0) }
            #expect(!page.canContinuePending)
            page.checkedAgain = true
            page.continuePending = { calls.append("language") }
            #expect(page.canContinuePending && page.offersManualCopy)
            #expect(page.pasteDetail.contains("keep checking"))
            #expect(page.reopenTitle == (access.limited ? "Review access in Settings" : "Reopen Settings with guide"))
            #expect(!access.allowed)
            #expect(try pressReturn(in: page))
            #expect(try pressReturn(in: page))
            #expect(calls == ["check", "check"])
            page.continuePending()
            #expect(calls == ["check", "check", "language"])
            let view = NSHostingView(rootView: page.frame(width: 792).fixedSize(horizontal: false, vertical: true))
            #expect(view.fittingSize.height <= 410)
            var denied = permissions(.denied, access, requested: true)
            denied.checkedAgain = true
            #expect(!denied.canContinuePending)
        }
    }

    @Test func continuingWhileWaitingDoesNotChooseManualCopyOrGrantAccess() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func readiness(_ access: DictationAccess, mic: AVAuthorizationStatus = .authorized) -> SetupProgress.Readiness {
            .init(microphone: mic, accessibility: access.approved, languageReady: true, pane: access.pane)
        }
        let waiting = readiness(limited)
        #expect(!readiness(missing, mic: .denied).continuePendingOverride(in: defaults))
        #expect(!readiness(.init(pane: .deviceControl, trusted: false, canPost: nil))
            .continuePendingOverride(in: defaults))
        #expect(waiting.continuePendingOverride(in: defaults))
        for step in [SetupProgress.language, .practice] {
            defaults.set(step.rawValue, forKey: SetupProgress.stepKey)
            waiting.prepareForLaunch(in: defaults)
            #expect(SetupProgress.initialStep(defaults: defaults) == step)
            #expect(readiness(missing, mic: .denied).requiresAccess(in: defaults, at: step))
        }
        waiting.rememberDeferrals(in: defaults)
        #expect(!SetupProgress.Readiness.choseManualCopy(in: defaults))
        #expect(!waiting.accessibility)
        #expect(SetupProgress.Readiness.checkingOverride(in: defaults))
        #expect(!readiness(pending).requiresAccess(in: defaults, at: .practice))
        #expect(!SetupProgress.Readiness.checkingOverride(in: defaults))
        #expect(waiting.requiresAccess(in: defaults, at: .language))
        #expect(waiting.continuePendingOverride(in: defaults))
        waiting.recordAccessChoice(in: defaults)
        #expect(SetupProgress.Readiness.choseManualCopy(in: defaults))
        #expect(!SetupProgress.Readiness.checkingOverride(in: defaults))
    }

    @Test func onlyNewGrantsOnThePermissionsPageAdvanceToLanguage() {
        for step in SetupProgress.allCases {
            for mic in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
                for previous in [missing, limited, granted] {
                    for current in [missing, limited, granted] {
                        let shouldAdvance = step.shouldContinueAfterGrant(
                            from: previous.allowed, to: current.allowed, microphone: mic)
                        #expect(shouldAdvance == (step == .access && mic == .authorized &&
                                                  previous != granted && current == granted))
                    }
                }
            }
        }
    }

    @Test func returnOpensSettingsFromEitherWalkthrough() throws {
        for restricted in [false, true] {
            var opens = 0
            let picker = AppPickerHelp()
            let steps = OverrideSteps(limited: restricted, picker: picker) { opens += 1 }
            let handled = try pressReturn(in: steps)
            #expect(handled)
            #expect(opens == 1)
            #expect(picker.message == nil)
        }
    }

    @Test func overrideInstructionsDistinguishTheTwoChoices() {
        #expect(OverrideSteps.fullAccessTitle.contains("Click Override System Protections"))
        #expect(OverrideSteps.appChoice.contains("recommend full access"))
        #expect(OverrideSteps.appChoice.contains("Choose Apps"))
        #expect(OverrideSteps.appChoice.contains("automatic paste off"))
        #expect(OverrideSteps.warning.contains("control your Mac"))
        #expect(OverrideSteps.purpose.contains("keyboard shortcuts"))
        #expect(OverrideSteps.purpose.contains("⌘V"))
        #expect(OverrideSteps.purpose.contains("doesn’t log"))
        #expect(OverrideSteps.finalStep.contains("OK"))
        #expect(OverrideSteps.finalStep.contains("Allow System & App Protection Override"))
        #expect(missing.pane.instructions(for: "Siloquy").contains("Override System Protections"))
        #expect(limited.manualSteps.contains("Override System Protections"))
    }

    @Test func firstRunNamesThePermissionBeforeOpeningSettings() {
        let initial = permissions(.notDetermined, missing)
        #expect(initial.microphoneDetail.contains("microphone access"))
        for mic in [AVAuthorizationStatus.notDetermined, .authorized] {
            let page = permissions(mic, missing)
            #expect(page.pasteRequirement?.contains("full access") == true)
            #expect(page.pasteRequirement?.contains(missing.pane.title) == true)
            #expect(page.pasteDetail.contains("Right Command"))
            for pane in [DictationAccess.Pane.accessibility, .deviceControl] {
                let older = DictationAccess(pane: pane, trusted: false, canPost: nil)
                let requirement = permissions(mic, older).pasteRequirement
                #expect(requirement?.contains(pane.title) == true)
                #expect(requirement?.contains("full access") == false)
            }
        }
        #expect(permissions(.authorized, granted).pasteRequirement == nil)
        #expect(permissions(.authorized, limited).pasteDetail.contains("Override System Protections"))
        #expect(permissions(.authorized, missing, requested: true).pasteDetail.contains("Override System Protections"))
        #expect(permissions(.authorized, missing, requested: true).pasteRequirement == nil)
    }

    @Test func welcomeConnectsTheConfiguredKeyToAutomaticPaste() {
        for key in ["Right Command", "Right Option", "⇧⌘D"] {
            let caption = SetupProgress.welcomeShortcut(key)
            #expect(caption.contains(key))
            #expect(caption.contains("automatic paste"))
        }
        #expect(SetupProgress.welcomeShortcut(nil).contains("Settings"))
    }

    @Test func permissionsAndInstructionsFitTheSmallestSetupWindow() {
        for access in [missing, limited, granted,
                       DictationAccess(pane: .deviceControl, trusted: false, canPost: nil),
                       DictationAccess(pane: .accessibility, trusted: false, canPost: nil)] {
            let picker = AppPickerHelp()
            for requested in [false, true] {
                if requested { picker.copyPath(Bundle.main.bundleURL) { _ in true } }
                for mic in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
                    let choice = NSHostingView(rootView: SetupPermissionList(
                        microphone: mic, access: access, shortcutName: requested ? "Right Command" : "Right Option",
                        inputName: String(repeating: "USB External Audio Device ", count: 5), requested: requested,
                        previewFirst: access.needsOverrideChoice && !requested,
                        requestMicrophone: { Issue.record("Unexpected microphone request") },
                        showSteps: { Issue.record("Unexpected preview") },
                        beginSetup: { Issue.record("Unexpected request") },
                        continueManually: { Issue.record("Unexpected opt-out") }
                    ).frame(width: 792).fixedSize(horizontal: false, vertical: true))
                    #expect(choice.fittingSize.height <= 410, "\(access.pane), mic \(mic.rawValue), requested \(requested)")
                }
            }
            picker.reset()
            guard access.needsOverrideChoice else { continue }
            for copied in [false, true] {
                if copied { picker.copyPath(Bundle.main.bundleURL) { _ in true } }
                let steps = NSHostingView(rootView: OverrideSteps(limited: access.limited, picker: picker,
                                                                  openSettings: { Issue.record("Unexpected request") }))
                #expect(steps.fittingSize.width <= 792)
                #expect(steps.fittingSize.height <= 580)
            }
        }
    }

    @Test func onlyAnExplicitNewOverrideRequestRegistersForThePlusMenu() {
        for access in [missing, limited, granted,
                       DictationAccess(pane: .accessibility, trusted: false, canPost: nil),
                       DictationAccess(pane: .deviceControl, trusted: false, canPost: nil)] {
            var calls = [String]()
            let opened = AccessibilityGuide.openPane(for: access, requestListing: { calls.append("list") }) { _ in
                calls.append("open")
                return true
            }
            #expect(opened == !access.allowed)
            if access == missing { #expect(calls == ["list", "open"]) }
            else if access.allowed { #expect(calls.isEmpty) }
            else { #expect(calls == ["open"]) }
        }
    }

    @Test func firstClickTargetsAccessibilityWithLegacyFallback() {
        var opened = [String]()
        let success = AccessibilityGuide.openPane(for: missing, requestListing: {}) {
            opened.append($0.absoluteString)
            return true
        }
        #expect(success)
        #expect(opened == ["x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"])

        opened.removeAll()
        let fallback = AccessibilityGuide.openPane(for: missing, requestListing: {}) {
            opened.append($0.absoluteString)
            return opened.count == 2
        }
        #expect(fallback)
        #expect(opened.count == 2)
        #expect(opened.last == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        let failed = AccessibilityGuide.openPane(for: missing, requestListing: {}) { _ in false }
        #expect(!failed)
    }

    @Test func privacyButtonsTryTheModernPaneBeforeTheLegacyPane() {
        let guide = AccessibilityGuide()
        for (pane, key) in [(AccessibilityGuide.PrivacyPane.microphone, "Microphone"),
                            (.inputMonitoring, "ListenEvent")] {
            let urls = [
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_\(key)",
                "x-apple.systempreferences:com.apple.preference.security?Privacy_\(key)"
            ]
            for success in 1...2 {
                var attempts = [String]()
                guide.openSettings(pane) {
                    attempts.append($0.absoluteString)
                    return attempts.count == success
                }
                #expect(attempts == Array(urls.prefix(success)))
                #expect(guide.unavailablePane == nil)
            }
        }
    }

    @Test func failedPrivacyLinksExplainTheRightPaneWithoutChangingPasteSetup() {
        let guide = AccessibilityGuide()
        for (pane, title) in [(AccessibilityGuide.PrivacyPane.microphone, "Microphone"),
                              (.inputMonitoring, "Input Monitoring")] {
            var attempts = 0
            guide.openSettings(pane) { _ in attempts += 1; return false }
            #expect(attempts == 2)
            #expect(guide.unavailablePane == pane)
            let guidance = guide.unavailablePane?.instructions ?? ""
            #expect(guidance.contains("System Settings → Privacy & Security → \(title)"))
            #expect(guidance.contains(AppContainer.displayName))
            #expect(!guide.settingsUnavailable)
            #expect(!guide.requested)
            guide.openSettings(pane) { _ in true }
            #expect(guide.unavailablePane == nil)
        }
    }

    @Test func onlyTheVisibleSettingsWindowCanAnchorTheGuide() {
        func entry(_ pid: Int, layer: Int = 0, alpha: Double = 1, _ rect: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: 37),
             kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let other = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let settings = CGRect(x: -1260, y: -250, width: 800, height: 660)
        let unrelated = [entry(99, other), entry(35, layer: 8, other), entry(35, alpha: 0, other),
                         entry(35, CGRect(x: 30, y: 10, width: 150, height: 50))]
        #expect(AccessibilityGuide.settingsWindow(in: unrelated, pid: 35, primaryTop: 900) == nil)
        let windows = unrelated + [entry(35, CGRect(x: 0, y: 0, width: 440, height: 300)), entry(35, settings)]
        let result = AccessibilityGuide.settingsWindow(in: windows, pid: 35, primaryTop: 900)
        #expect(result?.frame == CGRect(x: -1260, y: 490, width: 800, height: 660))
        #expect(result?.id == 37)
        #expect(AccessibilityGuide.settingsWindow(in: windows, pid: 35, primaryTop: 900,
                                                   requireSingleWindow: true) == nil)
        #expect(AccessibilityGuide.settingsWindow(in: unrelated + [entry(35, settings)], pid: 35,
                                                   primaryTop: 900, requireSingleWindow: true) == result)
    }

    @Test func guideFollowsSettingsAcrossDisplaysAndAvoidsDock() throws {
        let left = CGRect(x: -1512, y: -450, width: 1512, height: 960)
        for frame in [window, window.offsetBy(dx: -1500, dy: -430)] {
            let panel = try #require(AccessibilityGuide.placement(for: frame, screens: [screen, left], size: size))
            #expect(panel.maxY == frame.minY - 10)
            #expect(panel.midX == frame.midX)
            #expect((frame.minX < 0 ? left : screen).contains(panel))
        }
        let low = window.offsetBy(dx: 0, dy: -135)
        let above = try #require(AccessibilityGuide.placement(for: low, screens: [screen], size: size))
        #expect(above.minY > low.maxY)
        #expect(screen.contains(above))
        #expect(AccessibilityGuide.placement(for: screen, screens: [screen], size: size) == nil)
        #expect(AccessibilityGuide.placement(for: left, screens: [screen], size: size) == nil)
        #expect(AccessibilityGuide.placement(for: window, screens: [], size: size) == nil)
    }

    @Test func scrollingTheOverrideListKeepsTheGuideUntilAClickOrGrant() {
        let events = AccessibilityGuide.dismissalEvents
        #expect(!events.contains(.scrollWheel))
        #expect(events.contains([.leftMouseDown, .rightMouseDown, .otherMouseDown]))
        var session = AccessibilityGuide.Session()
        #expect(session.update(elapsed: .zero, granted: false, window: anchor) == .show(window))
        if events.contains(.scrollWheel) { session.end() }
        #expect(session.update(elapsed: .seconds(15), granted: false, window: anchor) == .show(window))
        #expect(session.update(elapsed: .seconds(16), granted: true, window: anchor) == .granted)
    }

    @Test func changingAppsNeverBringsTheGuideBackOverAnotherPermission() {
        var session = AccessibilityGuide.Session()
        #expect(session.update(elapsed: .zero, granted: false, window: nil) == .wait)
        #expect(session.update(elapsed: .seconds(2), granted: false, window: anchor) == .show(window))
        #expect(session.update(elapsed: .seconds(3), granted: false, window: nil) == .hide)
        #expect(session.update(elapsed: .seconds(4), granted: false, window: anchor) == .wait)
        #expect(session.update(elapsed: .seconds(12), granted: true, window: nil) == .granted)
    }

    @Test func changingWindowOrNavigatingWithinSettingsEndsTheHandoff() {
        let moved = AccessibilityGuide.SettingsWindow(id: anchor.id, frame: window.offsetBy(dx: 120, dy: 30))
        let other = AccessibilityGuide.SettingsWindow(id: 38, frame: window)
        for (target, navigated) in [(other, false), (moved, true)] {
            var session = AccessibilityGuide.Session()
            #expect(session.update(elapsed: .zero, granted: false, window: anchor) == .show(window))
            #expect(session.update(elapsed: .seconds(1), granted: false, window: moved) == .show(moved.frame))
            #expect(session.update(elapsed: .seconds(2), granted: false, window: target, navigated: navigated) == .hide)
            #expect(!session.isPresenting)
            #expect(session.update(elapsed: .seconds(3), granted: false, window: anchor) == .wait)
        }
    }

    @Test func dismissingThePanelStillDetectsADelayedGrant() {
        var session = AccessibilityGuide.Session()
        session.end() // Click in Settings, dismiss button or a different permission in Siloquy.
        #expect(session.update(elapsed: .seconds(1), granted: false, window: anchor) == .wait)
        #expect(session.update(elapsed: .seconds(40), granted: true, window: nil) == .granted)
    }

    @Test func slowLaunchAndTimeoutCannotLeaveAnOrphanGuide() {
        var session = AccessibilityGuide.Session()
        #expect(session.update(elapsed: .seconds(10), granted: false, window: nil) == .hide)
        #expect(session.update(elapsed: .seconds(11), granted: false, window: anchor) == .wait)
        #expect(session.update(elapsed: .seconds(120), granted: false, window: anchor) == .stop)
        var visible = AccessibilityGuide.Session()
        _ = visible.update(elapsed: .zero, granted: false, window: anchor)
        #expect(visible.update(elapsed: .seconds(120), granted: false, window: anchor) == .stop)
    }

    @Test(arguments: [DictationAccess.Pane.accessibility, .deviceControl, .protectionOverride])
    func waitingForApprovalKeepsManualCopyAvailableOnlyAfterMicAccess(_ pane: DictationAccess.Pane) {
        let denied = DictationAccess.read(pane: pane, trust: { false }, post: { false })
        let ready = DictationAccess.read(pane: pane, trust: { true }, post: { true })
        func height(_ page: SetupPermissionList) -> CGFloat {
            NSHostingView(rootView: page.frame(width: 792).fixedSize(horizontal: false, vertical: true))
                .fittingSize.height
        }
        for mic in [AVAuthorizationStatus.notDetermined, .denied, .restricted, .authorized] {
            let waiting = permissions(mic, denied, requested: true)
            #expect(waiting.offersManualCopy == (mic == .authorized))
            #expect(!permissions(mic, ready).offersManualCopy)
            #expect(height(permissions(mic, ready, requested: true)) == height(permissions(mic, ready)))
            #expect((permissions(mic, ready).readyGuidance != nil) == (mic == .authorized))
        }
    }

    @Test func lateGrantRecoversAFailedShortcutWithoutAppActivation() async {
        let center = NotificationCenter()
        var access = missing
        var attempts = 0
        var actions = [ShortcutAction]()
        let source = ShortcutEventSource(simulatedTap: { attempts += 1; return access.allowed })
        let monitor = ShortcutMonitor(source: source)
        defer { monitor.stop() }
        let bindings: [ShortcutAction: Shortcut] = [.primaryRecording: .key(keyCode: 35, modifierFlags: .option)]
        func install() {
            monitor.start(shortcuts: bindings, onKeyDown: { action, _ in actions.append(action) }, onKeyUp: { _, _ in })
        }
        install()
        #expect(!monitor.matches(bindings))
        let observer = ShortcutRecovery.observe(in: center) {
            ShortcutRecovery.needsRetry(monitoring: monitor.matches(bindings), suspended: false)
        } retry: { install() }
        defer { observer.cancel() }
        let permission = Binding(get: { access }, set: { access = $0 })
        AccessibilityGuide.update(permission, with: limited, center: center)
        #expect(access.limited)
        #expect(attempts == 1)
        #expect(!monitor.matches(bindings))
        AccessibilityGuide.update(permission, with: granted, center: center)
        #expect(access.allowed)
        #expect(monitor.matches(bindings))
        source.send(kind: .keyDown, keyCode: 35, modifierFlags: .option, eventTime: 1)
        AccessibilityGuide.update(permission, with: granted, center: center)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        source.send(kind: .keyUp, keyCode: 35, modifierFlags: .option, eventTime: 2)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(attempts == 2)
        #expect(actions == [.primaryRecording])
    }

    @Test func recoveryRespectsSuspensionAndKeepsTheActivationFallback() {
        let center = NotificationCenter()
        var attempts = 0
        var suspended = true
        let observer = ShortcutRecovery.observe(in: center) {
            ShortcutRecovery.needsRetry(monitoring: false, suspended: suspended)
        } retry: { attempts += 1 }
        defer { observer.cancel() }
        AccessibilityGuide.update(.constant(missing), with: granted, center: center)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(attempts == 0) // Practice and the shortcut editor own the keyboard.
        suspended = false
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(attempts == 1)
    }

    @Test func compactCardKeepsListClearOnLaptopScreens() throws {
        let card = AccessibilityGuideCard(appURL: URL(fileURLWithPath: "/Applications/Siloquy.app"),
                                          name: "Siloquy", icon: NSImage(size: size), dismiss: {}, compact: true,
                                          pane: .deviceControl)
        let panel = AccessibilityGuide.makePanel(for: card)
        defer { panel.close() }
        let small = panel.frame.size
        #expect(small.width < size.width)
        let host = try #require(panel.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(host.hitTest(NSPoint(x: small.width / 2, y: small.height - 48)) is AppDragView)
        let laptop = CGRect(x: 0, y: 65, width: 1280, height: 710)
        let left = CGRect(x: 0, y: 65, width: 1152, height: 720)
        for (display, frame) in [(screen, CGRect(x: 320, y: 148, width: 800, height: 640)),
                                 (laptop, CGRect(x: 240, y: 100, width: 800, height: 640)),
                                 (left, CGRect(x: 0, y: 65, width: 800, height: 700))] {
            #expect(AccessibilityGuide.placement(for: frame, screens: [display], size: size) == nil)
            let target = try #require(AccessibilityGuide.placement(for: frame, screens: [display], size: small))
            #expect(display.contains(target))
            #expect(!frame.intersects(target))
        }
        #expect(AccessibilityGuide.placement(for: screen, screens: [screen], size: small) == nil)
    }

    @Test func dragCarriesTheRunningApplicationAsAFileURL() throws {
        let view = AppDragView(frame: CGRect(x: 0, y: 0, width: 58, height: 58))
        view.image = NSImage(size: view.bounds.size)
        #expect(view.acceptsFirstMouse(for: nil))
        #expect(!view.mouseDownCanMoveWindow)
        for path in ["/Applications/Siloquy.app", "/Users/Test/.dist/Siloquy Dev.app"] {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            view.appURL = url
            let item = try #require(view.dragItem())
            let writer = try #require(item.item as? NSURL)
            #expect(writer as URL == url)
            #expect(writer.pasteboardPropertyList(forType: .fileURL) as? String == url.absoluteString)
            #expect(item.draggingFrame == view.bounds)
        }
        view.appURL = URL(fileURLWithPath: "/tmp/unrelated.txt")
        #expect(view.dragItem() == nil)
    }

    @Test func overrideGuideNeverOffersADragTarget() throws {
        for compact in [true, false] {
            let card = AccessibilityGuideCard(appURL: URL(fileURLWithPath: "/Applications/Siloquy Dev.app"),
                                              name: "Siloquy Dev", icon: NSImage(size: size), dismiss: {},
                                              compact: compact, pane: .protectionOverride)
            let panel = AccessibilityGuide.makePanel(for: card)
            defer { panel.close() }
            let host = try #require(panel.contentView)
            host.layoutSubtreeIfNeeded()
            func hasDragView(_ view: NSView) -> Bool {
                view is AppDragView || view.subviews.contains { hasDragView($0) }
            }
            #expect(!hasDragView(host))
            #expect(!panel.isVisible)
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(panel.frame.width == (compact ? 196 : 538))
            #expect(panel.frame.height <= (compact ? 164 : 56))
        }
    }

    @Test func guideFitsWithBothAppNamesAndKeepsDraggingInsideIcon() throws {
        for name in ["Siloquy", "Siloquy Dev"] {
            let card = AccessibilityGuideCard(appURL: URL(fileURLWithPath: "/Applications/\(name).app"),
                                              name: name, icon: NSImage(size: NSSize(width: 1024, height: 1024)),
                                              dismiss: {}, pane: .accessibility)
            let panel = AccessibilityGuide.makePanel(for: card)
            defer { panel.close() }
            #expect(!panel.isVisible)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(!panel.hidesOnDeactivate)
            #expect(panel.frame.width == size.width)
            #expect(panel.frame.height >= 96)
            #expect(panel.frame.height <= 128)
            let host = try #require(panel.contentView)
            host.layoutSubtreeIfNeeded()
            let icon = try #require(host.hitTest(NSPoint(x: 49, y: host.bounds.midY)) as? AppDragView)
            #expect(icon.bounds.size == CGSize(width: 58, height: 58))
            #expect(icon.appURL == card.appURL)
            #expect(!(host.hitTest(NSPoint(x: 110, y: host.bounds.midY)) is AppDragView))
        }
    }
}
