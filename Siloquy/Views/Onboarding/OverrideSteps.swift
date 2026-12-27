import SwiftUI

struct OverrideStepsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("See the steps", systemImage: "list.number")
        }
        .buttonStyle(.link)
    }
}

struct OverrideWalkthrough: ViewModifier {
    @ObservedObject var guide: AccessibilityGuide
    @Binding var access: DictationAccess

    func body(content: Content) -> some View {
        content
            .alert(item: $guide.unavailablePane) { pane in
                Alert(title: Text("Couldn’t open System Settings"), message: Text(pane.instructions))
            }
            .sheet(isPresented: $guide.showingSteps, onDismiss: guide.walkthroughClosed) {
                OverrideSteps(limited: access.limited, picker: guide.picker) { guide.show($access) }
            }
            .onChange(of: access.approved) { _, approved in
                if approved { guide.dismiss() }
            }
    }
}

/// Illustrations are static and decorative. The surrounding text explains
/// every step, including the choice to cancel, without reading another app.
struct OverrideSteps: View {
    let limited: Bool
    @ObservedObject var picker: AppPickerHelp
    let openSettings: () -> Void
    @Environment(\.dismiss) private var dismiss

    static let purpose = "Siloquy checks for your keyboard shortcuts and sends ⌘V to paste your words. It doesn’t log what you type, scan your messages or photos, or read your browsing history."
    static let fullAccessTitle = "2. Click Override System Protections"
    static let appChoice = "We recommend full access for dictation across apps. **Choose Apps** limits access to selected apps and leaves Siloquy’s global shortcuts and automatic paste off."
    static let warning = "Full access lets an app control your Mac and access your data. The warnings describe everything macOS allows."
    static let finalStep = "If you agree, click **OK** for each warning, then **Allow System & App Protection Override**. Authenticate if asked."

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Shortcuts and automatic paste")
                .font(.system(size: 32, weight: .medium, design: .serif))
                .accessibilityAddTraits(.isHeader)
            Text(Self.purpose)
                .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            Text("Privacy & Security → System & App Protection Override")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(Color.siloquyInk.opacity(0.78))
            Divider()
            step(limited ? "1. Review \(AppContainer.displayName)’s access" : "1. Add \(AppContainer.displayName)") {
                if limited {
                    Text(DictationAccess.limitedInstructions(for: AppContainer.displayName))
                } else {
                    Text("Click **+** below the list. Choose **\(AppContainer.displayName)** under **Recently Requested**. If it’s missing, use **Choose App…** to find it.")
                    HStack(spacing: 10) {
                        CopyAppPathButton(picker: picker)
                        Text(picker.message ?? "Copies the app’s location for the file picker.")
                            .font(.callout).foregroundStyle(Color.siloquyInk.opacity(0.8))
                    }
                }
            } illustration: {
                HStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 24, height: 24)
                    Text(AppContainer.displayName)
                    if limited {
                        Spacer(minLength: 0)
                        Image(systemName: "info.circle").foregroundStyle(Color.siloquyAccent)
                    }
                }
                if !limited {
                    Divider()
                    HStack {
                        Image(systemName: "plus").foregroundStyle(Color.siloquyAccent)
                        Spacer()
                    }
                }
            }
            step(Self.fullAccessTitle) {
                Text(LocalizedStringKey(Self.appChoice))
                Text("Some Macs call it **Bypass System Protections**.")
            } illustration: {
                Label("Choose Apps", systemImage: "circle").foregroundStyle(.secondary)
                Label("Override System Protections", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.siloquyInk)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            step("3. Review the macOS warnings") {
                Text(Self.warning)
                Text(LocalizedStringKey(Self.finalStep))
            } illustration: {
                ForEach(0..<3) { _ in
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary)
                        Capsule().fill(Color.siloquyInk.opacity(0.18)).frame(height: 4)
                        Text("OK").font(.system(size: 10, weight: .bold))
                    }
                }
            }
            Divider()
            Text("Prefer to skip full access? Go back and choose manual copy.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Back to Siloquy") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open System Settings", action: openSettings)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 728)
        .foregroundStyle(Color.siloquyInk)
        .background(Color.siloquyPaper)
        .focusEffectDisabled()
    }

    private func step<Detail: View, Art: View>(_ title: String,
                                              @ViewBuilder detail: () -> Detail,
                                              @ViewBuilder illustration: () -> Art) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6, content: illustration)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .frame(width: 164, height: 78)
                .background(Color.siloquyInk.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                detail().font(.system(size: 14)).lineSpacing(1.5)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
