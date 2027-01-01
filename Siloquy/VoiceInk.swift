import SwiftUI
import SwiftData
import Sparkle
import AppKit
import OSLog
import AppIntents
import FluidAudio

/// Handle maintenance before SwiftUI initialises the app, opens the store,
/// checks for updates or tries to close another instance.
@main
enum SiloquyLaunch {
    @MainActor
    static func main() {
        if let result = LoginRemoval.run(arguments: Array(CommandLine.arguments.dropFirst())) {
            exit(result)
        }
        #if LOCAL_BUILD
        // Xcode needs just the AppKit loop for the isolated test host.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
            NSClassFromString("XCTestCase") != nil {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.run()
            return
        }
        #if SILOQUY_REDESIGN
        if CommandLine.arguments.contains("--test-parakeet") {
            ParakeetTrialApp.main()
            return
        }
        if CommandLine.arguments.contains("--preview-model-updates") {
            ModelUpdatePreviewApp.main()
            return
        }
        #endif
        #endif
        VoiceInkApp.main()
    }
}

struct VoiceInkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    let container: ModelContainer
    let containerInitializationFailed: Bool

    @StateObject private var engine: VoiceInkEngine
    @StateObject private var whisperModelManager: WhisperModelManager
    @StateObject private var fluidAudioModelManager: FluidAudioModelManager
    @StateObject private var transcriptionModelManager: TranscriptionModelManager
    @StateObject private var recorderUIManager: RecorderUIManager
    @StateObject private var recordingShortcutManager: RecordingShortcutManager
    @StateObject private var updaterViewModel: UpdaterViewModel
    @StateObject private var menuBarManager: MenuBarManager
    @StateObject private var aiService: AIService
    @StateObject private var enhancementService: AIEnhancementService
    @AppStorage(SetupProgress.completionKey) private var didFinishSetup = false
    @AppStorage(SetupProgress.stepKey) private var setupStep: String?
    #if SILOQUY_REDESIGN
    @StateObject private var setupLaunch: SetupProgress.Launch
    private var hasCompletedOnboarding: Bool { !setupLaunch.checking && didFinishSetup && setupStep == nil }
    #else
    private var hasCompletedOnboarding: Bool { didFinishSetup && setupStep == nil }
    #endif
    @AppStorage("enableAnnouncements") private var enableAnnouncements = false
    @State private var showMenuBarIcon = true

    #if !SILOQUY_REDESIGN
    // Audio cleanup manager for automatic deletion of old audio files
    private let audioCleanupManager = AudioCleanupManager.shared

    // Transcription auto-cleanup service for zero data retention
    private let transcriptionAutoCleanupService = TranscriptionAutoCleanupService.shared
    #endif

    // Model prewarm service for optimizing model on wake from sleep
    @StateObject private var prewarmService: ModelPrewarmService

    init() {
        // Single-instance enforcement: terminate any existing instance before continuing.
        // Prevents duplicate paste when a startup instance and a fresh local build both run.
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            where app != NSRunningApplication.current {
            app.terminate()
        }

        // Disable HTTP response caching — prevents API responses from being stored in Cache.db
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)

        AppDefaults.registerDefaults()
        #if SILOQUY_REDESIGN
        ModelUpdateNotice.registerInstall(in: .standard, returning: DevUpgrade.isReturning())
        DevUpgrade.begin(in: .standard, domain: bundleID)
        SetupProgress.registerDevDefaults(in: .standard)
        #endif

        let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "Initialization")
        // Keep existing model order stable; append new models after synced entities.
        let schema = Schema([
            Transcription.self,
            VocabularyWord.self,
            WordReplacement.self,
            SessionMetric.self,
            ArchivedDevice.self
        ])
        let resolvedContainer: ModelContainer

        #if SILOQUY_REDESIGN
        // The recorder and file imports write real audio even when SwiftData
        // uses a temporary store. Never run them against an empty fallback.
        while true {
            if let store = Self.createPersistentContainer(schema: schema, logger: logger) {
                resolvedContainer = store
                break
            }
            let alert = NSAlert()
            alert.messageText = "\(AppContainer.displayName) couldn’t open its data."
            alert.informativeText = "Recording and automatic deletion are paused to protect your history. Check that your Mac has enough free space and try again."
            alert.alertStyle = .critical
            alert.addButton(withTitle: "Retry")
            alert.addButton(withTitle: "Quit")
            NSApplication.shared.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { exit(EXIT_FAILURE) }
        }
        let initializationFailed = false
        #else
        var initializationFailed = false
        // Attempt 1: Try persistent storage
        if let persistentContainer = Self.createPersistentContainer(schema: schema, logger: logger) {
            resolvedContainer = persistentContainer
        }
        // Attempt 2: Try in-memory storage
        else if let memoryContainer = Self.createInMemoryContainer(schema: schema, logger: logger) {
            resolvedContainer = memoryContainer

            logger.warning("Using in-memory storage as fallback. Data will not persist between sessions.")

            // Show alert to user about storage issue
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Storage Warning"
                alert.informativeText = "Siloquy couldn't access its storage location. Your transcriptions will not be saved between sessions."
                alert.alertStyle = .warning
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
        // All attempts failed
        else {
            logger.critical("ModelContainer initialization failed")
            initializationFailed = true

            // Create minimal in-memory container to satisfy initialization
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            resolvedContainer = (try? ModelContainer(for: schema, configurations: [config])) ?? {
                preconditionFailure("Unable to create ModelContainer. SwiftData is unavailable.")
            }()
        }

        #endif
        container = resolvedContainer
        containerInitializationFailed = initializationFailed

        // Initialize services with proper sharing of instances
        let aiService = AIService()
        _aiService = StateObject(wrappedValue: aiService)

        let updaterViewModel = UpdaterViewModel()
        _updaterViewModel = StateObject(wrappedValue: updaterViewModel)

        let enhancementService = AIEnhancementService(aiService: aiService, modelContext: resolvedContainer.mainContext)
        _enhancementService = StateObject(wrappedValue: enhancementService)

        // 1. Create modelsDirectory URL
        let appSupportDirectory = AppContainer.supportDirectory
        let modelsDirectory = appSupportDirectory.appendingPathComponent("WhisperModels")

        // 2. Create model managers
        let whisperModelManager = WhisperModelManager(modelsDirectory: modelsDirectory)
        let fluidAudioModelManager = FluidAudioModelManager()
        let transcriptionModelManager = TranscriptionModelManager(
            whisperModelManager: whisperModelManager,
            fluidAudioModelManager: fluidAudioModelManager
        )

        // 3. Create UI manager
        let recorderUIManager = RecorderUIManager()

        // 4. Create engine
        let engine = VoiceInkEngine(
            modelContext: resolvedContainer.mainContext,
            whisperModelManager: whisperModelManager,
            transcriptionModelManager: transcriptionModelManager,
            enhancementService: enhancementService
        )

        // 5. Configure circular deps
        recorderUIManager.configure(engine: engine, recorder: engine.recorder)
        engine.recorderUIManager = recorderUIManager
        // 6. Initialize model state
        // Migration and refreshAllAvailableModels must run before loadCurrentTranscriptionModel so renamed keys are remapped and imported models are present when restoring the saved selection.
        StreamingKeysMigration.run()
        whisperModelManager.createModelsDirectoryIfNeeded()
        whisperModelManager.loadAvailableModels()
        transcriptionModelManager.refreshAllAvailableModels()
        transcriptionModelManager.loadCurrentTranscriptionModel()

        // Backfill language assignments after restoring installed/imported models and
        // the legacy selection, so an upgrade preserves the model already in use.
        DictationLanguageManager.shared.configure(engine: engine, modelManager: transcriptionModelManager)
        enhancementService.refreshPromptSlots()
        #if SILOQUY_REDESIGN
        DevUpgrade.migrateShortcuts(in: .standard, store: ShortcutStore.devSettings)
        #endif

        _whisperModelManager = StateObject(wrappedValue: whisperModelManager)
        _fluidAudioModelManager = StateObject(wrappedValue: fluidAudioModelManager)
        _transcriptionModelManager = StateObject(wrappedValue: transcriptionModelManager)
        _recorderUIManager = StateObject(wrappedValue: recorderUIManager)
        _engine = StateObject(wrappedValue: engine)

        // 7. Create other services that depend on engine
        let recordingShortcutManager = RecordingShortcutManager(engine: engine, recorderUIManager: recorderUIManager)
        #if SILOQUY_REDESIGN
        let languages = DictationLanguageManager.shared
        let launch = SetupProgress.Launch(in: .standard, readiness: .current(),
                                          inventory: languages.initialAppleInventory) {
            guard !languages.recorderBusy, !languages.isPreparingOffline,
                  !AudioTranscriptionManager.shared.isProcessingAudio else { return nil }
            return .current()
        } finished: {
            recordingShortcutManager.setOnboardingActive(!SetupProgress.isComplete)
        }
        _setupLaunch = StateObject(wrappedValue: launch)
        let idle: @MainActor () -> Bool = {
            SetupProgress.isComplete && !launch.checking && !languages.recorderBusy &&
                !languages.isPreparingOffline && !AudioTranscriptionManager.shared.isProcessingAudio
        }
        aiService.gemmaService.isIdle = idle
        fluidAudioModelManager.isIdle = idle
        recordingShortcutManager.setOnboardingActive(launch.checking || !SetupProgress.isComplete)
        #endif
        _recordingShortcutManager = StateObject(wrappedValue: recordingShortcutManager)

        let menuBarManager = MenuBarManager()
        _menuBarManager = StateObject(wrappedValue: menuBarManager)
        menuBarManager.configure(modelContainer: resolvedContainer, engine: engine)
        #if SILOQUY_REDESIGN
        recordingShortcutManager.menuBarManager = menuBarManager
        recorderUIManager.menuBarManager = menuBarManager
        #endif

        let prewarmService = ModelPrewarmService(
            transcriptionModelManager: transcriptionModelManager,
            whisperModelManager: whisperModelManager,
            modelContext: resolvedContainer.mainContext
        )
        _prewarmService = StateObject(wrappedValue: prewarmService)

        appDelegate.menuBarManager = menuBarManager

        // Ensure no lingering recording state from previous runs
        Task {
            await recorderUIManager.resetOnLaunch()
        }

        AppShortcuts.updateAppShortcutParameters()

        let migrationTask = SessionMetricMigrationService.shared.runIfNeeded(modelContainer: resolvedContainer)
        let mainContext = resolvedContainer.mainContext
        #if SILOQUY_REDESIGN
        // Observe new work immediately, but let migration count existing
        // entries before applying the first retention sweep.
        TranscriptionAutoCleanupService.shared.startMonitoring(modelContext: mainContext, after: migrationTask)
        #else
        Task {
            await migrationTask?.value
            TranscriptionAutoCleanupService.shared.startMonitoring(modelContext: mainContext)
        }
        #endif
    }

    // MARK: - Container Creation Helpers

    private static func createPersistentContainer(schema: Schema, logger: Logger) -> ModelContainer? {
        do {
            // Create app-specific Application Support directory URL
            let appSupportURL = AppContainer.supportDirectory

            // Create the directory if it doesn't exist
            try? FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)

            // Define storage locations
            let defaultStoreURL = appSupportURL.appendingPathComponent("default.store")
            let dictionaryStoreURL = appSupportURL.appendingPathComponent("dictionary.store")
            let statsStoreURL = appSupportURL.appendingPathComponent("stats.store")

            // Transcript configuration
            let transcriptSchema = Schema([Transcription.self])
            let transcriptConfig = ModelConfiguration(
                "default",
                schema: transcriptSchema,
                url: defaultStoreURL,
                cloudKitDatabase: .none
            )

            // Dictionary configuration
            let dictionarySchema = Schema([VocabularyWord.self, WordReplacement.self])
            #if LOCAL_BUILD
            let dictionaryCloudKit: ModelConfiguration.CloudKitDatabase = .none
            #else
            let dictionaryCloudKit: ModelConfiguration.CloudKitDatabase = .private("iCloud.com.victorrodrigues.siloquy")
            #endif
            let dictionaryConfig = ModelConfiguration(
                "dictionary",
                schema: dictionarySchema,
                url: dictionaryStoreURL,
                cloudKitDatabase: dictionaryCloudKit
            )

            // Recorder session metrics configuration
            let statsSchema = Schema([SessionMetric.self, ArchivedDevice.self])
            // Stats sync targets each build's CloudKit environment: the test build uses an
            // isolated .dev container (Development); the release build syncs to the real
            // container (Developer-ID signing → Production). Dev builds stay local so they
            // never touch a real container.
            #if CLOUDKIT_TEST
            let statsCloudKit: ModelConfiguration.CloudKitDatabase = .private("iCloud.com.victorrodrigues.siloquy.dev")
            #elseif LOCAL_BUILD
            let statsCloudKit: ModelConfiguration.CloudKitDatabase = .none
            #else
            let statsCloudKit: ModelConfiguration.CloudKitDatabase = .private("iCloud.com.victorrodrigues.siloquy")
            #endif
            let statsConfig = ModelConfiguration(
                "stats",
                schema: statsSchema,
                url: statsStoreURL,
                cloudKitDatabase: statsCloudKit
            )

            // Initialize container
            let container = try ModelContainer(
                for: schema,
                configurations: transcriptConfig, dictionaryConfig, statsConfig
            )

            // Stamp any pre-attribution session metrics with this Mac's identity *before*
            // CloudKit could export them — otherwise another Mac would import them as its
            // own. Synchronous here, so it completes before the first mirror export.
            SessionMetricDeviceBackfill.runIfNeeded(container: container)

            return container
        } catch {
            logger.error("❌ Failed to create persistent ModelContainer: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func createInMemoryContainer(schema: Schema, logger: Logger) -> ModelContainer? {
        do {
            // Transcript configuration
            let transcriptSchema = Schema([Transcription.self])
            let transcriptConfig = ModelConfiguration(
                "default",
                schema: transcriptSchema,
                isStoredInMemoryOnly: true
            )

            // Dictionary configuration
            let dictionarySchema = Schema([VocabularyWord.self, WordReplacement.self])
            let dictionaryConfig = ModelConfiguration(
                "dictionary",
                schema: dictionarySchema,
                isStoredInMemoryOnly: true
            )

            let statsSchema = Schema([SessionMetric.self, ArchivedDevice.self])
            let statsConfig = ModelConfiguration(
                "stats",
                schema: statsSchema,
                isStoredInMemoryOnly: true
            )

            return try ModelContainer(for: schema, configurations: transcriptConfig, dictionaryConfig, statsConfig)
        } catch {
            logger.error("❌ Failed to create in-memory ModelContainer: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private var mainWindow: some View {
        Group {
            if hasCompletedOnboarding {
                ContentView()
                    .environmentObject(engine)
                    .environmentObject(whisperModelManager)
                    .environmentObject(fluidAudioModelManager)
                    .environmentObject(transcriptionModelManager)
                    .environmentObject(recorderUIManager)
                    .environmentObject(recordingShortcutManager)
                    .environmentObject(updaterViewModel)
                    .environmentObject(menuBarManager)
                    .environmentObject(aiService)
                    .environmentObject(enhancementService)
                    .modelContainer(container)
                    .onAppear {
                        recordingShortcutManager.setOnboardingActive(false)
                        // Check if container initialization failed
                        if containerInitializationFailed {
                            let alert = NSAlert()
                            alert.messageText = "Critical Storage Error"
                            alert.informativeText = "Siloquy cannot initialize its storage system. The app cannot continue.\n\nPlease try reinstalling the app or contact support if the issue persists."
                            alert.alertStyle = .critical
                            alert.addButton(withTitle: "Quit")
                            alert.runModal()

                            NSApplication.shared.terminate(nil)
                            return
                        }

                        #if !SILOQUY_REDESIGN
                        if enableAnnouncements {
                            AnnouncementsService.shared.start()
                        }
                        // Start the automatic audio cleanup process only if transcript cleanup is not enabled
                        if !UserDefaults.standard.bool(forKey: "IsTranscriptionCleanupEnabled") {
                            audioCleanupManager.startAutomaticCleanup(modelContext: container.mainContext)
                        }
                        // Process any pending open-file request now that the main ContentView is ready.
                        if let pendingURL = appDelegate.pendingOpenFileURL {
                            NotificationCenter.default.post(name: .navigateToDestination, object: nil, userInfo: ["destination": "Transcribe Audio"])
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                NotificationCenter.default.post(name: .openFileForTranscription, object: nil, userInfo: ["url": pendingURL])
                            }
                            appDelegate.pendingOpenFileURL = nil
                        }
                        #endif
                    }
                    .background(WindowAccessor(setup: false))
                    .onReceive(NotificationCenter.default.publisher(for: .replaySetup)) { notification in
                        #if SILOQUY_REDESIGN
                        guard !AudioTranscriptionManager.shared.isProcessingAudio,
                              !DictationLanguageManager.shared.isPreparingOffline else {
                            NotificationManager.shared.showNotification(
                                title: "Finish the current audio or language task before replaying setup.", type: .warning
                            )
                            return
                        }
                        #endif
                        guard engine.recordingState == .idle else {
                            NotificationManager.shared.showNotification(title: "Finish dictating before replaying setup", type: .warning)
                            return
                        }
                        let destination = notification.object as? SetupProgress ?? .welcome
                        recordingShortcutManager.setOnboardingActive(true)
                        setupStep = destination.rawValue
                    }
                    .onDisappear {
                        AnnouncementsService.shared.stop()
                        whisperModelManager.unloadModel()

                        #if !SILOQUY_REDESIGN
                        audioCleanupManager.stopAutomaticCleanup()
                        #endif
                    }
            } else {
                OnboardingView {
                    didFinishSetup = true
                    setupStep = nil
                }
                    .environmentObject(recordingShortcutManager)
                    .environmentObject(engine)
                    .environmentObject(whisperModelManager)
                    .environmentObject(fluidAudioModelManager)
                    .environmentObject(transcriptionModelManager)
                    .environmentObject(recorderUIManager)
                    .environmentObject(menuBarManager)
                    .environmentObject(aiService)
                    .environmentObject(enhancementService)
                    .onAppear { recordingShortcutManager.setOnboardingActive(true) }
                    .frame(minWidth: 900, minHeight: 620)
                    .background(WindowAccessor(setup: true))
            }
        }
    }

    var body: some Scene {
        // SwiftUI derives the saved frame key from the scene ID. An implicit
        // ID includes private view type names that can change between launches.
        WindowGroup(id: WindowManager.mainSceneID) {
            #if SILOQUY_REDESIGN
            if setupLaunch.checking {
                // Resolve the launch route before presenting Home, the upgrade
                // sheet or Practice. The inventory query already runs at startup.
                ProgressView("Checking dictation language…")
                    .frame(minWidth: 900, minHeight: 640)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.siloquyPaper.ignoresSafeArea())
                    .background(WindowAccessor(setup: !SetupProgress.isComplete))
            } else {
                mainWindow
            }
            #else
            mainWindow
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        #if SILOQUY_REDESIGN
        .defaultSize(width: 1000, height: 850)
        #else
        .defaultSize(width: 950, height: 730)
        #endif
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) { }

            #if SILOQUY_REDESIGN
            CommandGroup(replacing: .help) {
                Button("Siloquy Help") { SiloquyGuide.use.open() }
                    .keyboardShortcut("?", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    menuBarManager.openMainWindowAndNavigate(to: "Settings")
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!hasCompletedOnboarding)
            }
            #endif

            CommandGroup(after: .appInfo) {
                #if !LOCAL_BUILD
                CheckForUpdatesView(updaterViewModel: updaterViewModel)
                #else
                Button("Replay Setup…") {
                    NotificationCenter.default.post(name: .replaySetup, object: nil)
                }
                .disabled(!hasCompletedOnboarding || engine.recordingState != .idle)
                #endif
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            if !hasCompletedOnboarding {
                #if SILOQUY_REDESIGN
                if setupLaunch.checking {
                    Button("Checking dictation language…") {
                        if WindowManager.shared.showMainWindow() == nil { WindowManager.shared.showSetup() }
                    }
                } else {
                    Button("Continue Setup…") { WindowManager.shared.showSetup() }
                }
                #else
                Button("Continue Setup…") {
                    WindowManager.shared.showSetup()
                }
                #endif
                Divider()
                Button("Quit Siloquy") { NSApp.terminate(nil) }
            } else {
                MenuBarView()
                    .environmentObject(engine)
                    .environmentObject(whisperModelManager)
                    .environmentObject(fluidAudioModelManager)
                    .environmentObject(transcriptionModelManager)
                    .environmentObject(recorderUIManager)
                    .environmentObject(recordingShortcutManager)
                    .environmentObject(menuBarManager)
                    .environmentObject(updaterViewModel)
                    .environmentObject(aiService)
                    .environmentObject(enhancementService)
            }
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.menu)

        #if DEBUG
        WindowGroup("Debug") {
            Button("Toggle Menu Bar Only") {
                menuBarManager.isMenuBarOnly.toggle()
            }
        }
        #endif
    }
}

class UpdaterViewModel: ObservableObject {
    #if !LOCAL_BUILD
    private let updaterController: SPUStandardUpdaterController
    #endif

    @Published var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = false

    init() {
        #if !LOCAL_BUILD
        updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

        automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates

        updaterController.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)

        updaterController.updater.publisher(for: \.automaticallyChecksForUpdates)
            .assign(to: &$automaticallyChecksForUpdates)
        #endif
    }

    func setAutomaticallyChecksForUpdates(_ value: Bool) {
        #if !LOCAL_BUILD
        updaterController.updater.automaticallyChecksForUpdates = value
        #endif
    }

    func checkForUpdates() {
        // This is for manual checks - will show UI
        #if !LOCAL_BUILD
        updaterController.checkForUpdates(nil)
        #endif
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject var updaterViewModel: UpdaterViewModel

    var body: some View {
        Button("Check for Updates…", action: updaterViewModel.checkForUpdates)
            .disabled(!updaterViewModel.canCheckForUpdates)
    }
}

/// SwiftUI can reuse the same backing NSView when setup yields to the
/// workspace. Apply the new role on updates as well as initial attachment.
private struct WindowAccessor: NSViewRepresentable {
    let setup: Bool

    final class Host: NSView {
        var setup = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyRole()
        }

        func applyRole() {
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      setup != SetupProgress.isComplete else { return }
                WindowManager.shared.configure(window, forSetup: setup)
            }
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.setup = setup
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        view.setup = setup
        view.applyRole()
    }
}
