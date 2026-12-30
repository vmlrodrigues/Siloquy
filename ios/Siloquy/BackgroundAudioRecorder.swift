import Foundation
import AVFoundation

/// File-based background recording. `AVAudioRecorder` is a higher-level path than the
/// live `AVAudioEngine` input node and — under an `AudioRecordingIntent` — can open the
/// mic from a cold background launch (where the live engine fails with a HAL "mic
/// unavailable" error). Records to a file; transcribed on stop.
@MainActor
final class BackgroundAudioRecorder: NSObject, AVAudioRecorderDelegate {
    enum RecorderError: LocalizedError {
        case couldNotStart(String)
        var errorDescription: String? {
            switch self { case .couldNotStart(let info): return "record() returned false (\(info))" }
        }
    }

    private var recorder: AVAudioRecorder?
    private var deadline: ContinuousClock.Instant?
    var onLimit: (() -> Void)?
    var onUnexpectedStop: (() -> Void)?

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        reportStop(ObjectIdentifier(recorder), success: flag)
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        reportStop(ObjectIdentifier(recorder), success: false)
    }

    private nonisolated func reportStop(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let recorder = self.recorder, ObjectIdentifier(recorder) == id else { return }
            if success && self.reachedLimit { self.onLimit?() }
            else { self.onUnexpectedStop?() }
        }
    }

    private(set) var fileURL: URL?

    private static let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 16_000,          // 16 kHz mono is ample for speech
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
    ]

    private static var recordPermissionString: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return "granted"
        case .denied: return "denied"
        case .undetermined: return "undetermined"
        @unknown default: return "?"
        }
    }

    static func cleanOrphans(in directory: URL = FileManager.default.temporaryDirectory, keeping id: UUID? = nil,
                             retry: UUID? = nil) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.pathExtension == "m4a" && url.lastPathComponent.hasPrefix("siloquy-") {
            guard let found = UUID(uuidString: String(url.deletingPathExtension().lastPathComponent.dropFirst("siloquy-".count))),
                  found != id, found != retry else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    var isRecording: Bool { recorder?.isRecording == true }
    var reachedLimit: Bool {
        guard let deadline else { return false }
        return ContinuousClock.now >= deadline - .milliseconds(250)
    }

    /// Start recording. `prepareToRecord()` pre-arms the mic hardware; the retry loop
    /// re-activates the session between tries, because the usual background failure is the
    /// session coming up half-ready and a bare `record()` retry on the same half-ready
    /// session never recovers. On exhaustion it throws a rich diagnostic (route, permission,
    /// prepared/reactivation state) so a later log pull reveals the cause without a live
    /// capture.
    func start(id: UUID = UUID(), limit: TimeInterval? = nil, allowed: () -> Bool) async throws {
        guard allowed() else { throw DictationError.interrupted }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)

        let url = BackgroundRecordingFile.url(id)
        fileURL = url

        var lastPrepared = false          // captured for the failure diagnostic
        var reactivateError: String?

        func attempt() -> Bool {
            guard let r = try? AVAudioRecorder(url: url, settings: Self.settings) else { return false }
            // prepareToRecord() pre-allocates the mic hardware; record() alone must do that
            // synchronously and is likelier to bail if the input route hasn't settled
            // (e.g. a Bluetooth HFP mic coming up in the background).
            lastPrepared = r.prepareToRecord()
            let start = ContinuousClock.now
            guard (limit.map { r.record(forDuration: $0) } ?? r.record()) else { return false }
            deadline = limit.map { start + .seconds($0) }
            r.delegate = self
            recorder = r
            return true
        }

        if attempt() { return }
        for delayMs in [250, 600, 1200] {
            try await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            guard allowed() else { throw DictationError.interrupted }
            // A bare record() retry on the same half-ready session never recovers, so cycle
            // the session to give the input route a clean second chance. Deactivate is
            // best-effort; the reactivation error is the one that matters (and gets logged).
            try? session.setActive(false)
            do {
                try session.setActive(true)
                reactivateError = nil
            } catch {
                reactivateError = String((error as NSError).code)
            }
            if attempt() { return }
        }

        let route = session.currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
        throw RecorderError.couldNotStart(
            "inputAvail=\(session.isInputAvailable) otherAudio=\(session.isOtherAudioPlaying) "
            + "prepared=\(lastPrepared) route=[\(route.isEmpty ? "none" : route)] "
            + "perm=\(Self.recordPermissionString) reactivateErr=\(reactivateError ?? "none")")
    }

    func stop() -> URL? {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        deadline = nil
        releaseSession()
        defer { fileURL = nil }
        return fileURL
    }

    func discard() {
        if let url = stop() { try? FileManager.default.removeItem(at: url) }
    }

    /// Deactivate the shared session — a toggle/stop runs as an `AudioRecordingIntent`,
    /// which must not end with an active session and no Live Activity.
    func releaseSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
