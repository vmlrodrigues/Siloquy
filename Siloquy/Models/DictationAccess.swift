import ApplicationServices
import CoreGraphics
import Foundation

/// The pane name is version-dependent. What matters to our active keyboard
/// tap and simulated Command-V is whether macOS allows posting events.
struct DictationAccess: Equatable {
    enum Pane: Equatable {
        case accessibility, deviceControl, protectionOverride

        static let current = forVersion(ProcessInfo.processInfo.operatingSystemVersion)

        static func forVersion(_ version: OperatingSystemVersion) -> Self {
            switch (version.majorVersion, version.minorVersion) {
            case (..<27, _): .accessibility
            case (27, ..<3): .deviceControl
            default: .protectionOverride
            }
        }

        var title: String {
            switch self {
            case .accessibility: "Accessibility"
            case .deviceControl: "Device Control and Data Access"
            case .protectionOverride: "System & App Protection Override"
            }
        }

        var supportsDrag: Bool { self != .protectionOverride }

        func instructions(for name: String) -> String {
            if supportsDrag {
                return "Drag \(name) into the list, then turn it on. If it’s already there, just turn it on."
            }
            return "Click +, choose \(name), then choose Override System Protections."
        }
    }

    let pane: Pane
    let trusted: Bool
    let canPost: Bool?
    var allApps: Bool? = nil

    // The 27.3 SDK exports both CFStrings from HIServices. Resolve them
    // together so builds made with earlier SDKs can ask the targeted question.
    // Omitting the target would silently fall back to the any-app check.
    private static let allAppsOptions: [String: String]? = {
        guard #available(macOS 27.3, *),
              let key = axConstant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = axConstant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return [key: value]
    }()

    static func axConstant(_ name: String) -> String? {
        guard let services = CFBundleGetBundleWithIdentifier("com.apple.HIServices" as CFString),
              let address = CFBundleGetDataPointerForName(services, name as CFString),
              let value = address.load(as: Unmanaged<CFString>?.self) else { return nil }
        return value.takeUnretainedValue() as String
    }

    static func read(pane: Pane = .current) -> Self {
        read(pane: pane, trust: AXIsProcessTrusted, post: CGPreflightPostEventAccess) {
            // The prompt option defaults to false. Polling never requests access.
            allAppsOptions.map { AXIsProcessTrustedWithOptions($0 as CFDictionary) }
        }
    }

    static func read(pane: Pane, trust: () -> Bool, post: () -> Bool, allApps: () -> Bool? = { nil }) -> Self {
        let trusted = trust()
        guard pane == .protectionOverride else {
            return Self(pane: pane, trusted: trusted, canPost: nil)
        }
        return Self(pane: pane, trusted: trusted, canPost: post(), allApps: allApps())
    }

    // A confirmed override completes the permission step. Only a positive
    // event preflight can also enable the shortcut and paste on 27.3.
    var approved: Bool {
        pane == .protectionOverride ? (allApps ?? (trusted && canPost == true)) : trusted
    }
    var allowed: Bool { approved && (pane != .protectionOverride || canPost == true) }
    var awaitingKeystrokes: Bool { approved && !allowed }
    var limited: Bool { trusted && !approved }
    var needsOverrideChoice: Bool { pane == .protectionOverride && !approved }

    var detail: String {
        if awaitingKeystrokes {
            return "macOS hasn’t enabled shortcuts and automatic paste yet. You can record from the menu bar and choose Copy."
        }
        if limited {
            return "Limited access. Shortcuts and automatic paste require full access. You can still record from the menu bar and choose Copy."
        }
        if pane == .protectionOverride && !allowed {
            return "Siloquy needs full access to recognise your shortcuts and paste at the cursor across apps."
        }
        return "Use your shortcut in other apps and paste dictated text at the cursor."
    }

    static func limitedInstructions(for name: String) -> String {
        "Click Info ⓘ next to \(name) to review access, then Done. If you don’t see Override System Protections, remove \(name) from the list and add it again."
    }

    var manualSteps: String {
        let name = AppContainer.displayName
        if awaitingKeystrokes { return detail }
        if limited {
            return Self.limitedInstructions(for: name)
        }
        if pane.supportsDrag {
            return "In System Settings → Privacy & Security → \(pane.title), turn on \(name). If it’s missing, click + to add it."
        }
        return "Under Privacy & Security → \(pane.title), click + and select \(name) under Recently Requested. If it’s missing, use Choose App…"
    }
}
