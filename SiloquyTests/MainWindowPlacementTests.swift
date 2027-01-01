#if SILOQUY_REDESIGN
import AppKit
import Testing
@testable import Siloquy

@MainActor
struct MainWindowPlacementTests {
    // Exercise WindowManager without taking focus or changing the Dev
    // app's real window preferences.
    private final class TestWindow: NSWindow {
        override func orderFrontRegardless() {}
        override func makeKeyAndOrderFront(_ sender: Any?) {}
    }

    private func makeWindow() -> NSWindow {
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func mainWindowKeepsTheLatestRestoredFrameAcrossReopens() throws {
        let screen = try #require(NSScreen.main).visibleFrame
        let name = NSWindow.FrameAutosaveName("\(WindowManager.mainSceneID)-test-\(UUID())")
        defer { NSWindow.removeFrame(usingName: name) }
        var expected: NSRect?
        for offset in [16, 32, 48] {
            let window = makeWindow()
            defer {
                // All three simulated launches share one AppKit process.
                // Release the name even if AppKit still retains the window.
                window.setFrameAutosaveName("")
                window.close()
                window.identifier = nil
            }
            // SwiftUI restores its frame before attaching WindowAccessor.
            if let expected {
                try #require(window.setFrameUsingName(name))
                #expect(window.frame == expected)
            }
            try #require(window.setFrameAutosaveName(name))
            let restored = window.frame
            WindowManager.shared.configure(window, forSetup: false)
            #expect(window.frameAutosaveName == name)
            #expect(window.frame == restored)

            let frame = screen.insetBy(dx: CGFloat(offset), dy: CGFloat(offset))
            window.setFrame(frame, display: false)
            expected = window.frame
            window.saveFrame(usingName: name)
        }
    }

    @Test func setupAndWorkspaceKeepTheSamePlacement() throws {
        let window = makeWindow()
        defer {
            window.close()
            window.identifier = nil
        }
        let screen = try #require(NSScreen.main).visibleFrame
        window.setFrame(screen.insetBy(dx: 12, dy: 12), display: false)
        let restored = window.frame
        for setup in [true, false, true, false] {
            WindowManager.shared.configure(window, forSetup: setup)
            #expect(window.frame == restored)
        }
    }
}
#endif
