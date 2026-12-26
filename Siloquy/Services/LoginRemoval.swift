import Foundation
import ServiceManagement

/// Only the registered app can request removal of its own main-app service.
/// The standalone uninstaller checks the signed bundle's protocol version
/// before invoking this command. Older releases would start normally.
enum LoginRemoval {
    static func run(arguments: [String],
                    status: () -> SMAppService.Status = { SMAppService.mainApp.status },
                    wait: () -> Void = { Thread.sleep(forTimeInterval: 0.2) },
                    unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }) -> Int32? {
        guard arguments.first == "--siloquy-unregister-login" else { return nil }
        guard arguments.count == 1 else { return 64 }
        if status() == .notRegistered { return 0 }
        let failure: NSError?
        do {
            try unregister()
            failure = nil
        } catch {
            failure = error as NSError
        }

        // The service can take a moment to disappear. A lookup error alone
        // is inconclusive. Also require that unregister succeeded or that
        // ServiceManagement explicitly reported an absent job.
        let absent = failure?.domain == "SMAppServiceErrorDomain" && failure?.code == kSMErrorJobNotFound
        func confirmed(_ state: SMAppService.Status) -> Bool {
            state == .notRegistered || (state == .notFound && (failure == nil || absent))
        }
        var final = status()
        for _ in 0..<5 {
            if confirmed(final) { return 0 }
            wait()
            final = status()
        }
        if confirmed(final) { return 0 }
        let reason = switch final {
        case .enabled: "still enabled"
        case .requiresApproval: "still registered, awaiting approval"
        case .notFound: "service lookup failed"
        default: "unknown status \(final.rawValue)"
        }
        let error = failure.map { " (\($0.domain) \($0.code))" } ?? ""
        fputs("Launch at Login — \(reason)\(error).\n", stderr)
        return 1
    }
}
