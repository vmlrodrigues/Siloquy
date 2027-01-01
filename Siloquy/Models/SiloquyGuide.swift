import AppKit

/// Open the current guide in the default browser. Only the topic goes into the URL.
enum SiloquyGuide: String, CaseIterable {
    case use, setup, install, permissions, languages, shortcuts, help
    case practice = "try-it"
    case writingTools = "writing-tools"
    case bluetoothMic = "bluetooth-mic"

    var url: URL {
        URL(string: "https://siloquy.jeunj.com/guide.html#\(rawValue)")!
    }

    @MainActor
    func open() {
        Task {
            await open(using: { target in
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.promptsUserIfNeeded = false
                configuration.addsToRecentItems = false
                _ = try await NSWorkspace.shared.open(target, configuration: configuration)
            }, onFailure: Self.showAddress)
        }
    }

    @MainActor
    func open(using handoff: (URL) async throws -> Void, onFailure: (URL) -> Void) async {
        do {
            try await handoff(url)
        } catch is CancellationError {
            return
        } catch let error as CocoaError where error.code == .userCancelled {
            return
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr {
            return
        } catch {
            onFailure(url)
        }
    }

    @MainActor
    private static func showAddress(_ web: URL) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t open the Siloquy guide"
        alert.informativeText = "Copy this address and paste it into your browser."
        let address = NSTextField(labelWithString: web.absoluteString)
        address.isSelectable = true
        address.sizeToFit()
        alert.accessoryView = address
        alert.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

#if SILOQUY_REDESIGN
extension SetupProgress {
    var guide: SiloquyGuide {
        switch self {
        case .welcome: .install
        case .access: .permissions
        case .language: .languages
        case .practice: .practice
        }
    }
}
#endif
