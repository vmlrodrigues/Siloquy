import Foundation
import Speech
import AVFoundation

/// Apple owns the files. Give up only our own unused reservations, and
/// only when iOS cannot reserve the requested offline language.
struct SpeechReservations {
    let reserved: [Locale]
    let capacity: Int

    func releaseCandidates(for target: Locale, protecting protected: Set<String>, recent: [String]) throws -> [Locale] {
        let key = target.identifier(.bcp47)
        if reserved.contains(where: { $0.identifier(.bcp47) == key }) || reserved.count < capacity { return [] }
        let unused = reserved.filter { !protected.contains($0.identifier(.bcp47)) }
        guard capacity > 0, unused.count > reserved.count - capacity else { throw DictationError.languageCapacity }
        func rank(_ locale: Locale) -> Int { recent.firstIndex(of: locale.identifier(.bcp47)) ?? Int.max }
        return unused.sorted { rank($0) > rank($1) }
    }
}

/// On-device speech-to-text via iOS 26's SpeechAnalyzer / SpeechTranscriber.
/// Captures the mic with AVAudioEngine, feeds converted buffers into the
/// analyzer, and publishes a live (volatile) partial plus the finalized text.
@MainActor
final class SpeechTranscriptionService: ObservableObject {

    @Published private(set) var volatileText: String = ""
    @Published private(set) var finalizedText: String = ""
    @Published private(set) var lastError: String?

    private var hasTap = false
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private let audioEngine = AVAudioEngine()
    private var analyzerFormat: AVAudioFormat?

    #if DEBUG && targetEnvironment(simulator)
    // Per-launch inventory. A successful simulated download must also be
    // visible when the user reopens the sheet during the same walkthrough.
    static var testInstalledLanguages: Set<String> = ["en-AU", "de-DE", "hi-IN"]
    #endif

    static func languageChoices() async -> [LanguageChoice] {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            return LanguageChoice.apple(supported: ["en-AU", "pt-PT", "fr-FR", "de-DE", "hi-IN", "ta-IN"].map { Locale(identifier: $0) },
                                        installed: testInstalledLanguages.map { Locale(identifier: $0) })
        }
        #endif
        guard SpeechTranscriber.isAvailable else { return [] }
        return await LanguageChoice.apple(supported: SpeechTranscriber.supportedLocales,
                                          installed: SpeechTranscriber.installedLocales)
    }

    /// Only install speech assets in response to an explicit foreground action.
    static func locale(for language: SpeechLanguage) async throws -> Locale {
        guard SpeechTranscriber.isAvailable,
              let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.rawValue)),
              match.identifier(.bcp47) == language.rawValue else { throw DictationError.unsupported }
        return match
    }

    static func isInstalled(_ locale: Locale) async -> Bool {
        await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    static func preparationError(_ error: Error, fallback: DictationError) -> DictationError {
        if let speech = error as? SFSpeechError {
            switch speech.code {
            case .tooManyAssetLocalesAllocated: return .languageCapacity
            case .cannotAllocateUnsupportedLocale: return .unsupported
            case .assetLocaleNotAllocated, .noModel: return .language
            default: break
            }
        }
        if error is URLError { return .languageDownload }
        return fallback
    }

    static func prepare(_ language: SpeechLanguage, install: Bool, protecting protected: Set<String> = [],
                        recent: [String] = [], current: () -> Bool = { true }) async throws -> Locale {
        let locale = try await locale(for: language)
        if await isInstalled(locale) { return locale }
        guard install else { throw DictationError.language }
        let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let inventory = SpeechReservations(reserved: await AssetInventory.reservedLocales,
                                           capacity: AssetInventory.maximumReservedLocales)
        let candidates = try inventory.releaseCandidates(for: locale, protecting: protected, recent: recent)
        for unused in candidates {
            let reservations = await AssetInventory.reservedLocales
            try Task.checkCancellation()
            guard current() else { throw CancellationError() }
            if reservations.count < inventory.capacity || reservations.contains(locale) { break }
            guard reservations.contains(unused) else { continue }
            await AssetInventory.release(reservedLocale: unused)
        }
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
        let request: AssetInstallationRequest?
        do {
            request = try await AssetInventory.assetInstallationRequest(supporting: [module])
        } catch {
            let reason = preparationError(error, fallback: .language)
            guard reason == .language else { throw reason }
            let reserved = await AssetInventory.reservedLocales
            if reserved.count >= AssetInventory.maximumReservedLocales,
               !reserved.contains(where: { $0.identifier(.bcp47) == language.rawValue }) {
                throw DictationError.languageCapacity
            }
            throw DictationError.language
        }
        do {
            guard current() else { throw CancellationError() }
            try Task.checkCancellation()
            try await request?.downloadAndInstall()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw preparationError(error, fallback: .languageDownload)
        }
        guard await isInstalled(locale) else { throw DictationError.language }
        return locale
    }

    /// Finalized text plus the current volatile fragment, for a live preview.
    var combinedText: String {
        switch (finalizedText.isEmpty, volatileText.isEmpty) {
        case (true, _):  return volatileText
        case (_, true):  return finalizedText
        default:         return finalizedText + " " + volatileText
        }
    }

    static func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    func start(locale: Locale, didStart: () -> Void) async throws {
        finalizedText = ""
        volatileText = ""
        lastError = nil

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        )
        self.transcriber = transcriber


        analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        resultsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters)
                    if result.isFinal {
                        self.volatileText = ""
                        self.appendFinal(piece)
                    } else {
                        self.volatileText = piece
                    }
                }
            } catch {
                self.lastError = error.localizedDescription
            }
        }

        try configureAudioSession()
        try startAudioEngine(target: analyzerFormat, continuation: continuation)
        didStart()
        try await analyzer.start(inputSequence: stream)
    }

    func stop(discard: Bool = false) async throws -> String {
        if hasTap { audioEngine.inputNode.removeTap(onBus: 0); hasTap = false }
        if audioEngine.isRunning { audioEngine.stop() }
        inputContinuation?.finish()
        inputContinuation = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        defer {
            analyzer = nil
            transcriber = nil
            resultsTask = nil
            finalizedText = ""
            volatileText = ""
        }
        do {
            if discard { await analyzer?.cancelAndFinishNow() }
            else { try await analyzer?.finalizeAndFinishThroughEndOfInput() }
            // Final results may arrive after the last mic buffer. Drain before resetting.
            await resultsTask?.value
            if lastError != nil && !discard { throw DictationError.transcription }
            return finalizedText
        } catch {
            resultsTask?.cancel()
            await analyzer?.cancelAndFinishNow()
            await resultsTask?.value
            throw error
        }
    }

    // MARK: - Private

    private func appendFinal(_ piece: String) {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        finalizedText = finalizedText.isEmpty ? trimmed : finalizedText + " " + trimmed
        volatileText = ""
    }

    /// Transcribe a recorded audio file on-device. The background dictation path
    /// records to a file (the live mic engine can't start backgrounded) and calls
    /// this on stop. Reuses the same on-device model as the live path — no extra
    /// permission prompt.
    func transcribeFile(_ url: URL, locale: Locale) async throws -> String {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: []
        )

        let audioFile = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task { () -> String in
            var text = ""
            for try await result in transcriber.results {
                let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { text = text.isEmpty ? piece : text + " " + piece }
            }
            return text
        }

        do {
            if let end = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                throw DictationError.noSpeech
            }
            return try await collector.value
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            if error is SFSpeechError {
                throw Self.preparationError(error, fallback: .transcription)
            }
            throw error
        }
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
    }

    /// Installs the mic tap. The closure captures only local values (not `self`)
    /// so it can run on the realtime audio thread without actor hops.
    private func startAudioEngine(target: AVAudioFormat?,
                                  continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        let input = audioEngine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0, let target,
              let converter = AVAudioConverter(from: inputFormat, to: target) else { throw DictationError.recording }

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            let ratio = target.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1024
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

            var error: NSError?
            var supplied = false
            converter.convert(to: converted, error: &error) { _, statusPtr in
                if supplied { statusPtr.pointee = .noDataNow; return nil }
                supplied = true
                statusPtr.pointee = .haveData
                return buffer
            }
            if error == nil, converted.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: converted))
            }
        }

        hasTap = true
        audioEngine.prepare()
        try audioEngine.start()
    }
}
