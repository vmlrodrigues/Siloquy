#if SILOQUY_REDESIGN
import SwiftUI

/// Setup, updates and recovery for the local writing model.
struct DevGemmaStatus: View {
    @ObservedObject var gemma: GemmaService
    private let model = GemmaService.e4b
    @State private var confirmRepair = false

    var body: some View {
        let state = gemma.downloadStates[model.id] ?? .notDownloaded
        let installed = gemma.isDownloaded(model)
        let updating = gemma.isUpdatingModel && !gemma.needsSetup
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Label(model.displayName, systemImage: "desktopcomputer")
                    .fontWeight(.medium)
                    .fixedSize()
                Spacer()
                if case .downloading(let fraction) = state, !updating {
                    progress(fraction)
                } else if installed {
                    installedStatus
                } else if case .error = state {
                    Button("Retry download · \(model.formattedSize)") { gemma.startDownload(for: model) }
                } else {
                    Button("Download · \(model.formattedSize)") { gemma.startDownload(for: model) }
                }
            }

            if case .downloading(let fraction) = state {
                if updating {
                    HStack(spacing: 12) {
                        if !gemma.isCheckingDownload { Text("Updating Gemma…") }
                        progress(fraction)
                    }
                    note("You can keep refining and translating. If you cancel, your current version stays installed.")
                }
            } else if gemma.updateAvailable && !gemma.needsSetup && gemma.engineState != .initializing {
                if case .error(let reason) = state {
                    note("Your current version still works. \(reason)")
                    updateButton("Retry update")
                } else {
                    note("A Gemma update is available. It may catch more repetition but take a little longer to refine.")
                    updateButton("Update")
                }
            } else if case .error(let reason) = state {
                note(reason)
            } else if !installed {
                note("Allow \(GemmaStorage.requiredSize(for: model)) of free space to download and prepare Gemma.")
            }
        }
        .onAppear { gemma.refreshDownloadStates() }
        .alert("Download a fresh copy of Gemma?", isPresented: $confirmRepair) {
            Button("Cancel", role: .cancel) {}
            Button("Download · \(model.formattedSize)") { gemma.repairModel() }
        } message: {
            Text("Allow \(GemmaStorage.requiredSize(for: model)) of free space. Siloquy will check the download before replacing the existing copy. You can keep dictating with Original.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func updateButton(_ title: String) -> some View {
        HStack(spacing: 12) {
            Button("\(title) · \(model.formattedSize)") { gemma.updateModel() }
            note("Allow \(GemmaStorage.requiredSize(for: model)) of free space.")
        }
    }

    @ViewBuilder
    private var installedStatus: some View {
        switch gemma.engineState {
        case .ready:
            Label("Ready on this Mac", systemImage: "checkmark.circle")
        case .notReady:
            Text("Installed on this Mac")
        case .initializing:
            ProgressView().controlSize(.small)
            Text("Loading…")
        case .error(let reason):
            Text("Couldn’t load").help(reason)
            Button("Retry") { Task { await gemma.initializeEngine() } }
            Button("Repair…") { confirmRepair = true }
        }
    }

    @ViewBuilder
    private func progress(_ fraction: Double) -> some View {
        if gemma.waitingForIdle {
            Text("Waiting until Siloquy is idle…")
        } else if gemma.isCheckingDownload {
            ProgressView().controlSize(.small)
            Text(gemma.isUpdatingModel ? "Preparing update…" : "Checking download…")
        } else {
            ProgressView(value: fraction).frame(maxWidth: 150)
                .accessibilityLabel(gemma.isUpdatingModel ? "Gemma update" : "Gemma download")
            Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            if gemma.isUpdatingModel { Text("of \(model.formattedSize)") }
        }
        Button("Cancel") { gemma.cancelDownload(for: model) }
    }
}
#endif
