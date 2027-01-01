import Foundation
import SwiftUI
import AVFoundation
import SwiftData
import AppKit
import os

@MainActor
class VoiceInkEngine: NSObject, ObservableObject {
    @Published var recordingState: RecordingState = .idle {
        didSet {
            #if SILOQUY_REDESIGN
            if oldValue != recordingState { recorderReadout.transition(to: recordingState) }
            #endif
        }
    }
    @Published var shouldCancelRecording = false
    #if SILOQUY_REDESIGN
    // Partial words refresh just the recorder, not every window observing this engine.
    let recorderReadout = RecorderReadout()
    var partialTranscript: String {
        get { recorderReadout.transcript }
        set { recorderReadout.transcript = newValue }
    }
    #else
    var partialTranscript: String = ""
    #endif
    var currentSession: TranscriptionSession?
    private(set) var activeRecordingStartID: UUID?
    private var activePipelineTranscriptionID: UUID?
    private var canceledPipelineTranscriptionIDs = Set<UUID>()

    let recorder: Recorder
    var recordedFile: URL? = nil
    #if SILOQUY_REDESIGN
    private let recordingCleanup: TranscriptionAutoCleanupService
    private var pendingOutputToggle: (startID: UUID, taps: Int)?
    private var startingInput: RecordingInput?
    #else
    let recordingsDirectory: URL
    #endif

    // Injected managers
    let whisperModelManager: WhisperModelManager
    let transcriptionModelManager: TranscriptionModelManager
    weak var recorderUIManager: RecorderUIManager?

    let modelContext: ModelContext
    internal let serviceRegistry: TranscriptionServiceRegistry
    let enhancementService: AIEnhancementService?
    let pipeline: TranscriptionPipeline

    let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "VoiceInkEngine")

    init(
        modelContext: ModelContext,
        whisperModelManager: WhisperModelManager,
        transcriptionModelManager: TranscriptionModelManager,
        enhancementService: AIEnhancementService? = nil,
        recorder: Recorder? = nil,
        recordingCleanup: TranscriptionAutoCleanupService? = nil
    ) {
        self.recorder = recorder ?? Recorder()
        self.modelContext = modelContext
        self.whisperModelManager = whisperModelManager
        self.transcriptionModelManager = transcriptionModelManager
        self.enhancementService = enhancementService

        #if SILOQUY_REDESIGN
        // The retention service creates the appropriate directory for each take.
        self.recordingCleanup = recordingCleanup ?? .shared
        #else
        let appSupportDirectory = AppContainer.supportDirectory
        self.recordingsDirectory = appSupportDirectory.appendingPathComponent("Recordings")
        #endif

        self.serviceRegistry = TranscriptionServiceRegistry(
            modelProvider: whisperModelManager,
            modelsDirectory: whisperModelManager.modelsDirectory,
            modelContext: modelContext
        )
        self.pipeline = TranscriptionPipeline(
            modelContext: modelContext,
            serviceRegistry: serviceRegistry,
            enhancementService: enhancementService
        )

        super.init()

        setupNotifications()
        #if !SILOQUY_REDESIGN
        createRecordingsDirectoryIfNeeded()
        #endif
    }

    #if !SILOQUY_REDESIGN
    private func createRecordingsDirectoryIfNeeded() {
        do {
            try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            logger.error("❌ Error creating recordings directory: \(error.localizedDescription, privacy: .public)")
        }
    }
    #endif

    func getEnhancementService() -> AIEnhancementService? {
        return enhancementService
    }

    // MARK: - Toggle Record

    #if SILOQUY_REDESIGN
    // Apple Speech may begin checking its locale before the recorder opens.
    // A gesture during that check belongs to the same upcoming take.
    func beginLocaleCheck() -> UUID {
        let id = UUID()
        activeRecordingStartID = id
        pendingOutputToggle = nil
        recordingState = .starting
        return id
    }

    func endLocaleCheck(_ id: UUID) {
        guard activeRecordingStartID == id else { return }
        activeRecordingStartID = nil
        pendingOutputToggle = nil
        recordingState = .idle
    }

    /// An output modifier can be tapped while the input device is opening.
    /// Wait for the per-take default and a successful start before applying it.
    func toggleRecordingOutput(for startID: UUID) {
        guard activeRecordingStartID == startID else { return }
        switch recordingState {
        case .starting:
            pendingOutputToggle = (startID, (pendingOutputToggle?.taps ?? 0) + 1)
        case .recording:
            enhancementService?.toggleRecordingRefinement()
        default:
            break
        }
    }
    #endif

    func toggleRecord(afterLocaleCheck check: UUID? = nil) async {
        logger.notice("toggleRecord called – state=\(String(describing: self.recordingState), privacy: .public)")

        if recordingState == .starting {
            logger.notice("toggleRecord: cancelling in-flight recording start")
            await cancelRecording(.stopDuringStartup)
            return
        }

        if recordingState == .recording {
            activeRecordingStartID = nil
            #if !SILOQUY_REDESIGN
            partialTranscript = ""
            #endif
            recordingState = .transcribing
            #if SILOQUY_REDESIGN
            // #109. This stop owns the file until the device has closed it.
            let recordedFile = self.recordedFile
            #endif
            await recorder.stopRecording()

            if let recordedFile {
                if !shouldCancelRecording {
                    let transcription = makeRecordingTranscription(
                        for: recordedFile,
                        text: "",
                        duration: 0,
                        transcriptionStatus: .pending
                    )
                    #if SILOQUY_REDESIGN
                    if recordingCleanup.shouldDiscardRecording(at: recordedFile) {
                        recordingCleanup.invalidateLastDictation(in: modelContext)
                        // The pipeline can count the session without saving
                        // the pending record or the eventual text to History.
                        await runPipeline(on: transcription, audioURL: recordedFile, discardAudio: true)
                        return
                    }
                    #endif
                    modelContext.insert(transcription)
                    try? modelContext.save()
                    NotificationCenter.default.post(name: .transcriptionCreated, object: transcription)

                    await runPipeline(on: transcription, audioURL: recordedFile)
                } else {
                    #if SILOQUY_REDESIGN
                    await finishStoppedCancellation(file: recordedFile)
                    #else
                    await finishActiveRecorderCancellation()
                    #endif
                }
            } else {
                cancelCurrentSession()
                if !shouldCancelRecording {
                    logger.error("❌ No recorded file found after stopping recording")
                }
                #if SILOQUY_REDESIGN
                await finishStoppedCancellation(file: nil)
                #else
                recordingState = .idle
                await cleanupResources()
                #endif
            }
        } else {
            logger.notice("toggleRecord: entering start-recording branch")
            #if SILOQUY_REDESIGN
            guard recordingState == .idle else { return }
            guard !AudioTranscriptionManager.shared.isProcessingAudio else {
                NotificationManager.shared.showNotification(context: .recording, title: "Finish transcribing files before dictating.", type: .warning)
                return
            }
            guard !DictationLanguageManager.shared.isPreparingOffline else {
                NotificationManager.shared.showNotification(context: .recording, title: "Wait for offline setup to finish before dictating.", type: .warning)
                return
            }
            #endif
            guard transcriptionModelManager.currentTranscriptionModel != nil else {
                NotificationManager.shared.showNotification(context: .recording, title: "No AI Model Selected", type: .error)
                return
            }
            activePipelineTranscriptionID = nil
            shouldCancelRecording = false
            partialTranscript = ""

            #if SILOQUY_REDESIGN
            // Key-up can already be queued when the press reaches the main
            // actor. Publish the start before yielding to the hardware task.
            let startID = check ?? UUID()
            recorder.beginDictation()
            activeRecordingStartID = startID
            if pendingOutputToggle?.startID != startID { pendingOutputToggle = nil }
            recordingState = .starting
            #endif
            requestRecordPermission { [self] granted in
                if granted {
                    Task { @MainActor [self] in
                        #if SILOQUY_REDESIGN
                        guard self.activeRecordingStartID == startID else { return }
                        #else
                        let startID = UUID()
                        self.activeRecordingStartID = startID
                        #endif

                        do {
                            #if SILOQUY_REDESIGN
                            let permanentURL = try self.recordingCleanup.recordingURL(for: self.recordingCleanup.policy)
                            #else
                            let fileName = "\(UUID().uuidString).wav"
                            let permanentURL = self.recordingsDirectory.appendingPathComponent(fileName)
                            #endif
                            self.recordedFile = permanentURL

                            #if SILOQUY_REDESIGN
                            let input = RecordingInput { [weak self] input in
                                Task { @MainActor [weak self] in
                                    guard let self, self.activeRecordingStartID == startID,
                                          self.recordingState == .starting else { return }
                                    self.recorderReadout.watchStartup(of: input)
                                }
                            }
                            self.startingInput = input
                            self.enhancementService?.applyPerDictationEnhancementDefault()
                            #else
                            let input = RecordingInput()
                            self.recordingState = .starting
                            #endif
                            self.logger.notice("toggleRecord: state=starting, starting audio hardware")
                            try await self.recorder.startRecording(toOutputFile: permanentURL, input: input)
                            try await input.waitUntilReady(retryBluetooth: { route in
                                try await self.recorder.retryBluetoothStart(input, route: route)
                            }) {
                                self.activeRecordingStartID == startID && !self.shouldCancelRecording
                            }

                            guard self.activeRecordingStartID == startID,
                                  self.recorderUIManager?.isMiniRecorderVisible ?? false,
                                  !self.shouldCancelRecording else {
                                #if SILOQUY_REDESIGN
                                // A normal cancellation already owns its file.
                                // If only the panel vanished, cancel this start
                                // through the same retention-aware path.
                                if self.activeRecordingStartID == startID {
                                    await self.cancelRecording()
                                }
                                #else
                                let shouldKeepRecordingFile = self.shouldCancelRecording
                                if self.activeRecordingStartID == startID {
                                    await self.recorder.stopRecording()
                                    if !shouldKeepRecordingFile {
                                        self.recordedFile = nil
                                    }
                                    self.recordingState = .idle
                                    self.activeRecordingStartID = nil
                                }
                                #endif
                                return
                            }

                            #if SILOQUY_REDESIGN
                            self.startingInput = nil
                            if let pending = self.pendingOutputToggle, pending.startID == startID {
                                self.pendingOutputToggle = nil
                                self.enhancementService?.toggleRecordingRefinement(taps: pending.taps)
                            }
                            #endif
                            self.recordingState = .recording
                            self.recorder.signalReady()
                            self.logger.notice("toggleRecord: recording started successfully, state=recording")

                            #if !SILOQUY_REDESIGN
                            // A trigger word can still enable enhancement later in this dictation.
                            self.enhancementService?.applyPerDictationEnhancementDefault()
                            #endif

                            if self.recordingState == .recording,
                               let model = self.transcriptionModelManager.currentTranscriptionModel {
                                let session = self.serviceRegistry.createSession(
                                    for: model,
                                    onPartialTranscript: { [weak self] partial in
                                        guard let self, self.recordingState == .recording else { return }
                                        #if SILOQUY_REDESIGN
                                        guard self.activeRecordingStartID == startID else { return }
                                        #endif
                                        if self.partialTranscript != partial { self.partialTranscript = partial }
                                    }
                                )
                                self.currentSession = session
                                let realCallback = try await session.prepare(model: model)

                                #if SILOQUY_REDESIGN
                                guard self.activeRecordingStartID == startID else { return }
                                #endif
                                input.connect(to: realCallback)
                            }

                            Task { @MainActor [weak self] in
                                guard let self else { return }

                                if let model = self.transcriptionModelManager.currentTranscriptionModel,
                                   model.provider == .whisper {
                                    if let localWhisperModel = self.whisperModelManager.availableModels.first(where: { $0.name == model.name }),
                                       self.whisperModelManager.whisperContext == nil {
                                        do {
                                            try await self.whisperModelManager.loadModel(localWhisperModel)
                                        } catch {
                                            self.logger.error("❌ Model loading failed: \(error.localizedDescription, privacy: .public)")
                                        }
                                    }
                                } else if let fluidAudioModel = self.transcriptionModelManager.currentTranscriptionModel as? FluidAudioModel {
                                    try? await self.serviceRegistry.fluidAudioTranscriptionService.loadModel(for: fluidAudioModel)
                                }
                            }

                        } catch {
                            #if SILOQUY_REDESIGN
                            guard self.activeRecordingStartID == startID else { return }
                            if case RecordingInput.Failure.timedOut = error {
                                self.logger.warning("Microphone startup timed out waiting for audio")
                                await self.recorderUIManager?.cancelRecording(.noInput)
                                return
                            }
                            self.logger.error("❌ Failed to start recording: \(error.localizedDescription, privacy: .public)")
                            // Preparing the transcription session can fail
                            // after audio capture has already started.
                            await self.recorderUIManager?.cancelRecording(.inputFailure)
                            NotificationManager.shared.showNotification(context: .recordingResult, title: "Recording failed to start", type: .error)
                            #else
                            self.recordingState = .idle
                            self.recordedFile = nil
                            self.activeRecordingStartID = nil
                            NotificationManager.shared.showNotification(context: .recordingResult, title: "Recording failed to start", type: .error)
                            self.logger.notice("toggleRecord: calling dismissMiniRecorder from error handler")
                            await self.recorderUIManager?.dismissMiniRecorder()
                            #endif
                        }
                    }
                } else {
                    logger.error("❌ Recording permission denied.")
                }
            }
        }
    }

    private func requestRecordPermission(response: @escaping (Bool) -> Void) {
        response(true)
    }

    // MARK: - Pipeline Dispatch

    private func runPipeline(on transcription: Transcription, audioURL: URL, discardAudio: Bool = false) async {
        #if SILOQUY_REDESIGN
        var needsDiscard = discardAudio
        func discardWorkingCopy() {
            guard needsDiscard else { return }
            needsDiscard = false
            recordingCleanup.discardRecording(at: audioURL)
        }
        var discarded = false
        defer {
            discardWorkingCopy()
            if !discarded {
                NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)
                if !discardAudio { recordingCleanup.finishedRecording(at: audioURL) }
            }
        }
        #endif
        guard let model = transcriptionModelManager.currentTranscriptionModel else {
            transcription.text = "Transcription Failed: No model selected"
            transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
            try? modelContext.save()
            #if SILOQUY_REDESIGN
            await recorderUIManager?.dismissMiniRecorder()
            pipeline.reportRecognitionFailure(transcription, "Set up your dictation language.")
            cancelCurrentSession()
            recordedFile = nil
            #endif
            recordingState = .idle
            return
        }

        let session = currentSession
        let transcriptionID = transcription.id
        activePipelineTranscriptionID = transcriptionID
        await pipeline.run(
            transcription: transcription,
            audioURL: audioURL,
            model: model,
            session: session,
            onFinish: { [weak self] result in
                #if SILOQUY_REDESIGN
                guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                self.recorder.feedback.finish(result)
                #endif
            },
            onDiscard: {
                #if SILOQUY_REDESIGN
                discarded = true
                if !discardAudio {
                    recordingCleanup.discardAttempt(transcription, id: transcriptionID, at: audioURL)
                }
                #endif
            },
            onStateChange: { [weak self] state in
                guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                self.recordingState = state
            },
            shouldCancel: { [weak self] in
                guard let self else { return false }
                return self.canceledPipelineTranscriptionIDs.contains(transcriptionID)
                    || (self.activePipelineTranscriptionID == transcriptionID && self.shouldCancelRecording)
            },
            onCancel: { [weak self, session] in
                guard let self else { return }
                self.cancelPipelineSession(transcriptionID: transcriptionID, session: session)
            },
            onDismiss: { [weak self] in
                #if SILOQUY_REDESIGN
                // A Copy or Discard alert can stay open indefinitely.
                // Only the words should survive until the user decides.
                discardWorkingCopy()
                #endif
                guard let self, self.activePipelineTranscriptionID == transcriptionID else { return }
                #if SILOQUY_REDESIGN
                self.recorderReadout.clear()
                #endif
                await self.recorderUIManager?.dismissMiniRecorder()
            }
        )

        defer { canceledPipelineTranscriptionIDs.remove(transcriptionID) }
        guard activePipelineTranscriptionID == transcriptionID else { return }
        await cleanupResources()
        #if SILOQUY_REDESIGN
        // Cancellation may have freed the recorder for a new take during cleanup.
        guard activePipelineTranscriptionID == transcriptionID else { return }
        #endif
        activePipelineTranscriptionID = nil
        currentSession = nil
        recordedFile = nil
        shouldCancelRecording = false
        if recordingState == .transcribing || recordingState == .enhancing || recordingState == .busy {
            recordingState = .idle
        }
    }

    // MARK: - Cancellation

    func cancelRecording(_ reason: RecordingCancellation = .standard) async {
        logger.notice("cancelRecording called – state=\(String(describing: self.recordingState), privacy: .public)")

        #if SILOQUY_REDESIGN
        if reason == .cancelShortcut, recordingState != .idle, recordingState != .busy {
            recorder.feedback.finish(.noWords)
        }
        #endif
        switch recordingState {
        case .starting, .recording:
            requestRecordingCancellation()
            #if SILOQUY_REDESIGN
            if reason != .interruptedShortcut {
                recordingCleanup.invalidateLastDictation(in: modelContext)
            }
            let input = startingInput
            startingInput = nil
            activeRecordingStartID = nil
            pendingOutputToggle = nil
            recordingState = .busy
            let file = recordedFile
            await recorder.stopRecording()
            let stalled = reason == .noInput || reason == .stopDuringStartup
            let captured = stalled && input?.hasBufferedSignal == true
            let saved = await finishStoppedCancellation(file: file, recover: captured || reason == .inputFailure)
            if reason == .noInput || captured {
                recorderUIManager?.reportInputTimeout(recoverable: saved)
            }
            #else
            await finishActiveRecorderCancellation()
            #endif
        case .transcribing, .enhancing:
            requestRecordingCancellation()
            partialTranscript = ""
            #if SILOQUY_REDESIGN
            // Before recognition starts, toggleRecord is still awaiting the
            // microphone. Only that caller can finish the stop and return to idle.
            if activePipelineTranscriptionID == nil {
                recordingCleanup.invalidateLastDictation(in: modelContext)
                recordingState = .busy
                return
            }
            // The running pipeline owns its URL. An immediate cancellation of
            // the next start must not inherit it before allocating a new file.
            recordedFile = nil
            #endif
            recordingState = .idle
        case .idle, .busy:
            #if SILOQUY_REDESIGN
            guard recordingState != .busy else { return }
            #endif
            partialTranscript = ""
            shouldCancelRecording = false
            recordingState = .idle
        }
    }

    func resetRecordingSession() async {
        cancelCurrentSession()
        #if SILOQUY_REDESIGN
        startingInput = nil
        #endif
        activeRecordingStartID = nil
        activePipelineTranscriptionID = nil
        canceledPipelineTranscriptionIDs.removeAll()
        shouldCancelRecording = false
        partialTranscript = ""
        await recorder.stopRecording()
        #if SILOQUY_REDESIGN
        if let recordedFile { recordingCleanup.finishedRecording(at: recordedFile) }
        #endif
        recordedFile = nil
        recordingState = .idle
        await cleanupResources()
    }

    private func requestRecordingCancellation() {
        shouldCancelRecording = true

        if (recordingState == .transcribing || recordingState == .enhancing),
           let activePipelineTranscriptionID {
            canceledPipelineTranscriptionIDs.insert(activePipelineTranscriptionID)
        }

        cancelCurrentSession()
    }

    #if SILOQUY_REDESIGN
    @discardableResult
    private func finishStoppedCancellation(file: URL?, recover: Bool = false) async -> Bool {
        var saved = false
        if let file {
            if recover { saved = await saveInterruptedRecording(at: file) }
            if recover && !recordingCleanup.shouldDiscardRecording(at: file) {
                recordingCleanup.finishedRecording(at: file)
            } else {
                recordingCleanup.discardRecording(at: file)
            }
        }
        recordedFile = nil
        partialTranscript = ""
        await cleanupResources()
        shouldCancelRecording = false
        recordingState = .idle
        return saved
    }
    #else
    private func finishActiveRecorderCancellation() async {
        activeRecordingStartID = nil
        await recorder.stopRecording()
        if let recordedFile { await saveInterruptedRecording(at: recordedFile) }
        recordedFile = nil
        partialTranscript = ""
        recordingState = .idle
        await cleanupResources()
    }
    #endif

    @discardableResult
    private func saveInterruptedRecording(at recordedFile: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: recordedFile.path) else { return false }

        let duration = await AudioFileMetadata.duration(for: recordedFile)
        #if SILOQUY_REDESIGN
        guard !recordingCleanup.shouldDiscardRecording(at: recordedFile) else { return false }
        let transcription = makeRecordingTranscription(
            for: recordedFile, text: "Transcription Failed: Recording interrupted.",
            duration: duration, transcriptionStatus: .failed
        )
        #else
        let transcription = makeRecordingTranscription(
            for: recordedFile,
            text: Transcription.canceledTranscriptionText,
            duration: duration,
            transcriptionStatus: .canceled
        )
        #endif

        modelContext.insert(transcription)

        do {
            try modelContext.save()
            NotificationCenter.default.post(name: .transcriptionCreated, object: transcription)
            return true
        } catch {
            logger.error("Failed to save interrupted recording")
            return false
        }
    }

    private func makeRecordingTranscription(
        for audioURL: URL,
        text: String,
        duration: TimeInterval,
        transcriptionStatus: TranscriptionStatus
    ) -> Transcription {
        let item = Transcription(
            text: text,
            duration: duration,
            audioFileURL: audioURL.absoluteString,
            transcriptionModelName: transcriptionModelManager.currentTranscriptionModel?.displayName,
            transcriptionStatus: transcriptionStatus
        )
        #if SILOQUY_REDESIGN
        // Capture the live selection even when cancellation skips the pipeline.
        item.recordDictation(source: DictationLanguageManager.shared.current,
                             action: enhancementService?.output(for: .recording))
        #endif
        return item
    }

    // MARK: - Resource Cleanup

    private func cancelPipelineSession(transcriptionID: UUID, session: TranscriptionSession?) {
        session?.cancel()

        guard activePipelineTranscriptionID == transcriptionID else {
            logger.notice("Skipping stale pipeline cleanup")
            return
        }

        currentSession = nil
    }

    private func cancelCurrentSession() {
        currentSession?.cancel()
        currentSession = nil
    }

    func cleanupResources() async {
        #if SILOQUY_REDESIGN
        // A language switch queues cleanup. A new take can already own the
        // recorder when that task gets a turn on the main actor.
        guard recordingState != .starting, recordingState != .recording else { return }
        let pipelineID = activePipelineTranscriptionID
        #endif
        logger.notice("cleanupResources: releasing model resources")
        activeRecordingStartID = nil
        await whisperModelManager.cleanupResources()
        #if SILOQUY_REDESIGN
        guard activePipelineTranscriptionID == pipelineID,
              recordingState != .starting, recordingState != .recording else { return }
        #endif
        await serviceRegistry.cleanup()
        logger.notice("cleanupResources: completed")
    }

    // MARK: - Notification Handling

    func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLicenseStatusChanged),
            name: .licenseStatusChanged,
            object: nil
        )
        #if !SILOQUY_REDESIGN
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePromptChange),
            name: .promptDidChange,
            object: nil
        )
        #endif
    }

    @objc func handleLicenseStatusChanged() {
        pipeline.licenseViewModel = LicenseViewModel()
    }

    #if !SILOQUY_REDESIGN
    @objc func handlePromptChange() {
        Task {
            let currentPrompt = UserDefaults.standard.string(forKey: "TranscriptionPrompt")
                ?? whisperModelManager.whisperPrompt.transcriptionPrompt
            if let context = whisperModelManager.whisperContext {
                await context.setPrompt(currentPrompt)
            }
        }
    }
    #endif
}

enum AudioFileMetadata {
    static func duration(for url: URL) async -> TimeInterval {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        let seconds = CMTimeGetSeconds(duration)
        return seconds.isFinite ? seconds : 0
    }
}
