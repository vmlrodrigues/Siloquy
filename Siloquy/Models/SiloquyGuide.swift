import AppKit

/// Keep instructions in sync with the installed version, including offline.
enum SiloquyGuide: String, CaseIterable {
    case use, setup, install, permissions, languages, shortcuts, help
    case practice = "try-it"
    case writingTools = "writing-tools"
    case bluetoothMic = "bluetooth-mic"

    var url: URL {
        destination(offlinePage: Bundle.main.url(forResource: "guide", withExtension: "html"))
    }

    func destination(offlinePage: URL?) -> URL {
        let page = offlinePage ?? URL(string: "https://siloquy.jeunj.com/guide.html")!
        var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        parts?.fragment = rawValue
        return parts?.url ?? page
    }

    /// The default app for an HTML file can be an editor. Ask the user's
    /// web browser to open the bundled guide and observe the handoff.
    @MainActor
    func open() {
        Task {
            let workspace = NSWorkspace.shared
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.promptsUserIfNeeded = false
            configuration.addsToRecentItems = false
            await open(first: url, using: { target in
                if target.isFileURL, let browser = workspace.urlForApplication(toOpen: destination(offlinePage: nil)) {
                    _ = try await workspace.open([target], withApplicationAt: browser, configuration: configuration)
                } else {
                    _ = try await workspace.open(target, configuration: configuration)
                }
            }, onFailure: Self.showAddress)
        }
    }

    @MainActor
    func open(first: URL, using handoff: (URL) async throws -> Void, onFailure: (URL) -> Void) async {
        let web = destination(offlinePage: nil)
        for target in first.isFileURL ? [first, web] : [web] {
            do {
                try await handoff(target)
                return
            } catch is CancellationError {
                return
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr {
                return
            } catch {
                continue
            }
        }
        onFailure(web)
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
