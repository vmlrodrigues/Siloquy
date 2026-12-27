#if SILOQUY_REDESIGN
import SwiftUI

/// The two V3 encoders live in the same upstream revision.
struct InstalledModelRevision: Equatable {
    let commit: String
    let encoder: String?

    init(commit: String) {
        self.commit = commit
        encoder = nil
    }

    init(_ revision: ParakeetRevision, model: FluidAudioModel) {
        commit = revision.commit
        if model.name != DictationLanguage.parakeetV3 {
            encoder = nil
        } else if revision.encoder == ParakeetRevision.multilingual.encoder {
            encoder = "Original encoder"
        } else if revision.encoder == ParakeetRevision.multilingualInt8.encoder {
            encoder = "Updated encoder"
        } else {
            encoder = revision.encoder
        }
    }

    var caption: String {
        "Revision \(commit.prefix(7))" + (encoder.map { " · \($0)" } ?? "")
    }
}

struct RevisionText: View {
    let revision: InstalledModelRevision?
    let checking: Bool

    var body: some View {
        Group {
            if let revision {
                Text(revision.caption)
                    .textSelection(.enabled)
                    .help(revision.commit)
            } else if checking {
                Text("Checking revision…")
            } else {
                Text("Revision unavailable")
                    .help("Siloquy couldn’t identify this version. You can keep using the model if it works.")
            }
        }
        .font(.caption)
        .foregroundStyle(Color.siloquySecondaryInk)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ParakeetRevisionCaption: View {
    private struct Lookup: Equatable {
        let key: FluidAudioModelManager.InstalledRevisionKey
        let refresh: Int
    }

    @ObservedObject var fluid: FluidAudioModelManager
    let model: FluidAudioModel
    @State private var result: (key: FluidAudioModelManager.InstalledRevisionKey, revision: ParakeetRevision?)?

    var body: some View {
        switch fluid.revisionEntry(for: model) {
        case .needsRepair:
            SpeechRepairCaption(model: model)
        case .installed(let key):
            let checked = result?.key == key
            let revision = checked ? result?.revision : nil
            Group {
                if checked && key.complete && revision == nil {
                    SpeechRepairCaption(model: model)
                } else {
                    RevisionText(revision: revision.map { InstalledModelRevision($0, model: model) },
                                 checking: !checked)
                }
            }
            .task(id: Lookup(key: key, refresh: fluid.revisionRefresh), priority: .utility) {
                let value = await fluid.installedRevision(for: model)
                guard !Task.isCancelled, key == fluid.installedRevisionKey(for: model) else { return }
                result = (key, value)
            }
        case nil:
            EmptyView()
        }
    }
}

private struct SpeechRepairCaption: View {
    let model: FluidAudioModel
    @Environment(\.workspaceNavigation) private var navigation
    @ObservedObject private var languages = DictationLanguageManager.shared

    var body: some View {
        HStack(spacing: 8) {
            Text("Needs repair").foregroundStyle(Color.siloquySecondaryInk)
            if let navigation, navigation.wrappedValue.detail == .license,
               languages.enabled.contains(where: { languages.model(for: $0)?.name == model.name }) {
                Button("Open Languages") { navigation.wrappedValue.navigate(to: .languages) }
                    .buttonStyle(.link)
                    .accessibilityLabel("Open Languages to repair \(model.displayName)")
            }
        }
        .font(.caption)
    }
}

struct GemmaRevisionCaption: View {
    @ObservedObject var gemma: GemmaService
    var activationCenter = NotificationCenter.default
    @State private var checkedFile: LocalModelFile?

    var body: some View {
        if let file = gemma.installedModelFile {
            // Check again can identify the very same file. Only remember
            // whether the first lookup finished, never a copy of its result.
            let revision = gemma.installedRevision.map(InstalledModelRevision.init(commit:))
            RevisionText(revision: revision, checking: revision == nil && checkedFile != file)
                .task(id: file, priority: .utility) {
                    guard revision == nil else { return }
                    await gemma.checkInstalledRevision()
                    guard !Task.isCancelled else { return }
                    checkedFile = file
                }
                .onReceive(activationCenter.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // The updater skips current-sized imports. Retry a transient
                    // read error while visible. Confirmed mismatches are cached.
                    guard revision == nil, checkedFile == file else { return }
                    Task { await gemma.checkInstalledRevision() }
                }
        }
    }
}

/// Include a retained V3 even if no enabled language currently uses it.
struct InstalledModelList: View {
    @ObservedObject var fluid: FluidAudioModelManager
    @ObservedObject var gemma: GemmaService

    var body: some View {
        let speech = ModelUpdate.speechModels.filter { fluid.revisionEntry(for: $0) != nil }
        let writing = gemma.installedModelFile != nil
        VStack(alignment: .leading, spacing: 12) {
            ForEach(speech, id: \.name) { model in
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName).fontWeight(.medium)
                    ParakeetRevisionCaption(fluid: fluid, model: model)
                }
            }
            if writing {
                VStack(alignment: .leading, spacing: 2) {
                    Text(GemmaService.e4b.displayName).fontWeight(.medium)
                    GemmaRevisionCaption(gemma: gemma)
                }
            } else if speech.isEmpty {
                Text("No Parakeet or Gemma 4 E4B revisions to show.")
                    .foregroundStyle(Color.siloquySecondaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
