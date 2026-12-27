import Foundation
import CryptoKit
import LiteRTLM
import os

/// Serialise native initialisation so concurrent requests cannot populate or
/// repair the same on-disk model cache at once (#70).
actor LocalEngineLoader {
    static let shared = LocalEngineLoader()
    // Bump alongside the pinned package: do not assume native caches remain
    // compatible across releases just because LiteRT's filenames stay the same.
    static let runtimeVersion = "0.21.0"

    enum Attempt: String, Sendable, CaseIterable {
        case metalMTP, metal, cpu

        func configuration(modelPath: String, cache: URL) throws -> EngineConfig {
            try EngineConfig(
                modelPath: modelPath,
                backend: self == .cpu ? .cpu() : .gpu,
                cacheDir: cache.path,
                speculativeDecodingConfig: SpeculativeDecodingConfig(mode: self == .metalMTP ? .on : .off)
            )
        }
    }

    private var loading = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "LocalEngineLoader")

    nonisolated static var defaultCacheRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppContainer.assetDirectory, isDirectory: true)
            .appendingPathComponent("LiteRT-LM", isDirectory: true)
    }

    nonisolated private static func cacheDirectory(root: URL, identity: String, attempt: Attempt) -> URL {
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(runtimeVersion, isDirectory: true)
            .appendingPathComponent(attempt.rawValue, isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }

    nonisolated static func cacheDirectory(root: URL, modelPath: String, attempt: Attempt) -> URL {
        let url = URL(fileURLWithPath: modelPath).standardizedFileURL
        if let file = LocalModelFile(url) {
            return cacheDirectory(root: root, identity: file.cacheIdentity, attempt: attempt)
        }
        return cacheDirectory(root: root, identity: url.path, attempt: attempt)
    }

    #if SILOQUY_REDESIGN
    /// Only this runtime's generated files, never the weights or a shared
    /// installation. The file may have been replaced at its path already.
    nonisolated static func removeCaches(for file: LocalModelFile, root: URL) {
        for attempt in Attempt.allCases {
            let cache = cacheDirectory(root: root, identity: file.cacheIdentity, attempt: attempt)
            try? FileManager.default.removeItem(at: cache)
        }
    }
    #endif

    func load(modelPath: String, cacheDirectory: String? = nil) async throws -> Engine {
        let supportsMTP = ModelInfo(modelPath: modelPath)?.llm?.hasSpeculativeDecodingSupport() ?? false
        let cacheRoot = cacheDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultCacheRoot
        return try await load(supportsMTP: supportsMTP) { [logger] attempt in
            // A failed MTP initialization can leave incomplete cache files.
            // Normal Metal and CPU must not reuse that attempt's cache.
            let cache = Self.cacheDirectory(root: cacheRoot, modelPath: modelPath, attempt: attempt)
            let engine = try await Self.withCacheRepair(at: cache) { directory in
                let config = try attempt.configuration(modelPath: modelPath, cache: directory)
                let engine = Engine(engineConfig: config)
                try await engine.initialize()
                return engine
            }
            logger.info("Local enhancement engine ready: \(attempt.rawValue, privacy: .public)")
            return engine
        }
    }

    /// Retry once after discarding only this model/backend's generated cache.
    /// An empty cache cannot explain the failure; cancellation must not delete
    /// a cache that may have been built successfully while native code finished.
    nonisolated static func withCacheRepair<T: Sendable>(
        at cache: URL,
        removeCache: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        initialize: @Sendable (URL) async throws -> T
    ) async throws -> T {
        for pass in 0...1 {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            do {
                let result = try await initialize(cache)
                try Task.checkCancellation()
                return result
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                guard pass == 0,
                      !(try FileManager.default.contentsOfDirectory(atPath: cache.path)).isEmpty
                else { throw error }
                try removeCache(cache)
                Logger(subsystem: "com.victorrodrigues.siloquy", category: "LocalEngineLoader")
                    .notice("Retrying local engine initialization with a clean model cache")
            }
        }
        preconditionFailure("The final cache attempt must return or throw")
    }

    /// The injected initializer keeps failure and concurrency tests independent
    /// of model downloads and GPU availability.
    func load<T: Sendable>(
        supportsMTP: Bool,
        initialize: @Sendable (Attempt) async throws -> T
    ) async throws -> T {
        if loading {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            loading = true
        }
        defer {
            if waiters.isEmpty {
                loading = false
            } else {
                waiters.removeFirst().resume()
            }
        }

        let attempts: [Attempt] = supportsMTP ? [.metalMTP, .metal, .cpu] : [.metal, .cpu]
        for attempt in attempts {
            try Task.checkCancellation()
            do {
                let result = try await initialize(attempt)
                try Task.checkCancellation()
                return result
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                logger.warning("Local engine initialization failed (\(attempt.rawValue, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                if attempt == .cpu { throw error }
            }
        }
        preconditionFailure("The CPU attempt must return or throw")
    }
}
