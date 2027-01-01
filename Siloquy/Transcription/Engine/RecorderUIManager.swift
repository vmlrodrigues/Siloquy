import Foundation
import SwiftUI
import os

@MainActor
class RecorderUIManager: ObservableObject {
    @Published var miniRecorderError: String?

    @Published var recorderType: String = UserDefaults.standard.string(forKey: "RecorderType") ?? "mini" {
        didSet {
            if isMiniRecorderVisible {
                if oldValue == "notch" {
                    notchWindowManager?.destroyWindow()
                    notchWindowManager = nil
                } else {
                    miniWindowManager?.destroyWindow()
                    miniWindowManager = nil
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    showRecorderPanel()
                }
            }
            UserDefaults.standard.set(recorderType, forKey: "RecorderType")
        }
    }

    @Published var isMiniRecorderVisible = false {
        didSet {
            if isMiniRecorderVisible {
                showRecorderPanel()
            } else {
                hideRecorderPanel()
            }
        }
    }

    var notchWindowManager: NotchWindowManager?
    var miniWindowManager: MiniWindowManager?

    private weak var engine: VoiceInkEngine?
    private var recorder: Recorder?
    #if SILOQUY_REDESIGN
    weak var menuBarManager: MenuBarManager?
    private var isCancelling = false
    private var pendingLocaleCheck: UUID?
    #endif

    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "RecorderUIManager")

    init() {}

    /// Call after VoiceInkEngine is created to break the circular init dependency.
    func configure(engine: VoiceInkEngine, recorder: Recorder) {
        self.engine = engine
        self.recorder = recorder
        setupNotifications()
    }

    // MARK: - Recorder Panel Management

    func showRecorderPanel() {
        guard let engine = engine, let recorder = recorder else { return }
        logger.notice("Showing \(self.recorderType, privacy: .public) recorder")

        if recorderType == "notch" {
            if notchWindowManager == nil {
                notchWindowManager = NotchWindowManager(engine: engine, recorder: recorder)
            }
            notchWindowManager?.show()
        } else {
            if miniWindowManager == nil {
                miniWindowManager = MiniWindowManager(engine: engine, recorder: recorder)
            }
            miniWindowManager?.show()
        }
    }

    func hideRecorderPanel() {
        if recorderType == "notch" {
            notchWindowManager?.hide()
        } else {
            miniWindowManager?.hide()
        }
    }

    // MARK: - Mini Recorder Management

    func toggleMiniRecorder() async {
        guard let engine = engine else { return }
        logger.notice("toggleMiniRecorder called – visible=\(self.isMiniRecorderVisible, privacy: .public), state=\(String(describing: engine.recordingState), privacy: .public)")

        #if SILOQUY_REDESIGN
        guard !isCancelling else { return }
        let hasSession = isMiniRecorderVisible || engine.recordingState != .idle
        #else
        let hasSession = isMiniRecorderVisible
        #endif
        if hasSession {
            switch engine.recordingState {
            case .recording:
                logger.notice("toggleMiniRecorder: stopping recording (was recording)")
                await engine.toggleRecord()
            case .starting:
                await cancelRecording(.stopDuringStartup)
            case .transcribing, .enhancing:
                logger.notice("toggleMiniRecorder: cancelling active recorder work")
                await cancelRecording()
            case .idle, .busy:
                logger.notice("toggleMiniRecorder: dismissing recorder UI")
                await dismissMiniRecorder()
            }
        } else {
            #if SILOQUY_REDESIGN
            guard !AudioTranscriptionManager.shared.isProcessingAudio else {
                NotificationManager.shared.showNotification(context: .recording, title: "Finish transcribing files before dictating.", type: .warning)
                return
            }
            let languages = DictationLanguageManager.shared
            guard !languages.isPreparingOffline else {
                NotificationManager.shared.showNotification(context: .recording, title: "Wait for offline setup to finish before dictating.", type: .warning)
                return
            }
            let current = languages.current
            var verifiedCheck: UUID?
            defer {
                if let verifiedCheck, engine.recordingState == .idle {
                    engine.endLocaleCheck(verifiedCheck)
                }
            }
            if languages.needsAppleCheck(for: current) {
                // Key-up must be able to cancel even before the microphone
                // opens. A late result must never start a subsequent session.
                let check = engine.beginLocaleCheck()
                pendingLocaleCheck = check
                await languages.refreshSpeechModels(for: current)
                guard pendingLocaleCheck == check else { return }
                pendingLocaleCheck = nil
                guard engine.recordingState == .starting else { return }
                verifiedCheck = check
                engine.recordingState = .idle
                guard !Task.isCancelled, current == languages.current else { return }
            }
            languages.refreshSpeechModels()
            if let service = engine.enhancementService,
               service.output(for: .idle)?.isTranslation == true,
               service.translationUnavailable {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Choose Original on Home or set up Gemma before translating.",
                    type: .warning, duration: 8,
                    actionButton: ("Set up", { TranslationRecovery.openSetup() })
                )
                return
            }
            if let reason = AudioDeviceManager.shared.microphoneUnavailableReason {
                NotificationManager.shared.showNotification(context: .recording, title: reason, type: .warning)
                return
            }
            let state = languages.state(of: current)
            guard let selected = state.selected, state.isReady else {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Set up \(current.nativeName) in Languages before dictating.",
                    type: .warning, duration: 8,
                    actionButton: ("Languages", { [weak menuBarManager] in
                        menuBarManager?.openMainWindowAndNavigate(to: "Languages")
                    })
                )
                return
            }
            if engine.currentTranscriptionModel?.name != selected.name {
                languages.select(current)
                guard engine.currentTranscriptionModel?.name == selected.name else { return }
            }
            #endif
            isMiniRecorderVisible = true
            #if SILOQUY_REDESIGN
            await engine.toggleRecord(afterLocaleCheck: verifiedCheck)
            #else
            await engine.toggleRecord()
            #endif
        }
    }

    func dismissMiniRecorder() async {
        guard let engine = engine else { return }
        logger.notice("dismissMiniRecorder called – state=\(String(describing: engine.recordingState), privacy: .public)")

        hideRecorderPanel()
        isMiniRecorderVisible = false

        logger.notice("dismissMiniRecorder completed")
    }

    func resetOnLaunch() async {
        guard let engine = engine else { return }
        #if SILOQUY_REDESIGN
        pendingLocaleCheck = nil
        #endif
        logger.notice("Resetting recording state on launch")
        await engine.resetRecordingSession()
        hideRecorderPanel()
        isMiniRecorderVisible = false
        miniRecorderError = nil
    }

    func cancelRecording(_ reason: RecordingCancellation = .standard) async {
        guard let engine = engine else { return }
        #if SILOQUY_REDESIGN
        guard !isCancelling else { return }
        if let check = pendingLocaleCheck {
            pendingLocaleCheck = nil
            engine.endLocaleCheck(check)
            return
        }
        isCancelling = true
        defer { isCancelling = false }
        #endif
        logger.notice("cancelRecording called")
        await engine.cancelRecording(reason)
        await dismissMiniRecorder()
    }

    // MARK: - Notification Handling

    #if SILOQUY_REDESIGN
    func reportInputTimeout(recoverable: Bool) {
        Self.showInputTimeout(recoverable: recoverable, using: .shared) { destination in
            WindowManager.shared.showMainWindow(at: destination.rawValue)
        }
    }

    static func showInputTimeout(recoverable: Bool, using notifications: NotificationManager,
                                 open: @escaping (ViewType) -> Void) {
        notifications.showNotification(
            context: .recordingResult,
            title: recoverable
                ? "Your microphone didn’t get ready in time.\nRetry the recording in History."
                : "Your microphone didn’t get ready in time. Try again.",
            type: .warning, duration: 8,
            actionButton: recoverable ? ("History", { open(.history) }) : nil,
            secondaryButton: ("Settings", { open(.audioInput) })
        )
    }
    #endif

    private func setupNotifications() {
        #if SILOQUY_REDESIGN
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInputLoss),
            name: .recordingInputLost,
            object: nil
        )
        #endif
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleToggleMiniRecorder),
            name: .toggleMiniRecorder,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDismissMiniRecorder),
            name: .dismissMiniRecorder,
            object: nil
        )
    }

    #if SILOQUY_REDESIGN
    @objc private func handleInputLoss() {
        // Never treat a disconnected microphone as an instruction to paste.
        // Block key-up and menu actions while cancellation is queued.
        guard !isCancelling, let engine,
              engine.recordingState == .recording || engine.recordingState == .starting else { return }
        if let check = pendingLocaleCheck {
            pendingLocaleCheck = nil
            engine.endLocaleCheck(check)
            NotificationManager.shared.showNotification(context: .recording, title: "Microphone disconnected.", type: .warning)
            return
        }
        isCancelling = true
        let audio = engine.recordedFile
        let startID = engine.activeRecordingStartID
        Task {
            defer { isCancelling = false }
            guard engine.activeRecordingStartID == startID,
                  engine.recordingState == .recording || engine.recordingState == .starting else { return }
            await engine.cancelRecording(.inputFailure)
            await dismissMiniRecorder()
            let canRecover = DevRetentionPolicy.current != .history(minutes: 0)
                && audio.map { FileManager.default.fileExists(atPath: $0.path) } == true
            NotificationManager.shared.showNotification(
                context: .recordingResult,
                title: "Microphone disconnected. Nothing was pasted.",
                type: .warning,
                duration: 8,
                actionButton: canRecover ? ("Open History", { [weak menuBarManager] in
                    menuBarManager?.openMainWindowAndNavigate(to: "History")
                }) : nil
            )
        }
    }
    #endif

    @objc public func handleToggleMiniRecorder() {
        logger.notice("handleToggleMiniRecorder: .toggleMiniRecorder notification received")
        Task {
            await toggleMiniRecorder()
        }
    }

    @objc public func handleDismissMiniRecorder() {
        logger.notice("handleDismissMiniRecorder: .dismissMiniRecorder notification received")
        Task {
            switch engine?.recordingState {
            case .starting, .recording, .transcribing, .enhancing:
                await cancelRecording()
            case .idle, .busy, nil:
                await dismissMiniRecorder()
            }
        }
    }
}
