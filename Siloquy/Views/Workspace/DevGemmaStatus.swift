#if SILOQUY_REDESIGN
import SwiftUI

/// Setup and recovery for the single local enhancement model.
struct DevGemmaStatus: View {
    @ObservedObject var gemma: GemmaService
    private let model = GemmaService.e4b
    @State private var confirmRepair = false

    var body: some View {
        HStack(spacing: 12) {
            Label(model.displayName, systemImage: "desktopcomputer")
                .fontWeight(.medium)
                .fixedSize()
            Spacer()
            if case .downloading(let fraction) = gemma.downloadStates[model.id] {
                ProgressView(value: fraction).frame(maxWidth: 150)
                Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                Button("Cancel") { gemma.cancelDownload(for: model) }
            } else if gemma.isDownloaded(model) {
                switch gemma.engineState {
                case .ready:
                    Label("Ready on this Mac", systemImage: "checkmark.circle")
                case .notReady:
                    Text("Installed on this Mac")
                case .initializing:
                    ProgressView().controlSize(.small)
                    Text("Loading…")
                case .error(let reason):
                    if case .error(let error) = gemma.downloadStates[model.id] {
                        Text("Repair failed").help(error)
                    } else {
                        Text("Couldn’t load").help(reason)
                    }
                    Button("Retry") { Task { await gemma.initializeEngine() } }
                    Button("Repair…") { confirmRepair = true }
                }
            } else if case .error(let reason) = gemma.downloadStates[model.id] {
                Text("Download failed").help(reason)
                Button("Retry download") { gemma.startDownload(for: model) }
            } else {
                Button("Download · \(model.formattedSize)") { gemma.startDownload(for: model) }
            }
        }
        .onAppear { gemma.refreshDownloadStates() }
        .alert("Download a fresh copy of Gemma?", isPresented: $confirmRepair) {
            Button("Cancel", role: .cancel) {}
            Button("Download · \(model.formattedSize)") { gemma.repairModel() }
        } message: {
            Text("The download will be checked before it replaces the existing copy. You can keep dictating with Original.")
        }
    }
}
#endif
