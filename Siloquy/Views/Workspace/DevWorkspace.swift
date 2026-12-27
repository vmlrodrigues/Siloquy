#if SILOQUY_REDESIGN
import SwiftUI

enum WorkspaceTab: String, CaseIterable {
    case home = "Home"
    case languages = "Languages"
    case statistics = "Statistics"
    case settings = "Settings"

    init(parentOf detail: ViewType) {
        switch detail {
        case .metrics: self = .statistics
        case .history, .transcribeAudio: self = .home
        case .enhancement, .settings, .models, .permissions, .audioInput, .dictionary, .license, .shortcuts, .retention, .maintenance: self = .settings
        }
    }
}

/// An in-app link returns to its actual origin. A menu or file-open event
/// has no origin in the workspace, so it opens under the relevant tab.
struct WorkspaceNavigation: Equatable {
    var page: WorkspaceTab = .home
    private var path: [ViewType] = []
    var detail: ViewType? { path.last }
    var previousDetail: ViewType? { path.dropLast().last }
    var isHome: Bool { page == .home && detail == nil }

    mutating func show(_ view: ViewType) {
        if detail != view { path.append(view) }
    }

    mutating func back() {
        _ = path.popLast()
    }

    mutating func navigate(to tab: WorkspaceTab) {
        page = tab
        path.removeAll()
    }

    mutating func open(_ destination: String) {
        if let tab = WorkspaceTab(rawValue: destination) {
            navigate(to: tab)
        } else if let view = ViewType(destination: destination) {
            navigate(to: WorkspaceTab(parentOf: view))
            if view != .metrics { show(view) }
        }
    }
}

/// A menu or file request can arrive before SwiftUI has subscribed, or
/// while model verification is suspended. Keep the most recent request.
final class WorkspaceRequests {
    private(set) var destination: String?
    private(set) var generation = 0

    func request(_ name: String, notify: () -> Void) {
        generation += 1
        destination = name
        notify()
    }

    func take() -> String? {
        defer { destination = nil }
        return destination
    }

    @MainActor
    func openFile(_ url: URL, files: AudioTranscriptionManager, notify: () -> Void) {
        // The destination view may not yet exist, including during sheet dismissal.
        files.addToQueue(urls: [url])
        request(ViewType.transcribeAudio.rawValue, notify: notify)
    }
}

extension EnvironmentValues {
    @Entry var workspaceNavigation: Binding<WorkspaceNavigation>?
}

struct DevWorkspace<Detail: View>: View {
    let destination: (ViewType) -> Detail
    @State private var navigation = WorkspaceNavigation()
    @FocusState private var focusedTab: WorkspaceTab?
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @State private var showingUpgrade = DevUpgrade.shouldPresent(in: .standard)
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @State private var updateSelection: ModelUpdateSelection?
    @State private var allowLaunchOffer = !DevUpgrade.shouldPresent(in: .standard)
    @State private var scanningUpdates = true
    #if LOCAL_BUILD
    @State private var previewingUpdates = false
    @State private var testingParakeet = false
    @EnvironmentObject private var recordingKeys: RecordingShortcutManager
    #endif
    @EnvironmentObject private var ai: AIService
    #if !LOCAL_BUILD
    @EnvironmentObject private var updater: UpdaterViewModel
    #endif

    private func detailTitle(_ detail: ViewType) -> String {
        switch detail {
        case .models: "Transcript formatting"
        case .enhancement: "Writing tools"
        case .settings, .audioInput: "Recording and microphone"
        case .transcribeAudio: "Transcribe a file"
        case .license: "About \(AppContainer.displayName)"
        default: detail.rawValue
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let detail = navigation.detail {
                HStack(spacing: 12) {
                    Button {
                        navigation.back()
                    } label: {
                        Label(navigation.previousDetail.map(detailTitle) ?? navigation.page.rawValue, systemImage: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()
                    .keyboardShortcut("[", modifiers: .command)
                    .foregroundStyle(Color.siloquySecondaryInk)
                    Text("/").foregroundStyle(.tertiary)
                    Text(detailTitle(detail)).fontWeight(.semibold)
                    Spacer()
                }
                .padding(.horizontal, 36)
                .frame(height: 40)
                destination(detail)
                    .environment(\.workspaceNavigation, $navigation)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if navigation.page == .statistics {
                destination(.metrics)
            } else if navigation.page == .settings {
                DevSettings { navigation.show($0) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        switch navigation.page {
                        case .home:
                            DevHome(openLanguages: { navigation.navigate(to: .languages) },
                                    updates: offers, reviewUpdates: reviewUpdates) { navigation.show($0) }
                        case .languages: DevLanguages { navigation.show(.enhancement) }
                        case .settings, .statistics: EmptyView()
                        }
                    }
                    .frame(maxWidth: 940, alignment: .leading)
                    .padding(.horizontal, 50)
                    .padding(.vertical, 32)
                    .frame(maxWidth: .infinity)
                }
                .id(navigation.page)
            }
        }
        .frame(minWidth: 900, minHeight: 640)
        .background(Color.siloquyPaper.ignoresSafeArea())
        .tint(Color.siloquyAccent)
        .sheet(isPresented: $showingUpgrade, onDismiss: {
            DevUpgrade.acknowledge(in: .standard)
        }) {
            DevUpgradeView(gemma: ai.gemmaService) { destination in
                showingUpgrade = false
                if let destination { navigation.open(destination) }
            }
        }
        .sheet(item: $updateSelection) { selection in
            InstalledModelUpdates(selection: selection, gemma: ai.gemmaService, fluid: fluid) { model in
                switch model {
                case .gemma: navigation.show(.enhancement)
                case .parakeet: navigation.navigate(to: .languages)
                }
            }
        }
        #if LOCAL_BUILD
        .sheet(isPresented: $previewingUpdates) {
            ModelUpdatePreview { previewingUpdates = false }
        }
        .sheet(isPresented: $testingParakeet, onDismiss: {
            recordingKeys.setOnboardingActive(false)
        }) {
            ParakeetTrialView { testingParakeet = false }
        }
        #endif
        .onAppear { handleRequest() }
        .task {
            await ModelUpdateNotice.check(gemma: ai.gemmaService, fluid: fluid)
            guard !Task.isCancelled else { return }
            scanningUpdates = false
            presentLaunchOffer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard allowLaunchOffer, let window = note.object as? NSWindow,
                  window === WindowManager.shared.currentMainWindow() else { return }
            presentLaunchOffer()
        }
        .onReceive(NotificationCenter.default.publisher(for: .navigateToDestination)) { notification in
            handleRequest(notification.userInfo?["destination"] as? String)
        }
        .task { await languages.refreshInstalledAppleLocales() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            SetupProgress.Readiness.current().clearResolvedDeferrals(in: .standard)
            if navigation.detail == .license {
                fluid.refreshRevisionEntries()
            }
            Task { await languages.refreshInstalledAppleLocales() }
            presentLaunchOffer()
        }
    }

    private var offers: [ModelUpdate] {
        scanningUpdates ? [] : ModelUpdate.pending(gemma: ai.gemmaService, fluid: fluid,
                                                    speechInUse: ModelUpdate.parakeetInUse(languages))
    }

    private func handleRequest(_ fallback: String? = nil) {
        guard let name = WindowManager.shared.workspaceRequests.take() ?? fallback else { return }
        navigation.open(name)
        if !navigation.isHome {
            allowLaunchOffer = false
            updateSelection = nil
        }
    }

    private func reviewUpdates() {
        allowLaunchOffer = false
        updateSelection = ModelUpdateSelection(models: offers)
    }

    private func presentLaunchOffer() {
        // A large model may take a few seconds to verify. Don't reopen a
        // closed window or activate Siloquy over the user's current app.
        guard allowLaunchOffer, !scanningUpdates, !showingUpgrade,
              WindowManager.shared.workspaceRequests.destination == nil,
              NSApp.isActive, let window = WindowManager.shared.currentMainWindow(),
              window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        #if LOCAL_BUILD
        guard !previewingUpdates, !testingParakeet else { return }
        #endif
        let available = offers
        // Never steal focus from a dictation, a file-open request or a repair.
        // If launch is busy, the Home link stays available.
        guard ModelUpdateNotice.shouldPresent(available, in: .standard,
            idle: ai.gemmaService.isIdle(), onHome: navigation.isHome,
            presentingSheet: updateSelection != nil) else { return }
        reviewUpdates()
    }

    private var header: some View {
        HStack {
            SetupWordmark()
            Spacer()
            Menu {
                Button("What’s changed…") {
                    allowLaunchOffer = false
                    showingUpgrade = true
                }
                Button("Model updates…") {
                    guard !scanningUpdates else { return }
                    let request = WindowManager.shared.workspaceRequests.generation
                    let origin = navigation
                    allowLaunchOffer = false
                    scanningUpdates = true
                    Task {
                        await ModelUpdateNotice.check(gemma: ai.gemmaService, fluid: fluid)
                        scanningUpdates = false
                        #if LOCAL_BUILD
                        guard !previewingUpdates, !testingParakeet else { return }
                        #endif
                        guard !Task.isCancelled, navigation == origin,
                              request == WindowManager.shared.workspaceRequests.generation,
                              !showingUpgrade, updateSelection == nil, NSApp.isActive,
                              WindowManager.shared.currentMainWindow()?.isKeyWindow == true else { return }
                        updateSelection = ModelUpdateSelection(models: ModelUpdate.manualResults(
                            gemma: ai.gemmaService, fluid: fluid))
                    }
                }
                .disabled(scanningUpdates)
                #if LOCAL_BUILD
                Button("Test Parakeet…") {
                    guard engine.recordingState == .idle else { return }
                    recordingKeys.setOnboardingActive(true)
                    testingParakeet = true
                }
                .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
                Button("Preview model updates…") { previewingUpdates = true }
                Button("Replay setup…") {
                    NotificationCenter.default.post(name: .replaySetup, object: nil)
                }
                .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
                #endif
                Divider()
                Button("About \(AppContainer.displayName)") { navigation.open(ViewType.license.rawValue) }
                #if LOCAL_BUILD
                Link("Latest public release", destination: DevAbout.releases)
                #else
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                #endif
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 17))
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .focusEffectDisabled()
            .accessibilityLabel("More")
            .help("What’s changed, about and updates")
        }
        .overlay {
            HStack(spacing: 24) {
                ForEach(WorkspaceTab.allCases, id: \.self) { item in
                    WorkspaceTabButton(item: item, navigation: $navigation) { selected in
                        Text(item.rawValue)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected || focusedTab == item ? Color.siloquyInk : Color.siloquySecondaryInk)
                            .padding(.horizontal, 4)
                            .frame(height: 60)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if selected {
                                    Capsule().fill(Color.siloquyAccent).frame(height: 3)
                                }
                            }
                    }
                    .focused($focusedTab, equals: item)
                }
            }
        }
        .padding(.horizontal, 36)
        .frame(height: 60)
        .padding(.top, 16)
    }

}

struct WorkspaceTabButton<Label: View>: View {
    let item: WorkspaceTab
    @Binding var navigation: WorkspaceNavigation
    @ViewBuilder let label: (Bool) -> Label

    var body: some View {
        let selected = navigation.page == item
        Button {
            navigation.navigate(to: item)
        } label: {
            label(selected)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WorkspaceTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 44, weight: .semibold, design: .serif))
            .tracking(-1.1)
            .foregroundStyle(Color.siloquyInk)
    }
}

struct WorkspaceLink: View {
    let title: String
    let icon: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 15) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.siloquyAccent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.siloquyInk)
                    Text(subtitle).foregroundStyle(Color.siloquySecondaryInk).lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 5)
            .frame(minHeight: 46, maxHeight: 70)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct DevSettings: View {
    var show: (ViewType) -> Void
    @ObservedObject private var microphone = AudioDeviceManager.shared

    var body: some View {
        // Let the rows share the available height. Keep a scrollable fallback
        // when larger text or a long input name needs more room.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: 940, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 50)
        .frame(maxWidth: .infinity)
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspaceTitle("Settings")
            links
                .focusEffectDisabled()
        }
        .padding(.vertical, 16)
    }

    private var links: some View {
        VStack(spacing: 0) {
            WorkspaceLink(title: "Recording and microphone", icon: "mic",
                          subtitle: "\(microphone.microphoneSummary) · Sound and clipboard") { show(.settings) }
            Divider()
            WorkspaceLink(title: "Keyboard shortcuts", icon: "keyboard",
                          subtitle: "Dictation, writing tools, languages and history") { show(.shortcuts) }
            Divider()
            WorkspaceLink(title: "Writing tools", icon: "sparkles",
                          subtitle: "Offline refinement, translation and English spelling") { show(.enhancement) }
            Divider()
            WorkspaceLink(title: "Transcript formatting", icon: "textformat",
                          subtitle: "Paragraphs, punctuation and spacing") { show(.models) }
            Divider()
            WorkspaceLink(title: "Dictionary", icon: "character.book.closed",
                          subtitle: "Names, vocabulary and replacements") { show(.dictionary) }
            Divider()
            WorkspaceLink(title: "History and privacy", icon: "lock",
                          subtitle: DevRetentionPolicy.current.summary) { show(.retention) }
            Divider()
            WorkspaceLink(title: "Permissions", icon: "hand.raised",
                          subtitle: "Microphone access, shortcuts and automatic paste") { show(.permissions) }
            Divider()
            WorkspaceLink(title: "Backup and diagnostics", icon: "externaldrive",
                          subtitle: "Import or export preferences, copy system information and save logs") { show(.maintenance) }
            Divider()
            WorkspaceLink(title: "About \(AppContainer.displayName)", icon: "info.circle",
                          subtitle: "App version, model revisions, credits and licence") { show(.license) }
        }
    }
}
#endif
