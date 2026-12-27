import Foundation
import AppKit

struct EmailSupport {
    static let supportEmailAddress = "siloquy@jeunj.com"
    private static let supportEmailSubject = "Siloquy Support Request"

    static func generateSupportEmailBody() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let label = build.flatMap { $0 == version ? nil : "\(version) (build \($0))" } ?? version
        return """


        Siloquy \(label)
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString)

        Troubleshooting
        \(SiloquyGuide.help.destination(offlinePage: nil).absoluteString)
        """
    }

    static func generateSupportEmailURL(body: String = generateSupportEmailBody()) -> URL? {
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = supportEmailAddress
        mail.queryItems = [
            URLQueryItem(name: "subject", value: supportEmailSubject),
            URLQueryItem(name: "body", value: body)
        ]
        return mail.url
    }

    static func openSupportEmail() {
        Task { @MainActor in
            await compose(using: { url in
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.promptsUserIfNeeded = false
                configuration.addsToRecentItems = false
                _ = try await NSWorkspace.shared.open(url, configuration: configuration)
            }, onFailure: showSupportAddress)
        }
    }

    // Use one handoff to the default mail app so a failed launch is observable
    // and cancelling a draft never causes a second composer to appear.
    @MainActor
    static func compose(using open: (URL) async throws -> Void, onFailure: (String) -> Void) async {
        guard let url = generateSupportEmailURL() else { return onFailure(supportEmailAddress) }
        do {
            try await open(url)
        } catch is CancellationError {
            return
        } catch let error as CocoaError where error.code == .userCancelled {
            return
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == userCanceledErr {
            return
        } catch {
            onFailure(supportEmailAddress)
        }
    }

    @MainActor
    private static func showSupportAddress(_ address: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t open your email app"
        alert.informativeText = "You can copy this address and email us from any mail app."
        let field = NSTextField(labelWithString: address)
        field.isSelectable = true
        field.sizeToFit()
        alert.accessoryView = field
        alert.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
