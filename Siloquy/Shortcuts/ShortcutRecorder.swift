import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import SwiftUI

struct ShortcutRecorder: View {
    let action: ShortcutAction
    let defaultShortcut: Shortcut?
    let onShortcutChanged: () -> Void

    @StateObject private var recorder = ShortcutRecorderModel()
    @State private var recorderID = UUID()
    @State private var shortcut: Shortcut?

    init(
        action: ShortcutAction,
        defaultShortcut: Shortcut? = nil,
        onShortcutChanged: @escaping () -> Void = {}
    ) {
        self.action = action
        self.defaultShortcut = defaultShortcut
        self.onShortcutChanged = onShortcutChanged
        _shortcut = State(initialValue: ShortcutStore.shortcut(for: action))
    }

    var body: some View {
        #if SILOQUY_REDESIGN
        Button("Keyboard shortcuts") {
            NotificationCenter.default.post(name: .navigateToDestination, object: nil,
                                            userInfo: ["destination": ViewType.shortcuts.rawValue])
        }
        .buttonStyle(.link)
        #else
        HStack(spacing: 4) {
            Button {
                if recorder.isRecording {
                    recorder.cancel()
                } else {
                    NotificationCenter.default.post(
                        name: Self.shortcutRecordingDidStart,
                        object: recorderID
                    )
                    clearShortcutBeforeRecording()
                    recorder.start(action: action) { newShortcut in
                        shortcut = newShortcut
                        onShortcutChanged()
                    }
                }
            } label: {
                ShortcutVisualization(
                    shortcut: displayedShortcut,
                    isRecording: recorder.isRecording
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .help(accessibilityLabel)

        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { notification in
            guard let changedAction = notification.object as? ShortcutAction, changedAction == action else { return }
            shortcut = ShortcutStore.shortcut(for: action)
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.shortcutRecordingDidStart)) { notification in
            guard let activeRecorderID = notification.object as? UUID, activeRecorderID != recorderID else { return }
            recorder.cancel()
        }
        .onDisappear {
            recorder.cancel()
        }
        #endif
    }

    private var accessibilityLabel: String {
        if recorder.isRecording {
            return recorder.previewShortcut?.displayString ?? "Press shortcut"
        }

        return displayedShortcut?.displayString ?? "Record shortcut"
    }

    private var displayedShortcut: Shortcut? {
        if recorder.isRecording {
            return recorder.previewShortcut
        }

        return shortcut ?? defaultShortcut
    }

    private func clearShortcutBeforeRecording() {
        ShortcutStore.setShortcut(nil, for: action)
        shortcut = nil
        onShortcutChanged()
    }

    private static let shortcutRecordingDidStart = Notification.Name("ShortcutRecorderRecordingDidStart")
}

struct ShortcutVisualization: View {
    let shortcut: Shortcut?
    let isRecording: Bool
    var defaultLabel: String? = nil
    #if SILOQUY_REDESIGN
    private let emptyLabel = "Add shortcut"
    #else
    private let emptyLabel = "Record"
    #endif

    private func tokens(for shortcut: Shortcut) -> [String] {
        #if SILOQUY_REDESIGN
        if shortcut.isSingleModifierOnly { return [shortcut.instructionLabel] }
        #endif
        return shortcut.displayTokens
    }

    var body: some View {
        HStack(spacing: 4) {
            if let shortcut {
                ForEach(Array(tokens(for: shortcut).enumerated()), id: \.offset) { _, token in
                    ShortcutKeyCap(title: token, isRecording: isRecording)
                }
            } else if let defaultLabel, !isRecording {
                ShortcutKeyCap(title: defaultLabel, isRecording: false)
            } else {
                if isRecording {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                }

                Text(isRecording ? "Press shortcut" : emptyLabel)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(isRecording ? .primary : .secondary)
            }
        }
        .padding(4)
        .frame(minWidth: shortcut == nil && defaultLabel == nil ? 104 : nil, minHeight: 26)
        .fixedSize(horizontal: true, vertical: false)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(NSColor.controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(isRecording ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.25), lineWidth: 1)
        }
    }
}

private struct ShortcutKeyCap: View {
    let title: String
    let isRecording: Bool

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 5)
            .frame(minHeight: 18)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(backgroundColor)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(borderColor, lineWidth: 1)
            }
    }

    private var foregroundColor: Color {
        Color(NSColor.textBackgroundColor)
    }

    private var backgroundColor: Color {
        Color(NSColor.labelColor)
    }

    private var borderColor: Color {
        isRecording ? Color.accentColor.opacity(0.65) : foregroundColor.opacity(0.28)
    }
}

final class ShortcutRecorderModel: ObservableObject {
    @Published var isRecording = false
    @Published var previewShortcut: Shortcut?

    private var localMonitor: Any?
    private var onCapture: ((Shortcut) -> Void)?
    private(set) var activeAction: ShortcutAction?
    #if SILOQUY_REDESIGN
    @Published var errorMessage: String?
    private let settings: DevShortcutSettings

    init(settings: DevShortcutSettings = ShortcutStore.devSettings) {
        self.settings = settings
    }
    #endif
    private var pendingModifierShortcut: Shortcut?
    private var peakModifierFlags: NSEvent.ModifierFlags = []

    deinit {
        removeRecordingMonitor()
    }

    func start(action: ShortcutAction, onCapture: @escaping (Shortcut) -> Void = { _ in }) {
        cancel()

        activeAction = action
        self.onCapture = onCapture
        isRecording = true
        previewShortcut = nil
        installRecordingMonitor()
    }

    func cancel() {
        removeRecordingMonitor()
        resetRecordingState()
    }

    private func finish(with shortcut: Shortcut) {
        guard let activeAction else {
            cancel()
            return
        }

        #if SILOQUY_REDESIGN
        let error = settings.validationError(for: shortcut, action: activeAction)
        #else
        let error = ShortcutValidator.validationError(for: shortcut, action: activeAction)
        #endif
        if let validationError = error {
            cancel()
            showErrorNotification(validationError.notificationTitle(for: shortcut))
            return
        }

        let capture = onCapture
        removeRecordingMonitor()
        #if SILOQUY_REDESIGN
        // Commit while the app's shortcut handlers are still paused.
        settings.setShortcut(shortcut, for: activeAction)
        resetRecordingState()
        #else
        resetRecordingState()
        ShortcutStore.setShortcut(shortcut, for: activeAction)
        #endif
        capture?(shortcut)
    }

    private func resetRecordingState() {
        isRecording = false
        previewShortcut = nil
        onCapture = nil
        activeAction = nil
        pendingModifierShortcut = nil
        peakModifierFlags = []
    }

    private func showErrorNotification(_ title: String) {
        #if SILOQUY_REDESIGN
        errorMessage = title
        #else
        Task { @MainActor in
            NotificationManager.shared.showNotification(
                title: title,
                type: .error
            )
        }
        #endif
    }

    private func installRecordingMonitor() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            let shouldConsume = self.handleRecordingEvent(event)
            return shouldConsume ? nil : event
        }
    }

    private func removeRecordingMonitor() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    func handleRecordingEvent(_ event: NSEvent) -> Bool {
        guard isRecording else {
            return false
        }

        switch event.type {
        case .keyDown:
            if event.isARepeat { return true }
            return handleKeyDown(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
        case .flagsChanged:
            return handleFlagsChanged(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
        default:
            return false
        }
    }

    private func handleKeyDown(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: keyCode)

        if keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
            cancel()
            return true
        }

        guard !Shortcut.isModifierKeyCode(keyCode) else {
            return true
        }

        #if SILOQUY_REDESIGN && LOCAL_BUILD
        // Dev leaves Right Command combinations to the user's other dictation app.
        if modifierFlags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 {
            cancel()
            errorMessage = "Use Left Command for key combinations. Right Command combinations pass through to other apps."
            return true
        }
        #endif
        let shortcut = Shortcut.key(keyCode: keyCode, modifierFlags: modifiers)
        previewShortcut = shortcut
        finish(with: shortcut)
        return true
    }

    private func handleFlagsChanged(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: keyCode)

        if modifiers.isEmpty,
           Shortcut.isFunctionKeyCode(keyCode),
           Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: nil).contains(.function) {
            return true
        }

        if !modifiers.isEmpty {
            peakModifierFlags.formUnion(modifiers)
            let singleModifierKeyCode = Shortcut.modifierKeyCodeForSingleModifierEvent(
                keyCode: keyCode,
                modifiers: peakModifierFlags
            )
            let shortcut = Shortcut.modifierOnly(
                keyCode: singleModifierKeyCode,
                modifierFlags: peakModifierFlags
            )

            // Preview the chord either way so the user sees their modifiers register,
            // but only arm a *single* modifier for commit. Which action this is for makes
            // no difference — the ambiguity is in the chord, not the action.
            //
            // One modifier is never a prefix in practice: hold ⌥ and press E and
            // `handleKeyDown` fires first, so this path only runs when the chord is
            // released having pressed nothing, which says the modifier *is* the shortcut.
            // Two or more is the ambiguous case — releasing ⌥⌘ on the way to ⌥⌘E must not
            // commit ⌥⌘ — so it stays unarmed and the recorder keeps listening (#59).
            previewShortcut = shortcut
            pendingModifierShortcut = singleModifierKeyCode == nil ? nil : shortcut
            return true
        }

        if let pendingModifierShortcut {
            finish(with: pendingModifierShortcut)
            return true
        }

        // Nothing to commit: two or more modifiers were released without a key, which
        // is as likely to be an abandoned run at a combination as a deliberate chord. Go
        // back to waiting rather than committing a guess or leaving a stale preview.
        previewShortcut = nil
        peakModifierFlags = []
        return true
    }
}
