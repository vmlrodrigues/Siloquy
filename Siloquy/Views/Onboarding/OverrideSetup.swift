import SwiftUI

/// Shared by the two panel sizes and the in-app instructions. Nothing is
/// copied as a side effect of presenting the guide or opening System Settings.
@MainActor
final class AppPickerHelp: ObservableObject {
    @Published private(set) var message: String?
    private let changeCount: () -> Int
    private var copiedAt: Int?
    private var watch: Task<Void, Never>?

    init(changeCount: @escaping () -> Int = { NSPasteboard.general.changeCount }) {
        self.changeCount = changeCount
    }

    func reset() {
        watch?.cancel()
        watch = nil
        copiedAt = nil
        if message != nil { message = nil }
    }

    func refresh() {
        if let copiedAt, copiedAt != changeCount() { reset() }
    }

    func copyPath(_ url: URL, write: (String) -> Bool = ClipboardManager.copyToClipboard) {
        reset()
        guard url.isFileURL, url.pathExtension.lowercased() == "app", write(url.path) else {
            message = "Copy failed. Locate the app with Choose App…"
            return
        }
        copiedAt = changeCount()
        message = "In the file picker, press ⇧⌘G, paste and press Return."
        // Watch only the ownership counter, never the contents of a later copy.
        watch = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(120)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard let self else { return }
                self.refresh()
            }
            if !Task.isCancelled { self?.reset() }
        }
    }

    deinit { watch?.cancel() }
}

struct CopyAppPathButton: View {
    let picker: AppPickerHelp
    var appURL: URL = Bundle.main.bundleURL

    var body: some View {
        Button("Copy path") { picker.copyPath(appURL) }
            .buttonStyle(.bordered)
            .fixedSize()
            .help("Replace the clipboard with the path to \(appURL.lastPathComponent)")
            .accessibilityHint("Copies the location of this app for Choose App.")
    }
}

struct PickerDirections: View {
    @ObservedObject var picker: AppPickerHelp

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Click + and choose \(AppContainer.displayName) under Recently Requested. If it’s missing, use Choose App…")
                if let message = picker.message { Text(message).fontWeight(.medium) }
            }
            .font(.system(size: 14))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            CopyAppPathButton(picker: picker)
        }
    }
}
