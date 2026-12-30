import SwiftData
import Foundation

@MainActor
enum Persistence {
    private static let disk: ModelContainer? = {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SiloquyUITests") {
            return try? ModelContainer(for: DictationEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        #endif
        return try? ModelContainer(for: DictationEntry.self)
    }()
    static let available = disk != nil
    // Never replace a damaged store. Keep dictation usable for copying.
    static let container: ModelContainer = disk ?? {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try! ModelContainer(for: DictationEntry.self, configurations: config)
    }()

    static func save(_ result: DictationResult, at date: Date) -> Bool {
        guard available else { return false }
        return save(result, in: container.mainContext, retention: .current, at: date)
    }

    static func save(_ result: DictationResult, in context: ModelContext, retention: HistoryRetention, at date: Date = .now) -> Bool {
        // The shortcut may be the only entry point for weeks. A failed prune
        // must not roll back the incoming dictation.
        HistoryMaintenance.prune(context, retention: retention)
        let entry = DictationEntry(rawText: result.original, enhancedText: result.text, usedEnhancement: result.changed)
        entry.createdAt = date
        context.insert(entry)
        do { try context.save(); return true }
        catch { context.rollback(); return false }
    }
}
