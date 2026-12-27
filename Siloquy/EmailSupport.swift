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
        let body = generateSupportEmailBody()

        if let sharingService = NSSharingService(named: .composeEmail),
           sharingService.canPerform(withItems: [body]) {
            sharingService.recipients = [supportEmailAddress]
            sharingService.subject = supportEmailSubject
            sharingService.perform(withItems: [body])
            return
        }

        if let emailURL = generateSupportEmailURL(body: body) {
            NSWorkspace.shared.open(emailURL)
        }
    }
}
