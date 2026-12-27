import SwiftUI
import AppKit

@MainActor
final class NotificationManager {
    static let shared = NotificationManager(
        recorderType: { UserDefaults.standard.string(forKey: "RecorderType") },
        present: { panel, followsNotch in
            if followsNotch {
                panel.orderFrontRegardless()
            } else {
                panel.makeKeyAndOrderFront(nil)
            }
        }
    )

    enum Context {
        case general, recording, escapeHint, recordingResult

        func followsNotch(recorderType: String?) -> Bool {
            #if SILOQUY_REDESIGN
            return self != .general && recorderType == "notch"
            #else
            return false
            #endif
        }
    }

    private var notificationWindow: NSPanel?
    private var dismissTimer: Timer?
    private var context: Context = .general
    private var notificationID: UUID?
    private let recorderType: () -> String?
    private let present: (NSPanel, Bool) -> Void
    #if SILOQUY_REDESIGN
    private weak var recorderPanel: NSPanel?
    private(set) var hasResultAction = false
    private var recorderHeight: CGFloat = 0
    private var lastDisplay: NSNumber?
    #endif

    init(recorderType: @escaping () -> String?, present: @escaping (NSPanel, Bool) -> Void) {
        self.recorderType = recorderType
        self.present = present
    }

    func showNotification(
        context: Context = .general,
        title: String,
        type: AppNotificationView.NotificationType,
        duration: TimeInterval = 3.0,
        onTap: (() -> Void)? = nil,
        actionButton: (label: String, action: () -> Void)? = nil,
        secondaryButton: (label: String, action: () -> Void)? = nil
    ) {
        dismissTimer?.invalidate()
        dismissTimer = nil

        if let existingWindow = notificationWindow {
            existingWindow.close()
            notificationWindow = nil
        }
        
        if type == .error {
            SoundManager.shared.playErrorSound()
        }
        
        let id = UUID()
        notificationID = id
        self.context = context
        var notificationView = AppNotificationView(
            title: title,
            type: type,
            duration: duration,
            onClose: { [weak self] in
                Task { @MainActor in
                    guard self?.notificationID == id else { return }
                    self?.dismissNotification()
                }
            },
            onTap: onTap,
            actionButton: actionButton
        )
        #if SILOQUY_REDESIGN
        notificationView.secondaryButton = secondaryButton
        hasResultAction = (context == .recording || context == .recordingResult) &&
            (actionButton != nil || secondaryButton != nil)
        #endif
        let hostingController = NSHostingController(rootView: notificationView)
        let size = hostingController.view.fittingSize

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        panel.contentView = hostingController.view
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level.mainMenu
        panel.backgroundColor = NSColor.clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        
        let followsNotch = context.followsNotch(recorderType: recorderType())
        if followsNotch {
            panel.level = .statusBar + 4
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
        }
        positionWindow(panel, followsNotch: followsNotch)
        panel.alphaValue = 0
        self.notificationWindow = panel
        present(panel, followsNotch)
        
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        })
        
        // Schedule a new timer to dismiss the new notification.
        dismissTimer = Timer.scheduledTimer(
            withTimeInterval: duration,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor in
                guard self?.notificationID == id else { return }
                self?.dismissNotification()
            }
        }
    }

    #if SILOQUY_REDESIGN
    func notchDidChange(panel: NSPanel, height: CGFloat) {
        recorderPanel = panel
        recorderHeight = height
        if let screen = panel.screen {
            lastDisplay = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        }
        repositionRecorderMessage()
    }

    func notchDidHide(panel: NSPanel) {
        guard recorderPanel === panel else { return }
        recorderHeight = 0
        if context == .escapeHint {
            dismissNotification()
        } else {
            repositionRecorderMessage()
        }
        recorderPanel = nil
    }

    private func repositionRecorderMessage() {
        guard let window = notificationWindow,
              context.followsNotch(recorderType: recorderType())
        else { return }
        positionWindow(window, followsNotch: true)
    }
    #endif

    static func origin(size: NSSize, screen: NSRect, visible: NSRect, safeTop: CGFloat,
                       notchHeight: CGFloat?) -> NSPoint {
        guard let notchHeight else {
            // Keep floating-recorder and general notices above the Dock.
            return NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 74)
        }
        let upperEdge = min(visible.maxY, screen.maxY - max(safeTop, notchHeight))
        let x = min(screen.midX - size.width / 2, visible.maxX - size.width)
        return NSPoint(x: max(visible.minX, x), y: max(visible.minY, upperEdge - 10 - size.height))
    }

    private func positionWindow(_ window: NSWindow, followsNotch: Bool) {
        var screen = NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        var height: CGFloat?
        #if SILOQUY_REDESIGN
        if followsNotch {
            // The result arrives after the recorder has already been hidden.
            // Do not follow a newly focused window to a different display.
            if let recorderPanel {
                screen = recorderPanel.screen ?? screen
                height = recorderHeight
            } else {
                if context == .recordingResult, let lastDisplay {
                    screen = NSScreen.screens.first {
                        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == lastDisplay
                    } ?? screen
                }
                height = 0
            }
        }
        #endif
        guard let screen else { return }
        window.setFrameOrigin(Self.origin(size: window.frame.size, screen: screen.frame,
                                          visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top,
                                          notchHeight: height))
    }

    func dismissEscapeHint() {
        if context == .escapeHint { dismissNotification() }
    }

    func dismissNotification() {
        guard let window = notificationWindow else { return }
        
        notificationWindow = nil
        notificationID = nil
        context = .general
        #if SILOQUY_REDESIGN
        hasResultAction = false
        #endif
        
        dismissTimer?.invalidate()
        dismissTimer = nil
        
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: {
            window.close()
        })
    }
}
