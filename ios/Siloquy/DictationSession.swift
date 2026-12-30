import Foundation

enum DictationError: String, LocalizedError, Codable {
    case languageCapacity, languageDownload, recoveryPending, limitSaved
    case checkpoint, setup, interruptedSaved, microphone, activities, activityStart, language, unsupported, busy, interrupted, recording, noSpeech, transcription, save
    var errorDescription: String? {
        switch self {
        case .languageCapacity: "iOS has no free speech language slots. Try an installed language or free up storage on your iPhone."
        case .languageDownload: "Couldn’t download speech files. Check your connection and try again."
        case .recoveryPending: "Open Siloquy to recover or discard the interrupted recording."
        case .limitSaved: "Recording limit reached. Your text is in History. Press again to start a new dictation."
        case .checkpoint: "Couldn’t prepare recording storage. Check free space and try again."
        case .setup: "Open Siloquy and finish microphone and speech setup first."
        case .interruptedSaved: "Recording interrupted. The available text is in History. Press again to start a new dictation."
        case .microphone: "Allow microphone access for Siloquy in Settings."
        case .activities: "Enable Live Activities for Siloquy in Settings to dictate from another app."
        case .activityStart: "Couldn’t show the recording indicator. Open Siloquy and try again."
        case .language: "Open Siloquy to prepare your speech language."
        case .unsupported: "On-device speech isn’t available for this language on this iPhone."
        case .busy: "Siloquy is still working on your dictation."
        case .interrupted: "Recording interrupted. No text was copied. Press again to start a new dictation."
        case .recording: "Couldn’t start the microphone. End any call and try again."
        case .noSpeech: "No speech detected. Try again a little closer."
        case .transcription: "Couldn’t transcribe this recording. Check your speech language in Siloquy."
        case .save: "Couldn’t save to History. Open Siloquy to copy your text."
        }
    }
}

enum OutputMode: String, CaseIterable, Codable {
    case original = "Original"
    case refined = "Refine wording"
    static let key = "outputMode"
    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .original
    }
}

/// All entry points share one microphone. Claim the session before the first await.
/// Keep its identity through the last ActivityKit update to ignore stale controls.
struct DictationSession {
    enum Source { case practice, app, shortcut }
    enum Phase { case idle, starting, recording, transcribing, refining, finishing }
    private(set) var phase = Phase.idle
    private(set) var source = Source.app
    private(set) var mode = OutputMode.original
    private(set) var id = UUID()
    private(set) var startTime = Date()
    var idle: Bool { phase == .idle }
    var recording: Bool { phase == .recording }
    var canToggle: Bool { idle || recording }

    mutating func begin(_ source: Source, mode: OutputMode) throws {
        guard idle else { throw DictationError.busy }
        id = UUID()
        self.source = source
        self.mode = source == .practice ? .original : mode
        phase = .starting
    }

    mutating func started() {
        guard phase == .starting else { return }
        startTime = Date()
        phase = .recording
    }

    mutating func stop(id: UUID) throws {
        guard recording, self.id == id else { throw DictationError.busy }
        phase = .transcribing
    }

    mutating func refining() {
        if phase == .transcribing && mode == .refined { phase = .refining }
    }
    mutating func finish() { phase = .finishing }
    mutating func reset() { phase = .idle }
}

struct DictationResult: Equatable {
    let original: String
    let refined: String?
    var text: String { refined ?? original }
    var changed: Bool { text != original }

    init(_ input: String, refined: String? = nil) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DictationError.noSpeech }
        original = trimmed
        let output = refined?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.refined = output.isEmpty ? nil : output
    }
}

/// An unfinished Action Button session must never turn an intended stop into a start.
/// No text or audio in this file. Only the matching temporary file can be recovered.
struct ShortcutCheckpoint: Codable, Equatable {
    enum State: String, Codable { case recording, interrupted, saved, limitSaved, awaitingSpeech }
    static let retryInterval: TimeInterval = 600
    var expires: Date {
        date.addingTimeInterval(state == .recording ? 8 * 3600 : state == .awaitingSpeech ? Self.retryInterval : 300)
    }
    let id: UUID
    let date: Date
    let language: SpeechLanguage
    let state: State
    var nanoLanguage: NanoLanguage?
    var engine: SpeechEngine?

    var audioURL: URL { BackgroundRecordingFile.url(id) }

    struct Store {
        let url: URL
        var retry: Self { .init(url: url.appendingPathExtension("retry")) }
        static var standard: Self {
            .init(url: URL.applicationSupportDirectory.appendingPathComponent("active-dictation.json"))
        }

        func put(_ value: ShortcutCheckpoint) throws {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var file = url
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try? file.setResourceValues(attributes)
        }

        func read(now: Date = .now) -> ShortcutCheckpoint? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            guard let value = try? JSONDecoder().decode(ShortcutCheckpoint.self, from: data) else {
                clear()
                return nil
            }
            guard now < value.expires else {
                if value.state == .awaitingSpeech { try? FileManager.default.removeItem(at: value.audioURL) }
                clear()
                return nil
            }
            return value
        }

        func clear() { try? FileManager.default.removeItem(at: url) }
    }
}

enum BackgroundRecordingFile {
    static func url(_ id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("siloquy-\(id.uuidString).m4a")
    }
}
