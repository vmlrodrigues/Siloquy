import AppKit
import CoreGraphics
import Foundation

#if SILOQUY_REDESIGN
private extension ShortcutAction {
    var isRecorderControl: Bool {
        switch self {
        case .miniRecorderEscape, .cancelRecorder, .toggleEnhancement, .miniRecorderAlternateOutput, .writingPrompt: true
        default: false
        }
    }
}

private extension Shortcut {
    var isBareCommand: Bool { isModifierOnly && modifierFlags == .command }
}
#endif

final class ShortcutMonitor {
    enum EventKind {
        case keyDown
        case keyUp
        case flagsChanged
    }

    private struct ShortcutState {
        var shortcut: Shortcut
        var isDown = false
        var pressedAt: TimeInterval?
        var isInterrupted = false
        var waitingForChord = false
    }

    private var shortcuts: [ShortcutAction: ShortcutState] = [:]
    private var interruptibleActions: Set<ShortcutAction> = []
    private var onKeyDown: ((ShortcutAction, TimeInterval) -> Void)?
    private var onKeyUp: ((ShortcutAction, TimeInterval) -> Void)?
    private var onShortcutInterrupted: ((ShortcutAction, TimeInterval) -> Void)?
    private var canStartHold: (() -> Bool)?
    private let source: ShortcutEventSource
    private var isInstalled = false
    private var generation = 0

    init(source: ShortcutEventSource = .app) {
        self.source = source
    }

    private static let shortcutInterruptionWindow: TimeInterval = 1.0

    deinit {
        stop()
    }

    func matches(_ bindings: [ShortcutAction: Shortcut]) -> Bool {
        guard bindings.isEmpty || isInstalled else { return false }
        return shortcuts.mapValues(\.shortcut) == bindings
    }

    #if SILOQUY_REDESIGN
    /// When the mic opens, add the live writing tools without dropping an
    /// Option press already in progress or an output event queued on main.
    func addRecorderBindings(_ bindings: [ShortcutAction: Shortcut]) -> Bool {
        guard isInstalled, shortcuts.allSatisfy({ bindings[$0.key] == $0.value.shortcut }) else { return false }
        for (action, shortcut) in bindings where shortcuts[action] == nil {
            shortcuts[action] = ShortcutState(shortcut: shortcut)
        }
        return true
    }

    fileprivate func hasChord(using flags: NSEvent.ModifierFlags) -> Bool {
        shortcuts.values.contains {
            !$0.shortcut.isModifierOnly && $0.shortcut.modifierFlags.isSuperset(of: flags)
        }
    }

    fileprivate var heldRecordingKey: Shortcut? {
        for action in interruptibleActions {
            if let state = shortcuts[action], state.isDown, !state.waitingForChord,
               !state.isInterrupted || state.shortcut.isBareCommand {
                return state.shortcut
            }
        }
        return nil
    }

    fileprivate func chord(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> ShortcutAction? {
        shortcuts.first { $0.value.shortcut.matchesKeyEvent(keyCode: keyCode, modifierFlags: flags) }?.key
    }

    fileprivate func recorderModifier(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        shortcuts.contains { action, state in
            action.isRecorderControl && state.shortcut.isModifierOnly &&
                (state.isDown ? state.shortcut.shouldReleaseModifierEvent(keyCode: keyCode, modifierFlags: flags)
                              : state.shortcut.matchesModifierEvent(keyCode: keyCode, modifierFlags: flags))
        }
    }
    #endif

    @discardableResult
    func start(
        shortcuts: [ShortcutAction: Shortcut],
        interruptibleActions: Set<ShortcutAction> = [],
        canStartHold: (() -> Bool)? = nil,
        onKeyDown: @escaping (ShortcutAction, TimeInterval) -> Void,
        onKeyUp: @escaping (ShortcutAction, TimeInterval) -> Void,
        onShortcutInterrupted: ((ShortcutAction, TimeInterval) -> Void)? = nil
    ) -> Bool {
        stop()

        for (action, shortcut) in shortcuts {
            self.shortcuts[action] = ShortcutState(shortcut: shortcut)
        }

        guard !self.shortcuts.isEmpty else {
            return true
        }

        self.interruptibleActions = interruptibleActions
        self.canStartHold = canStartHold
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp
        self.onShortcutInterrupted = onShortcutInterrupted

        isInstalled = source.add(self)
        return isInstalled
    }

    func stop() {
        if isInstalled { source.remove(self) }
        isInstalled = false
        generation &+= 1
        shortcuts = [:]
        interruptibleActions = []
        canStartHold = nil
        onKeyDown = nil
        onKeyUp = nil
        onShortcutInterrupted = nil
    }

    fileprivate func resetPressedShortcutsAfterTapInterruption() {
        let eventTime = ProcessInfo.processInfo.systemUptime
        let pressedActions = shortcuts.compactMap { action, state in
            state.isDown ? action : nil
        }

        guard !pressedActions.isEmpty else {
            return
        }

        for action in pressedActions {
            if let state = shortcuts[action] {
                shortcuts[action] = ShortcutState(shortcut: state.shortcut)
                if state.waitingForChord { continue }
            }
            dispatchKeyUp(for: action, eventTime: eventTime)
        }
    }

    fileprivate func handleEvent(
        kind: EventKind,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        eventTime: TimeInterval,
        isRepeat: Bool,
        recorderFlags: NSEvent.ModifierFlags? = nil,
        holdingCommand: Bool = false
    ) -> Bool {
        var shouldSuppress = false

        #if SILOQUY_REDESIGN
        // The editor finishes on key-down and restores global shortcuts.
        // A held capture key must not immediately trigger the new action.
        if isRepeat {
            return shortcuts.values.contains { $0.isDown && $0.shortcut.keyCode == keyCode }
        }
        #endif

        if recorderFlags == nil && (kind == .keyDown || (holdingCommand && kind == .flagsChanged)) {
            handleShortcutInterruptions(keyCode: keyCode, eventTime: eventTime)
        }

        for action in Array(shortcuts.keys) {
            guard var state = shortcuts[action] else {
                continue
            }

            var flags = modifierFlags
            #if SILOQUY_REDESIGN
            if action.isRecorderControl {
                // A Command press that started this take still belongs to
                // the foreground app for typing chords such as ⌘1.
                // A pending Option tap still needs to see the third key
                // so its release cannot also change the recording output.
                if holdingCommand && kind == .keyDown && recorderFlags == nil && !state.waitingForChord { continue }
                flags = recorderFlags ?? modifierFlags
            }
            #endif
            if state.shortcut.isModifierOnly {
                handleModifierOnlyShortcut(
                    action: action,
                    state: state,
                    kind: kind,
                    keyCode: keyCode,
                    modifierFlags: flags,
                    eventTime: eventTime
                )
                continue
            }

            #if SILOQUY_REDESIGN
            // Let modifier changes through to the foreground app. Finish
            // a chord on physical key-up even if its modifier went up first.
            if kind == .flagsChanged { continue }
            if kind == .keyDown && state.isDown && keyCode == state.shortcut.keyCode {
                shouldSuppress = true
                continue
            }
            #endif
            let transition = transitionForKeyShortcut(
                state.shortcut,
                isDown: state.isDown,
                kind: kind,
                keyCode: keyCode,
                modifierFlags: flags
            )

            switch transition {
            case .none:
                break
            case .suppress:
                shouldSuppress = true
            case .keyDown:
                state.isDown = true
                state.pressedAt = eventTime
                state.isInterrupted = false
                shortcuts[action] = state
                shouldSuppress = true
                dispatchKeyDown(for: action, eventTime: eventTime)
            case .keyUp:
                state.isDown = false
                state.pressedAt = nil
                state.isInterrupted = false
                shortcuts[action] = state
                shouldSuppress = true
                dispatchKeyUp(for: action, eventTime: eventTime)
            }
        }

        return shouldSuppress
    }

    private enum ShortcutTransition {
        case none
        case suppress
        case keyDown
        case keyUp
    }

    private func transitionForKeyShortcut(
        _ shortcut: Shortcut,
        isDown: Bool,
        kind: EventKind,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags
    ) -> ShortcutTransition {
        switch kind {
        case .keyDown:
            guard shortcut.matchesKeyEvent(keyCode: keyCode, modifierFlags: modifierFlags) else {
                return .none
            }

            return isDown ? .suppress : .keyDown
        case .keyUp:
            return isDown && keyCode == shortcut.keyCode ? .keyUp : .none
        case .flagsChanged:
            guard isDown else {
                return .none
            }

            let currentFlags = Shortcut.normalizedModifierFlags(
                modifierFlags,
                forKeyCode: shortcut.keyCode
            )
            return currentFlags.isSuperset(of: shortcut.modifierFlags) ? .suppress : .keyUp
        }
    }

    private func handleModifierOnlyShortcut(
        action: ShortcutAction,
        state: ShortcutState,
        kind: EventKind,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        eventTime: TimeInterval
    ) {
        var state = state

        #if SILOQUY_REDESIGN
        if state.waitingForChord {
            if kind == .keyDown || (kind == .flagsChanged && keyCode != state.shortcut.keyCode) {
                // A chord owns the entire gesture, including modifier release.
                state.isInterrupted = true
                shortcuts[action] = state
            } else if kind == .flagsChanged {
                shortcuts[action] = ShortcutState(shortcut: state.shortcut)
                guard !state.isInterrupted else { return }
                dispatchKeyDown(for: action, eventTime: state.pressedAt ?? eventTime)
                dispatchKeyUp(for: action, eventTime: eventTime)
            }
            return
        }
        #endif

        guard kind == .flagsChanged else {
            return
        }

        if state.isDown {
            if state.shortcut.shouldReleaseModifierEvent(keyCode: keyCode, modifierFlags: modifierFlags) {
                state.isDown = false
                state.pressedAt = nil
                state.isInterrupted = false
                shortcuts[action] = state
                dispatchKeyUp(for: action, eventTime: eventTime)
            }

            return
        }

        if state.shortcut.matchesModifierEvent(keyCode: keyCode, modifierFlags: modifierFlags) {
            state.isDown = true
            state.pressedAt = eventTime
            state.isInterrupted = false
            #if SILOQUY_REDESIGN
            // Bare recorder actions such as cancel should never run on
            // the first key of a combination. Command is shared with the
            // foreground app even before the recorder installs its keys.
            let records = interruptibleActions.contains(action)
            let canStart = records && canStartHold?() != false
            if !canStart || state.shortcut.isBareCommand || source.hasChord(using: state.shortcut.modifierFlags) {
                state.waitingForChord = true
                shortcuts[action] = state
                // Once recording, an overlapping modifier can safely wait
                // until release. A slow chord must not stop dictation.
                if canStart {
                    beginHoldIfStillPressed(action, pressedAt: eventTime)
                }
                return
            }
            #endif
            shortcuts[action] = state
            dispatchKeyDown(for: action, eventTime: eventTime)
        }
    }

    #if SILOQUY_REDESIGN
    private func beginHoldIfStillPressed(_ action: ShortcutAction, pressedAt: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, generation] in
            guard let self, self.generation == generation,
                  var state = self.shortcuts[action], state.waitingForChord, !state.isInterrupted,
                  state.pressedAt == pressedAt else { return }
            state.waitingForChord = false
            self.shortcuts[action] = state
            self.dispatchKeyDown(for: action, eventTime: pressedAt)
        }
    }
    #endif

    private func handleShortcutInterruptions(keyCode: UInt16, eventTime: TimeInterval) {
        for action in interruptibleActions {
            guard var state = shortcuts[action],
                  state.isDown,
                  !state.waitingForChord,
                  !state.isInterrupted,
                  let pressedAt = state.pressedAt,
                  state.shortcut.isInterruptedByAdditionalKeyDown(keyCode: keyCode)
            else {
                continue
            }

            #if SILOQUY_REDESIGN
            if state.shortcut.isBareCommand {
                // Even a slow chord must discard the speculative start.
                guard keyCode != state.shortcut.keyCode else { continue }
            } else if Shortcut.isModifierKeyCode(keyCode) || eventTime - pressedAt > Self.shortcutInterruptionWindow {
                continue
            }
            #else
            guard !Shortcut.isModifierKeyCode(keyCode), eventTime - pressedAt <= Self.shortcutInterruptionWindow else { continue }
            #endif
            state.isInterrupted = true
            shortcuts[action] = state
            dispatchShortcutInterrupted(for: action, eventTime: eventTime)
        }
    }

    private func dispatchKeyDown(for action: ShortcutAction, eventTime: TimeInterval) {
        DispatchQueue.main.async { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            self.onKeyDown?(action, eventTime)
        }
    }

    private func dispatchKeyUp(for action: ShortcutAction, eventTime: TimeInterval) {
        DispatchQueue.main.async { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            self.onKeyUp?(action, eventTime)
        }
    }

    private func dispatchShortcutInterrupted(for action: ShortcutAction, eventTime: TimeInterval) {
        DispatchQueue.main.async { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            self.onShortcutInterrupted?(action, eventTime)
        }
    }
}

/// Dev gestures can share a modifier across scopes. Deliver each event to
/// every scope before swallowing it, so a language or prompt chord can
/// interrupt a pending dictation key. The tap lives on the main run loop.
final class ShortcutEventSource {
    #if SILOQUY_REDESIGN
    static let app = ShortcutEventSource()
    #else
    static var app: ShortcutEventSource { ShortcutEventSource() }
    #endif
    private let monitors = NSHashTable<ShortcutMonitor>.weakObjects()
    private var eventTap: CFMachPort?
    #if SILOQUY_REDESIGN
    var hasActiveTap: Bool {
        guard let eventTap, CFMachPortIsValid(eventTap) else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }
    #endif
    private var eventTapRunLoopSource: CFRunLoopSource?
    private let simulatedTap: (() -> Bool)?

    init(simulatedTap: (() -> Bool)? = nil) {
        self.simulatedTap = simulatedTap
    }

    convenience init(usesGlobalTap: Bool) {
        self.init(simulatedTap: usesGlobalTap ? nil : { true })
    }

    #if SILOQUY_REDESIGN
    fileprivate func hasChord(using flags: NSEvent.ModifierFlags) -> Bool {
        monitors.allObjects.contains { $0.hasChord(using: flags) }
    }

    /// A held recording modifier would otherwise turn Esc into ⌥Esc and
    /// ⌘1 into ⌥⌘1. Prefer an explicit chord and only relax matching for a
    /// live recorder action, never for a global paste or language shortcut.
    private func recorderFlags(for held: Shortcut, kind: ShortcutMonitor.EventKind,
                               keyCode: UInt16, flags: NSEvent.ModifierFlags,
                               monitors: [ShortcutMonitor]) -> NSEvent.ModifierFlags? {
        guard kind != .keyUp else { return nil }
        for candidate in [flags, flags.subtracting(held.modifierFlags)] {
            if kind == .flagsChanged {
                guard held.isModifierOnly, keyCode != held.keyCode else { return nil }
                if monitors.contains(where: { $0.recorderModifier(keyCode: keyCode, flags: candidate) }) {
                    return candidate
                }
                continue
            }
            for monitor in monitors {
                guard let action = monitor.chord(keyCode: keyCode, flags: candidate) else { continue }
                guard action.isRecorderControl else { return nil }
                if held.isBareCommand && candidate.contains(.command) { return nil }
                return candidate
            }
        }
        return nil
    }
    #endif

    fileprivate func add(_ monitor: ShortcutMonitor) -> Bool {
        #if SILOQUY_REDESIGN
        // Another scope (a language or the recorder) can still hold the
        // shared tap after a permission change invalidated its port.
        if eventTap != nil && !hasActiveTap { removeEventTap() }
        #endif
        guard eventTap != nil || (simulatedTap?() ?? installEventTap()) else { return false }
        monitors.add(monitor)
        return true
    }

    fileprivate func remove(_ monitor: ShortcutMonitor) {
        monitors.remove(monitor)
        guard monitors.allObjects.isEmpty else { return }
        removeEventTap()
    }

    private func removeEventTap() {
        if let eventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapRunLoopSource, .commonModes)
            self.eventTapRunLoopSource = nil
        }

        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    @discardableResult
    func send(
        kind: ShortcutMonitor.EventKind,
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        eventTime: TimeInterval,
        isRepeat: Bool = false
    ) -> Bool {
        var shouldSuppress = false
        let active = monitors.allObjects
        #if SILOQUY_REDESIGN
        // Snapshot before dispatch. One monitor may release or interrupt
        // the hold while the others still need to see the same gesture.
        let held = active.lazy.compactMap(\.heldRecordingKey).first
        let holdingCommand = held?.isBareCommand == true
        let recorderFlags = isRepeat ? nil : held.flatMap {
            self.recorderFlags(for: $0, kind: kind, keyCode: keyCode, flags: modifierFlags, monitors: active)
        }
        #else
        let recorderFlags: NSEvent.ModifierFlags? = nil
        let holdingCommand = false
        #endif
        for monitor in active {
            if monitor.handleEvent(
                kind: kind, keyCode: keyCode, modifierFlags: modifierFlags,
                eventTime: eventTime, isRepeat: isRepeat, recorderFlags: recorderFlags, holdingCommand: holdingCommand
            ) {
                shouldSuppress = true
            }
        }
        return shouldSuppress
    }

    private func installEventTap() -> Bool {
        // This is an active tap, using the same event posting grant as paste.
        // Never trigger a prompt at launch or ask for Input Monitoring.
        guard DictationAccess.read().allowed else {
            return false
        }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let source = Unmanaged<ShortcutEventSource>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                source.monitors.allObjects.forEach { $0.resetPressedShortcutsAfterTapInterruption() }
                if let eventTap = source.eventTap {
                    CGEvent.tapEnable(tap: eventTap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let shouldSuppress = source.handleCGEvent(type: type, event: event)
            return shouldSuppress ? nil : Unmanaged.passUnretained(event)
        }

        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventMask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0) else {
            CFMachPortInvalidate(eventTap)
            return false
        }

        self.eventTap = eventTap
        eventTapRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        return true
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Bool {
        #if SILOQUY_REDESIGN
        // CursorPaster sends its own Command-V, including a Left Command press.
        // That press must never start the next dictation.
        if event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return false }
        #endif
        guard let eventKind = ShortcutMonitor.EventKind(type) else {
            return false
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let modifierFlags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        return send(
            kind: eventKind,
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            eventTime: ProcessInfo.processInfo.systemUptime,
            isRepeat: eventKind == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        )
    }

    private static let eventMask: CGEventMask = [
        CGEventType.keyDown,
        CGEventType.keyUp,
        CGEventType.flagsChanged
    ].reduce(CGEventMask(0)) { mask, type in
        mask | (CGEventMask(1) << Int(type.rawValue))
    }
}

private extension ShortcutMonitor.EventKind {
    init?(_ type: CGEventType) {
        switch type {
        case .keyDown:
            self = .keyDown
        case .keyUp:
            self = .keyUp
        case .flagsChanged:
            self = .flagsChanged
        default:
            return nil
        }
    }
}
