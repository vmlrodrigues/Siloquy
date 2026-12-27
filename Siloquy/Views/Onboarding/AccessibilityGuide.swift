import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    static let siloquyAccessibilityGranted = Notification.Name("SiloquyAccessibilityGranted")
}

/// macOS owns the permission UI. Opening the pane or adding the app does
/// not establish that the keyboard features are available.
@MainActor
final class AccessibilityGuide: ObservableObject {
    @Published private(set) var requested = false
    @Published private(set) var settingsUnavailable = false
    @Published var unavailablePane: PrivacyPane?
    @Published var showingSteps = false
    @Published private(set) var previewed: Bool
    private let defaults: UserDefaults
    private static let previewKey = "setup.overrideWalkthroughOpened"
    let picker = AppPickerHelp()
    private var monitor: Task<Void, Never>?
    private var panel: NSPanel?
    private var compactPanel: NSPanel?
    private var session = Session()
    private var mouseMonitor: AnyCancellable?
    private var handoffFromPreview = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        previewed = defaults.bool(forKey: Self.previewKey)
    }

    func preview() {
        // Reading the steps again must not abandon a pending request.
        hideGuide()
        picker.reset()
        handoffFromPreview = true
        showingSteps = true
    }

    func needsWalkthrough(for access: DictationAccess) -> Bool {
        access.needsOverrideChoice && !previewed && !requested
    }

    func begin(_ access: Binding<DictationAccess>) {
        guard !access.wrappedValue.approved else { return }
        if needsWalkthrough(for: access.wrappedValue) {
            preview()
        } else {
            show(access)
        }
    }

    func recordHandoff(opened: Bool, pane: DictationAccess.Pane = .current) {
        // Opening Settings completes the instructions, not the permission.
        // Leave the grant monitor running even while the sheet goes away.
        let retriedWalkthrough = requested && settingsUnavailable && pane == .protectionOverride
        settingsUnavailable = !opened
        guard showingSteps || retriedWalkthrough else { return }
        showingSteps = false
        guard opened, !previewed else { return }
        defaults.set(true, forKey: Self.previewKey)
        previewed = true
    }

    func walkthroughClosed() {
        // A copied path is still useful in the Settings file picker.
        if handoffFromPreview { picker.reset() }
        handoffFromPreview = false
    }

    static func update(_ access: Binding<DictationAccess>, with result: DictationAccess,
                       center: NotificationCenter = .default) {
        if access.wrappedValue != result { access.wrappedValue = result }
        if result.allowed { center.post(name: .siloquyAccessibilityGranted, object: nil) }
    }

    static func openPane(for access: DictationAccess, requestListing: () -> Void,
                         using open: (URL) -> Bool) -> Bool {
        guard !access.approved else { return false }
        // On 27.3 a user-initiated request can put this exact build in the
        // + menu's Recently Requested section. Choose App… remains available.
        if access.pane == .protectionOverride && !access.trusted { requestListing() }
        return openPrivacySettings("Accessibility", using: open)
    }

    enum PrivacyPane: String, Identifiable {
        case microphone = "Microphone"
        case inputMonitoring = "ListenEvent"

        var id: String { rawValue }
        var instructions: String {
            switch self {
            case .microphone:
                return "Go to System Settings → Privacy & Security → Microphone and turn on \(AppContainer.displayName)."
            case .inputMonitoring:
                return "Go to System Settings → Privacy & Security → Input Monitoring and add \(AppContainer.displayName)."
            }
        }
    }

    func openSettings(_ pane: PrivacyPane, using open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        hideGuide()
        unavailablePane = Self.openPrivacySettings(pane.rawValue, using: open) ? nil : pane
    }

    private static func openPrivacySettings(_ section: String, using open: (URL) -> Bool) -> Bool {
        for pane in ["com.apple.settings.PrivacySecurity.extension", "com.apple.preference.security"] {
            if let url = URL(string: "x-apple.systempreferences:\(pane)?Privacy_\(section)"), open(url) {
                return true
            }
        }
        return false
    }

    func prepareHandoff() {
        // A path copied in the walkthrough is valid for its first handoff only.
        let fromPreview = showingSteps && handoffFromPreview
        handoffFromPreview = false
        stopMonitoring()
        if fromPreview { picker.refresh() } else { picker.reset() }
        requested = true
    }

    // Scrolling through the list is part of finding Siloquy. A click can
    // navigate to another pane or open an authentication dialog.
    static let dismissalEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    func show(_ access: Binding<DictationAccess>) {
        prepareHandoff()
        let initial = DictationAccess.read()
        Self.update(access, with: initial)
        if initial.approved {
            dismiss()
            return
        }
        // A Settings window doesn't identify its pane. Offer the guide only
        // during the uninterrupted handoff from this click. The global mouse
        // monitor excludes Siloquy's own panel, so its icon remains draggable.
        let keyCount = Self.keyDownCount
        session = Session()
        let click = NSEvent.addGlobalMonitorForEvents(matching: Self.dismissalEvents) {
            [weak self] _ in self?.hideGuide()
        }
        if let click { mouseMonitor = AnyCancellable { NSEvent.removeMonitor(click) } }
        let opened = Self.openPane(for: initial, requestListing: {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }, using: NSWorkspace.shared.open)
        recordHandoff(opened: opened, pane: initial.pane)
        if !opened {
            hideGuide()
            return
        }
        if mouseMonitor == nil || initial.limited { hideGuide() }
        monitor = Task { [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                let elapsed = start.duration(to: .now)
                let result = DictationAccess.read()
                Self.update(access, with: result)
                if result.limited && self.session.isPresenting { self.hideGuide() }
                let presenting = self.session.isPresenting && !result.approved
                let window = presenting ? Self.settingsWindow(for: initial.pane) : nil
                let navigated = presenting && keyCount != Self.keyDownCount
                switch self.session.update(elapsed: elapsed, granted: result.approved, window: window, navigated: navigated) {
                case .granted:
                    self.dismiss()
                    return
                case .stop:
                    self.stopMonitoring()
                    self.picker.reset()
                    return
                case .wait: break
                case .hide: self.hideGuide()
                case .show(let frame): self.position(near: frame, pane: initial.pane)
                }
                try? await Task.sleep(for: .milliseconds(self.session.isPresenting ? 250 : 500))
            }
        }
    }

    // Compare only the system event count. No key events or text are read.
    private static var keyDownCount: UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }

    // Keep checking for a grant during the switch click and authentication,
    // even when the guide is gone or the user goes straight to an editor.
    func hideGuide() {
        session.end()
        mouseMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        compactPanel?.orderOut(nil)
        compactPanel = nil
    }

    func dismiss() {
        stopMonitoring()
        picker.reset()
        handoffFromPreview = false
        requested = false
        settingsUnavailable = false
        showingSteps = false
    }

    private func stopMonitoring() {
        monitor?.cancel()
        monitor = nil
        hideGuide()
    }

    struct SettingsWindow: Equatable {
        let id: CGWindowID
        let frame: CGRect
    }

    struct Session {
        enum Action: Equatable { case wait, show(CGRect), hide, granted, stop }
        private var anchor: CGWindowID?
        private(set) var isPresenting = true

        mutating func end() { isPresenting = false }

        mutating func update(elapsed: Duration, granted: Bool, window: SettingsWindow?, navigated: Bool = false) -> Action {
            if granted { return .granted }
            if elapsed >= .seconds(120) { return .stop }
            guard isPresenting else { return .wait }
            guard !navigated, anchor != nil || elapsed < .seconds(10) else {
                end()
                return .hide
            }
            if let window, anchor == nil || anchor == window.id {
                anchor = window.id
                return .show(window.frame)
            }
            if anchor == nil { return .wait }
            end()
            return .hide
        }
    }

    private static func settingsWindow(for pane: DictationAccess.Pane) -> SettingsWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.systempreferences",
              let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        return settingsWindow(in: windows, pid: app.processIdentifier, primaryTop: primary.frame.maxY,
                              requireSingleWindow: pane == .protectionOverride)
    }

    /// Quartz uses the upper-left of the primary display. AppKit uses its
    /// lower-left, including for windows on monitors above or below it.
    static func settingsWindow(in windows: [[String: Any]], pid: pid_t, primaryTop: CGFloat,
                               requireSingleWindow: Bool = false) -> SettingsWindow? {
        let candidates = windows.compactMap { entry -> SettingsWindow? in
            guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width >= 400, rect.height >= 300 else { return nil }
            let frame = CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
            return SettingsWindow(id: id, frame: frame)
        }
        // A second large window may be a picker or a consent sheet. Keep
        // the instructions in Siloquy instead of guessing which one to follow.
        if requireSingleWindow && candidates.count != 1 { return nil }
        return candidates.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    static func placement(for window: CGRect, screens: [CGRect], size: CGSize,
                          alignWithList: Bool = false) -> CGRect? {
        let visible = screens.map { ($0, $0.intersection(window)) }
            .filter { !$0.1.isEmpty }
            .max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
        guard let (screen, portion) = visible else { return nil }
        let area = screen.insetBy(dx: 8, dy: 8)
        guard area.width >= size.width, area.height >= size.height else { return nil }
        let gap: CGFloat = 10
        // The list sits to the right of the Settings sidebar. Keep the bar
        // below it where possible without assuming a particular sidebar width.
        let leading = alignWithList ? portion.maxX - size.width : portion.midX - size.width / 2
        let x = min(max(leading, area.minX), area.maxX - size.width)
        let y = min(max(portion.midY - size.height / 2, area.minY), area.maxY - size.height)
        let origins = [
            CGPoint(x: x, y: window.minY - gap - size.height),
            CGPoint(x: x, y: window.maxY + gap),
            CGPoint(x: window.maxX + gap, y: y),
            CGPoint(x: window.minX - size.width - gap, y: y)
        ]
        return origins.map { CGRect(origin: $0, size: size) }.first(where: area.contains)
    }

    private func position(near frame: CGRect, pane: DictationAccess.Pane) {
        let screens = NSScreen.screens.map(\.visibleFrame)
        if panel == nil { panel = makePanel(compact: false, pane: pane) }
        if let panel, let target = Self.placement(for: frame, screens: screens, size: panel.frame.size,
                                                  alignWithList: pane == .protectionOverride) {
            if compactPanel?.isVisible == true { compactPanel?.orderOut(nil) }
            present(panel, at: target)
        } else {
            if panel?.isVisible == true { panel?.orderOut(nil) }
            if compactPanel == nil { compactPanel = makePanel(compact: true, pane: pane) }
            if let compactPanel, let target = Self.placement(for: frame, screens: screens, size: compactPanel.frame.size) {
                present(compactPanel, at: target)
            } else if compactPanel?.isVisible == true {
                // A maximised Settings window leaves no safe place for a panel.
                // The + instructions remain available in Siloquy.
                compactPanel?.orderOut(nil)
            }
        }
    }

    private func present(_ panel: NSPanel, at target: CGRect) {
        if panel.frame != target { panel.setFrame(target, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(compact: Bool, pane: DictationAccess.Pane) -> NSPanel {
        let card = AccessibilityGuideCard(
            appURL: Bundle.main.bundleURL, name: AppContainer.displayName,
            icon: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path),
            dismiss: { [weak self] in self?.hideGuide() }, compact: compact, pane: pane, picker: picker
        )
        return Self.makePanel(for: card)
    }

    static func makePanel(for card: AccessibilityGuideCard) -> NSPanel {
        let content = GuideHostingView(rootView: card)
        let panel = GuidePanel(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "\(card.name) shortcut and paste setup"
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }
}

private final class GuidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class GuideHostingView: NSHostingView<AccessibilityGuideCard> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct AccessibilityGuideCard: View {
    let appURL: URL
    let name: String
    let icon: NSImage
    let dismiss: () -> Void
    var compact = false
    var pane: DictationAccess.Pane = .current
    @ObservedObject var picker = AppPickerHelp()

    var body: some View {
        Group {
            if pane.supportsDrag { dragGuide }
            else { pickerGuide }
        }
        .foregroundStyle(Color.siloquyInk)
        .background(Color.siloquyPaper, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(Color.siloquyInk.opacity(0.16))
                .allowsHitTesting(false)
        }
        .overlay(alignment: compact || pane.supportsDrag ? .topTrailing : .trailing) {
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.siloquyInk.opacity(0.7))
            .accessibilityLabel("Dismiss setup guide")
            .padding(6)
        }
    }

    private var pickerGuide: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Image(nsImage: icon).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            Text(picker.message ?? pane.instructions(for: name))
                .font(.system(size: 13, weight: .medium))
                .multilineTextAlignment(compact ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            CopyAppPathButton(picker: picker, appURL: appURL)
        }
        .padding(.leading, 14)
        .padding(.trailing, compact ? 14 : 40)
        .frame(width: compact ? 196 : 538, height: compact ? 164 : 56)
    }

    private var dragGuide: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 15))
        return layout {
            AppDragIcon(appURL: appURL, icon: icon)
                .frame(width: 58, height: 58)
                .padding(4)
                .background(Color.siloquyAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(Color.siloquyAccent.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .allowsHitTesting(false)
                }
                .accessibilityLabel("Drag \(name) into the \(pane.title) list")
            VStack(alignment: compact ? .center : .leading, spacing: 5) {
                Text("Enable \(name)")
                    .font(.system(size: compact ? 16 : 18, weight: .semibold, design: .serif))
                Text(pane.instructions(for: name))
                    .font(.system(size: 13.5))
                    .lineSpacing(2)
                    .foregroundStyle(Color.siloquyInk.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(compact ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        }
        .padding(.leading, compact ? 14 : 16)
        .padding(.trailing, compact ? 14 : 34)
        .padding(.vertical, 15)
        .frame(width: compact ? 196 : 398)
    }
}

/// A real file URL on the drag pasteboard lets System Settings add the
/// running copy, including Dev or a renamed app. Never offer a file move.
private struct AppDragIcon: NSViewRepresentable {
    let appURL: URL
    let icon: NSImage

    func makeNSView(context: Context) -> AppDragView {
        let view = AppDragView()
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }

    func updateNSView(_ view: AppDragView, context: Context) {
        view.image = icon
        view.appURL = appURL
    }
}

final class AppDragView: NSImageView, NSDraggingSource {
    var appURL: URL?
    // Don't let a Retina icon's native size push into the instructions.
    override var intrinsicContentSize: NSSize { NSSize(width: 58, height: 58) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {}

    func dragItem() -> NSDraggingItem? {
        guard let appURL, appURL.isFileURL, appURL.pathExtension == "app", let image else { return nil }
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        return item
    }

    override func mouseDragged(with event: NSEvent) {
        guard let item = dragItem() else { return }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        window?.ignoresMouseEvents = true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        window?.ignoresMouseEvents = false
    }
}
