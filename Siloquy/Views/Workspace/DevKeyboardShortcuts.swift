#if SILOQUY_REDESIGN
import SwiftUI

struct DevKeyboardShortcuts: View {
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var manager: RecordingShortcutManager
    @EnvironmentObject private var writing: AIEnhancementService
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    @StateObject private var recorder = ShortcutRecorderModel()
    @State private var confirmReset = false
    @State private var showMore = false
    @State private var showLegacyMouse = UserDefaults.standard.bool(forKey: "isMiddleClickToggleEnabled") ||
        UserDefaults.standard.dictionary(forKey: DevUpgrade.snapshotKey)?["isMiddleClickToggleEnabled"] as? Bool == true

    private var recordingDetail: String {
        if let problem = shortcuts.problem { return problem.explanation }
        guard shortcuts.access.allowed else {
            return "To use global shortcuts, review access in Settings → Permissions."
        }
        let instructions = manager.primaryRecordingShortcutMode.instructions
        guard shortcuts.available else { return "Shortcuts are currently inactive." }
        let cancelKey = shortcuts.label(for: .cancelRecorder) ?? "Esc twice"
        return "\(instructions) Press \(cancelKey) to cancel."
    }

    private var languageActions: [ShortcutAction] {
        languages.enabled.count > 1 ? languages.enabled.map { .dictationLanguage($0.id) } : []
    }

    private var historyActions: [ShortcutAction] {
        ShortcutAction.globalUtilityActions.filter { $0 != .pasteLastEnhancement }
    }

    private var customCount: Int {
        let additional: [ShortcutAction] = [.secondaryRecording, .cancelRecorder] + languageActions
            + historyActions + writing.devShortcutPrompts.map { .writingPrompt($0.id) }
        return additional.filter { ShortcutStore.hasOverride(for: $0) && ShortcutStore.shortcut(for: $0) != nil }.count
    }

    var body: some View {
        Form {
            Section {
                row(.primaryRecording, detail: recordingDetail,
                    gesture: $manager.primaryRecordingShortcutMode)
                row(.toggleEnhancement, detail: "Switch between Original and Refine wording in the language you’re speaking.")
                row(.pasteLastEnhancement, detail: "Paste the refined or translated text when available, otherwise the original.")
            } footer: {
                if engine.recordingState != .idle {
                    Text("Finish this dictation before changing shortcuts.")
                } else {
                    Text("Click a shortcut to change it. Press Esc to cancel the edit.")
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showMore) {
                    row(.secondaryRecording, detail: manager.secondaryRecordingShortcutMode.instructions,
                        gesture: $manager.secondaryRecordingShortcutMode)
                    row(.cancelRecorder)
                    if showLegacyMouse {
                        Toggle("Dictate with the middle mouse button", isOn: $manager.isMiddleClickToggleEnabled)
                            .disabled(recorder.isRecording)
                    }
                    groupTitle("Writing tools", detail: languageActions.isEmpty
                               ? "Use while recording."
                               : "Use while recording. Translation requires a different source language.")
                    ForEach(writing.devShortcutPrompts) { prompt in
                        row(.writingPrompt(prompt.id), prompt.devActionTitle)
                    }
                    if !languageActions.isEmpty {
                        groupTitle("Dictation language", detail: "Switch languages in any app before recording.")
                        ForEach(languageActions, id: \.self) { row($0) }
                    }
                    groupTitle("History and dictionary", detail: "Shortcuts you assign here work in every app.")
                    ForEach(historyActions, id: \.self) { row($0) }
                } label: {
                    HStack {
                        Text("More shortcuts")
                        if customCount > 0 {
                            Text("\(customCount) custom").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { showMore.toggle() }
                }
            }

            if ShortcutStore.hasAnyDevOverrides || manager.primaryRecordingShortcutMode != .hybrid || manager.secondaryRecordingShortcutMode != .hybrid {
                Section {
                    Button("Restore all shortcut defaults…") { confirmReset = true }
                        .disabled(recorder.isRecording)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(engine.recordingState != .idle)
        .onReceive(recorder.$isRecording.removeDuplicates()) { manager.setShortcutEditing($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            recorder.cancel()
        }
        .onChange(of: engine.recordingState) { _, state in
            if state != .idle { recorder.cancel() }
        }
        .onChange(of: showMore) { _, _ in recorder.cancel() }
        .onDisappear {
            recorder.cancel()
            manager.setShortcutEditing(false)
        }
        .alert("Shortcut unavailable", isPresented: Binding(
            get: { recorder.errorMessage != nil },
            set: { if !$0 { recorder.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(recorder.errorMessage ?? "")
        }
        .alert("Restore all shortcut defaults?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Restore defaults", role: .destructive) {
                manager.primaryRecordingShortcutMode = .hybrid
                manager.secondaryRecordingShortcutMode = .hybrid
                ShortcutStore.resetDevShortcuts()
            }
        } message: {
            #if LOCAL_BUILD
            let outputKey = "Left Option"
            #else
            let outputKey = "either Option key"
            #endif
            Text("This removes your custom shortcuts in \(AppContainer.displayName). Use \(DevelopmentShortcuts.recording.instructionLabel) to dictate, \(outputKey) to switch output and \(RecommendedSettings.pasteLastEnhancementShortcut.instructionLabel) to paste the last result. Press Esc twice to cancel.")
        }
    }

    private func groupTitle(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private func row(_ action: ShortcutAction, _ customTitle: String? = nil, detail: String? = nil,
                     gesture: Binding<RecordingShortcutManager.Mode>? = nil) -> some View {
        let title = customTitle ?? action.displayName
        let editing = recorder.activeAction == action
        let changed = ShortcutStore.hasOverride(for: action)
        let menuDefault = changed ? nil : ShortcutStore.menuDefault(for: action)
        let key = ShortcutStore.shortcut(for: action) ?? menuDefault
        let cancel = action == .cancelRecorder
        let hasDefault = cancel || ShortcutStore.defaultShortcut(for: action) != nil || ShortcutStore.menuDefault(for: action) != nil
        let eitherOption = action == .toggleEnhancement && ShortcutStore.devSettings.outputAlternate != nil
        let fallback = eitherOption ? "Either Option" : (cancel && key == nil ? "Esc twice" : nil)
        let label = fallback ?? key?.instructionLabel ?? "Unassigned"
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle = menuDefault != nil ? "Menu only" : detail {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                if let gesture, gesture.wrappedValue != .hybrid {
                    Button("Use tap or hold") { gesture.wrappedValue = .hybrid }
                        .buttonStyle(.link)
                        .disabled(editing)
                        .accessibilityLabel("Use tap or hold for \(title)")
                        .help("Tap to start and stop or hold while speaking. Your shortcut stays the same.")
                }
            }
            Spacer()
            Button {
                if editing {
                    recorder.cancel()
                } else {
                    recorder.start(action: action)
                }
            } label: {
                ShortcutVisualization(shortcut: editing ? recorder.previewShortcut : (eitherOption ? nil : key),
                                      isRecording: editing, defaultLabel: fallback)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(editing ? "Cancel shortcut edit" : "Change shortcut for \(title)")
            .accessibilityValue(editing ? "Press shortcut" : label)
            .help(editing ? "Press Esc to cancel" : "Change shortcut for \(title)")
            HStack(spacing: 8) {
                if key != nil && !cancel {
                    Button {
                        ShortcutStore.setShortcut(nil, for: action)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .accessibilityLabel("Clear shortcut for \(title)")
                    .help("Clear shortcut")
                }
                if changed && (key == nil || hasDefault) {
                    Button {
                        restore(action)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel("Restore default for \(title)")
                    .help("Restore default")
                }
            }
            .disabled(editing)
            .frame(width: 44, alignment: .leading)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .disabled(recorder.isRecording && !editing)
        .onDisappear {
            if recorder.activeAction == action { recorder.cancel() }
        }
    }

    private func restore(_ action: ShortcutAction) {
        if let error = ShortcutStore.validationErrorForReset(action),
           let key = ShortcutStore.defaultShortcut(for: action) ?? ShortcutStore.menuDefault(for: action) {
            recorder.errorMessage = error.notificationTitle(for: key)
            return
        }
        ShortcutStore.resetShortcut(for: action)
    }
}
#endif
