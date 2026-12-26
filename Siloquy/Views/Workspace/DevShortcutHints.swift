#if SILOQUY_REDESIGN
import Combine
import Foundation

/// Keep open windows and the menu bar in sync with the same bindings as the recorder.
@MainActor
final class DevShortcutHints: ObservableObject {
    static let shared = DevShortcutHints(access: .read(), defaults: .standard)

    private let defaults: UserDefaults
    private var observer: AnyCancellable?
    @Published private(set) var access: DictationAccess
    @Published private(set) var available = false
    @Published private(set) var needsAccessReview = false

    init(access: DictationAccess, defaults: UserDefaults) {
        self.defaults = defaults
        self.access = access
        observer = NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        update(access: access, listenerActive: false)
    }

    // The app can start at login without opening a window. Distinguish an
    // unexpected loss of access from someone who already chose manual copy.
    func update(access: DictationAccess, listenerActive: Bool) {
        if access.allowed { SetupProgress.Readiness.setManualCopy(false, in: defaults) }
        let review = access.needsOverrideChoice && SetupProgress.isComplete(in: defaults)
            && !SetupProgress.Readiness.choseManualCopy(in: defaults)
        let usable = access.allowed && listenerActive
        if self.access != access { self.access = access }
        if available != usable { available = usable }
        if needsAccessReview != review { needsAccessReview = review }
    }

    func keepManualCopy() {
        guard needsAccessReview else { return }
        SetupProgress.Readiness.setManualCopy(true, in: defaults)
        needsAccessReview = false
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
