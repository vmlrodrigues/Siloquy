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
struct WorkspaceNavigation {
    var page: WorkspaceTab = .home
    private var path: [ViewType] = []
    var detail: ViewType? { path.last }
    var previousDetail: ViewType? { path.dropLast().last }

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

extension EnvironmentValues {
    @Entry var workspaceNavigation: Binding<WorkspaceNavigation>?
}

struct DevWorkspace<Detail: View>: View {
    let destination: (ViewType) -> Detail
    @State private var navigation = WorkspaceNavigation()
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @State private var showingUpgrade = DevUpgrade.shouldPresent(in: .standard)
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
                        case .home: DevHome(openLanguages: { navigation.navigate(to: .languages) }) { navigation.show($0) }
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
        .onReceive(NotificationCenter.default.publisher(for: .navigateToDestination)) { notification in
            if let name = notification.userInfo?["destination"] as? String {
                navigation.open(name)
            }
        }
        .task { await languages.refreshInstalledAppleLocales() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            SetupProgress.Readiness.current().clearResolvedDeferrals(in: .standard)
            Task { await languages.refreshInstalledAppleLocales() }
        }
    }

    private var header: some View {
        HStack {
            SetupWordmark()
            Spacer()
            Menu {
                Button("What’s changed…") { showingUpgrade = true }
                #if LOCAL_BUILD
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
            .accessibilityLabel("More")
            .help("What’s changed, about and updates")
        }
        .overlay {
            HStack(spacing: 24) {
                ForEach(WorkspaceTab.allCases, id: \.self) { item in
                    Button {
                        navigation.navigate(to: item)
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(navigation.page == item ? Color.siloquyInk : Color.siloquySecondaryInk)
                            .padding(.horizontal, 4)
                            .frame(height: 60)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if navigation.page == item {
                                    Capsule().fill(Color.siloquyAccent).frame(height: 3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(navigation.page == item ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 36)
        .frame(height: 60)
        .padding(.top, 16)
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
                          subtitle: "Version, updates, credits and licence") { show(.license) }
        }
    }
}
#endif
