#if SILOQUY_REDESIGN
import SwiftUI

struct DevOfflinePreparation: View {
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @EnvironmentObject private var whisper: WhisperModelManager

    private var busy: Bool {
        files.isProcessingAudio || engine.recordingState != .idle ||
        !languages.downloadingLanguages.isEmpty || !whisper.downloadProgress.isEmpty ||
        languages.offlinePreparation.contains { item in
            guard let model = item.model as? FluidAudioModel else { return false }
            return fluid.isFluidAudioModelDownloading(model)
        }
    }

    var body: some View {
        let plan = languages.offlinePreparation
        if languages.needsOfflinePreparation {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(plan) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(item.names) · \(item.model.displayName)")
                            .fontWeight(.medium)
                        if let speech = item.model as? FluidAudioModel, let status = fluid.downloadStatus(for: speech) {
                            ParakeetDownloadProgress(status: status)
                        } else if let status = whisper.downloadProgress[item.model.name + "_main"] {
                            ProgressView(value: status)
                            Text(status, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        } else if languages.preparingModelName == item.model.name {
                            Text("Preparing…")
                        } else if !item.requiresDownload {
                            Text("Ready to verify on this Mac")
                        } else if item.estimatedBytes > 0 {
                            Text("About \(item.estimatedBytes >> 20) MB to download")
                        } else {
                            Text("Download from Apple")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if plan.contains(where: { item in item.languages.contains { languages.isReady($0) } }) {
                    Text("Your current model stays in place until the replacement works.")
                        .foregroundStyle(.secondary)
                }
                if let issue = languages.preparationIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if languages.isPreparingOffline {
                    HStack {
                        Label(languages.isStoppingPreparation ? "Stopping setup…" : "Preparing offline dictation…",
                              systemImage: "arrow.down.circle")
                        Button("Cancel setup") { languages.cancelOfflinePreparation() }
                            .disabled(languages.isStoppingPreparation)
                    }
                    if languages.isStoppingPreparation {
                        Text("You can dictate again when the current step stops.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Dictation, language changes and file transcription pause during setup. You can cancel and keep completed downloads.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Prepare for offline use") {
                        languages.prepareForOfflineUse(fluid: fluid, whisper: whisper)
                    }
                    .disabled(busy || !languages.checkedAppleLocales)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif
