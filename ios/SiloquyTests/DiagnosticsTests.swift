import Foundation
import SwiftData
import Testing
@testable import Siloquy

@MainActor
struct DiagnosticsTests {
    private let t = ContinuousClock.now

    private func timer(_ model: SpeechEngine = .apple, mode: OutputMode = .original,
                       route: DictationMetrics.Route = .shortcut, date: Date = .now) -> DictationTimer {
        var timer = DictationTimer(id: UUID(), model: model, language: .australian,
                                   route: route, mode: mode, now: t, date: date)
        timer.started(at: t + .milliseconds(200))
        timer.stopped(at: t + .seconds(10))
        return timer
    }

    @Test func firstLoadAndRefinementHaveDistinctStopBasedTimings() throws {
        var timer = timer(.tiny, mode: .refined)
        timer.stopped(at: t + .seconds(11)) // A duplicate stop must not reset the clock.
        timer.recognized(loadTime: 0.5, recognitionTime: 0.375)
        timer.rawReady(at: t + .seconds(11))
        timer.refining(at: t + .milliseconds(11100))
        timer.refined(success: true, at: t + .milliseconds(11500))
        timer.saved(at: .now)
        let store = DiagnosticSessions(url: nil)
        store.record(timer, stage: .handoff, at: t + .milliseconds(11600))
        store.confirm(UUID())
        let sent = try #require(store.runs.first)
        #expect(sent.startup == 0.2 && sent.recording == 9.8)
        #expect(sent.load == .loaded && sent.modelLoad == 0.5 && sent.recognition == 0.375)
        #expect(sent.output == .refined && sent.refinement == 0.4)
        #expect(sent.stopToRaw == 1 && sent.stopToReady == 1.5 && sent.stopToHandoff == 1.6)
        #expect(sent.outcome == .unconfirmed && sent.stopToCopy == nil && !sent.comparable)
        store.confirm(sent.id, at: t + .seconds(14))
        store.confirm(sent.id, at: t + .seconds(19))
        let confirmed = try #require(store.runs.first)
        #expect(confirmed.comparable && confirmed.stopToCopy == 4)
        #expect(confirmed.handoffToCopy == 2.4)
        #expect(store.runs.count == 1)
    }

    @Test func appleFinalisationAndReusedModelsNeverInventLoadTime() {
        var live = timer(route: .app)
        live.recognizing(at: t + .seconds(10))
        live.rawReady(at: t + .milliseconds(10125))
        live.copied(at: t + .milliseconds(10250))
        let sample = live.finished(.ready, failure: nil, interrupted: false)
        #expect(sample.streamed && sample.recognition == 0.125 && sample.load == .managed)
        #expect(sample.modelLoad == nil && sample.stopToCopy == 0.25 && sample.stopToHandoff == nil)
        var repeatRun = timer(.nano)
        repeatRun.recognized(loadTime: nil, recognitionTime: 0.25)
        #expect(repeatRun.sample.load == .reused && repeatRun.sample.modelLoad == nil)
    }

    @Test func comparisonsKeepLikeRunsTogetherAndExcludeIncompleteAttempts() throws {
        func sample(_ engine: SpeechEngine, _ delay: Int, route: DictationMetrics.Route = .app,
                    mode: OutputMode = .original, language: SpeechLanguage = .australian, build: String = "a") -> DictationMetrics {
            var run = DictationMetrics(id: UUID(), date: .now, model: engine, language: language,
                                       route: route, requested: mode, build: build)
            run.outcome = .copied
            run.output = mode == .original ? .original : .refined
            run.recording = 9
            run.stopToRaw = Double(delay)
            run.stopToReady = Double(delay)
            run.stopToCopy = Double(delay) + 0.25
            return run
        }
        let base = sample(.apple, 2)
        var runs = [base, sample(.apple, 1), sample(.tiny, 7), sample(.tiny, 4), sample(.tiny, 5),
                    sample(.apple, 9, route: .shortcut), sample(.apple, 9, mode: .refined),
                    sample(.apple, 9, language: .british), sample(.apple, 9, build: "b")]
        for outcome: DictationMetrics.Outcome in [.unconfirmed, .cancelled, .empty, .failed, .interrupted, .recovered, .saved] {
            var bad = base
            bad.outcome = outcome
            runs.append(bad)
        }
        var failed = base
        failed.saveFailed = true
        var fallback = sample(.apple, 9, mode: .refined)
        fallback.output = .fallback
        let comparison = ModelComparison(runs + [failed, fallback])
        #expect(comparison.groups.count == 5)
        #expect(comparison.samples.count == 9)
        let rows = comparison.rows(for: .init(base))
        #expect(rows.map(\.id) == [.apple, .tiny])
        #expect(rows.first?.median(\.stopToRaw) == 1.5)
        #expect(rows.last?.median(\.stopToCopy) == 5.25)
        #expect(rows.first?.median(\.modelLoad) == nil)
    }

    @Test func historyMatchSurvivesReloadAndClearNeverRemovesText() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("test.json")
        let container = try ModelContainer(for: DictationEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let date = Date()
        let result = try DictationResult("Example secret text", refined: "Edited private text")
        #expect(Persistence.save(result, in: context, retention: .forever, at: date))
        let history = try ModelContext(container).fetch(FetchDescriptor<DictationEntry>())
        let saved = try #require(history.first?.createdAt)
        var sample = timer()
        sample.saved(at: date)
        let store = DiagnosticSessions(url: url)
        store.record(sample, stage: .handoff, at: t + .seconds(11))
        #expect(!store.storageFailed)
        let data = try Data(contentsOf: url)
        #expect(!String(decoding: data, as: UTF8.self).contains("text"))
        let reloaded = DiagnosticSessions(url: url)
        #expect(reloaded.runs == store.runs && reloaded.runs.first?.historyDate == saved)
        reloaded.confirm(sample.sample.id)
        #expect(reloaded.runs.first?.outcome == .unconfirmed)
        reloaded.remove(historyDate: saved)
        #expect(DiagnosticSessions(url: url).runs.isEmpty)
        store.clear()
        store.confirm(sample.sample.id)
        #expect(store.runs.isEmpty && !FileManager.default.fileExists(atPath: url.path))
        #expect(try context.fetchCount(FetchDescriptor<DictationEntry>()) == 1)
    }

    @Test func loadFiltersNeverGuessWarmOrColdForAppleSpeech() throws {
        let store = DiagnosticSessions(url: nil)
        for i in 0...2 {
            var measurement = timer(i == 0 ? .apple : .tiny)
            if i == 0 { measurement.recognizing(at: t + .seconds(10)) }
            else { measurement.recognized(loadTime: i == 1 ? 0.25 : nil, recognitionTime: 0.125) }
            measurement.rawReady(at: t + .milliseconds(10500))
            measurement.saved(at: .now)
            store.record(measurement, stage: .handoff, at: t + .seconds(11))
            store.confirm(measurement.sample.id, at: t + .seconds(12))
        }
        let comparison = ModelComparison(store.runs)
        let group = try #require(comparison.groups.first)
        #expect(comparison.rows(for: group).count == 2)
        #expect(comparison.rows(for: group, modelUse: .loaded).map(\.id) == [.tiny])
        #expect(comparison.rows(for: group, modelUse: .reused).first?.samples.count == 1)
        #expect(comparison.rows(for: group, length: { $0 > 10 }).isEmpty)
    }

    @Test func retentionCapacityAndFailedWrites() throws {
        let store = DiagnosticSessions(url: nil)
        for _ in 0...DiagnosticSessions.limit { store.record(timer(), stage: .cancelled) }
        #expect(store.runs.count == DiagnosticSessions.limit)
        store.record(timer(date: .now.addingTimeInterval(-2 * 86400)), stage: .cancelled)
        store.prune(.day)
        #expect(store.runs.allSatisfy { $0.date > Date.now.addingTimeInterval(-36 * 3600) })
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder)
        let broken = DiagnosticSessions(url: folder.appendingPathComponent("test.json"))
        broken.record(timer(), stage: .failed, failure: .recording)
        #expect(broken.storageFailed && broken.runs.count == 1)
        try FileManager.default.removeItem(at: folder)
        broken.record(timer(), stage: .cancelled)
        #expect(!broken.storageFailed && broken.runs.count == 2)
    }

    @Test func exportOmitsPrivateFieldsAndDistinguishesMissingTimesFromZero() throws {
        var measured = timer(.nano)
        measured.recognized(loadTime: nil, recognitionTime: 0.425)
        measured.rawReady(at: t + .milliseconds(10500))
        measured.saved(at: .now)
        let first = measured.finished(.handoff, failure: nil, interrupted: false, at: t + .milliseconds(10525))
        let last = timer().finished(.failed, failure: .transcription, interrupted: false, at: t + .seconds(11))
        let csv = TimingReport(runs: [last, first]).csv
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: ",") }
        #expect(lines.count == 3 && lines.allSatisfy { $0.count == 24 })
        #expect(!csv.contains(first.id.uuidString) && !csv.contains("date") && !csv.contains("historyDate"))
        #expect(lines[1][2] == "Cohere Nano" && lines[1][13] == "" && lines[1][14] == "425")
        #expect(lines[1][16] == "500" && lines[1][18] == "525" && lines[1][19] == "")
        #expect(lines[2][8] == "transcription" && lines[2][21] == "11000" && lines[2][22] == "Transcription")
        #expect(lines[0].last == "model_wait_ms" && lines[1].last == "" && lines[2].last == "")
    }

    @Test func modelLoadOverlapsSpeechWithoutInflatingStopTime() throws {
        var run = timer(.nano)
        run.recognized(loadTime: 1.7, recognitionTime: 0.22, modelWait: 0)
        run.rawReady(at: t + .milliseconds(10300))
        #expect(run.sample.stopToRaw == 0.3)
        #expect(run.sample.modelLoad == 1.7 && run.sample.modelWait == 0)
        let csv = TimingReport(runs: [run.sample]).csv
        #expect(csv.contains(",1700,220,") && csv.hasSuffix(",0\r\n"))
        var prior = run.sample
        prior.modelWait = nil
        let old = try JSONEncoder().encode(prior)
        #expect(try JSONDecoder().decode(DictationMetrics.self, from: old) == prior)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test func onlyMatchingConfirmationCountsAndNoTranscriptIsLogged() async throws {
        let secret = "A private test phrase"
        let model = DictationViewModel(testShortcut: { secret }, save: { _ in true })
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        model.confirmCopy(of: "different")
        #expect(model.diagnostics.runs.first?.outcome == .unconfirmed)
        model.confirmCopy(of: secret)
        let runs = model.diagnostics.runs
        #expect(runs.count == 1 && runs.first?.comparable == true)
        #expect(!TimingReport(runs: runs).csv.contains(secret))
        #expect(!String(decoding: try JSONEncoder().encode(runs), as: UTF8.self).contains(secret))
    }

    @Test func silenceFailureAndCancellationDoNotReportUsableText() async throws {
        let silent = DictationViewModel(testShortcut: { "   " }, save: { _ in true })
        _ = try await silent.shortcut()
        await #expect(throws: DictationError.noSpeech) { _ = try await silent.shortcut() }
        #expect(silent.diagnostics.runs.first?.outcome == .empty)
        #expect(silent.diagnostics.runs.first?.stopToRaw == nil)
        let broken = DictationViewModel(testShortcut: { throw DictationError.transcription }, save: { _ in true })
        _ = try await broken.shortcut()
        await #expect(throws: DictationError.transcription) { _ = try await broken.shortcut() }
        #expect(broken.diagnostics.runs.first?.elapsedToFailure != nil)
        _ = try await broken.shortcut()
        await broken.cancel()
        #expect(broken.diagnostics.runs.map(\.outcome) == [.cancelled, .failed])
        #expect(ModelComparison(broken.diagnostics.runs).samples.isEmpty)
    }

    @Test func saveOnlyAndInterruptedDictationsAreNotCopies() async throws {
        let model = DictationViewModel(testShortcut: { "Synthetic input" }, save: { _ in true })
        _ = try await model.shortcut()
        try await model.finishFromActivity(model.session.id)
        _ = try await model.shortcut()
        await model.cancel(interruption: true)
        #expect(model.diagnostics.runs.map(\.outcome) == [.recovered, .saved])
        #expect(model.diagnostics.runs.allSatisfy { !$0.comparable && $0.historyDate != nil && $0.stopToCopy == nil })
    }
    #endif
}
