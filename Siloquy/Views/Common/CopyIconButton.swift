import SwiftUI

struct CopyIconButton: View {
    let textToCopy: String
    @State private var copied = false

    var body: some View {
        Button(action: copy) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(copied ? .green : .secondary)
                .frame(width: 28, height: 28)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.9))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Copy to clipboard")
        #if SILOQUY_REDESIGN
        .onChange(of: textToCopy) { _, _ in copied = false }
        #endif
    }

    private func copy() {
        #if SILOQUY_REDESIGN
        guard ClipboardManager.copyToClipboard(textToCopy) else {
            copied = false
            NotificationManager.shared.showNotification(title: "Couldn’t copy the text", type: .error)
            return
        }
        #else
        let _ = ClipboardManager.copyToClipboard(textToCopy)
        #endif
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { copied = false }
        }
    }
}
