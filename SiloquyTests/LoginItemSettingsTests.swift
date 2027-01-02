#if SILOQUY_REDESIGN
import ServiceManagement
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct LoginItemSettingsTests {
    @Test(arguments: [SMAppService.Status.enabled, .notRegistered, .requiresApproval, .notFound])
    func loadingAndRefreshingPreserveTheExistingLoginChoice(_ status: SMAppService.Status) {
        let center = NotificationCenter()
        let login = LoginItemSettings(read: { status },
                                      write: { _ in Issue.record("Unexpected registration change") },
                                      openSettings: { Issue.record("Unexpected Settings launch") },
                                      center: center)
        #expect(login.enabled == (status == .enabled))
        #expect(login.needsApproval == (status == .requiresApproval))
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        center.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        login.enabled = login.enabled
        #expect(login.enabled == (status == .enabled))
    }

    @Test(arguments: [true, false])
    func registrationCanNeedApprovalEvenWhenItThrows(throwsError: Bool) {
        var status = SMAppService.Status.notRegistered
        var writes: [Bool] = []
        var opened = 0
        let login = LoginItemSettings(read: { status }, write: { enabled in
            writes.append(enabled)
            status = .requiresApproval
            if throwsError {
                throw NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorLaunchDeniedByUser)
            }
        }, openSettings: { opened += 1 }, center: NotificationCenter())

        login.enabled = true
        #expect(login.needsApproval && !login.enabled)
        #expect(opened == 0)
        login.enabled = true
        login.openLoginItems()
        #expect(opened == 1)
        // An approval that arrives just before a click makes the link unnecessary.
        status = .enabled
        login.openLoginItems()
        #expect(opened == 1)
        #expect(login.enabled && !login.needsApproval)
        #expect(writes == [true])
    }

    @Test func staleControlsNeverReregisterAnAlreadyEnabledItem() {
        var status = SMAppService.Status.notRegistered
        let login = LoginItemSettings(read: { status },
                                      write: { _ in Issue.record("Stale action changed registration") },
                                      openSettings: { Issue.record("Unexpected Settings launch") },
                                      center: NotificationCenter())
        status = .enabled
        login.enabled = true
        #expect(login.enabled)
        status = .requiresApproval
        login.enabled = false
        #expect(login.needsApproval && !login.enabled)
    }

    private struct SwitchProbe: ToggleStyle {
        @Environment(\.isEnabled) var enabled
        let report: (Binding<Bool>, Bool) -> Void

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onAppear { report(configuration.$isOn, enabled) }
                .onChange(of: configuration.isOn) { _, _ in report(configuration.$isOn, enabled) }
        }
    }

    @Test func mountedControlsTrackApprovalAndExternalChangesWithoutReopening() async throws {
        let center = NotificationCenter()
        var status = SMAppService.Status.enabled
        var writes: [Bool] = []
        var opened = 0
        let login = LoginItemSettings(read: { status }, write: { enabled in
            writes.append(enabled)
            status = enabled ? .enabled : .notRegistered
        }, openSettings: { opened += 1 }, center: center)

        var settingsValue: Bool?
        var menuValue: Bool?
        var settingsSwitch: Binding<Bool>?
        var menuSwitch: Binding<Bool>?
        var settingsEnabled = true
        var menuShowsLink = false
        var row = CGRect.zero
        let view = VStack {
            Form {
                LaunchAtLoginSetting(login: login)
                    .toggleStyle(SwitchProbe { binding, enabled in
                        settingsSwitch = binding
                        settingsValue = binding.wrappedValue
                        settingsEnabled = enabled
                    })
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row = $0 }
            }.formStyle(.grouped)
            LaunchAtLoginMenuItem(login: login)
                .toggleStyle(SwitchProbe { binding, _ in
                    menuSwitch = binding
                    menuValue = binding.wrappedValue
                })
                .buttonStyle(ButtonProbe { menuShowsLink = $0 })
        }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            repeat {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            } while !condition() && ContinuousClock.now < deadline
            try #require(condition(), sourceLocation: sourceLocation)
        }

        func approvalLink() -> NSButton? {
            // Only the link is an AppKit button. The switch probe renders its label.
            stride(from: row.minX, to: row.maxX, by: 4).lazy.compactMap { x -> NSButton? in
                let point = host.convert(NSPoint(x: x, y: row.midY), to: host.superview)
                return host.hitTest(point) as? NSButton
            }.first
        }

        try await waitFor { settingsValue == true && menuValue == true && !row.isEmpty }
        #expect(!menuShowsLink && approvalLink() == nil)
        try #require(settingsSwitch).wrappedValue = false
        try await waitFor { settingsValue == false && menuValue == false }
        try #require(menuSwitch).wrappedValue = true
        try await waitFor { settingsValue == true && menuValue == true }

        status = .requiresApproval
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await waitFor { settingsValue == false && !settingsEnabled && menuShowsLink && approvalLink() != nil }
        #expect(opened == 0)
        let link = try #require(approvalLink())
        #expect(link.isEnabled)
        link.performClick(nil)
        #expect(opened == 1)
        status = .enabled
        menuValue = nil
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await waitFor { settingsValue == true && settingsEnabled && menuValue == true && !menuShowsLink }
        #expect(approvalLink() == nil)
        status = .notRegistered
        center.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        try await waitFor { settingsValue == false && menuValue == false }
        #expect(writes == [false, true])
    }

    private struct ButtonProbe: ButtonStyle {
        let report: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { report(true) }.onDisappear { report(false) }
        }
    }
}
#endif
