#if SILOQUY_REDESIGN
import AppKit
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct RecorderNotificationTests {
    private typealias Context = NotificationManager.Context

    @Test(arguments: [true, false], ["notch", "mini"])
    func timeoutOffersOnlyAvailableActions(recoverable: Bool, recorder: String) throws {
        var panel: NSPanel?
        let manager = NotificationManager(recorderType: { recorder }) { message, follows in
            panel = message
            #expect(follows == (recorder == "notch"))
        }
        defer { manager.dismissNotification() }
        var destinations: [ViewType] = []
        RecorderUIManager.showInputTimeout(recoverable: recoverable, using: manager) { destinations.append($0) }
        let host = try #require(panel?.contentView as? NSHostingView<AppNotificationView>)
        let notice = host.rootView
        #expect(notice.title.contains("History") == recoverable)
        #expect(notice.title.contains("Try again") == !recoverable)
        #expect(notice.actionButton?.label == (recoverable ? "History" : nil))
        #expect(notice.secondaryButton?.label == "Settings")
        #expect(host.fittingSize.width <= 550)
        notice.actionButton?.action()
        notice.secondaryButton?.action()
        #expect(destinations == (recoverable ? [.history, .audioInput] : [.audioInput]))
    }

    @Test func restartProtectsPendingCopyActionsButIgnoresPassiveStatus() {
        let manager = NotificationManager(recorderType: { "notch" }) { _, _ in }
        for context in [NotificationManager.Context.recording, .recordingResult] {
            manager.showNotification(context: context, title: "Copy available", type: .info,
                                     actionButton: ("Copy", {}))
            #expect(manager.hasResultAction)
            manager.showNotification(context: context, title: "Copied", type: .success)
            #expect(!manager.hasResultAction)
            manager.dismissNotification()
            #expect(!manager.hasResultAction)
        }
    }

    @Test func onlyRecorderFeedbackMovesAndOnlyForTheNotch() {
        for context in [Context.escapeHint, .recording, .recordingResult, .general] {
            #expect(context.followsNotch(recorderType: "notch") == (context != .general))
            #expect(!context.followsNotch(recorderType: "mini"))
            #expect(!context.followsNotch(recorderType: nil))
        }
    }

    @Test func secondaryScreenCentresOnRecorderEvenWithASideDock() {
        let screen = NSRect(x: -1512, y: 300, width: 1512, height: 982)
        let visible = NSRect(x: -1440, y: 300, width: 1440, height: 944)
        let size = NSSize(width: 310, height: 44)
        func frame(_ height: CGFloat?) -> NSRect {
            let origin = NotificationManager.origin(size: size, screen: screen, visible: visible,
                                                     safeTop: 32, notchHeight: height)
            return NSRect(origin: origin, size: size)
        }
        #expect(frame(90).midX == screen.midX)
        #expect(frame(90).maxY == screen.maxY - 100)
        #expect(frame(0).maxY == visible.maxY - 10)
        #expect(frame(nil).midX == visible.midX)
        #expect(frame(nil).minY == visible.minY + 74)
    }

    @Test func silenceAfterClosingTheRecorderClearsCameraInFullScreen() {
        let screen = NSRect(x: 0, y: -900, width: 1440, height: 900)
        let size = NSSize(width: 380, height: 44)
        for camera in [CGFloat(0), 38] {
            let point = NotificationManager.origin(size: size, screen: screen, visible: screen,
                                                    safeTop: camera, notchHeight: 0)
            #expect(point.y + size.height == screen.maxY - camera - 10)
        }
    }

    // Exercise real SwiftUI sizing and panel lifecycle without ordering a
    // window onto the user's screen, changing preferences or taking focus.
    @Test func escapeFollowsCaptionsAndSilenceSurvivesAnOldDismissal() async throws {
        let screen = try #require(NSScreen.main)
        let placement = EmberPlacement.notch(cameraWidth: 180, menuHeight: 32)
        let recorder = NSPanel(contentRect: NSRect(x: screen.frame.midX - 250, y: screen.frame.maxY - 200,
                                                   width: 500, height: 200),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let output = EmberOutput(source: .english, prompt: nil)
        let surface = EmberSurface(placement: placement, state: .recording, output: output,
                                   words: "I think, I think we can make it work.") {
            EmberWaveform(input: nil)
        } duration: { Text("1:23") } button: {
            EmberOutputLabel(output: output, highlighted: false)
        }
        let height = NSHostingController(rootView: surface).sizeThatFits(in: placement.panelSize).height
        #expect(height > placement.rowHeight)
        var panels: [NSPanel] = []
        let manager = NotificationManager(recorderType: { "notch" }) { panel, follows in
            #expect(follows)
            panels.append(panel)
        }
        defer { manager.dismissNotification() }
        manager.notchDidChange(panel: recorder, height: placement.rowHeight)
        manager.showNotification(context: .escapeHint, title: "Press ESC again to cancel recording", type: .info)
        let escape = try #require(panels.first)
        #expect(escape.styleMask.contains(.nonactivatingPanel))
        #expect(escape.collectionBehavior.contains([.fullScreenAuxiliary, .canJoinAllSpaces]))
        #expect(escape.level > NSWindow.Level.statusBar + 3)
        #expect(!escape.hidesOnDeactivate)
        let compactTop = escape.frame.maxY
        manager.notchDidChange(panel: recorder, height: height)
        #expect(escape.frame.maxY < compactTop)
        #expect(escape.frame.maxY <= screen.frame.maxY - height - 9)
        let host = try #require(escape.contentView as? NSHostingView<AppNotificationView>)
        host.rootView.onClose()
        manager.notchDidHide(panel: recorder)
        manager.showNotification(context: .recordingResult, title: "No speech detected. Nothing was pasted.", type: .warning)
        let silence = try #require(panels.last)
        #expect(silence !== escape)
        #expect(silence.frame.maxY <= screen.visibleFrame.maxY - 9)
        let stoppedTop = silence.frame.maxY
        await Task.yield()
        manager.dismissEscapeHint()
        manager.notchDidChange(panel: recorder, height: height)
        #expect(silence.frame.maxY < stoppedTop)
        manager.notchDidHide(panel: recorder)
        #expect(silence.frame.maxY == stoppedTop)
    }
}
#endif
