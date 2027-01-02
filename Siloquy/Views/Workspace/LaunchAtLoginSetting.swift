#if SILOQUY_REDESIGN
import Combine
import ServiceManagement
import SwiftUI

/// Both entry points reflect the current app's registration. Never persist or
/// reapply a login preference when opening Settings or upgrading the app.
@MainActor
final class LoginItemSettings: ObservableObject {
    static let shared = LoginItemSettings(
        read: { SMAppService.mainApp.status },
        write: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        },
        openSettings: { SMAppService.openSystemSettingsLoginItems() }
    )

    @Published private var status: SMAppService.Status
    private let read: () -> SMAppService.Status
    private let write: (Bool) throws -> Void
    private let openSettings: () -> Void
    private var observer: AnyCancellable?

    init(read: @escaping () -> SMAppService.Status, write: @escaping (Bool) throws -> Void,
         openSettings: @escaping () -> Void, center: NotificationCenter = .default) {
        self.read = read
        self.write = write
        self.openSettings = openSettings
        status = read()
        // Opening a status menu doesn't necessarily activate the application.
        observer = center.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: center.publisher(for: NSMenu.didBeginTrackingNotification))
            .sink { [weak self] _ in self?.refresh() }
    }

    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        let current = read()
        if current != status { status = current }
    }

    func openLoginItems() {
        refresh()
        if needsApproval { openSettings() }
    }

    var enabled: Bool {
        get { status == .enabled }
        set {
            refresh()
            guard !needsApproval, newValue != enabled else { return }
            // A denied registration can throw and still require approval.
            // Publish the actual result even if the switch needs to revert.
            let result = Result { try write(newValue) }
            status = read()
            if case .failure = result, !needsApproval, enabled != newValue {
                NotificationManager.shared.showNotification(
                    title: "Couldn’t change Launch at Login. Try again.", type: .warning)
            }
        }
    }
}

struct LaunchAtLoginSetting: View {
    @ObservedObject var login: LoginItemSettings = .shared

    var body: some View {
        Group {
            if login.needsApproval {
                HStack {
                    Text("Launch at Login").accessibilityHidden(true)
                    Spacer()
                    Text("Approval required").foregroundStyle(.secondary)
                    Button("Open Login Items", action: login.openLoginItems)
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .fixedSize()
                    Toggle("Launch at Login", isOn: .constant(false))
                        .labelsHidden()
                        .disabled(true)
                }
            } else {
                Toggle("Launch at Login", isOn: $login.enabled)
            }
        }
        .onAppear { login.refresh() }
    }
}

struct LaunchAtLoginMenuItem: View {
    @ObservedObject var login: LoginItemSettings = .shared

    var body: some View {
        if login.needsApproval {
            Button("Launch at Login — Open Login Items…", action: login.openLoginItems)
        } else {
            Toggle("Launch at Login", isOn: $login.enabled)
        }
    }
}
#endif
