import Foundation
import AppKit
import Carbon.HIToolbox

@MainActor
class MiniRecorderShortcutManager: ObservableObject {
    private var engine: VoiceInkEngine
    private var recorderUIManager: RecorderUIManager
    private var visibilityTask: Task<Void, Never>?
    #if SILOQUY_REDESIGN
    private var stateTask: Task<Void, Never>?
    private var monitoredStartID: UUID?
    #endif
    private var shortcutChangeObserver: NSObjectProtocol?
    private let visibleRecorderMonitor = ShortcutMonitor()
    var isSuspended = false {
        didSet {
            if oldValue != isSuspended { refreshVisibleShortcuts() }
        }
    }
    
    // Double-tap Escape handling
    private var firstEscapePressTime: Date? = nil
    private let escapeDoublePressThreshold: TimeInterval = 1.5
    private var escapeTimeoutTask: Task<Void, Never>?
    
    init(engine: VoiceInkEngine, recorderUIManager: RecorderUIManager) {
        self.engine = engine
        self.recorderUIManager = recorderUIManager
        setupShortcutChangeObserver()
        setupVisibilityObserver()
    }

    private func setupShortcutChangeObserver() {
        shortcutChangeObserver = NotificationCenter.default.addObserver(
            forName: ShortcutStore.shortcutDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            #if !SILOQUY_REDESIGN
            guard
                let action = notification.object as? ShortcutAction,
                action == .cancelRecorder || action == .toggleEnhancement
            else {
                return
            }
            #endif

            Task { @MainActor in
                self?.refreshVisibleShortcuts()
            }
        }
    }

    private func setupVisibilityObserver() {
        #if SILOQUY_REDESIGN
        stateTask = Task { @MainActor [weak self, engine] in
            for await _ in engine.$recordingState.values {
                self?.refreshVisibleShortcuts()
            }
        }
        #endif
        visibilityTask = Task { @MainActor [weak self, recorderUIManager] in
            for await _ in recorderUIManager.$isMiniRecorderVisible.values {
                self?.refreshVisibleShortcuts()
            }
        }
    }

    private func resetEscapeState() {
        #if SILOQUY_REDESIGN
        if firstEscapePressTime != nil { NotificationManager.shared.dismissEscapeHint() }
        #endif
        firstEscapePressTime = nil
        escapeTimeoutTask?.cancel()
        escapeTimeoutTask = nil
    }
    
    #if SILOQUY_REDESIGN
    static func activeActions(state: RecordingState, prompts: [CustomPrompt]) -> [ShortcutAction] {
        guard state == .recording else { return [.cancelRecorder] }
        let tools = prompts.filter(PredefinedPrompts.isBuiltIn)
        return ShortcutAction.miniRecorderStoredActions + tools.map { .writingPrompt($0.id) }
    }

    static func recorderBindings(state: RecordingState, prompts: [CustomPrompt],
                                 settings: DevShortcutSettings) -> [ShortcutAction: Shortcut] {
        var bindings: [ShortcutAction: Shortcut] = [:]
        for action in activeActions(state: state, prompts: prompts) {
            bindings[action] = settings.shortcut(for: action)
        }
        // An output modifier runs only after an uninterrupted release.
        // Prompt and custom key combinations stay with the active editor
        // until the microphone opens.
        if state == .starting, let output = settings.shortcut(for: .toggleEnhancement),
           output.isSingleModifierOnly {
            bindings[.toggleEnhancement] = output
        }
        if bindings[.toggleEnhancement] != nil {
            bindings[.miniRecorderAlternateOutput] = settings.outputAlternate
        }
        return bindings
    }
    #endif

    private func refreshVisibleShortcuts() {
        let visible = recorderUIManager.isMiniRecorderVisible
        #if SILOQUY_REDESIGN
        let startID = engine.activeRecordingStartID
        let starting = engine.recordingState == .starting && startID != nil
        #else
        let starting = false
        #endif
        guard !isSuspended, visible || starting else {
            visibleRecorderMonitor.stop()
            resetEscapeState()
            return
        }

        #if SILOQUY_REDESIGN
        let prompts = engine.getEnhancementService()?.allPrompts ?? []
        var shortcuts = Self.recorderBindings(state: engine.recordingState, prompts: prompts,
                                               settings: ShortcutStore.devSettings)
        #else
        var shortcuts = ShortcutStore.shortcuts(for: ShortcutAction.miniRecorderStoredActions)
        shortcuts.merge(ShortcutStore.promptShortcuts) { _, prompt in prompt }
        #endif

        if shortcuts[.cancelRecorder] == nil {
            shortcuts[.miniRecorderEscape] = .key(keyCode: UInt16(kVK_Escape), modifierFlags: [])
        }

        #if SILOQUY_REDESIGN
        if monitoredStartID == startID {
            if visibleRecorderMonitor.matches(shortcuts) { return }
            if startID != nil, engine.recordingState == .recording,
               visibleRecorderMonitor.addRecorderBindings(shortcuts) { return }
        }
        monitoredStartID = startID
        #else
        if visibleRecorderMonitor.matches(shortcuts) { return }
        resetEscapeState()
        #endif
        visibleRecorderMonitor.start(
            shortcuts: shortcuts,
            onKeyDown: { [weak self] action, _ in
                #if SILOQUY_REDESIGN
                if action == .toggleEnhancement || action == .miniRecorderAlternateOutput {
                    guard let self, !self.isSuspended, let startID else { return }
                    self.engine.toggleRecordingOutput(for: startID)
                    return
                }
                #endif
                Task { @MainActor in
                    await self?.handleMiniRecorderShortcut(action)
                }
            },
            onKeyUp: { _, _ in }
        )
    }

    private func handleMiniRecorderShortcut(_ action: ShortcutAction) async {
        guard !isSuspended, recorderUIManager.isMiniRecorderVisible else { return }

        switch action {
        case .cancelRecorder:
            guard ShortcutStore.shortcut(for: .cancelRecorder) != nil else { return }
            await recorderUIManager.cancelRecording(.cancelShortcut)
        #if !SILOQUY_REDESIGN
        case .toggleEnhancement:
            guard let enhancementService = engine.getEnhancementService() else { return }
            enhancementService.isEnhancementEnabled.toggle()
        #endif
        case .miniRecorderEscape:
            await handleEscapeShortcut()
        #if SILOQUY_REDESIGN
        case .writingPrompt(let id):
            guard engine.recordingState == .recording,
                  let service = engine.getEnhancementService(),
                  let prompt = service.allPrompts.first(where: { $0.id == id }) else { return }
            service.chooseLivePrompt(prompt)
        #else
        case .miniRecorderPrompt(let index):
            handlePromptShortcut(index: index)
        #endif
        default:
            break
        }
    }

    private func handleEscapeShortcut() async {
        guard ShortcutStore.shortcut(for: .cancelRecorder) == nil else { return }

        let now = Date()
        if let firstTime = firstEscapePressTime,
           now.timeIntervalSince(firstTime) <= escapeDoublePressThreshold {
            resetEscapeState()
            await recorderUIManager.cancelRecording(.cancelShortcut)
            return
        }

        firstEscapePressTime = now
        NotificationManager.shared.showNotification(
            context: .escapeHint,
            title: "Press ESC again to cancel recording",
            type: .info,
            duration: escapeDoublePressThreshold
        )
        escapeTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.escapeDoublePressThreshold ?? 1.5) * 1_000_000_000))
            guard !Task.isCancelled, self?.firstEscapePressTime == now else { return }
            self?.firstEscapePressTime = nil
        }
    }

    #if !SILOQUY_REDESIGN
    private func handlePromptShortcut(index: Int) {
        guard let enhancementService = engine.getEnhancementService() else { return }

        // Indexes the slot list, not the offered list. Each dictation language keeps a
        // permanent key, and the one you are speaking leaves its slot empty — pressing
        // that key does nothing, rather than selecting whichever prompt would otherwise
        // have shuffled into the position.
        let slots = enhancementService.promptSlots
        guard index < slots.count, let prompt = slots[index] else { return }

        if !enhancementService.isEnhancementEnabled {
            enhancementService.isEnhancementEnabled = true
        }

        enhancementService.setActivePrompt(prompt)
    }
    #endif

    deinit {
        if let shortcutChangeObserver {
            NotificationCenter.default.removeObserver(shortcutChangeObserver)
        }

        visibilityTask?.cancel()
        #if SILOQUY_REDESIGN
        stateTask?.cancel()
        #endif
        MainActor.assumeIsolated {
            visibleRecorderMonitor.stop()
            resetEscapeState()
        }
    }
}
