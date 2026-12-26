import SwiftUI
import AVFoundation
import Cocoa
import CoreGraphics

struct PermissionCard: View {
    let icon: String
    let title: String
    let description: String
    let isGranted: Bool
    let buttonTitle: String
    let buttonAction: () -> Void
    let checkPermission: () -> Void
    var infoTipMessage: String?
    @State private var isRefreshing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                // Icon with background
                ZStack {
                    Circle()
                        .fill(isGranted ? Color.green.opacity(0.15) : Color.orange.opacity(0.15))
                        .frame(width: 44, height: 44)

                    Image(systemName: isGranted ? "\(icon).fill" : icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(isGranted ? .green : .orange)
                        .symbolRenderingMode(.hierarchical)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title)
                            .font(.headline)
                        if let message = infoTipMessage {
                            InfoTip(message)
                        }
                    }
                    Text(description)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                // Status indicator with refresh
                HStack(spacing: 12) {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.5)) {
                            isRefreshing = true
                        }
                        checkPermission()
                        
                        // Reset the animation after a delay
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            isRefreshing = false
                        }
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.secondary)
                            .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    
                    if isGranted {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.green)
                            .symbolRenderingMode(.hierarchical)
                    } else {
                        Image(systemName: "xmark.seal.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
            }
            
            if !isGranted {
                Button(action: buttonAction) {
                    HStack {
                        Text(buttonTitle)
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.8)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding()
        .background(CardBackground(isSelected: false))
        .cornerRadius(16)
        .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
    }
}

struct PermissionsView: View {
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var access = DictationAccess.read()
    @StateObject private var guide = AccessibilityGuide()
    #if SILOQUY_REDESIGN
    @State private var showShortcutHelp = false
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    #endif

    private var accessDetail: String {
        if access.awaitingKeystrokes { return access.detail }
        if !access.allowed && guide.settingsUnavailable {
            return "Couldn’t open Settings. Go to System Settings → Privacy & Security → \(access.pane.title)."
        }
        #if SILOQUY_REDESIGN
        if access.allowed && shortcuts.recording != nil && !shortcuts.available {
            return "The recording shortcut is inactive. You can start dictation from the menu bar."
        }
        #endif
        return access.detail
    }

    private var accessAction: String {
        if guide.settingsUnavailable { return "Retry Settings" }
        if access.limited { return "Review access…" }
        if guide.needsWalkthrough(for: access) { return "Review the steps…" }
        if guide.requested { return "Reopen Settings with guide" }
        return "Open System Settings"
    }

    var body: some View {
        Form {
            Section {
                permissionRow(
                    "Microphone", icon: "mic",
                    detail: "Record your voice during dictation. You can import audio without this.",
                    allowed: microphone == .authorized,
                    actionTitle: microphone == .notDetermined ? "Allow" : "Open Settings"
                ) {
                    guide.hideGuide()
                    if microphone == .notDetermined {
                        Task {
                            _ = await AVCaptureDevice.requestAccess(for: .audio)
                            refresh()
                        }
                    } else {
                        openSettings("Microphone")
                    }
                }

                permissionRow(
                    access.pane.title, icon: "keyboard",
                    detail: accessDetail,
                    allowed: access.approved, actionTitle: accessAction
                ) {
                    guide.begin($access)
                }
                if access.needsOverrideChoice {
                    if !guide.needsWalkthrough(for: access) { OverrideStepsButton(action: guide.preview) }
                    if !access.limited && guide.requested {
                        PickerDirections(picker: guide.picker)
                    }
                }
            } header: {
                Text("Voice and typing")
            } footer: {
                if access.pane == .protectionOverride && access.allowed {
                    Text("To check automatic paste, dictate into a blank TextEdit document. The test in setup only checks recording inside Siloquy.")
                } else if !access.approved && (!access.needsOverrideChoice || access.limited) {
                    if guide.requested || access.limited {
                        Text(access.manualSteps)
                    } else {
                        Text("You can also record from the menu bar and choose Copy when you finish.")
                    }
                }
            }

            #if SILOQUY_REDESIGN
            Section {
                LabeledContent("Guided setup") {
                    Button("Set up dictation…") {
                        NotificationCenter.default.post(name: .replaySetup, object: nil)
                    }
                }
                Link("How permissions work on your Mac", destination: SiloquyGuide.permissions.url)
            } footer: {
                Text("Check permissions, choose a language and try dictating a sentence.")
            }
            #endif

            #if SILOQUY_REDESIGN && (LOCAL_BUILD || SILOQUY_PRIVATE_BETA)
            if access.pane == .protectionOverride {
                Section {
                    DisclosureGroup("Shortcut and paste diagnostics") {
                        LabeledContent("All apps", value: access.allApps.map { $0 ? "Yes" : "No" } ?? "Unknown")
                        LabeledContent("App control reported by macOS", value: access.trusted ? "Yes" : "No")
                        LabeledContent("Simulated keystrokes allowed", value: access.canPost == true ? "Yes" : "No")
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            LabeledContent("Global shortcut listener",
                                           value: ShortcutEventSource.app.hasActiveTap ? "Active" : "Inactive")
                        }
                    }
                }
            }
            #endif

            if access.allowed && access.pane != .protectionOverride {
                Section {
                    #if SILOQUY_REDESIGN
                    DisclosureGroup(isExpanded: $showShortcutHelp) {
                        shortcutHelp
                    } label: {
                        Text("Shortcut not working in another app?")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { showShortcutHelp.toggle() }
                    }
                    #else
                    DisclosureGroup("Shortcut not working in another app?") { shortcutHelp }
                    #endif
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .modifier(OverrideWalkthrough(guide: guide, access: $access))
        .onAppear(perform: refresh)
        .task(id: access.awaitingKeystrokes) {
            while access.awaitingKeystrokes && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                AccessibilityGuide.update($access, with: .read())
            }
        }
        .onDisappear { guide.dismiss() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func permissionRow(
        _ title: String, icon: String, detail: String, allowed: Bool,
        actionTitle: String, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    #if SILOQUY_REDESIGN
                    .accessibilityLabel("\(actionTitle) for \(title)")
                    #endif
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private var shortcutHelp: some View {
        Text("Try your shortcut in a text editor first. If it only works inside Siloquy, add this app to Input Monitoring in System Settings.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Button("Open Input Monitoring") {
            guide.hideGuide()
            openSettings("ListenEvent")
        }
    }

    private func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        access = .read()
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

#Preview {
    PermissionsView()
}
