#if SILOQUY_REDESIGN
import SwiftData
import SwiftUI

/// The full history rule takes precedence on older installations with both flags set.
enum DevRetentionPolicy: Hashable, Identifiable {
    case keep
    case audio(days: Int)
    case history(minutes: Int)

    enum Scope: String, CaseIterable {
        case keep = "Keep everything"
        case audio = "Delete audio only"
        case history = "Delete text and audio"
    }

    static var current: Self { read(from: .standard) }

    static func read(from defaults: UserDefaults) -> Self {
        if defaults.bool(forKey: "IsTranscriptionCleanupEnabled") {
            return .history(minutes: defaults.object(forKey: "TranscriptionRetentionMinutes") as? Int ?? 1440)
        }
        if defaults.bool(forKey: "IsAudioCleanupEnabled") {
            return .audio(days: defaults.object(forKey: "AudioRetentionPeriod") as? Int ?? 7)
        }
        return .keep
    }

    var scope: Scope {
        switch self {
        case .keep: .keep
        case .audio: .audio
        case .history: .history
        }
    }

    var id: Self { self }

    static func duration(_ minutes: Int) -> String {
        if minutes <= 0 { return "Immediately" }
        if minutes.isMultiple(of: 1440) { return minutes == 1440 ? "1 day" : "\(minutes / 1440) days" }
        if minutes.isMultiple(of: 60) { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    var immediateDeletionMessage: String? {
        guard case .history(let minutes) = self, minutes <= 0 else { return nil }
        return "Immediate deletion is on. New dictations won’t appear here."
    }

    var summary: String {
        switch self {
        case .keep: "Keep text and recordings until I delete them"
        case .audio(let days): "Keep text and delete audio after \(Self.duration(days * 1440))"
        case .history(0): "Delete text and audio immediately"
        case .history(let minutes): "Delete text and audio after \(Self.duration(minutes))"
        }
    }

    var warning: String {
        switch self {
        case .keep: "Automatic deletion will stop. Previously deleted items can’t be restored."
        case .audio(let days): "Recordings older than \(Self.duration(days * 1440)) can be deleted immediately. The text will stay in History. This can’t be undone."
        case .history(0): "This permanently deletes existing history and recordings. New dictations won’t be saved. Copy, Paste and Retry Last will be unavailable. New file results stay in the file list until you clear it or quit. This can’t be undone."
        case .history(let minutes): "This permanently deletes transcripts and recordings older than \(Self.duration(minutes)), including existing entries. This can’t be undone."
        }
    }

    func save(to defaults: UserDefaults) {
        if case .audio(let days) = self { defaults.set(days, forKey: "AudioRetentionPeriod") }
        if case .history(let minutes) = self { defaults.set(minutes, forKey: "TranscriptionRetentionMinutes") }
        defaults.set(scope == .audio, forKey: "IsAudioCleanupEnabled")
        defaults.set(scope == .history, forKey: "IsTranscriptionCleanupEnabled")
    }
}

struct DevRetentionSettings: View {
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @State private var saved = DevRetentionPolicy.current
    @State private var draft = DevRetentionPolicy.current
    @State private var confirmation: DevRetentionPolicy?

    var body: some View {
        Form {
            Section {
                LabeledContent("Current rule", value: saved.summary)
                Picker("Automatic deletion", selection: Binding(
                    get: { draft.scope },
                    set: { selection in
                        if selection == saved.scope { draft = saved; return }
                        switch selection {
                        case .keep: draft = .keep
                        case .audio: draft = .audio(days: 7)
                        case .history: draft = .history(minutes: 1440)
                        }
                    }
                )) {
                    ForEach(DevRetentionPolicy.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                switch draft {
                case .keep: EmptyView()
                case .audio(let days):
                    Picker("Keep recordings for", selection: $draft) {
                        ForEach(Array(Set([1, 3, 7, 14, 30, days])).sorted(), id: \.self) { count in
                            Text(DevRetentionPolicy.duration(count * 1440)).tag(DevRetentionPolicy.audio(days: count))
                        }
                    }
                case .history(let minutes):
                    Picker("Delete after", selection: $draft) {
                        ForEach(Array(Set([0, 60, 1440, 4320, 10080, minutes])).sorted(), id: \.self) { count in
                            Text(DevRetentionPolicy.duration(count)).tag(DevRetentionPolicy.history(minutes: count))
                        }
                    }
                }
                if draft != saved {
                    LabeledContent {
                        Button("Cancel") { draft = saved }
                        Button(draft == .keep ? "Stop automatic deletion" : "Review changes…") {
                            if draft == .keep { apply(.keep) } else { confirmation = draft }
                        }
                    } label: {
                        Text("Unsaved change").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("History and recordings")
            } footer: {
                if files.isProcessingAudio {
                    Text("Finish transcribing audio before changing automatic deletion.")
                } else if engine.recordingState != .idle {
                    Text("Finish this dictation before changing automatic deletion.")
                } else {
                    Text(draft == .keep
                         ? "To delete specific dictations, open All history on Home and select the entries."
                         : draft.warning)
                }
            }
            .disabled(engine.recordingState != .idle || files.isProcessingAudio)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .alert(item: $confirmation) { rule in
            Alert(title: Text("Change automatic deletion?"), message: Text(rule.warning),
                  primaryButton: .destructive(Text("Apply rule")) { apply(rule) },
                  secondaryButton: .cancel())
        }
    }

    private func apply(_ policy: DevRetentionPolicy) {
        guard engine.recordingState == .idle, !files.isProcessingAudio else { return }
        policy.save(to: .standard)
        saved = policy
        TranscriptionAutoCleanupService.shared.applyPolicy()
    }
}
#endif
