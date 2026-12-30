import AVFoundation
import ActivityKit
import Combine
import UIKit

/// The app and both intents live in the host process. A single owner prevents an
/// Action Button press and a screen tap from competing for the same audio route.
@MainActor
final class DictationViewModel: ObservableObject {
    static let shared = DictationViewModel()
    @Published private(set) var session = DictationSession()
    @Published private(set) var issue: DictationError?
    @Published private(set) var result: DictationResult?
    @Published private(set) var notice: String?
    @Published private(set) var practiceText: String?
    @Published private(set) var preparing = false
    @Published private(set) var languageReady = false
    @Published private(set) var permission = AVAudioApplication.shared.recordPermission
    @Published private(set) var activities = ActivityAuthorizationInfo().areActivitiesEnabled
    @Published private(set) var refinementIssue = EnhancementService.unavailableMessage
    @Published private(set) var selectedLanguage: DictationLanguage
    @Published private(set) var recentLanguages: [String] = []
    @Published private(set) var switchingTo: SpeechLanguage?
    @Published var switchFailure: String?
    private var switchID = UUID()
    private var preparedSwitch: SpeechLanguage?
    var usesAppleSpeech: Bool { selectedLanguage.engine == .apple }
    private var language: SpeechLanguage {
        if case .apple(let region) = selectedLanguage { return region }
        return .preferred()
    }
    private let legacyRecoveryEngine: SpeechEngine
    @Published private(set) var shortcutUsed = false
    @Published private(set) var copyPending = false
    @Published private(set) var resultCopied = false
    // Shortcuts can confirm a copy while another app is frontmost. Keep the
    // signal here, independent of whether the Home view is on screen.
    private var playCopyCue: (UIImpactFeedbackGenerator.FeedbackStyle) -> Void = { style in
        // An App Intent may have no foreground view. iOS decides whether
        // to play the tap. Never retry with a stronger vibration.
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
    private var checkpoint: ShortcutCheckpoint.Store?
    private var defaults: UserDefaults?
    private var pendingCopyID: UUID?
    private var cancelStart = false
    @Published private(set) var recoveryInProgress = false
    @Published private(set) var pendingRecovery: ShortcutCheckpoint?
    @Published private(set) var recoveryFailure: String?
    private var expiryTask: Task<Void, Never>?
    private var finishingInterruption = false
    @Published private(set) var nearingLimit = false
    private var limitTimer: Task<Void, Never>?
    private var automaticStop = false
    var needsShortcutGuide: Bool { ready && (!shortcutUsed || !activities || copyPending) }

    /// Older workflows can still return text. Only the new post-copy step
    /// confirms completion. Never infer a successful copy from a transcription.
    func confirmCopy(of text: String) {
        guard copyPending, let pendingCopyID, session.id == pendingCopyID, result?.text == text else { return }
        diagnostics.confirm(pendingCopyID)
        shortcutUsed = true
        defaults?.set(true, forKey: "shortcutCopyConfirmed")
        setPendingCopy(false)
        signalCopy()
        let fallback = session.mode == .refined && result?.refined == nil
        let copied = fallback ? "Refinement unavailable. Copied the original." : "Copied. Ready to paste."
        notice = showingSavedResult ? copied : "Copied. Couldn’t save to History."
        event("Copy confirmed by shortcut")
    }

    private func signalCopy() {
        guard !resultCopied else { return }
        resultCopied = true
        playCopyCue(.light)
    }

    private func setPendingCopy(_ pending: Bool) {
        pendingCopyID = pending ? session.id : nil
        copyPending = pending
        defaults?.set(pending, forKey: "shortcutCopyPending")
    }

    #if DEBUG && targetEnvironment(simulator)
    // Only deliver synthetic input to explicitly launched UI tests. Their data
    // store is in memory, and no audio session or pasteboard is opened.
    private var syntheticShortcut: (() async throws -> String)?
    private var simulateStartup: (() async -> Void)?
    var simulateLanguagePreparation: (() async throws -> Void)?
    convenience init(testShortcut: @escaping () async throws -> String, save: @escaping (DictationResult) -> Bool,
                     checkpoint: ShortcutCheckpoint.Store? = nil, playCopyCue: @escaping (UIImpactFeedbackGenerator.FeedbackStyle) -> Void = { _ in },
                     startup: (() async -> Void)? = nil) {
        self.init(observeAudio: false)
        syntheticShortcut = testShortcut
        saveResult = { result, _ in save(result) }
        self.checkpoint = checkpoint
        restorePendingRecovery()
        self.playCopyCue = playCopyCue
        simulateStartup = startup
        event = { _ in }
    }

    private var testCapture: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-SiloquyUITests") && args.contains("-SyntheticSpeech")
    }
    #endif
    private var saveResult: (DictationResult, Date) -> Bool = Persistence.save
    private(set) var diagnostics: DiagnosticSessions
    private var measurement: DictationTimer?
    private func save(_ output: DictationResult) -> Bool {
        let date = Date()
        let saved = saveResult(output, date)
        result = output
        resultCopied = false
        resultDate = saved ? date : nil
        measurement?.saved(at: resultDate)
        return saved
    }
    private var event: (String) -> Void = { DiagnosticLog.shared.log($0) }
    private let speech = SpeechTranscriptionService()
    private let recorder = BackgroundAudioRecorder()
    private let enhancement = EnhancementService()
    private let activity = RecordingActivity()
    private var interrupted = false
    private var resultDate: Date?
    var showingSavedResult: Bool { result != nil && resultDate != nil }

    func expireResult(before cutoff: Date?) {
        if let resultDate, let cutoff, resultDate < cutoff { forgetResult() }
    }

    func appBackgrounded() async {
        // Only the Action Button route has a visible background stop control.
        // Close an in-app session on departure, without writing the clipboard.
        guard session.source != .shortcut else { return }
        if session.phase == .starting { interrupted = true; return }
        guard session.recording else { return }
        if session.source == .practice { await cancel(interruption: true); return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "Finish dictation")
        defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        _ = try? await stop(id: session.id, viaShortcut: false, saveOnly: true)
    }

    private var sessionLocale: Locale?
    private lazy var nano = NanoTranscriber()
    #if DEBUG && targetEnvironment(simulator)
    var simulateNanoPreparation: (() -> Void)?
    #endif

    private func commitLanguage(_ selection: DictationLanguage) {
        checkID = UUID()
        selectedLanguage = selection
        if let defaults { selection.store(in: defaults) }
        recentLanguages = selection.updatingRecents(recentLanguages)
        defaults?.set(recentLanguages, forKey: DictationLanguage.recentKey)
        languageReady = true
        if let issue, [.language, .languageCapacity, .languageDownload, .unsupported, .setup].contains(issue) {
            self.issue = nil
        }
    }

    func cancelLanguageSwitch() {
        switchID = UUID()
        preparedSwitch = nil
        switchingTo = nil
        switchFailure = nil
    }

    func selectNanoLanguage(_ hint: NanoLanguage) {
        guard !busy else { return }
        cancelLanguageSwitch()
        commitLanguage(.nano(hint))
    }

    private var protectedLanguages: Set<String> {
        var codes = Set<String>()
        if usesAppleSpeech { codes.insert(language.rawValue) }
        if let pendingRecovery { codes.insert(pendingRecovery.language.rawValue) }
        if let prior = checkpoint?.read(), prior.state == .recording, prior.engine != .nano {
            codes.insert(prior.language.rawValue)
        }
        if let switchingTo { codes.insert(switchingTo.rawValue) }
        return codes
    }

    private var fileSession: Bool { session.source == .shortcut || !usesAppleSpeech }

    private func prepareLanguage(install: Bool) async throws -> Locale {
        guard usesAppleSpeech else { return Locale(identifier: language.rawValue) }
        return try await SpeechTranscriptionService.prepare(language, install: install,
            protecting: install ? protectedLanguages : [], recent: recentLanguages)
    }
    private var tokens = Set<AnyCancellable>()
    private var checkID = UUID()

    var ready: Bool { permission == .granted && languageReady }
    var liveText: String { session.recording ? speech.combinedText : "" }
    var busy: Bool { !session.idle || preparing || recoveryInProgress }

    private init(observeAudio: Bool = true) {
        selectedLanguage = .preferred()
        legacyRecoveryEngine = UserDefaults.standard.string(forKey: DictationLanguage.legacyEngineKey) != SpeechEngine.apple.rawValue
            ? .nano : .apple
        diagnostics = observeAudio ? .shared : DiagnosticSessions(url: nil)
        guard observeAudio else { return }
        defaults = .standard
        checkpoint = .standard
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            defaults = nil
            checkpoint = nil
            if ProcessInfo.processInfo.arguments.contains("-PendingSpeechRecovery") {
                let sample = ShortcutCheckpoint(id: UUID(), date: .now,
                    language: SpeechLanguage(rawValue: "ta-IN")!, state: .awaitingSpeech, engine: .apple)
                try? Data([0]).write(to: sample.audioURL)
                pendingRecovery = sample
            }
        }
        #endif
        shortcutUsed = defaults?.bool(forKey: "shortcutCopyConfirmed") == true
        recentLanguages = selectedLanguage.recents(in: .standard)
        copyPending = defaults?.bool(forKey: "shortcutCopyPending") == true
        let prior = checkpoint?.read()
        if checkpoint != nil {
            restorePendingRecovery()
            BackgroundAudioRecorder.cleanOrphans(keeping: prior?.state == .recording ? prior?.id : nil, retry: pendingRecovery?.id)
        }
        recorder.onUnexpectedStop = { [weak self] in self?.interrupt() }
        recorder.onLimit = { [weak self] in
            guard let self else { return }
            let id = self.session.id
            Task { await self.stopAtLimit(id: id) }
        }
        let files = FileManager.default
        try? files.removeItem(at: files.temporaryDirectory.appendingPathComponent("warm.m4a"))
        if let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? files.removeItem(at: caches.appendingPathComponent("bg-dictation.m4a"))
        }
        speech.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &tokens)
        let center = NotificationCenter.default
        let call = center.publisher(for: AVAudioSession.interruptionNotification).filter {
            ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
        }
        let unplug = center.publisher(for: AVAudioSession.routeChangeNotification).filter {
            ($0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        }
        call.merge(with: unplug, center.publisher(for: AVAudioSession.mediaServicesWereResetNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.interrupt() }.store(in: &tokens)
    }

    func refresh() async {
        permission = AVAudioApplication.shared.recordPermission
        activities = ActivityAuthorizationInfo().areActivitiesEnabled
        refinementIssue = EnhancementService.unavailableMessage
        guard !preparing else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            permission = testCapture ? .granted : .undetermined
            languageReady = testCapture && (!usesAppleSpeech ||
                SpeechTranscriptionService.testInstalledLanguages.contains(language.rawValue) ||
                !ProcessInfo.processInfo.arguments.contains("-MissingSpeechFiles"))
            activities = !ProcessInfo.processInfo.arguments.contains("-NoLiveActivities")
            return
        }
        #endif
        let id = UUID()
        checkID = id
        let ready = try? await prepareLanguage(install: false)
        guard checkID == id else { return }
        languageReady = ready != nil
        if self.ready, let issue, [.language, .languageCapacity, .languageDownload, .microphone, .setup, .unsupported].contains(issue) {
            self.issue = nil
        }
        if activities && issue == .activities { issue = nil }
    }

    /// Keep the last working language if a download fails. Do not start a
    /// microphone permission request just to change the regional selection.
    func selectAppleLanguage(_ value: SpeechLanguage, install: Bool) async throws {
        guard !busy else { throw DictationError.busy }
        try Task.checkCancellation()
        let target = DictationLanguage.route(value)
        if case .nano(let hint) = target {
            selectNanoLanguage(hint)
            return
        }
        cancelLanguageSwitch()
        let request = switchID
        switchingTo = value
        do {
            try await prepareSelection(value, install: install)
            try Task.checkCancellation()
            guard request == switchID else { throw CancellationError() }
            preparedSwitch = value
            await applyPreparedSwitch()
        } catch {
            if request == switchID {
                cancelLanguageSwitch()
                if !Task.isCancelled && !(error is CancellationError) {
                    let message = (error as? DictationError)?.errorDescription ?? "Couldn’t prepare \(value.name)."
                    switchFailure = message + " Your language hasn’t changed."
                }
            }
            throw error
        }
    }

    private func prepareSelection(_ value: SpeechLanguage, install: Bool) async throws {
        #if DEBUG && targetEnvironment(simulator)
        if let simulateLanguagePreparation { return try await simulateLanguagePreparation() }
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            if install { SpeechTranscriptionService.testInstalledLanguages.insert(value.rawValue) }
            guard SpeechTranscriptionService.testInstalledLanguages.contains(value.rawValue) else {
                throw DictationError.language
            }
            return
        }
        #endif
        let request = switchID
        _ = try await SpeechTranscriptionService.prepare(value, install: install,
            protecting: protectedLanguages, recent: recentLanguages, current: { self.switchID == request })
    }

    /// Downloads can finish during a recording, recognition or recovery.
    /// Commit before the next session can begin, never during this one.
    private func applyPreparedSwitch() async {
        guard !busy, let value = preparedSwitch else { return }
        cancelLanguageSwitch()
        let unloadingNano = !usesAppleSpeech
        commitLanguage(.apple(value))
        if unloadingNano { await nano.models.unload() }
    }

    func prepare() async {
        guard !busy, switchingTo == nil else { return }
        checkID = UUID()
        preparing = true
        issue = nil
        defer { preparing = false }
        if permission == .undetermined { _ = await SpeechTranscriptionService.requestMicrophonePermission() }
        permission = AVAudioApplication.shared.recordPermission
        guard permission == .granted else { issue = .microphone; return }
        do {
            _ = try await prepareLanguage(install: true)
            languageReady = true
        } catch {
            languageReady = false
            issue = (error as? DictationError) ?? .language
        }
    }

    func toggle(practice: Bool = false) async {
        do {
            if session.recording {
                _ = try await stop(id: session.id, viaShortcut: false)
            } else {
                try await start(practice ? .practice : .app)
            }
        } catch { /* The error is already presented in the view. */ }
    }

    func foregroundIntent() async throws {
        guard UserDefaults.standard.bool(forKey: "hasSeenOnboarding"), session.idle || session.source == .app
        else { throw DictationError.busy }
        if session.recording { _ = try await stop(id: session.id, viaShortcut: false) }
        else { try await start(.app) }
    }

    func shortcut() async throws -> String? {
        guard !recoveryInProgress else { throw DictationError.busy }
        if session.source == .shortcut {
            if session.phase == .starting {
                cancelStart = true
                return nil
            }
            if session.recording {
                return try await stop(id: session.id, viaShortcut: true)
            }
        }
        if session.idle, let interruption = await recoverIfNeeded() { throw interruption }
        try await start(.shortcut)
        return nil
    }

    private func restorePendingRecovery() {
        guard let prior = checkpoint?.retry.read(), prior.state == .awaitingSpeech else { return }
        guard FileManager.default.fileExists(atPath: prior.audioURL.path) else {
            checkpoint?.retry.clear()
            return
        }
        pendingRecovery = prior
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(max(0, prior.expires.timeIntervalSinceNow)))
                self?.expireRecovery()
            } catch { return }
        }
    }

    func expireRecovery(now: Date = .now) {
        guard let pendingRecovery, now >= pendingRecovery.expires else { return }
        discardRecovery()
    }

    func discardRecovery() {
        guard let pendingRecovery else { return }
        expiryTask?.cancel()
        try? FileManager.default.removeItem(at: pendingRecovery.audioURL)
        checkpoint?.retry.clear()
        self.pendingRecovery = nil
        recoveryFailure = nil
        if issue == .recoveryPending { issue = nil }
    }

    /// Keep the retry separate from the active checkpoint so a new button
    /// press can dictate normally. Never automatically re-download a language.
    private func offerRecovery(_ prior: ShortcutCheckpoint) -> Bool {
        updateRecoveryReadiness(prior.language, ready: false)
        guard let checkpoint, pendingRecovery == nil,
              FileManager.default.fileExists(atPath: prior.audioURL.path) else { return false }
        let item = ShortcutCheckpoint(id: prior.id, date: .now, language: prior.language,
                                      state: .awaitingSpeech, engine: .apple)
        do { try checkpoint.retry.put(item) }
        catch { return false }
        restorePendingRecovery()
        return pendingRecovery != nil
    }

    private func updateRecoveryReadiness(_ language: SpeechLanguage, ready: Bool) {
        // A retry may be for a different language from the next dictation.
        guard selectedLanguage == .apple(language) else { return }
        checkID = UUID()
        languageReady = ready
    }

    func retryRecovery() async {
        expireRecovery()
        guard !busy, switchingTo == nil, let item = pendingRecovery else { return }
        recoveryInProgress = true
        recoveryFailure = nil
        do {
            try await prepareSelection(item.language, install: true)
            expireRecovery()
            if pendingRecovery?.id == item.id {
                let reason = await recoverRecording(item)
                if reason == .interruptedSaved || reason == .save {
                    updateRecoveryReadiness(item.language, ready: true)
                }
                if reason != .recoveryPending { discardRecovery() }
                else { recoveryFailure = "Speech files are still unavailable. Please try again." }
                issue = reason
            }
        } catch {
            if pendingRecovery != nil {
                recoveryFailure = (error as? DictationError)?.errorDescription ?? "Couldn’t prepare speech files. Try again."
            }
        }
        recoveryInProgress = false
        await applyPreparedSwitch()
    }

    /// Called on foreground entry and before an idle button press. A process
    /// restart cannot resume capture. Consume the press and salvage a readable
    /// file once, using the language that was selected when it was recorded.
    @discardableResult
    func recoverIfNeeded(matching id: UUID? = nil) async -> DictationError? {
        expireRecovery()
        guard !busy, let prior = checkpoint?.read(), id == nil || id == prior.id else { return nil }
        recoveryInProgress = true
        var reason: DictationError = prior.state == .saved ? .interruptedSaved : .interrupted
        if prior.state == .limitSaved { reason = .limitSaved }
        if prior.state == .recording, pendingRecovery?.id == prior.id {
            // Termination between saving the retry and clearing the old marker.
            reason = .recoveryPending
        } else if prior.state == .recording {
            await activity.closeInterrupted(id: prior.id)
            reason = await recoverRecording(prior)
            if reason != .recoveryPending { try? FileManager.default.removeItem(at: prior.audioURL) }
        }
        checkpoint?.clear()
        recoveryInProgress = false
        issue = reason
        await applyPreparedSwitch()
        return reason
    }

    private func recoverRecording(_ prior: ShortcutCheckpoint) async -> DictationError {
        var reason = DictationError.interrupted
        // Build 3 only recorded the region. Recover its original hint even
        // if the next recording is set to Auto.
        let hint = prior.nanoLanguage ?? prior.language.nanoHint
        let engine = prior.engine ?? (prior.nanoLanguage == nil ? legacyRecoveryEngine : .nano)
        let selection: DictationLanguage = engine == .nano
            ? .nano(hint) : .apple(prior.language)
        measurement = DictationTimer(id: prior.id, model: selection.engine, language: prior.language,
                                     route: .recovery, mode: .original, nanoLanguage: hint)
        defer {
            if let measurement {
                diagnostics.record(measurement, stage: .interrupted, failure: reason, interrupted: true)
            }
            measurement = nil
        }
        if FileManager.default.fileExists(atPath: prior.audioURL.path) {
            do {
                let raw = try await transcribeFile(prior.audioURL, selection: selection)
                let output = try DictationResult(raw)
                measurement?.rawReady()
                let saved = save(output)
                notice = saved ? "Recovered from an interrupted recording." : "Tap Copy to keep this text."
                reason = saved ? .interruptedSaved : .save
            } catch let error as DictationError where engine == .apple &&
                    [.language, .languageCapacity, .languageDownload].contains(error) {
                if pendingRecovery?.id == prior.id || (prior.state == .recording && offerRecovery(prior)) {
                    reason = .recoveryPending
                }
            } catch { event("Interrupted file unavailable") }
        }
        return reason
    }

    func finishFromActivity(_ id: UUID) async throws {
        if session.idle {
            if let reason = await recoverIfNeeded(matching: id), reason != .interruptedSaved { throw reason }
            return
        }
        guard session.source == .shortcut, session.id == id, session.recording else { return }
        _ = try await stop(id: id, viaShortcut: false)
    }

    private func recordingStarted() async {
        session.started()
        guard !usesAppleSpeech else { return }
        let id = session.id
        limitTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(NanoRecordingLimit.warnAfter))
                await self?.warnAtLimit(id: id)
            } catch { return }
        }
        #if DEBUG && targetEnvironment(simulator)
        if testCapture || syntheticShortcut != nil {
            simulateNanoPreparation?()
            return
        }
        #endif
        // Only enqueue the load. A second press may arrive before it finishes.
        await nano.models.prepare()
    }

    func warnAtLimit(id: UUID) async {
        guard session.id == id, session.recording, !usesAppleSpeech else { return }
        nearingLimit = true
        if session.source == .shortcut { await activity.update(.recording, nearingLimit: true) }
    }

    /// The timed recorder stops even if the UI is suspended. An automatic
    /// stop has no Shortcuts clipboard action, so save only.
    func stopAtLimit(id: UUID) async {
        guard session.id == id, session.recording, !usesAppleSpeech else { return }
        automaticStop = true
        let task = UIApplication.shared.beginBackgroundTask(withName: "Finish timed dictation")
        defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        _ = try? await stop(id: id, viaShortcut: false, saveOnly: true)
    }

    private func start(_ source: DictationSession.Source) async throws {
        guard !preparing, !recoveryInProgress else { throw DictationError.busy }
        if source == .practice && UIApplication.shared.applicationState == .background { throw DictationError.interrupted }
        #if DEBUG && targetEnvironment(simulator)
        try session.begin(source, mode: syntheticShortcut == nil ? OutputMode.current : .original)
        #else
        try session.begin(source, mode: OutputMode.current)
        #endif
        let id = session.id
        measurement = source == .practice ? nil : DictationTimer(
            id: id, model: selectedLanguage.engine, language: language,
            route: source == .shortcut ? .shortcut : .app, mode: session.mode, nanoLanguage: selectedLanguage.hint)
        issue = nil
        if source != .practice {
            if showingSavedResult { forgetResult() }
            notice = nil
        }
        practiceText = nil
        interrupted = false
        cancelStart = false
        finishingInterruption = false
        automaticStop = false
        event("Starting \(source) · \(selectedLanguage.engine.rawValue) · \(selectedLanguage.id)")
        do {
            #if DEBUG && targetEnvironment(simulator)
            if (testCapture && source != .shortcut) || (syntheticShortcut != nil && source == .shortcut) {
                if source == .shortcut {
                    try writeCheckpoint(.recording)
                    await simulateStartup?()
                    guard !cancelStart && !interrupted else { throw DictationError.interrupted }
                }
                measurement?.started()
                await recordingStarted()
                return
            }
            #endif
            permission = AVAudioApplication.shared.recordPermission
            guard permission != .undetermined else { throw DictationError.setup }
            guard permission == .granted else { throw DictationError.microphone }
            let locale = try await prepareLanguage(install: false)
            sessionLocale = locale
            languageReady = true
            try Task.checkCancellation()
            guard !cancelStart && !interrupted else { throw DictationError.interrupted }
            if source == .shortcut {
                try writeCheckpoint(.recording)
                try await activity.start(id: id, languageBadge: selectedLanguage.recordingBadge) { [weak self] in
                    guard self?.session.id == id else { return }
                    self?.interrupt()
                }
            }
            guard !cancelStart && !interrupted else { throw DictationError.interrupted }
            if fileSession {
                try await recorder.start(id: id, limit: usesAppleSpeech ? nil : NanoRecordingLimit.stopAfter) {
                    !cancelStart && !interrupted && (source != .shortcut || activity.active)
                }
                measurement?.started()
                guard (source != .shortcut || activity.active) && recorder.isRecording else { throw DictationError.interrupted }
            } else {
                try await speech.start(locale: locale) { self.measurement?.started() }
            }
            guard !cancelStart && !interrupted && !Task.isCancelled else { throw DictationError.interrupted }
            await recordingStarted()
            if source == .shortcut, session.id == id, session.recording {
                await activity.update(.recording, since: session.startTime)
            }
        } catch {
            if case BackgroundAudioRecorder.RecorderError.couldNotStart(let details) = error {
                event("Microphone start failed \(details)")
            }
            if fileSession {
                #if DEBUG && targetEnvironment(simulator)
                if syntheticShortcut == nil { recorder.discard() }
                #else
                recorder.discard()
                #endif
            } else if sessionLocale != nil { _ = try? await speech.stop(discard: true) }
            if cancelStart {
                await finish(.cancelled)
                return
            }
            let reason = (error as? DictationError) ?? (sessionLocale == nil ? .language : .recording)
            if reason == .language || reason == .unsupported { languageReady = false }
            await fail(reason)
            throw reason
        }
    }

    private func writeCheckpoint(_ state: ShortcutCheckpoint.State) throws {
        do {
            try checkpoint?.put(.init(id: session.id, date: .now, language: language, state: state,
                                      nanoLanguage: selectedLanguage.hint, engine: selectedLanguage.engine))
        } catch { throw DictationError.checkpoint }
    }

    private func stop(id: UUID, viaShortcut: Bool, saveOnly: Bool = false) async throws -> String? {
        try session.stop(id: id)
        clearLimitWarning()
        measurement?.stopped()
        do {
            let raw = try await transcribe()
            var output = try DictationResult(raw)
            measurement?.rawReady()
            if session.source == .practice {
                practiceText = output.text
                await finish(.ready)
                return nil
            }
            if session.mode == .refined && !finishingInterruption && !automaticStop {
                session.refining()
                await activity.update(.refining)
                measurement?.refining()
                let refined = await enhancement.refine(output.original)
                output = try DictationResult(output.original, refined: refined)
                measurement?.refined(success: output.refined != nil)
            }

            let fallback = session.mode == .refined && output.refined == nil
            let saved = save(output)
            var stage: ActivityStage = fallback ? .original : .ready
            let prefix = fallback ? "Refinement unavailable. " : ""
            if finishingInterruption {
                guard saved else { throw DictationError.save }
                stage = .saved
                issue = .interruptedSaved
                notice = "Recovered from an interrupted recording. Tap Copy to paste."
            } else if viaShortcut {
                setPendingCopy(true)
                stage = .handoff
                notice = prefix + "Sent to Shortcuts. If copying failed, tap Copy."
            } else if !saveOnly && session.source == .app && UIApplication.shared.applicationState == .active {
                #if DEBUG && targetEnvironment(simulator)
                if !testCapture { Self.copy(output.text) }
                #else
                Self.copy(output.text)
                #endif
                measurement?.copied()
                signalCopy()
                notice = prefix + "Copied. Paste wherever you’re writing."
            } else {
                guard saved else { throw DictationError.save }
                stage = .saved
                notice = automaticStop ? "Recording limit reached. Original saved to History. Tap Copy to paste."
                                       : prefix + "Saved to History. Tap Copy to paste."
            }
            if !saved { notice = resultCopied ? "Copied. Couldn’t save to History." : "Text ready. Couldn’t save to History." }
            await finish(stage)
            if !viaShortcut { return nil }
            if !finishingInterruption { return output.text }
        } catch {
            if session.source == .shortcut, usesAppleSpeech, let failure = error as? DictationError,
               [.language, .languageCapacity, .languageDownload].contains(failure),
               let prior = checkpoint?.read(), prior.id == id, prior.state == .recording, offerRecovery(prior) {
                await fail(.recoveryPending)
                throw DictationError.recoveryPending
            }
            let reason = finishingInterruption && (error as? DictationError) != .save
                ? DictationError.interrupted : (error as? DictationError ?? .transcription)
            await fail(reason)
            if viaShortcut && finishingInterruption { checkpoint?.clear() }
            throw reason
        }
        // The recorder stopped just before the button press, while its
        // delegate notification was still queued. This press acknowledges it.
        checkpoint?.clear()
        throw DictationError.interruptedSaved
    }

    private func transcribe() async throws -> String {
        if !fileSession { measurement?.recognizing() }
        #if DEBUG && targetEnvironment(simulator)
        if let syntheticShortcut, session.source == .shortcut {
            measurement?.recognizing()
            return try await syntheticShortcut()
        }
        if testCapture && session.source != .shortcut {
            if ProcessInfo.processInfo.arguments.contains("-SilentInput") { return "" }
            if !usesAppleSpeech {
                // Simulated timings for the History detail UI, never device data.
                measurement?.recognized(loadTime: 0.5, recognitionTime: 0.2, modelWait: 0)
            }
            return "Please review the merge request before we deploy."
        }
        #endif
        guard fileSession else { return try await speech.stop() }
        if !recorder.isRecording && !recorder.reachedLimit && session.source != .practice { finishingInterruption = true }
        guard let url = recorder.stop() else { throw DictationError.interrupted }
        event(finishingInterruption ? "Interrupted during recording" : "Recording stopped")
        // An unfinished shortcut can still be recovered during refinement.
        // Its recording is removed in finish after the save attempt.
        defer { if session.source != .shortcut { try? FileManager.default.removeItem(at: url) } }
        await activity.update(.transcribing)
        return try await transcribeFile(url, selection: selectedLanguage, locale: sessionLocale)
    }

    private func transcribeFile(_ url: URL, selection: DictationLanguage,
                                locale: Locale? = nil) async throws -> String {
        #if DEBUG && targetEnvironment(simulator)
        if let syntheticShortcut { measurement?.recognizing(); return try await syntheticShortcut() }
        if testCapture && recoveryInProgress { return "Recovered example" }
        #endif
        if case .nano(let nanoLanguage) = selection {
            do {
                let result = try await nano.transcribe(url, language: nanoLanguage)
                measurement?.recognized(loadTime: result.loadTime, recognitionTime: result.recognitionTime,
                                        modelWait: result.waitTime)
                return result.text
            } catch let failure as NanoTranscriber.Failure {
                measurement?.failed(at: failure.point)
                throw DictationError.transcription
            }
        }
        guard case .apple(let language) = selection else { throw DictationError.unsupported }
        let prepared: Locale
        if let locale { prepared = locale }
        else { prepared = try await SpeechTranscriptionService.prepare(language, install: false) }
        measurement?.recognizing()
        return try await speech.transcribeFile(url, locale: prepared)
    }

    func cancel(interruption: Bool = false) async {
        guard session.recording else { return }
        if interruption, session.source != .practice {
            finishingInterruption = true
            let task = UIApplication.shared.beginBackgroundTask(withName: "Save interrupted dictation")
            defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
            _ = try? await stop(id: session.id, viaShortcut: false, saveOnly: true)
            return
        }
        measurement?.stopped()
        session.finish()
        #if DEBUG && targetEnvironment(simulator)
        if testCapture || syntheticShortcut != nil {
            await finish(.cancelled)
            return
        }
        #endif
        if fileSession { recorder.discard() }
        else { _ = try? await speech.stop(discard: true) }
        if interruption { issue = .interrupted }
        await finish(interruption ? .interrupted : .cancelled)
    }

    func interrupt() {
        if session.phase == .starting { interrupted = true }
        let id = session.id
        guard session.recording else { return }
        finishingInterruption = session.source != .practice
        Task { if session.id == id { await cancel(interruption: true) } }
    }

    private func fail(_ failure: DictationError) async {
        issue = failure
        event("Failed \(failure)")
        await finish(failure == .noSpeech ? .empty : .failed)
    }

    private func clearLimitWarning() {
        limitTimer?.cancel()
        limitTimer = nil
        nearingLimit = false
    }

    private func finish(_ stage: ActivityStage) async {
        clearLimitWarning()
        session.finish()
        if session.source == .shortcut {
            if pendingRecovery?.id != session.id {
                try? FileManager.default.removeItem(at: BackgroundRecordingFile.url(session.id))
            }
            if pendingRecovery?.id == session.id {
                checkpoint?.clear()
            } else if automaticStop && stage == .saved {
                try? writeCheckpoint(.limitSaved)
            } else if finishingInterruption {
                try? writeCheckpoint(stage == .saved ? .saved : .interrupted)
            } else {
                checkpoint?.clear()
            }
        }
        await activity.end(stage)
        sessionLocale = nil
        if let measurement {
            diagnostics.record(measurement, stage: stage, failure: issue, interrupted: finishingInterruption || issue == .interrupted)
        }
        measurement = nil
        session.reset()
        await applyPreparedSwitch()
        event(stage.rawValue)
    }

    func clearPractice() { practiceText = nil }
    func forgetResult() { result = nil; resultDate = nil; resultCopied = false; notice = nil }
    static func copy(_ text: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
    }
}
