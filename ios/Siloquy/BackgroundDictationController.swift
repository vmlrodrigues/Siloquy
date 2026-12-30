import ActivityKit
import Foundation

typealias ActivityStage = DictationActivityAttributes.ContentState.Stage

@MainActor
final class RecordingActivity {
    typealias Recording = Activity<DictationActivityAttributes>
    private var current: Recording?
    private var observer: Task<Void, Never>?
    private var startedAt = Date()

    var active: Bool { current?.activityState == .active }

    func closeInterrupted(id: UUID) async {
        for old in Recording.activities where old.attributes.sessionID == id {
            await old.end(content(.interrupted), dismissalPolicy: .immediate)
        }
    }

    func start(id: UUID, languageBadge: String, lost: @escaping @MainActor () -> Void) async throws {
        for old in Recording.activities { await old.end(nil, dismissalPolicy: .immediate) }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw DictationError.activities }
        startedAt = .now
        let activity: Recording
        do {
            activity = try Recording.request(attributes: .init(sessionID: id, languageBadge: languageBadge), content: content(.starting))
        } catch {
            throw DictationError.activityStart
        }
        current = activity
        observer = Task {
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .dismissed || state == .ended { lost(); return }
            }
        }
    }

    func update(_ stage: ActivityStage, since: Date? = nil, nearingLimit: Bool = false) async {
        if let since { startedAt = since }
        await current?.update(content(stage, nearingLimit: nearingLimit))
    }

    func end(_ stage: ActivityStage) async {
        observer?.cancel()
        observer = nil
        await current?.end(content(stage), dismissalPolicy: .after(.now.addingTimeInterval(3)))
        current = nil
    }

    private func content(_ stage: ActivityStage, nearingLimit: Bool = false) -> ActivityContent<DictationActivityAttributes.ContentState> {
        ActivityContent(state: .init(stage: stage, startedAt: startedAt, nearingLimit: nearingLimit ? true : nil), staleDate: nil)
    }
}
