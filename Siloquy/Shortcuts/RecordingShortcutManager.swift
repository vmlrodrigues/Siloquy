import Foundation
import AppKit
import Combine
import os

/// A late grant can arrive while the user is still in Settings. Returning to
/// Siloquy remains the fallback for changes made outside the guided flow.
@MainActor
struct ShortcutRecovery {
    static func observe(in center: NotificationCenter = .default,
                        shouldRetry: @escaping () -> Bool, retry: @escaping () -> Void) -> AnyCancellable {
        center.publisher(for: .siloquyAccessibilityGranted)
            .merge(with: center.publisher(for: NSApplication.didBecomeActiveNotification))
            .sink { _ in
                // Both notifications originate on the main thread.
                if shouldRetry() { retry() }
            }
    }

    static func needsRetry(monitoring: Bool, suspended: Bool) -> Bool {
        !monitoring && !suspended
    }

    #if SILOQUY_REDESIGN
    // On 27.3, System Settings can report approval before the system accepts
    // keystrokes. Catch that transition even if the user is already in an editor.
    static func waitForKeyboardAccess(
        delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)],
        read: () -> DictationAccess = { .read() }, refresh: () -> Void
    ) async {
        for delay in delays {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            if !read().awaitingKeystrokes {
                refresh()
                return
            }
        }
    }
    #endif
}

@MainActor
class RecordingShortcutManager: ObservableObject {
    @Published var primaryRecordingShortcut: ShortcutSelection {
        didSet {
            UserDefaults.standard.set(primaryRecordingShortcut.rawValue, forKey: "primaryRecordingShortcut")
            refreshShortcutMonitoring()
        }
    }
    @Published var secondaryRecordingShortcut: ShortcutSelection {
        didSet {
            if secondaryRecordingShortcut == .none {
                ShortcutStore.setShortcut(nil, for: .secondaryRecording)
            }
            UserDefaults.standard.set(secondaryRecordingShortcut.rawValue, forKey: "secondaryRecordingShortcut")
            refreshShortcutMonitoring()
        }
    }
    @Published var primaryRecordingShortcutMode: Mode {
        didSet {
            UserDefaults.standard.set(primaryRecordingShortcutMode.rawValue, forKey: "primaryRecordingShortcutMode")
        }
    }
    @Published var secondaryRecordingShortcutMode: Mode {
        didSet {
            UserDefaults.standard.set(secondaryRecordingShortcutMode.rawValue, forKey: "secondaryRecordingShortcutMode")
        }
    }
    @Published var isMiddleClickToggleEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMiddleClickToggleEnabled, forKey: "isMiddleClickToggleEnabled")
            refreshShortcutMonitoring()
        }
    }
    @Published var middleClickActivationDelay: Int {
        didSet {
            UserDefaults.standard.set(middleClickActivationDelay, forKey: "middleClickActivationDelay")
        }
    }
    
    private var engine: VoiceInkEngine
    private var recorderUIManager: RecorderUIManager
    private var miniRecorderShortcutManager: MiniRecorderShortcutManager
    private var dictationLanguageShortcutManager: DictationLanguageShortcutManager?
    private let shortcutMonitor = ShortcutMonitor()
    private var shortcutChangeObserver: NSObjectProtocol?
    private var recoveryObserver: AnyCancellable?
    #if SILOQUY_REDESIGN
    private var settingsObserver: AnyCancellable?
    private var keyboardAccessCheck: Task<Void, Never>?
    #endif
    private var isOnboardingActive = !SetupProgress.isComplete
    private var isEditingShortcut = false
    private var monitoringSuspended: Bool { isOnboardingActive || isEditingShortcut }
    #if SILOQUY_REDESIGN
    weak var menuBarManager: MenuBarManager?
    #endif
    @Published private var isMonitoring = false
    private let shortcutModeHandler: RecordingShortcutModeHandler

    // MARK: - Helper Properties
    private var canHandleShortcutAction: Bool {
        Self.canHandleShortcutAction(for: engine.recordingState)
    }
    
    // Middle-click event monitoring
    private var middleClickMonitors: [Any?] = []
    private var middleClickTask: Task<Void, Never>?

    enum Mode: String, CaseIterable {
        case toggle = "toggle"
        case pushToTalk = "pushToTalk"
        case hybrid = "hybrid"

        #if SILOQUY_REDESIGN
        /// Read the gesture independently of key migration. Restoring a
        /// push-to-talk preference must never rebind Right Command.
        static func saved(for action: ShortcutAction, in defaults: UserDefaults = .standard) -> Mode {
            let keys: [String]
            switch action {
            case .primaryRecording: keys = ["primaryRecordingShortcutMode", "hotkeyMode1"]
            case .secondaryRecording: keys = ["secondaryRecordingShortcutMode", "hotkeyMode2"]
            default: return .hybrid
            }
            for key in keys {
                if let value = defaults.string(forKey: key), let mode = Mode(rawValue: value) { return mode }
            }
            return .hybrid
        }

        var instructions: String {
            switch self {
            case .hybrid: "Tap to start and stop, or hold while speaking."
            case .pushToTalk: "Hold while speaking. Release to stop."
            case .toggle: "Tap to start. Tap again to stop."
            }
        }
        #endif

        var displayName: String {
            switch self {
            case .toggle: return "Toggle"
            case .pushToTalk: return "Push to Talk"
            case .hybrid: return "Hybrid"
            }
        }
    }

    enum ShortcutSelection: String, CaseIterable {
        case none = "none"
        case custom = "custom"
        
        var displayName: String {
            switch self {
            case .none: return "None"
            case .custom: return "Custom"
            }
        }
    }

    private static func canHandleShortcutAction(for recordingState: RecordingState) -> Bool {
        recordingState != .transcribing &&
        recordingState != .enhancing &&
        recordingState != .busy
    }

    init(engine: VoiceInkEngine, recorderUIManager: RecorderUIManager) {
        #if SILOQUY_REDESIGN
        // Dev imported compatible keys before installing the first event tap.
        self.primaryRecordingShortcut = .custom
        // An unassigned secondary shortcut simply has no entry in the store.
        self.secondaryRecordingShortcut = .custom
        self.primaryRecordingShortcutMode = .saved(for: .primaryRecording)
        self.secondaryRecordingShortcutMode = .saved(for: .secondaryRecording)
        self.isMiddleClickToggleEnabled = UserDefaults.standard.bool(forKey: "isMiddleClickToggleEnabled")
        #else
        ShortcutMigration.migrateLegacyShortcutsIfNeeded()

        self.primaryRecordingShortcut = ShortcutMigration.migrateShortcutSelection(
            action: .primaryRecording,
            allowsNone: false
        )
        self.secondaryRecordingShortcut = ShortcutMigration.migrateShortcutSelection(
            action: .secondaryRecording,
            allowsNone: true
        )

        self.primaryRecordingShortcutMode = ShortcutMigration.migrateShortcutMode(
            for: .primaryRecording
        )
        self.secondaryRecordingShortcutMode = ShortcutMigration.migrateShortcutMode(
            for: .secondaryRecording
        )

        self.isMiddleClickToggleEnabled = UserDefaults.standard.bool(forKey: "isMiddleClickToggleEnabled")
        #endif
        self.middleClickActivationDelay = UserDefaults.standard.integer(forKey: "middleClickActivationDelay")

        let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "RecordingShortcutManager")
        let shortcutModeHandler = RecordingShortcutModeHandler(
            logger: logger,
            canHandleShortcutAction: {
                Self.canHandleShortcutAction(for: engine.recordingState)
            },
            isRecorderVisible: {
                recorderUIManager.isMiniRecorderVisible
            },
            recordingState: {
                engine.recordingState
            },
            toggleMiniRecorder: {
                await recorderUIManager.toggleMiniRecorder()
            },
            cancelRecording: { reason in
                await recorderUIManager.cancelRecording(reason)
            }
        )

        self.engine = engine
        self.recorderUIManager = recorderUIManager
        self.miniRecorderShortcutManager = MiniRecorderShortcutManager(engine: engine, recorderUIManager: recorderUIManager)
        self.shortcutModeHandler = shortcutModeHandler
        shortcutChangeObserver = NotificationCenter.default.addObserver(
            forName: ShortcutStore.shortcutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshShortcutMonitoring()
            }
        }

        recoveryObserver = ShortcutRecovery.observe { [weak self] in
            guard let self else { return false }
            #if SILOQUY_REDESIGN
            // Recheck revocations too. The unchanged-bindings guard below
            // keeps an active key gesture intact on normal app activation.
            return !self.monitoringSuspended
            #else
            return ShortcutRecovery.needsRetry(monitoring: self.isMonitoring, suspended: self.monitoringSuspended)
            #endif
        } retry: { [weak self] in
            self?.refreshShortcutMonitoring()
        }

        #if SILOQUY_REDESIGN
        // A menu-bar user may return directly from Settings to an editor.
        if DictationAccess.Pane.current == .protectionOverride {
            let workspace = NSWorkspace.shared.notificationCenter
            settingsObserver = workspace.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
                .filter { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .bundleIdentifier == "com.apple.systempreferences" }
                .merge(with: workspace.publisher(for: NSWorkspace.didWakeNotification))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshShortcutMonitoring() }
        }
        #endif

        refreshShortcutMonitoring()
    }

    /// Practice owns the local keyboard events until the user finishes or
    /// skips setup. This also applies to replaying setup with existing data.
    func setOnboardingActive(_ active: Bool) {
        guard isOnboardingActive != active else { return }
        isOnboardingActive = active
        refreshShortcutMonitoring()
    }

    #if SILOQUY_REDESIGN
    /// Let the editor see a shortcut even when that key is already bound.
    func setShortcutEditing(_ active: Bool) {
        guard isEditingShortcut != active else { return }
        isEditingShortcut = active
        refreshShortcutMonitoring()
    }
    #endif
    
    private func refreshShortcutMonitoring() {
        #if SILOQUY_REDESIGN
        let access = DictationAccess.read()
        defer { DevShortcutHints.shared.update(access: access, listenerActive: recordingListenerActive) }
        keyboardAccessCheck?.cancel()
        keyboardAccessCheck = nil
        if !monitoringSuspended && access.awaitingKeystrokes {
            keyboardAccessCheck = Task { [weak self] in
                await ShortcutRecovery.waitForKeyboardAccess {
                    self?.refreshShortcutMonitoring()
                }
            }
        }
        miniRecorderShortcutManager.isSuspended = monitoringSuspended || !access.allowed
        #else
        miniRecorderShortcutManager.isSuspended = monitoringSuspended
        #endif
        guard !monitoringSuspended else {
            removeAllMonitoring()
            dictationLanguageShortcutManager = nil
            return
        }

        let shortcuts = globalShortcuts()
        #if SILOQUY_REDESIGN
        if !access.allowed {
            removeAllMonitoring()
            dictationLanguageShortcutManager = nil
            setupMiddleClickMonitoring()
            return
        }
        // Rebuilding prompt slots or rebinding a language also posts a
        // shortcut notification. Preserve any recording gesture in flight.
        if isMonitoring && (shortcuts.isEmpty || recordingListenerActive) && shortcutMonitor.matches(shortcuts) &&
            isMiddleClickToggleEnabled == !middleClickMonitors.isEmpty { return }
        #endif
        removeAllMonitoring()
        refreshShortcutMonitor(shortcuts)
        if isMonitoring && dictationLanguageShortcutManager == nil {
            dictationLanguageShortcutManager = DictationLanguageShortcutManager()
        }
        setupMiddleClickMonitoring()
    }
    
    private func setupMiddleClickMonitoring() {
        guard isMiddleClickToggleEnabled else { return }

        // Mouse Down
        let downMonitor = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self = self, event.buttonNumber == 2 else { return }

            self.middleClickTask?.cancel()
            self.middleClickTask = Task {
                do {
                    #if SILOQUY_REDESIGN
                    let delay = UInt64(clamping: min(self.middleClickActivationDelay, 60_000)) * 1_000_000
                    #else
                    let delay = UInt64(self.middleClickActivationDelay) * 1_000_000
                    #endif
                    try await Task.sleep(nanoseconds: delay)
                    
                    guard self.isMiddleClickToggleEnabled, !Task.isCancelled else { return }
                    
                    Task { @MainActor in
                        guard self.canHandleShortcutAction else { return }
                        await self.recorderUIManager.toggleMiniRecorder()
                    }
                } catch {
                    // Cancelled
                }
            }
        }

        // Mouse Up
        let upMonitor = NSEvent.addGlobalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
            guard let self = self, event.buttonNumber == 2 else { return }
            self.middleClickTask?.cancel()
        }

        middleClickMonitors = [downMonitor, upMonitor]
    }
    
    private func globalShortcuts() -> [ShortcutAction: Shortcut] {
        var shortcuts = ShortcutStore.shortcuts(for: ShortcutAction.globalUtilityActions)
        if primaryRecordingShortcut == .custom {
            shortcuts[.primaryRecording] = ShortcutStore.shortcut(for: .primaryRecording)
        }
        if secondaryRecordingShortcut == .custom {
            shortcuts[.secondaryRecording] = ShortcutStore.shortcut(for: .secondaryRecording)
        }
        return shortcuts
    }

    private func refreshShortcutMonitor(_ shortcuts: [ShortcutAction: Shortcut]) {
        isMonitoring = shortcutMonitor.start(
            shortcuts: shortcuts,
            interruptibleActions: [.primaryRecording, .secondaryRecording],
            canStartHold: { [weak self] in self?.recorderUIManager.isMiniRecorderVisible == false },
            onKeyDown: { [weak self] action, eventTime in
                Task { @MainActor in
                    guard let self, !self.monitoringSuspended else { return }
                    guard let mode = self.recordingMode(for: action) else { return }
                    await self.shortcutModeHandler.handleKeyDown(
                        action: action,
                        eventTime: eventTime,
                        mode: mode
                    )
                }
            },
            onKeyUp: { [weak self] action, eventTime in
                Task { @MainActor in
                    guard let self, !self.monitoringSuspended else { return }
                    if let mode = self.recordingMode(for: action) {
                        await self.shortcutModeHandler.handleKeyUp(
                            action: action,
                            eventTime: eventTime,
                            mode: mode
                        )
                    } else {
                        await self.handleGlobalShortcut(action)
                    }
                }
            },
            onShortcutInterrupted: { [weak self] action, _ in
                Task { @MainActor in
                    guard let self, !self.monitoringSuspended, self.recordingMode(for: action) != nil else { return }
                    await self.shortcutModeHandler.handleInterruption(action: action)
                }
            }
        )
    }

    #if SILOQUY_REDESIGN
    var recordingListenerActive: Bool {
        isMonitoring && ShortcutEventSource.app.hasActiveTap
    }

    var displayedRecordingMode: Mode {
        ShortcutStore.shortcut(for: .primaryRecording) == nil ? secondaryRecordingShortcutMode : primaryRecordingShortcutMode
    }
    #endif

    private func recordingMode(for action: ShortcutAction) -> Mode? {
        switch action {
        case .primaryRecording:
            return primaryRecordingShortcutMode
        case .secondaryRecording:
            return secondaryRecordingShortcutMode
        default:
            return nil
        }
    }

    private func handleGlobalShortcut(_ action: ShortcutAction) async {
        switch action {
        #if SILOQUY_REDESIGN
        case .copyLastTranscription:
            LastTranscriptionService.copyLastTranscription(from: engine.modelContext)
        #endif
        case .pasteLastTranscription:
            LastTranscriptionService.pasteLastTranscription(from: engine.modelContext)
        case .pasteLastEnhancement:
            LastTranscriptionService.pasteLastEnhancement(from: engine.modelContext)
        case .retryLastTranscription:
            LastTranscriptionService.retryLastTranscription(
                from: engine.modelContext,
                transcriptionModelManager: engine.transcriptionModelManager,
                serviceRegistry: engine.serviceRegistry,
                enhancementService: engine.enhancementService
            )
        case .openHistoryWindow:
            #if SILOQUY_REDESIGN
            menuBarManager?.openMainWindowAndNavigate(to: "History")
            #else
            HistoryWindowController.shared.showHistoryWindow(
                modelContainer: engine.modelContext.container,
                engine: engine
            )
            #endif
        case .quickAddToDictionary:
            DictionaryQuickAddManager.shared.toggle(modelContainer: engine.modelContext.container)
        default:
            break
        }
    }

    private func removeAllMonitoring() {
        shortcutMonitor.stop()
        isMonitoring = false
        
        for monitor in middleClickMonitors {
            if let monitor = monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        middleClickMonitors = []
        middleClickTask?.cancel()
        
        shortcutModeHandler.reset()
    }
    
    var isShortcutConfigured: Bool {
        #if SILOQUY_REDESIGN
        return ShortcutStore.shortcut(for: .primaryRecording) != nil ||
            ShortcutStore.shortcut(for: .secondaryRecording) != nil
        #else
        let isPrimaryShortcutConfigured = primaryRecordingShortcut != .none && ShortcutStore.shortcut(for: .primaryRecording) != nil
        let isSecondaryShortcutConfigured = secondaryRecordingShortcut == .none || ShortcutStore.shortcut(for: .secondaryRecording) != nil
        return isPrimaryShortcutConfigured && isSecondaryShortcutConfigured
        #endif
    }
    
    func updateShortcutStatus() {
        // Called when a shortcut changes
        refreshShortcutMonitoring()
    }
    
    deinit {
        #if SILOQUY_REDESIGN
        keyboardAccessCheck?.cancel()
        #endif
        if let shortcutChangeObserver {
            NotificationCenter.default.removeObserver(shortcutChangeObserver)
        }

        MainActor.assumeIsolated {
            removeAllMonitoring()
        }
    }
}

@MainActor
final class RecordingShortcutModeHandler {
    private let logger: Logger
    private let canHandleShortcutAction: @MainActor () -> Bool
    private let isRecorderVisible: @MainActor () -> Bool
    private let recordingState: @MainActor () -> RecordingState
    private let toggleMiniRecorder: @MainActor () async -> Void
    private let cancelRecording: @MainActor (RecordingCancellation) async -> Void

    private var shortcutPressStartTime: TimeInterval?
    #if !SILOQUY_REDESIGN
    private var isHandsFreeRecording = false
    private var lastShortcutPressTime: Date?
    private let shortcutPressCooldown: TimeInterval = 0.5
    #endif
    private var isShortcutPressed = false
    private var activeRecordingShortcutAction: ShortcutAction?
    private var interruptedRecordingActions = Set<ShortcutAction>()
    private var activeShortcutCanCancelAccidentalStart = false
    private let hybridPressThreshold: TimeInterval = 0.5

    init(
        logger: Logger,
        canHandleShortcutAction: @escaping @MainActor () -> Bool,
        isRecorderVisible: @escaping @MainActor () -> Bool,
        recordingState: @escaping @MainActor () -> RecordingState,
        toggleMiniRecorder: @escaping @MainActor () async -> Void,
        cancelRecording: @escaping @MainActor (RecordingCancellation) async -> Void
    ) {
        self.logger = logger
        self.canHandleShortcutAction = canHandleShortcutAction
        self.isRecorderVisible = isRecorderVisible
        self.recordingState = recordingState
        self.toggleMiniRecorder = toggleMiniRecorder
        self.cancelRecording = cancelRecording
    }

    func reset() {
        isShortcutPressed = false
        shortcutPressStartTime = nil
        #if !SILOQUY_REDESIGN
        isHandsFreeRecording = false
        #endif
        activeRecordingShortcutAction = nil
        interruptedRecordingActions.removeAll()
        activeShortcutCanCancelAccidentalStart = false
    }

    func handleKeyDown(
        action: ShortcutAction,
        eventTime: TimeInterval,
        mode: RecordingShortcutManager.Mode
    ) async {
        if interruptedRecordingActions.remove(action) != nil {
            return
        }

        #if SILOQUY_REDESIGN
        // The menu, an automation or either recording key can start a
        // session. A stop press owns no hold and must never be debounced.
        guard !isShortcutPressed, canHandleShortcutAction() else { return }
        switch recordingState() {
        case .starting:
            await cancelRecording(.standard)
            return
        case .recording:
            await toggleMiniRecorder()
            return
        case .idle:
            guard !isRecorderVisible() else { return }
        case .transcribing, .enhancing, .busy:
            return
        }
        #else
        if let lastTrigger = lastShortcutPressTime,
           Date().timeIntervalSince(lastTrigger) < shortcutPressCooldown {
            return
        }

        guard !isShortcutPressed else { return }
        lastShortcutPressTime = Date()
        #endif
        isShortcutPressed = true
        activeRecordingShortcutAction = action
        activeShortcutCanCancelAccidentalStart = canCurrentShortcutPressCancelAccidentalStart
        shortcutPressStartTime = eventTime

        #if SILOQUY_REDESIGN
        await toggleMiniRecorder()
        #else
        switch mode {
        case .toggle, .hybrid:
            if isHandsFreeRecording {
                isHandsFreeRecording = false
                guard canHandleShortcutAction() else { return }
                logger.notice("handleShortcutKeyDown: toggling mini recorder (hands-free toggle)")
                await toggleMiniRecorder()
                return
            }

            if !isRecorderVisible() {
                guard canHandleShortcutAction() else { return }
                logger.notice("handleShortcutKeyDown: toggling mini recorder (key down while not visible)")
                await toggleMiniRecorder()
            }

        case .pushToTalk:
            if !isRecorderVisible() {
                guard canHandleShortcutAction() else { return }
                logger.notice("handleShortcutKeyDown: starting recording (push-to-talk key down)")
                await toggleMiniRecorder()
            }
        }
        #endif
    }

    func handleKeyUp(
        action: ShortcutAction,
        eventTime: TimeInterval,
        mode: RecordingShortcutManager.Mode
    ) async {
        guard isShortcutPressed, activeRecordingShortcutAction == action else { return }
        isShortcutPressed = false
        activeRecordingShortcutAction = nil
        activeShortcutCanCancelAccidentalStart = false

        #if SILOQUY_REDESIGN
        let duration = shortcutPressStartTime.map { eventTime - $0 } ?? 0
        shortcutPressStartTime = nil
        guard mode == .pushToTalk || (mode == .hybrid && duration >= hybridPressThreshold),
              canHandleShortcutAction() else { return }
        switch recordingState() {
        case .starting: await cancelRecording(.standard)
        case .recording: await toggleMiniRecorder()
        default: break
        }
        #else
        switch mode {
        case .toggle:
            isHandsFreeRecording = true

        case .pushToTalk:
            if isRecorderVisible() {
                guard canHandleShortcutAction() else { return }
                logger.notice("handleShortcutKeyUp: stopping recording (push-to-talk key up)")
                await toggleMiniRecorder()
            }

        case .hybrid:
            let pressDuration = shortcutPressStartTime.map { eventTime - $0 } ?? 0
            if pressDuration >= hybridPressThreshold && recordingState() == .recording {
                guard canHandleShortcutAction() else { return }
                logger.notice("handleShortcutKeyUp: stopping recording (hybrid push-to-talk, duration=\(pressDuration, privacy: .public)s)")
                await toggleMiniRecorder()
            } else {
                isHandsFreeRecording = true
            }
        }

        shortcutPressStartTime = nil
        #endif
    }

    func handleInterruption(action: ShortcutAction) async {
        guard isShortcutPressed, activeRecordingShortcutAction == action else {
            if canCurrentShortcutPressCancelAccidentalStart {
                interruptedRecordingActions.insert(action)
            }
            return
        }

        guard activeShortcutCanCancelAccidentalStart else { return }

        logger.notice("handleShortcutInterruption: cancelling recording shortcut that became part of a larger key chord")
        reset()
        await cancelRecording(.interruptedShortcut)
    }

    private var canCurrentShortcutPressCancelAccidentalStart: Bool {
        !isRecorderVisible() && recordingState() == .idle
    }
}
