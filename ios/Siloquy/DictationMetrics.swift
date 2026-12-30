import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A closed set of fields. Neither errors from external libraries nor arbitrary
/// strings (transcripts, app names, file paths, etc.) belong in a sample.
struct DictationMetrics: Codable, Identifiable, Equatable {
    enum Route: String, Codable { case app = "In app", shortcut = "Shortcut", recovery = "Recovery" }
    enum Outcome: String, Codable {
        case copied = "Copied", unconfirmed = "Copy unconfirmed", saved = "Saved only"
        case cancelled = "Cancelled", empty = "No speech", interrupted = "Interrupted"
        case recovered = "Recovered", failed = "Failed"
    }
    enum Output: String, Codable { case original = "Original", refined = "Refined", fallback = "Original fallback" }
    enum Load: String, Codable { case managed = "Managed by iOS", loaded = "Loaded", reused = "Reused" }
    enum FailurePoint: String, Codable {
        case setup = "Startup", recording = "Recording", audio = "Reading audio"
        case loading = "Loading the model", transcription = "Transcription", saving = "Saving to History"
    }

    let id: UUID
    let date: Date
    let model: SpeechEngine
    let language: SpeechLanguage
    let route: Route
    let requested: OutputMode
    let build: String
    // Older records contain only the regional selection. Keep that field
    // readable by previous builds, without reporting it as a detected language.
    var nanoLanguage: NanoLanguage?
    var languageCode: String { nanoLanguage?.rawValue ?? language.rawValue }
    var languageName: String { nanoLanguage?.name ?? language.name }
    var outcome: Outcome = .failed
    var failure: DictationError?
    var failurePoint: FailurePoint?
    var output: Output?
    var load: Load?
    var historyDate: Date?
    var saveFailed = false
    // All timings in seconds. Nil is unknown or not reached, never a zero.
    var startup: Double?
    var elapsedToFailure: Double?
    var recording: Double?
    var modelLoad: Double?
    // Portion still blocking recognition once the recording is decoded.
    // A prepared model can take seconds to load and add zero wait.
    var modelWait: Double?
    var recognition: Double?
    var stopToRaw: Double?
    var refinement: Double?
    var stopToReady: Double?
    var stopToHandoff: Double?
    var stopToCopy: Double?
    var handoffToCopy: Double? {
        guard let stopToHandoff, let stopToCopy else { return nil }
        return max(0, stopToCopy - stopToHandoff)
    }
    var streamed: Bool { route == .app && model == .apple }
    var comparable: Bool {
        outcome == .copied && !saveFailed && failure == nil && output == (requested == .refined ? .refined : .original) &&
            route != .recovery && stopToRaw != nil && stopToReady != nil && recording != nil && stopToCopy != nil
    }
    static var currentBuild: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let number = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(number))"
    }
}

enum SpeechEngine: String, Codable, CaseIterable {
    case apple = "Apple Speech"
    // Preserved for decoding and displaying measurements from earlier builds.
    case tiny = "TinyASR"
    case nano = "Cohere Nano"
}

extension Duration {
    var secondsValue: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// Only the main actor owns the in-flight timer. Wall time is for History
/// matching and display. A monotonic clock measures every interval.
struct DictationTimer {
    private(set) var sample: DictationMetrics
    private let start: ContinuousClock.Instant
    private var listening: ContinuousClock.Instant?
    private(set) var stop: ContinuousClock.Instant?
    private var recognitionStart: ContinuousClock.Instant?
    private var refinementStart: ContinuousClock.Instant?

    init(id: UUID, model: SpeechEngine, language: SpeechLanguage, route: DictationMetrics.Route,
         mode: OutputMode, nanoLanguage: NanoLanguage? = nil, now: ContinuousClock.Instant = .now, date: Date = .now) {
        start = now
        sample = .init(id: id, date: date, model: model, language: language, route: route,
                       requested: mode, build: DictationMetrics.currentBuild,
                       nanoLanguage: model == .nano ? nanoLanguage : nil)
    }

    mutating func started(at now: ContinuousClock.Instant = .now) {
        listening = now
        sample.startup = (now - start).secondsValue
    }

    mutating func stopped(at now: ContinuousClock.Instant = .now) {
        guard stop == nil else { return }
        stop = now
        if let listening { sample.recording = (now - listening).secondsValue }
    }

    mutating func recognizing(at now: ContinuousClock.Instant = .now) {
        recognitionStart = now
        if sample.model == .apple { sample.load = .managed }
    }

    mutating func recognized(loadTime: Double?, recognitionTime: Double, modelWait: Double? = nil) {
        sample.load = loadTime == nil ? .reused : .loaded
        sample.modelLoad = loadTime
        sample.modelWait = modelWait
        sample.recognition = recognitionTime
    }

    mutating func failed(at point: DictationMetrics.FailurePoint) { sample.failurePoint = point }

    mutating func rawReady(at now: ContinuousClock.Instant = .now) {
        if let recognitionStart, sample.model == .apple {
            sample.recognition = (now - recognitionStart).secondsValue
        }
        sample.stopToRaw = stop.map { (now - $0).secondsValue }
        sample.stopToReady = sample.stopToRaw
        sample.output = .original
    }

    mutating func refining(at now: ContinuousClock.Instant = .now) { refinementStart = now }

    mutating func refined(success: Bool, at now: ContinuousClock.Instant = .now) {
        sample.output = success ? .refined : .fallback
        sample.refinement = refinementStart.map { (now - $0).secondsValue }
        sample.stopToReady = stop.map { (now - $0).secondsValue }
    }

    mutating func saved(at date: Date?) {
        sample.historyDate = date
        sample.saveFailed = date == nil
    }

    mutating func copied(at now: ContinuousClock.Instant = .now) {
        sample.stopToCopy = stop.map { (now - $0).secondsValue }
    }

    func finished(_ stage: ActivityStage, failure: DictationError?, interrupted: Bool,
                  at now: ContinuousClock.Instant = .now) -> DictationMetrics {
        var result = sample
        result.failure = failure
        if result.saveFailed { result.failurePoint = .saving }
        if let failure, result.failurePoint == nil, !interrupted, failure != .noSpeech {
            result.failurePoint = sample.startup == nil ? .setup : stop == nil ? .recording : .transcription
        }
        if failure != nil && sample.historyDate == nil {
            result.elapsedToFailure = (now - start).secondsValue
        }
        if interrupted {
            result.outcome = result.historyDate == nil ? .interrupted : .recovered
        } else {
            switch stage {
            case .handoff:
                result.outcome = .unconfirmed
                result.stopToHandoff = stop.map { (now - $0).secondsValue }
            case .saved: result.outcome = .saved
            case .cancelled: result.outcome = .cancelled
            case .empty: result.outcome = .empty
            case .interrupted: result.outcome = .interrupted
            case .ready, .original: result.outcome = .copied
            default: result.outcome = .failed
            }
        }
        return result
    }
}

struct ModelComparison {
    enum ModelUse: String, CaseIterable {
        case all = "All runs", loaded = "New load", reused = "Reused"
        func includes(_ run: DictationMetrics) -> Bool {
            switch self {
            case .all: true
            case .loaded: run.load == .loaded
            case .reused: run.load == .reused
            }
        }
    }
    struct Group: Hashable {
        let route: DictationMetrics.Route
        let language: String
        let output: OutputMode
        let build: String
        init(_ item: DictationMetrics) {
            route = item.route
            language = item.languageCode
            output = item.requested
            build = item.build
        }
        var label: String { "\(route.rawValue) · \(language) · \(output.rawValue)" }
    }
    struct Row: Identifiable {
        let id: SpeechEngine
        let samples: [DictationMetrics]
        func median(_ field: KeyPath<DictationMetrics, Double?>) -> Double? {
            let values = samples.compactMap { $0[keyPath: field] }.sorted()
            guard !values.isEmpty else { return nil }
            return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
    }
    let groups: [Group]
    let samples: [DictationMetrics]

    init(_ runs: [DictationMetrics]) {
        samples = runs.filter(\.comparable)
        var seen = Set<Group>()
        groups = samples.map(Group.init).filter { seen.insert($0).inserted }
    }

    func rows(for group: Group, modelUse: ModelUse = .all, length: (Double) -> Bool = { _ in true }) -> [Row] {
        let matches = samples.filter { Group($0) == group && modelUse.includes($0) && length($0.recording ?? 0) }
        let subsets = Dictionary(grouping: matches, by: \.model)
        return SpeechEngine.allCases.compactMap { model in
            subsets[model].map { Row(id: model, samples: $0) }
        }
    }
}

/// Deliberately omit absolute timestamps, identifiers and event text.
struct TimingReport: Transferable {
    let runs: [DictationMetrics]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { report in
            Data(report.csv.utf8)
        }.suggestedFileName("Siloquy-timings.csv")
    }

    var csv: String {
        var lines = ["attempt,build,engine,language,route,requested,output,outcome,error,save_failed,load,startup_ms,recording_ms,model_load_ms,recognition_ms,refinement_ms,stop_to_raw_ms,stop_to_ready_ms,stop_to_handoff_ms,stop_to_copy_ms,handoff_to_copy_ms,elapsed_to_failure_ms,failure_point,model_wait_ms"]
        for (index, item) in runs.reversed().enumerated() {
            let fields = [String(index + 1), item.build, item.model.rawValue, item.languageCode,
                          item.route.rawValue, item.requested.rawValue, item.output?.rawValue ?? "",
                          item.outcome.rawValue, item.failure?.rawValue ?? "", String(item.saveFailed),
                          item.load?.rawValue ?? ""]
            let durations = [item.startup, item.recording, item.modelLoad, item.recognition, item.refinement,
                             item.stopToRaw, item.stopToReady, item.stopToHandoff, item.stopToCopy, item.handoffToCopy,
                             item.elapsedToFailure]
            let values = durations.map { time in time.map { String(Int(($0 * 1000).rounded())) } ?? "" }
            let wait = item.modelWait.map { String(Int(($0 * 1000).rounded())) } ?? ""
            lines.append((fields + values + [item.failurePoint?.rawValue ?? "", wait]).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
