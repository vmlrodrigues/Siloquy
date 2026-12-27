#if SILOQUY_REDESIGN
import Combine
import Foundation

/// Keep open windows and the menu bar in sync with the same bindings as the recorder.
@MainActor
final class DevShortcutHints: ObservableObject {
    static let shared = DevShortcutHints(access: .read(), defaults: .standard)

    enum Problem: Equatable {
        case keystrokes, listener

        var explanation: String {
            switch self {
            case .keystrokes: "macOS approved access, but shortcuts and automatic paste are still off."
            case .listener: "Your shortcut is inactive. Automatic paste is still available."
            }
        }

        static func detect(access: DictationAccess, listenerActive: Bool, configured: Bool, suspended: Bool) -> Self? {
            guard !suspended else { return nil }
            if access.awaitingKeystrokes { return .keystrokes }
            return access.allowed && configured && !listenerActive ? .listener : nil
        }
    }

    private let defaults: UserDefaults
    private let delays: [Duration]
    private var startedRecovery = false
    private(set) var recovery: Task<Void, Never>?
    @Published private(set) var problem: Problem?
    // Setup can already have spent minutes waiting for the grant. Offer a
    // restart immediately while still giving macOS time to recover on its own.
    var canRestart: Bool { problem != nil }
    private var observer: AnyCancellable?
    @Published private(set) var access: DictationAccess
    @Published private(set) var available = false
    @Published private(set) var needsPermissionReview = false

    // The menu-bar reminder is specific to the optional override on 27.3.
    var needsAccessReview: Bool { needsPermissionReview && access.needsOverrideChoice }

    init(access: DictationAccess, defaults: UserDefaults,
         delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]) {
        self.delays = delays
        self.defaults = defaults
        self.access = access
        observer = NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        update(access: access, listenerActive: false, suspended: true)
    }

    // The app can start at login without opening a window. Distinguish an
    // unexpected loss of access from someone who already chose manual copy.
    func update(access: DictationAccess, listenerActive: Bool, configured: Bool = true,
                suspended: Bool = false, retry: (@MainActor () -> Void)? = nil) {
        if access.allowed { SetupProgress.Readiness.setManualCopy(false, in: defaults) }
        let review = !access.approved && SetupProgress.isComplete(in: defaults)
            && !SetupProgress.Readiness.choseManualCopy(in: defaults)
        let usable = access.allowed && listenerActive
        if self.access != access { self.access = access }
        if available != usable { available = usable }
        if needsPermissionReview != review { needsPermissionReview = review }

        let issue = Problem.detect(access: access, listenerActive: listenerActive,
                                   configured: configured, suspended: suspended)
        if problem != issue {
            recovery?.cancel()
            recovery = nil
            startedRecovery = false
            problem = issue
        }
        // App activation and Settings refreshes mustn't reset the same retry
        // window. A grant, revocation or suspension cancels it immediately.
        guard let issue, let retry, !startedRecovery else { return }
        startedRecovery = true
        recovery = Task { [weak self, delays] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, self?.problem == issue else { return }
                retry()
            }
            guard !Task.isCancelled, self?.problem == issue else { return }
            self?.recovery = nil
        }
    }

    deinit { recovery?.cancel() }

    var homeTitle: String {
        if problem != nil || needsPermissionReview { return "Shortcuts unavailable." }
        return "Ready to dictate."
    }

    func keepManualCopy() {
        guard needsAccessReview else { return }
        SetupProgress.Readiness.setManualCopy(true, in: defaults)
        needsPermissionReview = false
    }

    var recording: Shortcut? {
        ShortcutStore.shortcut(for: .primaryRecording) ?? ShortcutStore.shortcut(for: .secondaryRecording)
    }

    func label(for action: ShortcutAction) -> String? {
        if action == .toggleEnhancement, ShortcutStore.devSettings.outputAlternate != nil {
            return "either Option key"
        }
        return ShortcutStore.shortcut(for: action)?.instructionLabel
    }

    /// Settings still displays configured bindings while global keys are off.
    func availableLabel(for action: ShortcutAction) -> String? {
        available ? label(for: action) : nil
    }
}
#endif
