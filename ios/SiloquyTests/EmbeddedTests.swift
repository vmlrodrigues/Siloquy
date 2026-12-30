import AVFoundation
import UIKit
import Testing
import Speech
@testable import Siloquy

private final class TestResources {}

private actor LoadProbe {
    private(set) var starts = 0
    enum Failure: Error { case unavailable }

    func load(failures: Int = 0) throws -> Int {
        starts += 1
        guard starts > failures else { throw Failure.unavailable }
        return starts
    }
}

@Suite(.serialized)
struct EmbeddedTests {
    @Test func rapidStopJoinsPreparationAndNextTakeReusesIt() async throws {
        let probe = LoadProbe()
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let loader = NanoModelLoader {
            let number = try await probe.load()
            started.continuation.finish()
            for await _ in gate.stream {}
            return number
        }
        await loader.prepare()
        for await _ in started.stream {}
        await loader.prepare() // Cancel and immediately start a new take.
        let stop = Task { try await loader.model() }
        gate.continuation.finish()
        let first = try await stop.value
        #expect(first.value == 1 && first.loadTime != nil)
        #expect((first.waitTime ?? -1) >= 0)
        await loader.prepare()
        let second = try await loader.model()
        #expect(second.value == 1 && second.loadTime == nil && second.waitTime == nil)
        #expect(await probe.starts == 1)
    }

    @Test func engineSwitchDiscardsUnfinishedPreparation() async throws {
        let probe = LoadProbe()
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let loader = NanoModelLoader {
            let number = try await probe.load()
            if number == 1 {
                started.continuation.finish()
                for await _ in gate.stream {}
            }
            return number
        }
        await loader.prepare()
        for await _ in started.stream {}
        await loader.unload()
        await loader.prepare()
        let fresh = try await loader.model()
        gate.continuation.finish()
        let reused = try await loader.model()
        #expect(fresh.value == 2 && reused.value == 2)
        #expect(await probe.starts == 2)
    }

    @Test func failedPreparationRetriesOnceAndDoesNotPoisonNextAttempt() async throws {
        let probe = LoadProbe()
        let loader = NanoModelLoader { try await probe.load(failures: 2) }
        await loader.prepare()
        await #expect(throws: LoadProbe.Failure.unavailable) { _ = try await loader.model() }
        #expect(await probe.starts == 2)
        let recovered = try await loader.model()
        #expect(recovered.value == 3)
        let transient = LoadProbe()
        let retry = NanoModelLoader { try await transient.load(failures: 1) }
        await retry.prepare()
        let ready = try await retry.model()
        #expect(ready.value == 2 && ready.loadTime != nil)
    }

    @Test func migrateBuildSevenWithoutRequiringHomeOrAnAppleDownload() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for old in ["", "Unknown", "TinyASR", "Cohere Nano"] {
            defaults.set(old, forKey: DictationLanguage.legacyEngineKey)
            #expect(DictationLanguage.preferred(in: defaults) == .nano(.automatic))
        }
        defaults.set("pt-PT", forKey: SpeechLanguage.key)
        defaults.set("nl", forKey: NanoLanguage.key)
        #expect(DictationLanguage.preferred(in: defaults) == .nano(.dutch))
        defaults.set("Apple Speech", forKey: DictationLanguage.legacyEngineKey)
        #expect(DictationLanguage.preferred(in: defaults) == .nano(.portuguese))
        let region = try #require(SpeechLanguage(rawValue: "hi-IN"))
        defaults.set(region.rawValue, forKey: SpeechLanguage.key)
        #expect(DictationLanguage.preferred(in: defaults) == .apple(region))
        for hint in NanoLanguage.allCases {
            DictationLanguage.nano(hint).store(in: defaults)
            #expect(DictationLanguage.preferred(in: defaults) == .nano(hint))
        }
        DictationLanguage.apple(region).store(in: defaults)
        #expect(DictationLanguage.preferred(in: defaults) == .apple(region))
        #expect(defaults.string(forKey: SpeechLanguage.key) == "hi-IN")
    }

    @Test func oldTimingsRemainReadable() throws {
        let prior = try JSONDecoder().decode(SpeechEngine.self, from: Data(#""TinyASR""#.utf8))
        #expect(prior == .tiny)
        #expect(Bundle.main.url(forResource: "Samples", withExtension: nil) == nil)
        #expect(Bundle.main.url(forResource: "nano", withExtension: nil) != nil)
        #expect(Bundle.main.url(forResource: "english", withExtension: "tzf") == nil)
    }

    @Test func nanoStartsOnAutoAndKeepsItsOwnPreference() throws {
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set("pt-PT", forKey: SpeechLanguage.key)
        #expect(NanoLanguage.preferred(in: store) == .automatic)
        store.set("unknown", forKey: NanoLanguage.key)
        #expect(NanoLanguage.preferred(in: store) == .automatic)
        for language in NanoLanguage.allCases {
            store.set(language.rawValue, forKey: NanoLanguage.key)
            #expect(NanoLanguage.preferred(in: store) == language)
            #expect(store.string(forKey: SpeechLanguage.key) == "pt-PT")
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor @Test func prepareOnlyDuringActiveNanoCapture() async throws {
        var preparations = 0
        var transcriptions = 0
        let model = DictationViewModel(testShortcut: {
            transcriptions += 1
            return "Test"
        }, save: { _ in true })
        model.simulateNanoPreparation = { [weak model] in
            #expect(model?.session.recording == true)
            preparations += 1
        }
        model.selectNanoLanguage(.automatic)
        #expect(preparations == 0)
        _ = try await model.shortcut()
        #expect(preparations == 1 && transcriptions == 0)
        await model.cancel()
        #expect(transcriptions == 0)
        model.simulateLanguagePreparation = {}
        let hindi = try #require(SpeechLanguage(rawValue: "hi-IN"))
        try await model.selectAppleLanguage(hindi, install: false)
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        #expect(preparations == 1 && transcriptions == 1)

        let gate = AsyncStream<Void>.makeStream()
        let starting = AsyncStream<Void>.makeStream()
        let failed = DictationViewModel(testShortcut: { "Test" }, save: { _ in true }, startup: {
            starting.continuation.finish()
            for await _ in gate.stream {}
        })
        failed.selectNanoLanguage(.automatic)
        failed.simulateNanoPreparation = { preparations += 1 }
        let start = Task { try await failed.shortcut() }
        for await _ in starting.stream {}
        _ = try await failed.shortcut()
        gate.continuation.finish()
        _ = try await start.value
        #expect(failed.session.idle && preparations == 1)
    }

    @MainActor @Test func shortcutRequestsOneLightTapAfterCopy() async throws {
        var cues: [UIImpactFeedbackGenerator.FeedbackStyle] = []
        let model = DictationViewModel(testShortcut: { "Example" }, save: { _ in true },
                                       playCopyCue: { cues.append($0) })
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        #expect(cues.isEmpty)
        model.confirmCopy(of: "Example")
        model.confirmCopy(of: "Example")
        #expect(cues == [.light])
    }

    @MainActor @Test func shortcutUsesSelectionUntilStopAndSeparatesTimings() async throws {
        let model = DictationViewModel(testShortcut: { "Example" }, save: { _ in true })
        model.selectNanoLanguage(.automatic)
        let region = try #require(SpeechLanguage(rawValue: "hi-IN"))
        for mode in NanoLanguage.allCases {
            model.selectNanoLanguage(mode)
            _ = try await model.shortcut()
            model.selectNanoLanguage(mode == .automatic ? .english : .automatic)
            await #expect(throws: DictationError.busy) {
                try await model.selectAppleLanguage(region, install: false)
            }
            #expect(model.selectedLanguage == .nano(mode))
            _ = try await model.shortcut()
            model.confirmCopy(of: "Example")
            let run = try #require(model.diagnostics.runs.first)
            #expect(run.languageCode == mode.rawValue && run.languageName == mode.name)
            #expect(TimingReport(runs: [run]).csv.contains(",Cohere Nano,\(mode.rawValue),Shortcut,"))
        }
        #expect(ModelComparison(model.diagnostics.runs).groups.count == NanoLanguage.allCases.count)
        model.simulateLanguagePreparation = {}
        try await model.selectAppleLanguage(region, install: false)
        #expect(model.selectedLanguage == .apple(region))
        _ = try await model.shortcut()
        model.selectNanoLanguage(.english)
        #expect(model.selectedLanguage == .apple(region))
        _ = try await model.shortcut()
        #expect(model.diagnostics.runs.first?.languageCode == region.rawValue)
        #expect(model.diagnostics.runs.first?.model == .apple)
        model.simulateLanguagePreparation = { Issue.record("Shared languages never need Apple files") }
        try await model.selectAppleLanguage(.brazilian, install: true)
        #expect(model.selectedLanguage == .nano(.portuguese))
        model.selectNanoLanguage(.automatic)
        #expect(model.selectedLanguage == .nano(.automatic))
        #expect(model.recentLanguages.prefix(2) == ["pt", "hi-IN"])
    }

    @MainActor @Test func timedStopSavesOnceWithoutHapticAndIgnoresStaleTimer() async throws {
        let store = ShortcutCheckpoint.Store(url: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { store.clear() }
        var saves = 0
        var signals = 0
        let model = DictationViewModel(testShortcut: { "Long recording" }, save: { _ in saves += 1; return true },
                                       checkpoint: store, playCopyCue: { _ in signals += 1 })
        model.selectNanoLanguage(.automatic)
        _ = try await model.shortcut()
        let id = model.session.id
        await model.warnAtLimit(id: UUID())
        #expect(!model.nearingLimit)
        await model.warnAtLimit(id: id)
        #expect(model.nearingLimit)
        await model.stopAtLimit(id: id)
        await model.stopAtLimit(id: id)
        #expect(saves == 1 && signals == 0 && !model.copyPending && !model.nearingLimit)
        #expect(model.session.idle && store.read()?.state == .limitSaved)
        #expect(model.diagnostics.runs.first?.outcome == .saved)
        await #expect(throws: DictationError.limitSaved) { _ = try await model.shortcut() }
        _ = try await model.shortcut()
        await model.warnAtLimit(id: id)
        await model.stopAtLimit(id: id)
        #expect(model.session.recording && !model.nearingLimit)
        await model.cancel()
        model.simulateLanguagePreparation = {}
        try await model.selectAppleLanguage(try #require(SpeechLanguage(rawValue: "hi-IN")), install: false)
        _ = try await model.shortcut()
        await model.warnAtLimit(id: model.session.id)
        await model.stopAtLimit(id: model.session.id)
        #expect(model.session.recording && !model.nearingLimit)
        await model.cancel()
    }

    @MainActor @Test func downloadCompletesDuringButtonRecording() async throws {
        let model = DictationViewModel(testShortcut: { "One" }, save: { _ in true })
        let next = try #require(SpeechLanguage(rawValue: "hi-IN"))
        model.selectNanoLanguage(.portuguese)
        model.simulateLanguagePreparation = { [weak model] in _ = try await model?.shortcut() }
        try await model.selectAppleLanguage(next, install: true)
        #expect(model.selectedLanguage == .nano(.portuguese) && model.switchingTo == next)
        _ = try await model.shortcut()
        #expect(model.diagnostics.runs.first?.languageCode == "pt")
        #expect(model.selectedLanguage == .apple(next))
        model.confirmCopy(of: "One")
        #expect(model.resultCopied)
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        #expect(model.diagnostics.runs.first?.languageCode == "hi-IN")
    }

    @MainActor @Test func interruptedShortcutRetainsItsOriginalLanguageHint() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let checkpoint = ShortcutCheckpoint.Store(url: folder.appendingPathComponent("recording.json"))
        let model = DictationViewModel(testShortcut: { "Example" }, save: { _ in true }, checkpoint: checkpoint)
        model.selectNanoLanguage(.automatic)
        _ = try await model.shortcut()
        #expect(checkpoint.read()?.nanoLanguage == .automatic)
        #expect(checkpoint.read()?.engine == .nano)
        await model.cancel()
        model.selectNanoLanguage(.english)
        for hint in [NanoLanguage.automatic, .dutch, .japanese, nil] {
            let record = ShortcutCheckpoint(id: UUID(), date: .now, language: .brazilian,
                                            state: .recording, nanoLanguage: hint)
            try checkpoint.put(record)
            try Data([0]).write(to: record.audioURL)
            defer { try? FileManager.default.removeItem(at: record.audioURL) }
            let outcome = await model.recoverIfNeeded()
            #expect(outcome == .interruptedSaved)
            #expect(model.diagnostics.runs.first?.nanoLanguage == (hint ?? .portuguese))
            #expect(model.selectedLanguage == .nano(.english))
        }
        let hindi = try #require(SpeechLanguage(rawValue: "hi-IN"))
        let apple = ShortcutCheckpoint(id: UUID(), date: .now, language: hindi, state: .recording, engine: .apple)
        try checkpoint.put(apple)
        try Data([0]).write(to: apple.audioURL)
        defer { try? FileManager.default.removeItem(at: apple.audioURL) }
        let recovered = await model.recoverIfNeeded()
        #expect(recovered == .interruptedSaved)
        #expect(model.diagnostics.runs.first?.model == .apple)
        #expect(model.diagnostics.runs.first?.languageCode == "hi-IN")
        #expect(model.selectedLanguage == .nano(.english))
    }
    #endif

    @Test func everyNanoLanguageUsesAnExplicitSupportedHintExceptAuto() throws {
        let fixed = NanoLanguage.allCases.filter { $0 != .automatic }
        #expect(fixed.count == 14)
        #expect(Set(fixed.map(\.rawValue)) == NanoLanguage.decoderCodes)
        for language in fixed {
            #expect(try language.decoderHint()?.rawValue == language.rawValue)
        }
        #expect(try NanoLanguage.automatic.decoderHint() == nil)
    }

    @Test func unreadableAudioDoesNotExportAPathOrModelError() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await NanoTranscriber().transcribe(url, language: .english)
            Issue.record("Missing audio unexpectedly succeeded")
        } catch let error as NanoTranscriber.Failure {
            #expect(error.point == .audio)
        }
    }

    @Test(.enabled("An offline English Apple Speech asset is required") { await hasEnglishSpeech() })
    @MainActor func checkInstalledAppleSpeech() async throws {
        let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
        let language = try #require(installed.compactMap(SpeechLanguage.init(rawValue:)).first { $0.rawValue.hasPrefix("en-") })
        let dir = try #require(Bundle(for: TestResources.self).resourceURL)
        let locale = try await SpeechTranscriptionService.prepare(language, install: false)
        let text = try await SpeechTranscriptionService().transcribeFile(dir.appendingPathComponent("en-tech.wav"), locale: locale)
        #expect(!text.isEmpty)
    }

    @Test func timedRecordingLeavesHeadroomForRealAACPadding() throws {
        #expect(NanoRecordingLimit.stopTime == "29:59")
        #expect(NanoRecordingLimit.stopAfter - NanoRecordingLimit.warnAfter == 60)
        let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
        let silence = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000))
        silence.frameLength = 16_000
        silence.floatChannelData![0].initialize(repeating: 0, count: 16_000)
        for _ in 0..<Int(NanoRecordingLimit.stopAfter) { try file.write(from: silence) }
        file.close()
        let frames = try AVAudioFile(forReading: url).length
        #expect(frames >= 1799 * 16_000 && frames <= NanoRecordingLimit.maximumFrames)
        #expect(1801 * 16_000 > NanoRecordingLimit.maximumFrames)
    }

    @Test func transcribeAACRecordingsInBothLanguages() async throws {
        let dir = try #require(Bundle(for: TestResources.self).resourceURL)
        for (sample, language, keyword) in [("en-tech", NanoLanguage.english, "merge request"),
                                           ("pt-simple", .portuguese, "mercado")] {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent(sample + ".wav"))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            let audio = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ])
            try audio.write(from: buffer)
            audio.close()
            let transcriber = NanoTranscriber()
            await transcriber.models.prepare()
            let first = try await transcriber.transcribe(url, language: language)
            #expect(first.text.lowercased().contains(keyword))
            #expect((first.loadTime ?? 0) > 0)
            #expect((first.waitTime ?? -1) >= 0)
            #expect(first.recognitionTime > 0)
            await transcriber.models.prepare()
            let repeatRun = try await transcriber.transcribe(url, language: .automatic)
            #expect(repeatRun.loadTime == nil && repeatRun.waitTime == nil)
            #expect(repeatRun.recognitionTime > 0)
            #expect(repeatRun.text.lowercased().contains(keyword))
        }
    }
}

private func hasEnglishSpeech() async -> Bool {
    guard SpeechTranscriber.isAvailable else { return false }
    let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
    return installed.contains { $0.hasPrefix("en-") }
}
