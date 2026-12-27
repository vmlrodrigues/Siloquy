#if SILOQUY_REDESIGN
import SwiftUI

struct ModelUpdateLink: View {
    let models: [ModelUpdate]
    let phase: (ModelUpdate) -> ModelUpdate.Phase
    let review: () -> Void

    var body: some View {
        Button(action: review) {
            HStack(spacing: 9) {
                Image(systemName: "arrow.down.circle").foregroundStyle(Color.siloquyAccent)
                Text(models.count == 1 ? "Model update" : "Model updates").fontWeight(.semibold)
                Text(models.map { $0.homeStatus(phase($0)) }.joined(separator: " · "))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color.siloquySecondaryInk)
                Spacer()
                Text("Review")
                Image(systemName: "chevron.right").font(.caption.weight(.bold))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.siloquyInk.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// Capture the offered models for the lifetime of the sheet, so a finished
/// download can stay visible without continuing to advertise it on Home.
struct ModelUpdateSelection: Identifiable {
    let id = UUID()
    let models: [ModelUpdate]

    func includingRestoredParakeet(_ restored: Bool) -> [ModelUpdate] {
        restored && !models.contains(.parakeet) ? models + [.parakeet] : models
    }
}

struct InstalledModelUpdates: View {
    let selection: ModelUpdateSelection
    @ObservedObject var gemma: GemmaService
    @ObservedObject var fluid: FluidAudioModelManager
    let manage: (ModelUpdate) -> Void
    @ObservedObject private var languages = DictationLanguageManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var checking: Set<ModelUpdate> = []
    @State private var restoreConfirmation = false
    @State private var restoreError: String?
    @State private var restored = false
    private var models: [ModelUpdate] { selection.includingRestoredParakeet(restored) }

    var body: some View {
        // File-backed model checks are shared by the heading, progress rows
        // and notice acknowledgement for this render.
        let phases = Dictionary(uniqueKeysWithValues: models.map { model in
            (model, checking.contains(model) ? .checking : model.phase(gemma: gemma, fluid: fluid))
        })
        ModelUpdatePanel(models: models, phase: { phases[$0] ?? .unavailable },
                         start: start, cancel: cancel, close: { dismiss() },
                         speech: .init(languages), check: check, manage: { model in
                             dismiss()
                             manage(model)
                         }) {
            #if LOCAL_BUILD
            if let model = ModelUpdate.multilingual, fluid.revisionStatus(for: model).canRestore {
                Button("Restore original Parakeet V3…") { restoreConfirmation = true }
                    .buttonStyle(.link)
                    .alert("Restore the original Parakeet V3?", isPresented: $restoreConfirmation) {
                        Button("Cancel", role: .cancel) {}
                        Button("Restore") {
                            do {
                                try fluid.restoreOriginalRevision(model)
                                restored = true
                            }
                            catch { restoreError = error.localizedDescription }
                        }
                    } message: {
                        Text("This removes the update from Siloquy Dev. Your next dictation will use the original model.")
                    }
                    .alert("Couldn’t restore Parakeet", isPresented: Binding(
                        get: { restoreError != nil }, set: { if !$0 { restoreError = nil } }
                    )) { Button("OK") {} } message: { Text(restoreError ?? "") }
            }
            #endif
        }
        .onChange(of: models.filter { phases[$0]?.isPending == true }, initial: true) { _, offers in
            // A failed local check isn't an offer. A successful retry might
            // reveal one while the sheet is already open.
            if !offers.isEmpty { ModelUpdateNotice.acknowledge(offers, in: .standard) }
        }
    }

    private func check(_ model: ModelUpdate) {
        guard model.phase(gemma: gemma, fluid: fluid) == .checkFailed, checking.insert(model).inserted else { return }
        Task {
            await model.check(gemma: gemma, fluid: fluid)
            checking.remove(model)
        }
    }

    private func start(_ model: ModelUpdate) {
        guard models.contains(model), model.phase(gemma: gemma, fluid: fluid).canStart else { return }
        switch model {
        case .gemma: gemma.updateModel()
        case .parakeet:
            if let speech = ModelUpdate.multilingual { fluid.startRevisionUpdate(speech) }
        }
    }

    private func cancel(_ model: ModelUpdate) {
        switch model {
        case .gemma: gemma.cancelDownload(for: GemmaService.e4b)
        case .parakeet:
            if let speech = ModelUpdate.multilingual { fluid.cancelRevisionUpdate(speech) }
        }
    }
}

/// The Dev simulator renders this same view, with no reference to a live
/// service, user preferences, or model files.
struct ModelUpdatePanel<Footer: View>: View {
    let models: [ModelUpdate]
    let phase: (ModelUpdate) -> ModelUpdate.Phase
    let start: (ModelUpdate) -> Void
    let cancel: (ModelUpdate) -> Void
    let close: () -> Void
    let speech: ModelUpdate.SpeechUsage
    let check: (ModelUpdate) -> Void
    let manage: (ModelUpdate) -> Void
    @ViewBuilder let extra: () -> Footer

    private var running: Bool { models.contains { phase($0).inProgress } }
    private var attention: Bool { models.contains { phase($0).requiresAttention } }
    private var checking: Bool { models.contains { phase($0) == .checking } }
    private var finished: Bool { !models.isEmpty && models.allSatisfy { phase($0) == .installed } }
    private var heading: String {
        if models.isEmpty { return "No updates available" }
        if finished { return "You’re up to date" }
        if running { return "Updating on this Mac" }
        if attention || checking { return "Model updates" }
        return models.filter { phase($0) != .installed }.count == 1 ? "Model update available" : "Model updates available"
    }

    private var explanation: String {
        if models.isEmpty { return "There are no updates for the models on this Mac." }
        if finished { return "You can start dictating straight away." }
        if attention || checking { return "Siloquy checks the files on this Mac. You choose what to download." }
        if running { return "Keep dictating. Choose Review on Home to check progress." }
        return "Download when it suits you. Your current models will keep working."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: finished || models.isEmpty ? "checkmark.circle" : "arrow.down.circle")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color.siloquyAccent)
                    .accessibilityHidden(true)
                Text(heading)
                    .font(.system(size: 33, weight: .semibold, design: .serif))
                    .tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 10)
            Text(explanation)
                .font(.system(size: 15))
                .foregroundStyle(Color.siloquySecondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 22)
            ForEach(models) { model in
                Divider()
                ModelUpdateRow(model: model, phase: phase(model), speech: speech,
                               start: { start(model) }, cancel: { cancel(model) },
                               check: { check(model) }, manage: { manage(model) })
            }
            Divider()
            HStack(spacing: 16) {
                extra()
                Spacer()
                Button(finished || models.isEmpty ? "Done" : running || attention || checking ? "Close" : "Maybe later",
                       action: close)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .padding(.vertical, 6)
            }
            .padding(.top, 16)
        }
        .padding(.horizontal, 30)
        .padding(.top, 30)
        .padding(.bottom, 22)
        .frame(width: 620, alignment: .leading)
        .foregroundStyle(Color.siloquyInk)
        .background(Color.siloquyPaper)
        .tint(Color.siloquyAccent)
        .focusEffectDisabled()
    }
}

private struct ModelUpdateRow: View {
    let model: ModelUpdate
    let phase: ModelUpdate.Phase
    let speech: ModelUpdate.SpeechUsage
    let start: () -> Void
    let cancel: () -> Void
    let check: () -> Void
    let manage: () -> Void

    private var detail: String {
        switch model {
        case .gemma:
            let space = GemmaStorage.requiredSize(for: GemmaService.e4b).replacingOccurrences(of: " ", with: "\u{00A0}")
            return "May catch more repetition but take a little longer to refine. Needs \(space) free."
        case .parakeet: return speech.detail
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(model.title, systemImage: model == .gemma ? "text.badge.star" : "waveform")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.siloquyInk)
                    switch phase {
                    case .installed:
                        Text("Ready for your next dictation.")
                    case .unavailable:
                        Text("This update is no longer available on this Mac.")
                    case .needsRepair:
                        Text("This model needs repair before you can use it.")
                    case .checking:
                        Text("Checking the installed model…")
                    case .checkFailed:
                        Text("Couldn’t verify \(model.title) on this Mac. Your files are unchanged.")
                    case .failed(let message):
                        Text(message).lineLimit(3).help(message)
                    default:
                        Text(detail)
                    }
                }
                .foregroundStyle(Color.siloquySecondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                action.fixedSize()
            }
            if phase.inProgress {
                HStack(spacing: 12) {
                    switch phase {
                    case .downloading:
                        let bounded = phase.progress ?? 0
                        ProgressView(value: bounded)
                            .accessibilityLabel("Downloading \(model.title)")
                        Text("\(Int(bounded * 100))% of \(model.size)").monospacedDigit()
                    case .waiting:
                        Text("Finishing when dictation is idle…")
                    default:
                        ProgressView().controlSize(.small)
                        Text("Checking the update on this Mac…")
                    }
                }
            }
        }
        .padding(.vertical, 18)
        .font(.system(size: 14))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var action: some View {
        switch phase {
        case .warmingUp:
            Text("Loading Gemma…").foregroundStyle(Color.siloquySecondaryInk)
        case .installed:
            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(Color.siloquyInk)
        case .unavailable, .needsRepair:
            Button("Open \(model.settingsName)", action: manage).buttonStyle(.link)
                .accessibilityLabel("Open \(model.settingsName) for \(model.title)")
        case .checking:
            ProgressView().controlSize(.small).accessibilityLabel("Checking \(model.title)")
        case .checkFailed:
            Button("Check again", action: check).controlSize(.large)
                .tint(Color.siloquyInk)
                .accessibilityLabel("Check \(model.title) again")
                .accessibilityHint("Checks the files on this Mac without downloading.")
        case .available, .failed:
            let verb = phase == .available ? "Download" : "Retry"
            Button("\(verb) · \(model.size)", action: start)
                .buttonStyle(SetupAction())
                .accessibilityLabel("\(verb) \(model.title) update, \(model.size)")
                .accessibilityHint("Downloads \(model.title) on this connection.")
        case .downloading, .waiting, .verifying:
            Button("Cancel", action: cancel).controlSize(.large)
                .tint(Color.siloquyInk)
                .accessibilityLabel("Cancel \(model.title) update")
        }
    }
}
#endif
