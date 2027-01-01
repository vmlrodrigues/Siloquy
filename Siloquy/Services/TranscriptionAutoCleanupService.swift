import Foundation
import SwiftData
import OSLog

#if SILOQUY_REDESIGN
import Combine

/// One retention rule runs for the life of the app, even when its window is
/// closed. Saved recordings and disposable audio have separate lifetimes.
@MainActor
final class TranscriptionAutoCleanupService: ObservableObject {
    static let shared = TranscriptionAutoCleanupService()
    private let defaults: UserDefaults
    private let recordingsDirectory: URL
    private let latestKey = "LatestHistoryEntryID"
    private var context: ModelContext?
    private var timer: Timer?
    private var migration: Task<Void, Never>?
    private var activeRecordings = Set<String>()
    @Published private var inFlight = Set<UUID>()
    @Published private var edits = [UUID: (before: Transcription.HistoryVersion, after: Transcription.HistoryVersion)]()
    private let saveChanges: (ModelContext) throws -> Void
    private let warn: @MainActor (String) -> Void

    var policy: DevRetentionPolicy { DevRetentionPolicy.read(from: defaults) }

    func shouldDiscardRecording(at url: URL) -> Bool {
        isTemporaryRecording(url) || policy == .history(minutes: 0)
    }

    init(defaults: UserDefaults = .standard,
         recordingsDirectory: URL = AppContainer.supportDirectory.appendingPathComponent("Recordings"),
         saveChanges: @escaping (ModelContext) throws -> Void = { try $0.save() },
         warn: @escaping @MainActor (String) -> Void = {
             NotificationManager.shared.showNotification(title: $0, type: .warning, duration: 8)
         }) {
        self.defaults = defaults
        self.recordingsDirectory = recordingsDirectory
        self.saveChanges = saveChanges
        self.warn = warn
    }

    func startMonitoring(modelContext: ModelContext, after task: Task<Void, Never>? = nil) {
        stopMonitoring()
        guard modelContext.container.hasPersistentStores else { return }
        context = modelContext
        // This runs synchronously before any new recording can start, even
        // if the user now has a different retention preference.
        removeInterruptedTemporaryAudio()
        if defaults.object(forKey: latestKey) == nil {
            var fetch = FetchDescriptor<Transcription>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            fetch.fetchLimit = 1
            if let latest = try? modelContext.fetch(fetch).first {
                defaults.set(latest.id.uuidString, forKey: latestKey)
            }
        }
        for name in [Notification.Name.transcriptionCreated, .transcriptionCompleted] {
            NotificationCenter.default.addObserver(self, selector: #selector(historyChanged(_:)), name: name, object: nil)
        }
        guard let task else { finishStartup(); return }
        migration = Task { [weak self] in
            await task.value
            guard !Task.isCancelled else { return }
            self?.migration = nil
            self?.finishStartup()
        }
    }

    private func finishStartup() {
        guard let context else { return }
        defer { applyPolicy() }
        do {
            // A crash during enhancement can leave a complete raw transcript
            // behind. Preserve that text regardless of the recording name.
            let pending = FetchDescriptor<Transcription>(predicate: #Predicate { $0.transcriptionStatus == "pending" })
            let interrupted = try context.fetch(pending).filter { !inFlight.contains($0.id) }
            guard !interrupted.isEmpty else { return }
            for item in interrupted {
                let hasText = !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasOutput = item.enhancedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                item.transcriptionStatus = (hasText || hasOutput || item.historyStatus == .completed
                    ? TranscriptionStatus.completed : .failed).rawValue
            }
            try context.save()
        } catch {
            warn("Couldn’t finish recovering interrupted dictations. Reopen Siloquy to try again.")
        }
    }

    func stopMonitoring() {
        NotificationCenter.default.removeObserver(self)
        migration?.cancel()
        migration = nil
        timer?.invalidate()
        timer = nil
        context = nil
        activeRecordings.removeAll()
        inFlight.removeAll()
        edits.removeAll()
    }

    func canSelect(_ item: Transcription) -> Bool {
        item.modelContext != nil && !item.isDeleted && !inFlight.contains(item.id) && item.historyStatus != .pending
    }

    // Keep one previous result per edited entry in memory. Closing a detail
    // view or changing apps must not lose Undo. Deletion purges both versions.
    func rememberEdit(of item: Transcription, previous: Transcription.HistoryVersion) {
        guard canSelect(item), item.modelContext === context else { return }
        edits[item.id] = (previous, item.historyVersion)
    }

    func previousVersion(of item: Transcription) -> Transcription.HistoryVersion? {
        guard canSelect(item), let edit = edits[item.id], edit.after == item.historyVersion else { return nil }
        return edit.before
    }

    func forgetEdit(_ id: UUID) {
        edits.removeValue(forKey: id)
    }

    @objc private func historyChanged(_ notification: Notification) {
        guard let context, let item = notification.object as? Transcription,
              item.modelContext?.container === context.container else { return }
        if notification.name == .transcriptionCreated {
            // Keep only the identity, never the text. Deleting the latest
            // entry must not turn an older one into the target of Paste Last.
            defaults.set(item.id.uuidString, forKey: latestKey)
            if item.historyStatus == .pending {
                inFlight.insert(item.id)
                return
            }
            // File imports post both created and completed in sequence.
            if item.historyStatus == .completed { return }
        } else {
            inFlight.remove(item.id)
        }
        // The recorder can publish completion even after a failed save.
        // Keep the marker until History has actually taken ownership.
        if let path = item.audioFileURL, let url = localRecording(path),
           activeRecordings.remove(url.lastPathComponent) != nil, !item.hasChanges, !item.isDeleted {
            forgetMarker(for: url)
        }
        applyPolicy()
    }

    // A take with no pending row must still block Paste Last across a relaunch.
    func invalidateLastDictation(in modelContext: ModelContext) {
        guard context?.container === modelContext.container else { return }
        defaults.set("discarded", forKey: latestKey)
    }

    func allowsLast(_ item: Transcription, in modelContext: ModelContext, now: Date = Date()) -> Bool {
        guard context?.container === modelContext.container else { return true }
        guard !inFlight.contains(item.id) else { return false }
        if let latest = defaults.string(forKey: latestKey), latest != item.id.uuidString { return false }
        if case .history(let minutes) = policy {
            return minutes > 0 && item.timestamp.addingTimeInterval(Double(minutes) * 60) > now
        }
        return true
    }

    func runManualCleanup(modelContext: ModelContext) async {
        guard context?.container === modelContext.container else { return }
        applyPolicy()
    }

    func applyPolicy(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        guard let context, migration == nil else { return }
        let policy = self.policy
        let delay: TimeInterval
        switch policy {
        case .keep: return
        case .history(let minutes): delay = Double(minutes) * 60
        case .audio(let days): delay = Double(days) * 86_400
        }

        // Immediate means all saved entries, even after a system clock correction.
        let cutoff = delay == 0 ? Date.distantFuture : now.addingTimeInterval(-delay)
        let audioOnly = policy.scope == .audio
        var hadFailure = !expireInterruptedAudio(in: context, cutoff: cutoff, delay: delay)
        do {
            let expired = FetchDescriptor<Transcription>(predicate: #Predicate { item in
                item.timestamp <= cutoff && (!audioOnly || item.audioFileURL != nil)
            })
            let items = try context.fetch(expired).filter { !inFlight.contains($0.id) }
            if !remove(items, audioOnly: audioOnly, automatic: true).isEmpty { hadFailure = true }
            if delay > 0 {
                var upcoming = FetchDescriptor<Transcription>(predicate: #Predicate { item in
                    item.timestamp > cutoff && (!audioOnly || item.audioFileURL != nil)
                }, sortBy: [SortDescriptor(\.timestamp)])
                upcoming.fetchLimit = 1
                if let first = try context.fetch(upcoming).first {
                    schedule(at: first.timestamp.addingTimeInterval(delay))
                }
            }
        } catch {
            hadFailure = true
        }
        if hadFailure {
            warn("Some history couldn’t be deleted. Siloquy will try again.")
            schedule(at: now.addingTimeInterval(60))
        }
    }

    /// Returns exactly the IDs to keep selected for Retry. Recheck activity at
    /// confirmation as the list may have changed while the dialog was open.
    func deleteSelected(_ items: [Transcription], textOnly: Bool = false) -> Set<UUID> {
        remove(items, audioOnly: false, automatic: false, textOnly: textOnly)
    }

    private func remove(_ items: [Transcription], audioOnly: Bool, automatic: Bool, textOnly: Bool = false) -> Set<UUID> {
        guard !items.isEmpty else { return [] }
        var failed = Set(items.map(\.id))
        guard let context else { return failed }
        // Avoid rolling back unrelated work if the deletion fails to save.
        if context.hasChanges {
            do { try context.save() }
            catch { return failed }
        }
        var changed = Set<UUID>()
        var hadMovedAudio = false
        for item in items where item.modelContext === context && canSelect(item) {
            if !textOnly, let path = item.audioFileURL {
                guard let url = localRecording(path) else { continue }
                do {
                    try removeAudio(at: url, in: recordingsDirectory)
                    if URL(string: path)?.standardizedFileURL.path != url.standardizedFileURL.path { hadMovedAudio = true }
                } catch { continue }
            }
            changed.insert(item.id)
            if audioOnly { item.audioFileURL = nil }
            else { context.delete(item) }
        }
        guard !changed.isEmpty else { return failed }
        do {
            try saveChanges(context)
        } catch {
            // The audio may already be gone. The surviving entry can be
            // retried safely even when the original file is missing.
            context.rollback()
            return failed
        }
        failed.subtract(changed)
        if hadMovedAudio {
            warn("Only this Mac’s Recordings folder was checked. Copies in an old home folder may remain.")
        }
        if !audioOnly {
            edits = edits.filter { !changed.contains($0.key) }
            AudioTranscriptionManager.shared.forgetHistory(changed)
            NotificationCenter.default.post(name: .transcriptionDeleted, object: automatic ? self : nil)
        }
        return failed
    }

    private func schedule(at date: Date) {
        if let timer, timer.fireDate <= date { return }
        timer?.invalidate()
        let next = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.applyPolicy() }
        }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    // Only throwaway jobs write into this private directory. Older unlisted
    // WAVs in Recordings may be someone's only copy and must never be swept.
    private var temporaryAudio: URL {
        recordingsDirectory.deletingLastPathComponent()
            .appendingPathComponent("Temporary Recordings", isDirectory: true)
    }

    /// v0.18 saved absolute file URLs. A restored store may refer to another
    /// home directory. Never follow that path, even if it still exists.
    private func localRecording(_ path: String) -> URL? {
        guard let url = URL(string: path), url.isFileURL, url.host?.isEmpty != false,
              url.query == nil, url.fragment == nil, url.pathExtension.lowercased() == "wav",
              !url.pathComponents.contains(".."), !url.lastPathComponent.contains("/") else { return nil }
        let parent = url.deletingLastPathComponent()
        if parent.standardizedFileURL.path != recordingsDirectory.standardizedFileURL.path {
            let parts = Array(parent.pathComponents.suffix(4))
            guard parts.count == 4, parts[0] == "Library", parts[1] == "Application Support",
                  ["com.victorrodrigues.siloquy", "com.victorrodrigues.siloquy.dev"].contains(parts[2]),
                  parts[3] == "Recordings", Self.knownRecordingName(url.lastPathComponent) else { return nil }
        }
        return recordingsDirectory.appendingPathComponent(url.lastPathComponent, isDirectory: false)
    }

    private static func knownRecordingName(_ name: String) -> Bool {
        guard name.hasSuffix(".wav") else { return false }
        var stem = name.dropLast(4)
        for prefix in ["transcribed_", "retranscribed_"] where stem.hasPrefix(prefix) {
            stem = stem.dropFirst(prefix.count)
            break
        }
        return UUID(uuidString: String(stem)) != nil
    }

    func playableRecording(_ path: String) -> URL? {
        guard let url = localRecording(path),
              (try? verifyDirectory(recordingsDirectory)) != nil,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return url
    }

    func finishedRecording(at url: URL) {
        if isTemporaryRecording(url) {
            discardRecording(at: url)
            return
        }
        guard activeRecordings.remove(url.lastPathComponent) != nil else { return }
        applyPolicy()
    }

    func recordingURL(for policy: DevRetentionPolicy, isImport: Bool = false) throws -> URL {
        let temporary = policy == .history(minutes: 0)
        var directory = temporary ? temporaryAudio : recordingsDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try verifyDirectory(directory)
        if temporary {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        let prefix = isImport && !temporary ? "transcribed_" : ""
        let url = directory.appendingPathComponent("\(prefix)\(UUID().uuidString).wav", isDirectory: false)
        if !temporary {
            // Establish ownership *before* the first write. Unsaved jobs must
            // survive a crash in the same retention policy as saved History.
            try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try verifyDirectory(pendingDirectory)
            let marker = pendingDirectory.appendingPathComponent(url.lastPathComponent + ".pending")
            try Data().write(to: marker, options: .withoutOverwriting)
            activeRecordings.insert(url.lastPathComponent)
        }
        return url
    }

    func isTemporaryRecording(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().path == temporaryAudio.standardizedFileURL.path &&
        url.pathExtension == "wav" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
    }

    func removeInterruptedTemporaryAudio() {
        do {
            try verifyDirectory(temporaryAudio)
            let files = try FileManager.default.contentsOfDirectory(at: temporaryAudio, includingPropertiesForKeys: nil)
            var failed = false
            for file in files where isTemporaryRecording(file) {
                do { try removeAudio(at: file, in: temporaryAudio) }
                catch { failed = true }
            }
            if failed { warn("Some temporary recordings couldn’t be deleted. Siloquy will retry on launch.") }
        } catch where isMissingFile(error) {
            // No private jobs have been recorded yet.
        } catch {
            warn("Couldn’t check temporary recordings. Siloquy will retry on launch.")
        }
    }

    // Only the recorder calls this for a newly allocated take. Keep the
    // latest ID as-is. A newer recording may already own Paste Last.
    func discardAttempt(_ item: Transcription, id: UUID, at url: URL) {
        guard activeRecordings.contains(url.lastPathComponent) else { return }
        let store = item.modelContext
        if store != nil && !item.isDeleted {
            guard item.id == id, item.audioFileURL == url.absoluteString else { return }
        }
        discardRecording(at: url)
        inFlight.remove(id)
        guard let store, !item.isDeleted else { return }
        // Drop any visible pending row before SwiftData invalidates it.
        NotificationCenter.default.post(name: .transcriptionDeleted, object: id)
        store.delete(item)
        do {
            try saveChanges(store)
        } catch {
            warn("Siloquy couldn’t remove a discarded recording from History.")
        }
    }

    func discardRecording(at url: URL) {
        let directory = isTemporaryRecording(url) ? temporaryAudio : recordingsDirectory
        guard url.standardizedFileURL.deletingLastPathComponent().path == directory.standardizedFileURL.path else { return }
        let tracked = activeRecordings.remove(url.lastPathComponent) != nil
        do {
            try removeAudio(at: url, in: directory)
            if tracked { forgetMarker(for: url) }
        } catch {
            warn("Siloquy couldn’t delete the recording.")
            if tracked { applyPolicy() }
        }
    }

    // An empty marker stores only the app-generated filename and filesystem
    // timestamp. A copied import may carry a much older creation date.
    private var pendingDirectory: URL {
        recordingsDirectory.appendingPathComponent(".pending", isDirectory: true)
    }

    private func forgetMarker(for url: URL) {
        do {
            try verifyDirectory(recordingsDirectory)
            try verifyDirectory(pendingDirectory)
            let marker = pendingDirectory.appendingPathComponent(url.lastPathComponent + ".pending")
            try removeRegularFile(marker)
        } catch {
            // A stale marker will be reconciled against the store on expiry.
        }
    }

    /// Only inspect jobs we allocated. A crash between saving the row and
    /// unlinking the marker must never expire a saved recording prematurely.
    private func expireInterruptedAudio(in context: ModelContext, cutoff: Date, delay: TimeInterval) -> Bool {
        let markers: [URL]
        do {
            try verifyDirectory(recordingsDirectory)
            try verifyDirectory(pendingDirectory)
            markers = try FileManager.default.contentsOfDirectory(at: pendingDirectory, includingPropertiesForKeys: nil)
        } catch where isMissingFile(error) {
            return true
        } catch {
            return false
        }
        var success = true
        for marker in markers where marker.pathExtension == "pending" {
            let name = marker.deletingPathExtension().lastPathComponent
            guard Self.knownRecordingName(name), !activeRecordings.contains(name) else { continue }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: marker.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let date = attributes[.modificationDate] as? Date else { continue }
                if date > cutoff {
                    schedule(at: date.addingTimeInterval(delay))
                    continue
                }
                // Check only this filename, including previously relocated
                // paths. An uncommitted insertion can't take over retention.
                var owner = FetchDescriptor<Transcription>(predicate: #Predicate {
                    $0.audioFileURL?.localizedStandardContains(name) ?? false
                })
                owner.includePendingChanges = false
                owner.propertiesToFetch = [\.audioFileURL]
                let claimed = try context.fetch(owner).contains {
                    $0.audioFileURL.flatMap(localRecording)?.lastPathComponent == name
                }
                if !claimed {
                    let audio = recordingsDirectory.appendingPathComponent(name, isDirectory: false)
                    try removeAudio(at: audio, in: recordingsDirectory)
                }
                try removeRegularFile(marker)
            } catch where isMissingFile(error) {
                // A marker already removed needs no retry.
            } catch {
                success = false
            }
        }
        return success
    }

    private func verifyDirectory(_ directory: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadNoPermission)
        }
    }

    private func removeAudio(at url: URL, in directory: URL) throws {
        // Use the verified directory plus a single filename. A stored path
        // with a symlink or traversal component can't redirect removal.
        guard url.isFileURL, url.pathExtension.lowercased() == "wav",
              url.standardizedFileURL.deletingLastPathComponent().path == directory.standardizedFileURL.path
        else { throw CocoaError(.fileWriteNoPermission) }
        let file = directory.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        do {
            try verifyDirectory(directory)
            try removeRegularFile(file)
        } catch where isMissingFile(error) {
            // Missing audio, including a concurrent removal, is already gone.
        }
    }

    // FileManager can return an NSError from Objective-C. Check both Cocoa
    // codes directly so a missing folder cannot start a minute-by-minute retry.
    private func isMissingFile(_ error: Error) -> Bool {
        let failure = error as NSError
        return failure.domain == NSCocoaErrorDomain &&
            (failure.code == CocoaError.fileReadNoSuchFile.rawValue || failure.code == CocoaError.fileNoSuchFile.rawValue)
    }

    private func removeRegularFile(_ file: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.removeItem(at: file)
    }
}

extension ModelContainer {
    var hasPersistentStores: Bool {
        !configurations.isEmpty && configurations.allSatisfy { !$0.isStoredInMemoryOnly && $0.allowsSave }
    }
}
#else
class TranscriptionAutoCleanupService {
    static let shared = TranscriptionAutoCleanupService()

    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "TranscriptionAutoCleanupService")
    private var modelContext: ModelContext?

    private let keyIsEnabled = "IsTranscriptionCleanupEnabled"
    private let keyRetentionMinutes = "TranscriptionRetentionMinutes"

    private let defaultRetentionMinutes: Int = 24 * 60

    private var recordingsDirectory: URL {
        AppContainer.supportDirectory
            .appendingPathComponent("Recordings")
    }

    private init() {}

    func startMonitoring(modelContext: ModelContext) {
        self.modelContext = modelContext

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTranscriptionCompleted(_:)),
            name: .transcriptionCompleted,
            object: nil
        )

        if UserDefaults.standard.bool(forKey: keyIsEnabled) {
            let container = modelContext.container
            Task { [weak self] in
                guard let self else { return }
                await self.sweepOldTranscriptions(modelContainer: container)
                await self.cleanupOrphanAudioFiles(modelContainer: container)
            }
        }
    }

    func stopMonitoring() {
        NotificationCenter.default.removeObserver(self, name: .transcriptionCompleted, object: nil)
    }

    @MainActor func runManualCleanup(modelContext: ModelContext) async {
        await sweepOldTranscriptions(modelContainer: modelContext.container)
    }

    @objc private func handleTranscriptionCompleted(_ notification: Notification) {
        let isEnabled = UserDefaults.standard.bool(forKey: keyIsEnabled)
        guard isEnabled else { return }

        let minutes = UserDefaults.standard.integer(forKey: keyRetentionMinutes)
        if minutes > 0 {
            if let container = modelContext?.container {
                Task { [weak self] in
                    guard let self = self else { return }
                    await self.sweepOldTranscriptions(modelContainer: container)
                }
            }
            return
        }

        guard let transcription = notification.object as? Transcription,
              let modelContext = self.modelContext else {
            logger.error("Invalid transcription or missing model context")
            return
        }

        if let urlString = transcription.audioFileURL,
           let url = URL(string: urlString) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                logger.error("Failed to delete audio file: \(error.localizedDescription, privacy: .public)")
            }
        }

        modelContext.delete(transcription)

        do {
            try modelContext.save()
            NotificationCenter.default.post(name: .transcriptionDeleted, object: nil)
        } catch {
            logger.error("Failed to save after transcription deletion: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func sweepOldTranscriptions(modelContainer: ModelContainer) async {
        guard UserDefaults.standard.bool(forKey: keyIsEnabled) else {
            return
        }

        let retentionMinutes = UserDefaults.standard.integer(forKey: keyRetentionMinutes)
        let effectiveMinutes = max(retentionMinutes, 0)

        let cutoffDate = Date().addingTimeInterval(TimeInterval(-effectiveMinutes * 60))

        do {
            let backgroundContext = ModelContext(modelContainer)

            let descriptor = FetchDescriptor<Transcription>(
                predicate: #Predicate<Transcription> { transcription in
                    transcription.timestamp < cutoffDate
                }
            )
            let items = try backgroundContext.fetch(descriptor)
            var deletedCount = 0
            for transcription in items {
                if let urlString = transcription.audioFileURL,
                   let url = URL(string: urlString),
                   FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.removeItem(at: url)
                }
                backgroundContext.delete(transcription)
                deletedCount += 1
            }
            if deletedCount > 0 {
                try backgroundContext.save()
                logger.notice("Cleaned up \(deletedCount, privacy: .public) old transcription(s)")
                await MainActor.run {
                    NotificationCenter.default.post(name: .transcriptionDeleted, object: nil)
                }
            }
        } catch {
            logger.error("Failed during transcription cleanup: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Deletes audio files in Recordings directory that have no corresponding Transcription record
    private func cleanupOrphanAudioFiles(modelContainer: ModelContainer) async {
        guard UserDefaults.standard.bool(forKey: keyIsEnabled) else {
            return
        }

        do {
            let backgroundContext = ModelContext(modelContainer)

            var descriptor = FetchDescriptor<Transcription>()
            descriptor.propertiesToFetch = [\.audioFileURL]

            let transcriptions = try backgroundContext.fetch(descriptor)
            let referencedFiles = Set(transcriptions.compactMap { transcription -> String? in
                guard let urlString = transcription.audioFileURL,
                      let url = URL(string: urlString) else { return nil }
                return url.lastPathComponent
            })

            guard FileManager.default.fileExists(atPath: recordingsDirectory.path) else { return }
            let filesInDirectory = try FileManager.default.contentsOfDirectory(
                at: recordingsDirectory,
                includingPropertiesForKeys: nil
            )

            var deletedCount = 0
            for fileURL in filesInDirectory {
                let fileName = fileURL.lastPathComponent
                if !referencedFiles.contains(fileName) {
                    try? FileManager.default.removeItem(at: fileURL)
                    deletedCount += 1
                }
            }

            if deletedCount > 0 {
                logger.notice("Cleaned up \(deletedCount, privacy: .public) orphan audio file(s)")
            }
        } catch {
            logger.error("Failed during orphan audio cleanup: \(error.localizedDescription, privacy: .public)")
        }
    }
}
#endif
