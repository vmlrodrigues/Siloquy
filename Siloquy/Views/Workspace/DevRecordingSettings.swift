#if SILOQUY_REDESIGN
import SwiftUI
import SwiftData

struct DevRecordingSettings: View {
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var menu: MenuBarManager
    @EnvironmentObject private var recorder: RecorderUIManager
    @ObservedObject private var sounds = SoundManager.shared
    @ObservedObject private var media = MediaController.shared
    @AppStorage("restoreClipboardAfterPaste") private var restoreClipboard = true
    @AppStorage("clipboardRestoreDelay") private var clipboardDelay = 2.0
    @AppStorage("showLiveTextPreview") private var livePreview = true

    var body: some View {
        Form {
            Section("Recording") {
                DevMicrophonePicker()
                Group {
                    Toggle("Show words as I speak", isOn: $livePreview)
                    Toggle("Play dictation sounds", isOn: $sounds.isEnabled)
                    Toggle("Mute other audio while recording", isOn: $media.isSystemMuteEnabled)
                    LegacyMediaSetting()
                }
                .disabled(engine.recordingState != .idle)
            }

            Section {
                Toggle("Restore the clipboard after pasting", isOn: $restoreClipboard)
                if restoreClipboard {
                    Picker("Restore after", selection: $clipboardDelay) {
                        ForEach(Array(Set([0.25, 0.5, 1, 2, 5, clipboardDelay])).sorted(), id: \.self) { delay in
                            Text("\(delay.formatted()) s").tag(delay)
                        }
                    }
                }
            } header: {
                Text("Pasting")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(restoreClipboard
                         ? "A longer delay gives slow apps more time to paste. You’ll wait that long to use the previous clipboard again."
                         : "Your last dictation stays on the clipboard until you copy something else.")
                    Text(DevRetentionPolicy.current == .history(minutes: 0)
                         ? "If Siloquy can’t send Paste, you can copy or discard the text. Immediate deletion leaves no copy in History."
                         : "If pasting fails, choose Copy when offered or copy the saved text from History.")
                }
            }

            AppearanceAndStartupSettings(recorderType: $recorder.recorderType,
                                         hideDockIcon: $menu.isMenuBarOnly,
                                         recorderBusy: engine.recordingState != .idle)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct AppearanceAndStartupSettings: View {
    @Binding var recorderType: String
    @Binding var hideDockIcon: Bool
    let recorderBusy: Bool
    var login: LoginItemSettings = .shared

    var body: some View {
        Section("Appearance and startup") {
            Picker("Recorder", selection: $recorderType) {
                Text("Notch").tag("notch")
                Text("Floating").tag("mini")
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(recorderBusy)
            Toggle("Hide the Dock icon when the window closes", isOn: $hideDockIcon)
            LaunchAtLoginSetting(login: login)
        }
    }
}

/// Only expose pausing if the user previously enabled the experimental feature.
/// Keep the control visible until navigation so a click can be undone.
private struct LegacyMediaSetting: View {
    @ObservedObject private var playback = PlaybackController.shared
    @State private var wasEnabled = PlaybackController.shared.isPauseMediaEnabled

    var body: some View {
        if wasEnabled {
            Toggle("Pause media while recording", isOn: $playback.isPauseMediaEnabled)
        }
    }
}

struct DevMaintenanceSettings: View {
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @ObservedObject private var languages = DictationLanguageManager.shared
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var menu: MenuBarManager
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @EnvironmentObject private var recorder: RecorderUIManager
    @EnvironmentObject private var models: TranscriptionModelManager
    @EnvironmentObject private var enhancement: AIEnhancementService

    var body: some View {
        Form {
            Section {
                LabeledContent("Save a backup") {
                    Button("Export…") {
                        ImportExportService.shared.exportSettings(
                            enhancementService: enhancement, recordingShortcutManager: shortcuts,
                            menuBarManager: menu, mediaController: .shared, playbackController: .shared,
                            soundManager: .shared, recorderUIManager: recorder, modelContext: modelContext
                        )
                    }
                }
                LabeledContent("Restore from a backup") {
                    Button("Import…") {
                        ImportExportService.shared.importSettings(
                            enhancementService: enhancement, recordingShortcutManager: shortcuts,
                            menuBarManager: menu, mediaController: .shared, playbackController: .shared,
                            soundManager: .shared, recorderUIManager: recorder, modelContext: modelContext,
                            transcriptionModelManager: models
                        )
                    }
                    .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
                }
            } header: {
                Text("Backup")
            } footer: {
                Text("Includes dictionary entries, replacements, recorder appearance, sound, formatting and paste settings. Languages, output defaults, spelling, shortcuts, microphone, live preview, deletion rules and History stay on this Mac. New backups require the redesigned app.")
            }
            Section {
                DiagnosticsSettingsView()
                LabeledContent("System and app details") { CopySystemInfoButton() }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Review exported logs and system information before sharing them.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
#endif
