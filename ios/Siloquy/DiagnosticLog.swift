import Foundation

/// A persistent breadcrumb log for debugging the background dictation flow
/// without device-log access. Each step is appended and saved to UserDefaults,
/// so it survives the background process being killed and can be read back in
/// the app UI after a test.
@MainActor
final class DiagnosticLog: ObservableObject {
    static let shared = DiagnosticLog()

    private let key = "bgDiagnosticLog"
    private var defaults: UserDefaults? {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") { return nil }
        #endif
        return .standard
    }
    @Published private(set) var lines: [String] = []

    private init() {
        refresh()
    }

    /// Re-read from UserDefaults (the background process may have appended while
    /// the foreground app was suspended / in another process).
    func refresh() {
        lines = defaults?.stringArray(forKey: key) ?? []
    }

    func log(_ message: String) {
        let line = "\(Self.formatter.string(from: Date()))  \(message)"
        var stored = lines
        stored.append(line)
        if stored.count > 300 { stored.removeFirst(stored.count - 300) }
        defaults?.set(stored, forKey: key)
        lines = stored
    }

    func clear() {
        defaults?.removeObject(forKey: key)
        lines = []
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

/// A small, independent store keeps the History schema compatible with the
/// previous build. Match by the exact Date assigned when inserting that row.
/// One writer in the host process, shared by the app and App Intents.
@MainActor
final class DiagnosticSessions: ObservableObject {
    static let limit = 100
    static let shared: DiagnosticSessions = {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            let sessions = DiagnosticSessions(url: nil)
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-SeedTimings") {
                sessions.seedForUITests(multipleGroups: arguments.contains("-SeveralGroups"))
            }
            return sessions
        }
        #endif
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Diagnostics", isDirectory: true)
        return DiagnosticSessions(url: folder.appendingPathComponent("sessions-v1.json"))
    }()

    @Published private(set) var runs: [DictationMetrics] = []
    @Published private(set) var storageFailed = false
    private let url: URL?
    private var awaiting: (id: UUID, stop: ContinuousClock.Instant)?

    init(url: URL?, retention: HistoryRetention = .current) {
        self.url = url
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            runs = try JSONDecoder().decode([DictationMetrics].self, from: Data(contentsOf: url))
            prune(retention)
        } catch {
            storageFailed = true
        }
    }

    func record(_ timer: DictationTimer, stage: ActivityStage, failure: DictationError? = nil,
                interrupted: Bool = false, at now: ContinuousClock.Instant = .now) {
        let sample = timer.finished(stage, failure: failure, interrupted: interrupted, at: now)
        if sample.outcome == .unconfirmed, let stop = timer.stop {
            awaiting = (sample.id, stop)
        } else { awaiting = nil }
        runs.removeAll { $0.id == sample.id }
        runs.insert(sample, at: 0)
        trim(.current)
        persist()
    }

    /// Called only after the app has checked the live session and text. Never
    /// reconstruct monotonic timestamps from wall time after a process restart.
    func confirm(_ id: UUID, at now: ContinuousClock.Instant = .now) {
        guard let pending = awaiting, pending.id == id,
              let i = runs.firstIndex(where: { $0.id == id && $0.outcome == .unconfirmed }) else { return }
        awaiting = nil
        runs[i].stopToCopy = (now - pending.stop).secondsValue
        runs[i].outcome = .copied
        persist()
    }

    func remove(historyDate: Date) {
        let count = runs.count
        runs.removeAll { $0.historyDate == historyDate }
        if runs.count != count { persist() }
    }

    func clear() {
        awaiting = nil
        runs.removeAll()
        persist()
    }

    func prune(_ retention: HistoryRetention) {
        let count = runs.count
        trim(retention)
        if runs.count != count { persist() }
    }

    private func trim(_ retention: HistoryRetention) {
        if let cutoff = retention.cutoff() { runs.removeAll { ($0.historyDate ?? $0.date) < cutoff } }
        if runs.count > Self.limit { runs.removeLast(runs.count - Self.limit) }
    }

    private func persist() {
        guard let url else { return }
        do {
            let files = FileManager.default
            if runs.isEmpty {
                if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            } else {
                var folder = url.deletingLastPathComponent()
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try folder.setResourceValues(values)
                try JSONEncoder().encode(runs).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            storageFailed = false
        } catch {
            storageFailed = true
        }
    }
}
