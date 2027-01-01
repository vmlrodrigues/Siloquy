#if SILOQUY_REDESIGN
import SwiftUI

/// Returning users get the same short explanation of the redesign. The
/// optional second page is for migration notes and downloads on this Mac.
struct DevUpgradeView: View {
    @ObservedObject var gemma: GemmaService
    let finish: (String?) -> Void
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var audio = AudioDeviceManager.shared
    @EnvironmentObject private var writing: AIEnhancementService
    @State private var showingDetails = false
    private let summary = DevUpgrade.Summary(.standard)

    private var writingSetup: DevUpgrade.Summary.WritingSetup? {
        summary.writingSetup(for: gemma, startsEnhanced: writing.startsEnhanced)
    }

    // An optional first download shouldn't displace a shortcut warning or
    // make a working dictation setup look incomplete.
    private var hasDownloads: Bool { languages.needsOfflinePreparation || writingSetup == .restore }

    private var nextStep: DevUpgrade.NextStep? {
        guard languages.checkedAppleLocales else { return nil }
        return summary.nextStep(
            speechReady: languages.isReady(languages.current),
            canPrepareSpeech: languages.offlinePreparation.contains { $0.languages.contains(languages.current) },
            translationNeedsSetup: gemma.needsSetup && writing.output(for: .idle)?.isTranslation == true,
            microphoneUnavailable: audio.microphoneChoice != .followSystem && audio.microphoneUnavailableReason != nil,
            hasRecordingOverride: ShortcutStore.hasOverride(for: .primaryRecording)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showingDetails {
                details
            } else {
                overview
            }
            Divider()
            HStack(spacing: 16) {
                if !showingDetails, let step = nextStep {
                    setupFooter(step)
                } else {
                    if showingDetails {
                        Button { showingDetails = false } label: {
                            Label("What’s changed", systemImage: "chevron.left")
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                    } else if let note = summary.inlineShortcutNote(needsSetup: hasDownloads) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note).foregroundStyle(Color.siloquySecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            reviewShortcuts
                        }
                    } else if hasDownloads || summary.hasPersonalChanges {
                        changesLink
                    }
                    Spacer()
                    Button("Got it") { finish(nil) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(SetupAction())
                }
            }
            .padding(.horizontal, 34).padding(.vertical, 16)
        }
        .frame(width: 630, height: 552)
        .background(Color.siloquyPaper)
        .foregroundStyle(Color.siloquyInk)
        .tint(Color.siloquyAccent)
        .focusEffectDisabled()
    }

    private var changesLink: some View {
        Button { showingDetails = true } label: {
            Label(hasDownloads ? "Review offline setup" : "Changes on this Mac",
                  systemImage: hasDownloads ? "arrow.down.circle" : "slider.horizontal.3")
        }
        .buttonStyle(.link)
        .foregroundStyle(Color.siloquyAccent)
    }

    @ViewBuilder
    private func setupFooter(_ step: DevUpgrade.NextStep) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                switch step {
                case .speech: Text("\(languages.current.nativeName) needs setup before you can dictate.")
                case .languages: Text("Choose an available dictation language.")
                case .translation: Text("Your default translation needs Gemma.")
                case .microphone: Text("Your saved microphone is unavailable.")
                case .shortcut: Text("Your dictation shortcut couldn’t be restored.")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if step != .speech && step != .translation && (hasDownloads || summary.hasPersonalChanges) {
                changesLink
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("Not now") { finish(nil) }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .fixedSize()
        Button(step == .shortcut ? "Review shortcuts" : "Finish setup") {
            switch step {
            case .speech, .translation: showingDetails = true
            case .languages: finish(WorkspaceTab.languages.rawValue)
            case .microphone: finish(ViewType.audioInput.rawValue)
            case .shortcut: finish(ViewType.shortcuts.rawValue)
            }
        }
        .keyboardShortcut(.defaultAction)
        .buttonStyle(SetupAction())
        .fixedSize()
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image("SiloquyWaveform")
                        .resizable()
                        .frame(width: 40, height: 40)
                        .foregroundStyle(Color.siloquyAccent)
                        .accessibilityHidden(true)
                    Text("A simpler Siloquy.")
                        .font(.system(size: 36, weight: .semibold, design: .serif))
                        .tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                }
                Text("I built Siloquy for offline dictation. I’ve removed a few features to keep it simple and make it easier to get straight to writing.")
                    .font(.system(size: 15))
                    .lineSpacing(3).padding(.top, 10).padding(.bottom, 16)

                if let writingSetup {
                    UpgradeWritingTools(gemma: gemma, setup: writingSetup)
                        .padding(.bottom, 18)
                }

                HStack(alignment: .top, spacing: 22) {
                    Text("What’s gone").frame(width: 160, alignment: .leading)
                    Text("What happens now")
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.siloquySecondaryInk)
                .padding(.bottom, 10)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 0) {
                    change("Trigger words, custom prompts and Assistant", "On Home, choose Original, Refine wording or a translation under Default output. You can switch while dictating.")
                    change("Screen capture", "Screen text rarely improved my results with Gemma. Siloquy no longer asks for Screen Recording permission.")
                    change("Power Mode", "Switching apps no longer changes your settings. Home remembers your preferred output for each language.")
                    change("Model and provider menus", "Siloquy picks a speech model for each language. All writing tools now use Gemma on your Mac.")
                }
                .font(.system(size: 14))
                .accessibilityElement(children: .contain)
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("If I’ve taken away something you relied on, I’m sorry. For custom prompts and per-app settings, I’d recommend the original app.")
                        .lineSpacing(3)
                    Link(destination: URL(string: "https://tryvoiceink.com/")!) {
                        Label("VoiceInk by Prakash Joshi Pax", systemImage: "arrow.up.right")
                    }
                    .accessibilityHint("Opens the VoiceInk website in your browser.")
                }
                .font(.system(size: 14))
                .padding(.top, 12)
                .accessibilityElement(children: .contain)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 34).padding(.top, 28).padding(.bottom, 12)
            .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private func change(_ removed: String, _ result: String) -> some View {
        Divider()
        // GridRow applies accessibility modifiers to each cell. Group the
        // two columns as one navigable section with its own heading instead.
        HStack(alignment: .top, spacing: 22) {
            Text(removed).fontWeight(.semibold).frame(width: 160, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Text(result).frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineSpacing(2)
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }

    private var reviewShortcuts: some View {
        Button("Review shortcuts") { finish(ViewType.shortcuts.rawValue) }
            .buttonStyle(.link)
            .foregroundStyle(Color.siloquyAccent)
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Changes on this Mac")
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                if languages.needsOfflinePreparation {
                    section("Offline dictation") { DevOfflinePreparation() }
                }
                if let writingSetup {
                    Divider()
                    UpgradeWritingTools(gemma: gemma, setup: writingSetup)
                }
                if !summary.shortcutNotes.isEmpty {
                    section("Keyboard shortcuts") {
                        ForEach(summary.shortcutNotes.indices, id: \.self) { index in
                            Text(summary.shortcutNotes[index])
                        }
                        reviewShortcuts
                    }
                }
                if !summary.personalNotes.isEmpty {
                    section("Previous settings") {
                        ForEach(summary.personalNotes, id: \.self) { Text($0) }
                    }
                }
                if !hasDownloads && writingSetup == nil && !summary.hasPersonalChanges {
                    Label("Ready for offline use", systemImage: "checkmark.circle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(34)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().padding(.bottom, 6)
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

struct UpgradeWritingTools: View {
    @ObservedObject var gemma: GemmaService
    let setup: DevUpgrade.Summary.WritingSetup

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(setup == .optional ? "Optional writing tools" : "Set up writing tools")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Gemma refines and translates on this Mac. You can keep dictating with Original.")
                .fixedSize(horizontal: false, vertical: true)
            DevGemmaStatus(gemma: gemma)
        }
        .padding(14)
        .background(Color.siloquyAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}
#endif
