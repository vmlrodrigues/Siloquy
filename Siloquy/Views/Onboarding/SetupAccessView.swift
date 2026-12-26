import SwiftUI
import AVFoundation

struct SetupAccessView: View {
    @Binding var microphone: AVAuthorizationStatus
    @Binding var access: DictationAccess
    let shortcutName: String?
    let continueManually: () -> Void
    let continuePending: () -> Void
    @StateObject private var guide = AccessibilityGuide()
    @State private var checkedAgain = false

    @ObservedObject private var audio = AudioDeviceManager.shared

    var body: some View {
        SetupPermissionList(
            microphone: microphone, access: access, shortcutName: shortcutName,
            inputName: microphone == .authorized ? audio.getSystemDefaultDeviceName() : nil,
            requested: guide.requested,
            previewFirst: guide.needsWalkthrough(for: access),
            requestMicrophone: requestMicrophone,
            showSteps: guide.preview,
            beginSetup: { checkedAgain = false; guide.begin($access) },
            continueManually: continueManually, settingsUnavailable: guide.settingsUnavailable,
            checkedAgain: checkedAgain,
            continuePending: continuePending,
            checkAgain: {
                checkedAgain = true
                microphone = AVCaptureDevice.authorizationStatus(for: .audio)
                AccessibilityGuide.update($access, with: .read())
            }
        )
        .modifier(OverrideWalkthrough(guide: guide, access: $access))
        .onChange(of: guide.showingSteps) { _, showing in
            if showing { checkedAgain = false }
        }
        .onDisappear { guide.dismiss() }
        .task {
            // macOS may change the grant while the app stays in front.
            while !Task.isCancelled {
                microphone = AVCaptureDevice.authorizationStatus(for: .audio)
                access = .read()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func requestMicrophone() {
        guide.hideGuide()
        if microphone == .notDetermined {
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            }
        } else if microphone == .denied {
            openSettings("Microphone")
        }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Keep the same overview as permissions change. The view has no access to
/// system prompts or devices, so every permission state can be rendered offline.
struct SetupPermissionList: View {
    let microphone: AVAuthorizationStatus
    let access: DictationAccess
    let shortcutName: String?
    let inputName: String?
    let requested: Bool
    let previewFirst: Bool
    let requestMicrophone: () -> Void
    let showSteps: () -> Void
    let beginSetup: () -> Void
    let continueManually: () -> Void
    var settingsUnavailable = false
    var checkedAgain = false
    var continuePending: () -> Void = {}
    var checkAgain: () -> Void = {}

    private var hasMicrophoneAccess: Bool { microphone == .authorized }
    var missingInput: Bool {
        hasMicrophoneAccess && (inputName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
    var offersManualCopy: Bool { hasMicrophoneAccess && !access.approved }
    var canContinuePending: Bool {
        hasMicrophoneAccess && requested && checkedAgain && !settingsUnavailable && access.needsOverrideChoice
    }
    var reopenTitle: String {
        access.limited ? "Review access in Settings" : "Reopen Settings with guide"
    }

    var microphoneDetail: String {
        switch microphone {
        case .authorized:
            if missingInput {
                return "Access is on. Connect a microphone or select one in System Settings → Sound → Input."
            }
            return "System input · \(inputName ?? "")"
        case .restricted: return "This Mac restricts microphone access. Choose Finish later to work with audio files."
        case .denied: return "In System Settings, turn on \(AppContainer.displayName) under Microphone."
        default: return "Siloquy needs microphone access to hear you while you dictate."
        }
    }

    var pasteRequirement: String? {
        guard !access.approved && !requested && !access.limited else { return nil }
        if access.needsOverrideChoice {
            return "Requires full access in \(access.pane.title)."
        }
        return "Requires permission in \(access.pane.title)."
    }

    var readyGuidance: String? {
        guard hasMicrophoneAccess && !missingInput && access.allowed else { return nil }
        return access.pane == .protectionOverride
            ? "Permissions are on. After setup, try dictating in a blank TextEdit document to check automatic paste."
            : "Both permissions are on. Next, choose your dictation language."
    }

    var pasteDetail: String {
        if access.awaitingKeystrokes { return "You can choose your language while Siloquy checks keyboard access." }
        if canContinuePending {
            return access.limited
                ? "Choose Apps leaves automatic paste off. If you just allowed full access, we can keep checking during setup."
                : "Automatic paste is still off. Finish in Settings. If you’ve already allowed access, we can keep checking while you choose a language."
        }
        if hasMicrophoneAccess && requested && !access.allowed {
            if settingsUnavailable {
                let status = checkedAgain
                    ? (access.limited ? "Keystrokes are still blocked." : "Access is still unconfirmed.")
                    : "Couldn’t open Settings."
                return "\(status) Go to System Settings → Privacy & Security → \(access.pane.title)."
            }
            if checkedAgain {
                return access.limited
                    ? "Keystrokes are still blocked. Review access in Settings or continue with manual copy."
                    : "Access is still unconfirmed. Check the setting or continue with manual copy."
            }
            if access.limited {
                return "Full access isn’t confirmed. If you chose Override System Protections, click Check again."
            }
            return access.needsOverrideChoice
                ? "In Settings, click Override System Protections for automatic paste. We’re checking access."
                : "We’re checking access. Once macOS confirms it, you’ll go straight to language selection."
        }
        if access.limited {
            return "Limited access. Choose Override System Protections to enable shortcuts and automatic paste."
        }
        return shortcutName.map { "Dictate with \($0) in other apps. Siloquy pastes at the cursor." }
            ?? "Dictate from the menu bar. Siloquy pastes at the cursor."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dictation permissions.")
                .font(.system(size: 48, weight: .medium, design: .serif)).tracking(-1.6)
                .accessibilityAddTraits(.isHeader)
            row("Microphone", icon: "mic", badge: hasMicrophoneAccess ? nil : "Required") {
                Text(microphoneDetail)
                    .lineLimit(hasMicrophoneAccess && !missingInput ? 2 : nil)
            } action: {
                if missingInput {
                    Label("No input", systemImage: "exclamationmark.triangle")
                        .fontWeight(.medium)
                } else if hasMicrophoneAccess {
                    allowed
                } else if microphone == .restricted {
                    Text("Restricted").fontWeight(.medium)
                } else {
                    Button(microphone == .notDetermined ? "Allow microphone" : "Open Microphone Settings",
                           action: requestMicrophone)
                        .buttonStyle(SetupAction())
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel(microphone == .notDetermined ? "Allow microphone" : "Open microphone settings")
                }
            }
            .modifier(PermissionHighlight(active: !hasMicrophoneAccess))
            if !access.approved && (!requested || !hasMicrophoneAccess) {
                Text(hasMicrophoneAccess ? "How should Siloquy insert your words?" : "Next, choose how to insert your words")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.horizontal, 18)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 8) {
                row("Automatic paste", icon: "keyboard", badge: access.approved ? nil : "Recommended") {
                    Text(pasteDetail)
                    if canContinuePending {
                        Button("Continue setup while checking", action: continuePending)
                            .buttonStyle(.link)
                            .accessibilityHint("Choose a language now. Automatic paste stays off until macOS confirms access.")
                    } else if let pasteRequirement {
                        Text(pasteRequirement)
                            .font(.system(size: 13, weight: .medium))
                    }
                } action: {
                    if access.allowed {
                        allowed
                    } else if access.awaitingKeystrokes {
                        Label("Waiting for macOS", systemImage: "clock")
                    } else if hasMicrophoneAccess {
                        pasteActions
                    }
                }
                if hasMicrophoneAccess && !access.approved && requested && !access.needsOverrideChoice {
                    Divider().padding(.horizontal, 18)
                    Text(access.manualSteps).font(.system(size: 14))
                        .padding(.horizontal, 18)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .modifier(PermissionHighlight(active: hasMicrophoneAccess && !access.approved))
            if !access.approved {
                row("Manual copy", icon: "doc.on.doc") {
                    Text(requested && hasMicrophoneAccess
                         ? "Choose your language now and set up automatic paste later in Settings → Permissions."
                         : "Dictate from the menu bar, choose Copy, then press ⌘V. No extra permission needed.")
                } action: {
                    if offersManualCopy {
                        Button("Continue with manual copy", action: continueManually)
                            .buttonStyle(.bordered).controlSize(.large)
                            .accessibilityHint("Choose your language next. You can set up automatic paste later.")
                    }
                }
            } else if let readyGuidance {
                Label(readyGuidance, systemImage: "checkmark.circle")
                    .font(.system(size: 14)).padding(.horizontal, 18)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 14))
    }

    private var pasteActions: some View {
        VStack(spacing: 6) {
            if settingsUnavailable || (access.limited && !requested) {
                Button(settingsUnavailable ? "Retry Settings" : "Review access…",
                       action: previewFirst ? showSteps : beginSetup)
                    .buttonStyle(SetupAction()).keyboardShortcut(.defaultAction)
                if requested {
                    Button("Check again", action: checkAgain).buttonStyle(.link)
                }
            } else if requested {
                Button("Check again", action: checkAgain)
                    .buttonStyle(SetupAction()).keyboardShortcut(.defaultAction)
                Button(reopenTitle, action: beginSetup).buttonStyle(.link)
            } else {
                Button(previewFirst ? "Review the steps…" : "Open System Settings",
                       action: previewFirst ? showSteps : beginSetup)
                    .buttonStyle(SetupAction()).keyboardShortcut(.defaultAction)
                    .accessibilityHint("Set up automatic paste and dictation shortcuts.")
            }
            if access.needsOverrideChoice && (!previewFirst || requested) {
                OverrideStepsButton(action: showSteps)
            }
        }
    }

    private var allowed: some View {
        Label("Allowed", systemImage: "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
    }

    private func row<Detail: View, Action: View>(
        _ title: String, icon: String, badge: String? = nil,
        @ViewBuilder detail: () -> Detail, @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 21)).frame(width: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(title).font(.system(size: 18, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let badge {
                        Text(badge).font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Color.siloquyInk.opacity(0.07), in: Capsule())
                    }
                }
                detail().foregroundStyle(Color.siloquyInk.opacity(0.78))
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action().fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
    }
}

private struct PermissionHighlight: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .padding(.vertical, active ? 12 : 4)
            .background(Color.siloquyAccent.opacity(active ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.siloquyAccent.opacity(active ? 0.3 : 0)))
    }
}
