import SwiftUI
import AppKit

@MainActor
class NotchWindowManager: ObservableObject {
    @Published var isVisible = false
    #if SILOQUY_REDESIGN
    @Published private(set) var placement = EmberPlacement.notch(cameraWidth: 180, menuHeight: 32)
    #endif
    private var windowController: NSWindowController?
    private var panel: NotchRecorderPanel?

    private let makeView: (NotchWindowManager) -> AnyView
    private let enhancementService: AIEnhancementService

    init(engine: VoiceInkEngine, recorder: Recorder) {
        guard let enhancementService = engine.enhancementService else {
            preconditionFailure("VoiceInkEngine.enhancementService must be non-nil when creating NotchWindowManager")
        }
        self.enhancementService = enhancementService
        self.makeView = { manager in
            AnyView(
                NotchRecorderView(stateProvider: engine, recorder: recorder)
                    .environmentObject(manager)
                    .environmentObject(enhancementService)
                    #if SILOQUY_REDESIGN
                    .environmentObject(enhancementService.writingModel)
                    #endif
            )
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHideNotification),
            name: NSNotification.Name("HideNotchRecorder"),
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleHideNotification() {
        hide()
    }

    func show() {
        if isVisible { return }
        if panel == nil { initializeWindow() }
        isVisible = true
        #if SILOQUY_REDESIGN
        measuredHeight = 0
        #endif
        panel?.show()
    }

    #if SILOQUY_REDESIGN
    private var measuredHeight: CGFloat = 0

    func updateMessageAnchor(height: CGFloat) {
        guard isVisible, let panel else { return }
        measuredHeight = height
        NotificationManager.shared.notchDidChange(panel: panel, height: max(placement.rowHeight, height))
    }
    #endif

    func hide() {
        guard isVisible else { return }
        isVisible = false
        #if SILOQUY_REDESIGN
        if let panel { NotificationManager.shared.notchDidHide(panel: panel) }
        #endif
        panel?.orderOut(nil)
    }

    func destroyWindow() {
        hide()
        deinitializeWindow()
    }

    private func initializeWindow() {
        deinitializeWindow()
        let metrics = NotchRecorderPanel.calculateWindowMetrics()
        let newPanel = NotchRecorderPanel(contentRect: metrics.frame)
        #if SILOQUY_REDESIGN
        newPanel.onPlacementChange = { [weak self] placement in
            guard let self else { return }
            self.placement = placement
            // A display can change without changing the size of the SwiftUI view.
            self.updateMessageAnchor(height: self.measuredHeight)
        }
        #endif
        let view = makeView(self)
        let hostingController = NotchRecorderHostingController(rootView: view)
        newPanel.contentView = hostingController.view
        panel = newPanel
        windowController = NSWindowController(window: newPanel)
        newPanel.orderFrontRegardless()
    }

    private func deinitializeWindow() {
        panel?.orderOut(nil)
        windowController?.close()
        windowController = nil
        panel = nil
    }

    func toggle() {
        isVisible ? hide() : show()
    }
}
