import SwiftUI
import AVFoundation

struct OnboardingView: View {
    @EnvironmentObject private var model: DictationViewModel
    @AppStorage("hasSeenOnboarding") private var seen = false
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var showPrivacy = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if step == 0 { Signature() }
                else {
                    Button { step -= 1 } label: { Label("Back", systemImage: "chevron.left") }
                        .disabled(model.busy)
                }
                Spacer()
                if step < 2 {
                    Button("Later", action: finish).foregroundStyle(.secondary).disabled(model.busy)
                }
            }
            .frame(minHeight: 46).padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 5) {
                        ForEach(0..<3) { index in
                            Capsule().fill(index <= step ? Color.ember : .secondary.opacity(0.18))
                                .frame(width: index == step ? 30 : 12, height: 4)
                        }
                    }.accessibilityElement().accessibilityLabel("Step \(step + 1) of 3")
                    if step == 0 { welcome }
                    else if step == 1 { practice }
                    else { ActionButtonGuide() }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
            }.id(step)
            VStack(spacing: 5) {
                if step == 0 {
                    if model.preparing {
                        ProgressView("Preparing offline speech…").padding()
                    } else if model.permission == .denied {
                        OpenSettings().buttonStyle(PrimaryAction())
                    } else {
                        Button(model.ready ? "Try dictation" : model.permission == .granted ? "Prepare speech" : "Allow microphone") {
                            Task {
                                if !model.ready { await model.prepare() }
                                if model.ready { step = 1 }
                            }
                        }.buttonStyle(PrimaryAction()).disabled(model.busy)
                    }
                } else if step == 1 {
                    if model.session.recording {
                        Button("Cancel recording") { Task { await model.cancel() } }
                            .frame(minHeight: 44)
                    } else if model.practiceText == nil {
                        Button("Skip practice") { step = 2 }.frame(minHeight: 44).disabled(model.busy)
                    } else {
                        Button("Continue") {
                            model.clearPractice()
                            step = 2
                        }.buttonStyle(PrimaryAction()).disabled(model.busy)
                    }
                } else {
                    Button("Start using Siloquy", action: finish).buttonStyle(PrimaryAction())
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .background(Color.paper.ignoresSafeArea())
        .sheet(isPresented: $showPrivacy) {
            NavigationStack {
                DocumentView(document: .privacy)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showPrivacy = false }
                        }
                    }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: step)
        .interactiveDismissDisabled()
        .onChange(of: model.ready) { _, ready in
            if step > 0 && !ready && !model.busy { step = 0 }
        }
        .onDisappear { model.clearPractice() }
    }

    private var welcome: some View {
        Group {
            Text("Speak freely.\nType less.").font(.system(.largeTitle, design: .serif, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Dictate without leaving the app you’re in. Use the Action Button to record, then tap Paste.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            EmberWave().frame(height: typeSize.isAccessibilitySize ? 64 : 130).padding(.horizontal, -24)
            ActionRow(icon: "mic", title: "Your voice, on this iPhone",
                      detail: "Allow the microphone to record when you ask. Speech is processed on this device.")
            VStack(alignment: .leading, spacing: 6) {
                SpeechLanguageButton()
                Text(model.languageGuidance)
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Color.card, in: RoundedRectangle(cornerRadius: 20))
            if model.permission == .denied {
                Text("Turn on Microphone for Siloquy in Settings, then come back here.")
            } else if let issue = model.issue, !model.ready {
                Text(issue == .language ? "Speech files aren’t ready. Try preparing this language again." : issue.localizedDescription)
                    .font(.callout)
            }
            Button("Privacy policy") { showPrivacy = true }
                .font(.callout).frame(minHeight: 44)
        }
    }

    private var practice: some View {
        Group {
            Text("Give it a go.").font(.editorial)
            Text("Tap the microphone, say a sentence, then tap stop. This practice stays out of History and off the clipboard.")
                .foregroundStyle(.secondary)
            RecordControl(practice: true)
            SessionLabel().frame(maxWidth: .infinity)
            if let issue = model.issue {
                Text(issue.localizedDescription)
                if !model.ready { Button("Review setup") { step = 0 } }
            }
            if let text = model.practiceText {
                Text(text).font(.title3).textSelection(.enabled)
                Text("Tap the microphone to try again.").font(.subheadline).foregroundStyle(.secondary)
            } else if !model.liveText.isEmpty {
                Text(model.liveText).font(.title3)
            }
        }
    }

    private func finish() {
        seen = true
        dismiss()
    }
}

struct ActionButtonGuide: View {
    @EnvironmentObject private var model: DictationViewModel
    static let shortcut = Bundle.main.url(forResource: "Dictate with Siloquy", withExtension: "shortcut")
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Action Button").font(.editorial).accessibilityAddTraits(.isHeader)
            if !model.ready {
                ActionRow(icon: "mic", title: "Finish dictation setup",
                          detail: "Return to Siloquy to allow the microphone and prepare offline speech.")
                if model.permission == .denied { OpenSettings() }
            } else if !model.activities {
                ActionRow(icon: "waveform", title: "Allow Live Activities",
                          detail: "Turn on Live Activities in Settings to dictate from another app. You can still record in Siloquy without them.")
                OpenSettings().buttonStyle(PrimaryAction())
            } else {
                if model.copyPending { recovery }
                if !model.copyPending && !model.shortcutUsed {
                    instructions
                } else {
                    DisclosureGroup("Add or replace the shortcut") {
                        instructions.padding(.top, 12)
                    }
                }
                Divider()
                firstRun
                if !model.copyPending {
                    DisclosureGroup("If nothing pastes") { recovery.padding(.top, 10) }
                }
                manual
            }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dictate with your usual keyboard. No Action Button? Use the microphone in Siloquy.")
                .foregroundStyle(.secondary)
            if let url = Self.shortcut {
                ActionRow(icon: "1.circle", title: "Add the shortcut",
                          detail: "Tap Get shortcut, choose Shortcuts, then tap Add Shortcut.")
                ShareLink(item: url, preview: SharePreview("Dictate with Siloquy", image: Image(systemName: "waveform"))) {
                    Label("Get shortcut", systemImage: "square.and.arrow.up")
                }.buttonStyle(PrimaryAction())
            }
            ActionRow(icon: "2.circle", title: "Assign the button",
                      detail: "In Settings → Action Button → Shortcut, choose Dictate with Siloquy. The separate Record in Siloquy action opens the app.")
        }
    }

    private var firstRun: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try it in Notes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Use a blank note. This test saves to History and replaces your clipboard.")
                .font(.subheadline).foregroundStyle(.secondary)
            ActionRow(icon: "waveform", title: "Press and hold to start",
                      detail: model.selectedLanguage.practiceInstruction)
            ActionRow(icon: "doc.on.clipboard", title: "Press and hold again to copy",
                      detail: "iOS may show your words. Choose Allow Once to try it or Always Allow to skip future copy prompts.")
            ActionRow(icon: "text.cursor", title: "Tap the cursor and choose Paste",
                      detail: "Wait for the shortcut to finish. The stop icon on the Lock Screen or Dynamic Island saves to History without copying.")
        }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check your copy").font(.headline)
            Text("Tap Copy on your latest dictation in Siloquy. If iOS blocked copying, open Dictate with Siloquy in Shortcuts and check Details → Privacy. If you use an older shortcut, replace it to confirm each copy.")
                .font(.subheadline).foregroundStyle(.secondary)
            Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
        }
    }

    private var manual: some View {
        DisclosureGroup(Self.shortcut == nil ? "1. Build the shortcut" : "Build it manually instead") {
            VStack(alignment: .leading, spacing: 12) {
                Text("In Shortcuts, tap + and name it “Dictate with Siloquy”.")
                Text("Add Siloquy’s Background Dictation. Add If and choose “has any value” for the result.")
                Text("Inside If, add Copy to Clipboard using the Background Dictation result. Turn on Local Only.")
                Text("After Copy, still inside If, add Confirm Dictation Copy using the same result. Leave Otherwise empty. Add Nothing after End If.")
                Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
            }.font(.subheadline).padding(.vertical, 10)
        }
    }
}
