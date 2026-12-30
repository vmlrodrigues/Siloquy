import AVFoundation
import SwiftData
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: DictationViewModel
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    @AppStorage("hasSeenOnboarding") private var seen = false
    @AppStorage("historyRetention") private var retention = HistoryRetention.month.rawValue
    @AppStorage(OutputMode.key) private var output = OutputMode.original
    @State private var setup = false
    @State private var guide = false
    @State private var path = [Page]()
    @State private var checked = false

    enum Page: Hashable { case history, settings }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 24) {
                    if model.session.idle, !model.recoveryInProgress, let item = model.pendingRecovery {
                        recoveryCard(item)
                    }
                    if model.recoveryInProgress {
                        ProgressView("Recovering dictation…").padding(.top, 32)
                    } else if !model.session.idle || model.ready {
                        recordPanel
                    } else if checked {
                        setupPanel
                    } else {
                        ProgressView("Checking offline speech…").padding(.top, 32)
                    }
                    if model.session.idle {
                        if let failure = model.switchFailure {
                            HStack {
                                Text(failure).font(.callout)
                                Button("Dismiss") { model.switchFailure = nil }
                            }
                        }
                        if let issue = model.issue, issue != .recoveryPending,
                           !(issue == .interruptedSaved && model.showingSavedResult),
                           model.ready || [.interrupted, .interruptedSaved, .save, .limitSaved].contains(issue) {
                            Text(issue.localizedDescription).font(.callout)
                            if issue == .activities { OpenSettings() }
                        }
                        if let result = model.result { latest(result) }
                        if model.needsShortcutGuide && model.issue != .activities {
                            Button { guide = true } label: {
                                HStack {
                                    ActionRow(icon: "iphone.gen3", title: model.copyPending ? "Trouble pasting?" : "Dictate in other apps",
                                              detail: !model.activities ? "Turn on Live Activities." : model.copyPending ? "Check the shortcut and clipboard permission." : "Set up your Action Button.")
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }.padding(18).background(Color.card, in: RoundedRectangle(cornerRadius: 22))
                            }.buttonStyle(.plain)
                        }
                        if !Persistence.available {
                            Text("History is unavailable. You can still copy your dictations.")
                        } else { RecentList(path: $path) }
                    }
                }
                .padding(22)
            }
            .background(Color.paper)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EmberMark()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Siloquy")
                        .accessibilityAddTraits(.isImage)
                        .accessibilityIdentifier("homeMark")
                }.sharedBackgroundVisibility(.hidden)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.session.idle {
                        NavigationLink(value: Page.history) { Label("History", systemImage: "clock.arrow.circlepath") }
                        NavigationLink(value: Page.settings) { Label("Settings", systemImage: "gearshape") }
                    }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .history: HistoryView()
                case .settings: AppSettings(setup: $setup)
                }
            }
        }
        .fullScreenCover(isPresented: $setup) { OnboardingView() }
        .sheet(isPresented: $guide) {
            NavigationStack {
                ScrollView { ActionButtonGuide().padding(24) }.background(Color.paper)
                    .toolbar { Button("Done") { guide = false } }
            }
        }
        .onAppear { if !seen && model.session.idle { setup = true } }
        .task(id: scene) {
            if scene == .active {
                prune()
                await model.recoverIfNeeded()
                await model.refresh()
                checked = true
            } else if scene == .background {
                await model.appBackgrounded()
            }
        }
        .onChange(of: model.session.phase) { _, phase in
            if phase == .starting {
                if model.session.source == .app { path = []; guide = false; setup = false }
            }
        }
        .onChange(of: model.session.recording) { _, recording in
            if recording && model.session.source == .shortcut {
                seen = true
                setup = false
                guide = false
                path = []
            }
        }
        .onChange(of: retention) { prune() }
    }

    private func prune() {
        let policy = HistoryRetention(rawValue: retention) ?? .month
        model.expireResult(before: policy.cutoff())
        HistoryMaintenance.prune(context, retention: policy)
        DiagnosticSessions.shared.prune(policy)
    }

    private func recoveryCard(_ item: ShortcutCheckpoint) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recover interrupted dictation").font(.headline)
            Text("Download \(item.language.name) speech files to save the text to History. Audio stays on this iPhone. Retry by \(item.expires.formatted(date: .omitted, time: .shortened)).")
                .font(.subheadline).foregroundStyle(.secondary)
            if let failure = model.recoveryFailure { Text(failure).font(.callout) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { recoveryActions.fixedSize() }
                VStack(alignment: .leading) { recoveryActions }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private var recoveryActions: some View {
        Button("Download and retry") { Task { await model.retryRecovery() } }
            .disabled(model.busy || model.switchingTo != nil).frame(minHeight: 44)
        Button("Discard audio", role: .destructive) { model.discardRecovery() }.frame(minHeight: 44)
    }

    private var setupPanel: some View {
        VStack(spacing: 16) {
            Text("Set up dictation").font(.editorial)
            EmberWave().frame(height: 120)
            if model.preparing { ProgressView("Preparing speech…") }
            else {
                if model.permission == .granted && model.usesAppleSpeech {
                    SpeechLanguageButton(home: true)
                    Text("Prepare this language for offline speech or choose another one.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                } else {
                    Text(model.permission == .denied ? "Allow microphone access in Settings to dictate." :
                         "Allow microphone access to dictate on this iPhone.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                if model.permission == .denied { OpenSettings().buttonStyle(PrimaryAction()) }
                else { Button("Continue setup") { setup = true }.buttonStyle(PrimaryAction()) }
            }
        }
    }

    private var recordPanel: some View {
        VStack(spacing: 14) {
            ZStack {
                Text("Ready to dictate.").opacity(model.session.idle ? 1 : 0).accessibilityHidden(!model.session.idle)
                if !model.session.idle { Text(model.session.recording ? "Listening…" : "One moment…") }
            }.font(.editorial).multilineTextAlignment(.center)
            HomeLanguage()
            RecordControl()
            SessionLabel()
            if model.session.recording {
                Button("Cancel recording") { Task { await model.cancel() } }
                    .frame(minHeight: 44)
                if model.session.source == .shortcut {
                    Text("Press the Action Button again to copy. Tapping stop saves to History without copying.")
                        .foregroundStyle(.secondary)
                } else if !model.liveText.isEmpty {
                    Text(model.liveText).font(.title3).frame(maxWidth: .infinity, alignment: .leading)
                } else if !model.usesAppleSpeech {
                    Text("Your text will appear when you stop.").foregroundStyle(.secondary)
                }
            } else if model.session.idle {
                Text("Tap again to stop and copy.").font(.subheadline).foregroundStyle(.secondary)
                if output == .refined, let reason = model.refinementIssue {
                    Text(reason + " Using Original for now.").font(.footnote).foregroundStyle(.secondary)
                }
                OutputPicker(output: $output)
            }
        }.padding(.top, 16)
    }

    private func latest(_ result: DictationResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout())
            layout {
                Text("Latest dictation").font(.headline)
                if !typeSize.isAccessibilitySize { Spacer() }
                CopyButton(text: result.text)
            }
            Text(result.text).textSelection(.enabled)
            if let notice = model.notice {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if model.resultCopied {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .accessibilityIdentifier("copyConfirmed")
                    }
                    Text(notice)
                }.font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(18).background(Color.card, in: RoundedRectangle(cornerRadius: 22))
    }
}

struct OutputPicker: View {
    @EnvironmentObject private var model: DictationViewModel
    @Binding var output: OutputMode
    var body: some View {
        Menu {
            Picker("Output", selection: $output) {
                ForEach(OutputMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode).disabled(mode == .refined && model.refinementIssue != nil)
                }
            }
            if let message = model.refinementIssue { Text(message) }
        } label: {
            HStack {
                Label(output.rawValue, systemImage: output == .original ? "waveform" : "sparkles")
                Image(systemName: "chevron.down").font(.caption.bold())
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }.accessibilityLabel("Output, \(output.rawValue)")
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            DictationViewModel.copy(text)
            copied = true
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
        }.buttonStyle(.borderless)
        .sensoryFeedback(.success, trigger: copied) { _, value in value }
        .task(id: copied) {
            if copied {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }.onChange(of: text) { copied = false }
    }
}
