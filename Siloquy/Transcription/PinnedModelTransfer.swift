import Foundation

final class PinnedModelTransfer: NSObject, URLSessionDownloadDelegate {
    static func download(from source: URL, to destination: URL, bytes: Int64,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        // The async download convenience method suppresses byte callbacks.
        let (events, continuation) = AsyncThrowingStream.makeStream(of: Double.self)
        let delegate = PinnedModelTransfer(destination, bytes: bytes, events: continuation)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: source).resume()
        for try await fraction in events { progress(fraction) }
        try Task.checkCancellation()
    }

    private let destination: URL
    private let bytes: Int64
    private let events: AsyncThrowingStream<Double, Error>.Continuation

    private init(_ destination: URL, bytes: Int64, events: AsyncThrowingStream<Double, Error>.Continuation) {
        self.destination = destination
        self.bytes = bytes
        self.events = events
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
                  LocalModelFile(location)?.bytes == bytes else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: location, to: destination)
            events.finish()
        } catch {
            events.finish(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { events.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64,
                    totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard total <= bytes else { downloadTask.cancel(); return }
        guard total * 100 / bytes > (total - written) * 100 / bytes else { return }
        events.yield(Double(total) / Double(bytes))
    }
}
