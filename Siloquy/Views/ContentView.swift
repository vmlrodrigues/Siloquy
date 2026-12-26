import SwiftUI
import SwiftData
import OSLog

// ViewType enum with all cases
enum ViewType: String, CaseIterable, Identifiable {
    case metrics = "Dashboard"
    case transcribeAudio = "Transcribe Audio"
    case history = "History"
    case models = "Dictation Models"
    case enhancement = "AI Enhancement"
    case permissions = "Permissions"
    case audioInput = "Audio Input"
    case dictionary = "Dictionary"
    case settings = "Settings"
    case license = "About Siloquy"
    #if SILOQUY_REDESIGN
    case shortcuts = "Keyboard shortcuts"
    case retention = "History and privacy"
    case maintenance = "Backup and diagnostics"
    #endif

    var id: String { rawValue }

    // Existing menu items, import handlers and file-open events use these names.
    init?(destination: String) {
        switch destination {
        case "AI Models": self = .models
        case "VoiceInk Pro", "Siloquy Pro": self = .license
        case "Enhancement": self = .enhancement
        default: self.init(rawValue: destination)
        }
    }

    var icon: String {
        switch self {
        case .metrics: return "gauge.medium"
        case .transcribeAudio: return "waveform.circle.fill"
        case .history: return "doc.text.fill"
        case .models: return "brain.head.profile"
        case .enhancement: return "wand.and.stars"
        case .permissions: return "shield.fill"
        case .audioInput: return "mic.fill"
        case .dictionary: return "character.book.closed.fill"
        case .settings: return "gearshape.fill"
        case .license: return "info.circle.fill"
        #if SILOQUY_REDESIGN
        case .shortcuts: return "keyboard"
        case .retention: return "lock"
        case .maintenance: return "externaldrive"
        #endif
        }
    }
}

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let visualEffectView = NSVisualEffectView()
        visualEffectView.material = material
        visualEffectView.blendingMode = blendingMode
        visualEffectView.state = .active
        return visualEffectView
    }

    func updateNSView(_ visualEffectView: NSVisualEffectView, context: Context) {
        visualEffectView.material = material
        visualEffectView.blendingMode = blendingMode
    }
}

struct ContentView: View {
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "ContentView")
    @EnvironmentObject private var whisperModelManager: WhisperModelManager
    #if !SILOQUY_REDESIGN
    @State private var selectedView: ViewType? = .metrics
    #endif

    var body: some View {
        #if SILOQUY_REDESIGN
        DevWorkspace { detailView(for: $0) }
        #else
        workspace
            .onReceive(NotificationCenter.default.publisher(for: .navigateToDestination)) { notification in
                guard let name = notification.userInfo?["destination"] as? String,
                      let destination = ViewType(destination: name) else { return }
                logger.notice("navigateToDestination received: \(name, privacy: .public)")
                selectedView = destination
            }
        #endif
    }

    #if !SILOQUY_REDESIGN
    private var workspace: some View {
        NavigationSplitView {
            List(selection: $selectedView) {
                Section {
                    // App Header
                    HStack(spacing: 6) {
                        if let appIcon = NSApp.applicationIconImage ?? NSImage(named: "AppIcon") {
                            Image(nsImage: appIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 28, height: 28)
                                .cornerRadius(8)
                        }

                        Text("Siloquy")
                            .font(.system(size: 14, weight: .semibold))

                        Spacer()
                    }
                    .padding(.vertical, 4)
                }

                ForEach(ViewType.allCases) { viewType in
                    Section {
                        NavigationLink(value: viewType) {
                            SidebarItemView(viewType: viewType)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Siloquy")
            .navigationSplitViewColumnWidth(210)
        } detail: {
            if let selectedView = selectedView {
                detailView(for: selectedView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(selectedView.rawValue)
            } else {
                Text("Select a view")
                    .foregroundColor(.secondary)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(width: 950)
        .frame(minHeight: 730)
        .onAppear {
            logger.notice("ContentView appeared")
        }
        .onDisappear {
            logger.notice("ContentView disappeared")
        }
    }
    #endif

    @ViewBuilder
    private func detailView(for viewType: ViewType) -> some View {
        switch viewType {
        case .metrics:
            MetricsView()
        case .models:
            #if SILOQUY_REDESIGN
            ModelSettingsView(whisperPrompt: whisperModelManager.whisperPrompt)
            #else
            ModelManagementView()
            #endif
        case .enhancement:
            EnhancementSettingsView()
        case .transcribeAudio:
            AudioTranscribeView()
        case .history:
            InlineHistoryView()
        case .dictionary:
            DictionarySettingsView(whisperPrompt: whisperModelManager.whisperPrompt)
        #if SILOQUY_REDESIGN
        case .settings, .audioInput:
            DevRecordingSettings()
        case .shortcuts:
            DevKeyboardShortcuts()
        case .retention:
            DevRetentionSettings()
        case .maintenance:
            DevMaintenanceSettings()
        #else
        case .settings:
            SettingsView()
        case .audioInput:
            AudioInputSettingsView()
        #endif
        case .license:
            #if SILOQUY_REDESIGN
            DevAbout()
            #else
            LicenseManagementView()
            #endif
        case .permissions:
            PermissionsView()
        }
    }
}

private struct SidebarItemView: View {
    let viewType: ViewType

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: viewType.icon)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 24, height: 24)

            Text(viewType.rawValue)
                .font(.system(size: 14, weight: .medium))

            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
    }
}
