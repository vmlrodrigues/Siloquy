import SwiftUI
import AVFoundation
import Combine

extension Notification.Name {
    static let replaySetup = Notification.Name("SiloquyReplaySetup")
}

enum SetupProgress: String, CaseIterable {
    case welcome = "Welcome", access = "Access", language = "Language", practice = "Practice"

    var title: String {
        switch self {
        case .access: "Permissions"
        case .practice: "Try it"
        default: rawValue
        }
    }
    static let stepKey = "setupStep"

    #if LOCAL_BUILD
    static let completionKey = "devSetupComplete"
    #else
    static let completionKey = "hasCompletedOnboarding"
    #endif
    static var isComplete: Bool { isComplete(in: .standard) }

    static func isComplete(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: completionKey) && defaults.string(forKey: stepKey) == nil
    }

    // Old numeric permission indices correspond to screens which no longer exist.
    // Resume at the two live checks and never infer grants from a saved step.
    static func initialStep(defaults: UserDefaults) -> Self {
        if let saved = defaults.string(forKey: stepKey), let step = Self(rawValue: saved) {
            return step
        }
        return defaults.bool(forKey: "onboardingStarted") && !defaults.bool(forKey: "hasCompletedOnboarding")
            ? .access : .welcome
    }

    static func registerDevDefaults(in defaults: UserDefaults) {
        #if SILOQUY_REDESIGN
        // A pre-reset profile with enhancement enabled started enhanced. Avoid
        // masking a missing legacy reset flag with the new-install Raw default.
        let reset = !defaults.bool(forKey: "isAIEnhancementEnabled")
        let preview = !DevUpgrade.isLegacyProfile(defaults)
        #else
        let reset = true
        let preview = true
        #endif
        // Registration only supplies missing values, so preferences survive replay.
        defaults.register(defaults: [
            "selectedAIProvider": AIProvider.gemmaLocal.rawValue,
            "resetEnhancementPerDictation": reset,
            "showLiveTextPreview": preview,
            "enableAnnouncements": false
        ])
        // On a clean Mac, macOS can advertise Apple Speech before its English
        // asset exists. Don't let that displace the English recommendation.
        guard !defaults.bool(forKey: "hasCompletedOnboarding"),
              !defaults.bool(forKey: completionKey),
              defaults.string(forKey: "CurrentTranscriptionModel") == nil,
              defaults.object(forKey: "dictationLanguagesEnabled") == nil,
              let recommended = DictationLanguage.english.preferredModelNames.first else { return }
        defaults.register(defaults: ["dictationLanguageModels": [DictationLanguage.english.id: recommended]])
    }

    #if SILOQUY_REDESIGN
    // A previous release could mark setup complete without ever showing the
    // permissions page. Keep its completion flag intact for migration and rollback.
    struct Readiness {
        let microphone: AVAuthorizationStatus
        let accessibility: Bool
        let languageReady: Bool?
        var languageID: String = DictationLanguage.english.id
        var pane: DictationAccess.Pane = .current
        private static let deferredKey = "setup.deferred"
        private static let pendingKey = "setup.checkingOverride"

        @MainActor static func current(access: DictationAccess = .read()) -> Self {
            let languages = DictationLanguageManager.shared
            let language = languages.current
            // A pending macOS inventory check is not a missing download.
            let checking = languages.needsAppleCheck(for: language) && !languages.appleInventoryReady
            return Self(microphone: AVCaptureDevice.authorizationStatus(for: .audio),
                        accessibility: access.approved,
                        languageReady: checking ? nil : languages.isReady(language),
                        languageID: language.id, pane: access.pane)
        }

        private var missing: Set<String> {
            var items = Set<String>()
            if microphone != .authorized { items.insert("microphone") }
            if !accessibility { items.insert("accessibility") }
            if languageReady == false { items.insert(languageDeferral) }
            return items
        }

        private var languageDeferral: String { "language." + languageID }

        // A grant ends a previous opt-out. The optional 27.3 override
        // doesn't need another setup decision after onboarding is complete.
        @discardableResult
        func clearResolvedDeferrals(in defaults: UserDefaults) -> Set<String> {
            var deferred = Set(defaults.stringArray(forKey: Self.deferredKey) ?? [])
            let previous = deferred
            if microphone == .authorized { deferred.remove("microphone") }
            if accessibility {
                deferred.remove("accessibility")
                Self.clearPendingOverride(in: defaults)
            }
            // Migrate the original, unqualified deferral once. Skipping one
            // missing language must not hide a different missing Apple asset.
            if deferred.remove("language") != nil { deferred.insert(languageDeferral) }
            if languageReady == true { deferred.remove(languageDeferral) }
            if previous != deferred { defaults.set(Array(deferred), forKey: Self.deferredKey) }
            return deferred
        }

        func recordAccessChoice(in defaults: UserDefaults) {
            clearResolvedDeferrals(in: defaults)
            Self.clearPendingOverride(in: defaults)
            if !accessibility { Self.setManualCopy(true, in: defaults) }
        }

        // Choosing a language while macOS catches up is neither an opt-out
        // nor a grant. This flag only affects resuming an unfinished setup.
        func continuePendingOverride(in defaults: UserDefaults) -> Bool {
            guard pane == .protectionOverride, microphone == .authorized else { return false }
            Self.setManualCopy(false, in: defaults)
            defaults.set(!accessibility, forKey: Self.pendingKey)
            return true
        }

        static func checkingOverride(in defaults: UserDefaults) -> Bool {
            defaults.bool(forKey: pendingKey)
        }

        static func clearPendingOverride(in defaults: UserDefaults) {
            if checkingOverride(in: defaults) { defaults.removeObject(forKey: pendingKey) }
        }

        static func choseManualCopy(in defaults: UserDefaults) -> Bool {
            defaults.stringArray(forKey: deferredKey)?.contains("accessibility") == true
        }

        // A menu-bar decision must leave speech and microphone deferrals alone.
        static func setManualCopy(_ chosen: Bool, in defaults: UserDefaults) {
            var deferred = Set(defaults.stringArray(forKey: deferredKey) ?? [])
            guard deferred.contains("accessibility") != chosen else { return }
            if chosen { deferred.insert("accessibility") } else { deferred.remove("accessibility") }
            defaults.set(Array(deferred), forKey: deferredKey)
        }

        func requiresAccess(in defaults: UserDefaults, at step: SetupProgress, downloading: Bool = false) -> Bool {
            let deferred = clearResolvedDeferrals(in: defaults)
            guard !downloading, step == .language || step == .practice else { return false }
            return microphone != .authorized || (!accessibility && !deferred.contains("accessibility")
                && !(pane == .protectionOverride && Self.checkingOverride(in: defaults))
                && !canResumeWithManualCopy(in: defaults))
        }

        // The override is optional. Losing it after setup should leave Home
        // usable, including when a missing speech asset needs a new download.
        private func canResumeWithManualCopy(in defaults: UserDefaults) -> Bool {
            pane == .protectionOverride && defaults.bool(forKey: completionKey)
        }

        /// Return a pending decision only when the inventory can change the
        /// first screen. Never mark the profile incomplete while waiting.
        @discardableResult
        func prepareForLaunch(in defaults: UserDefaults) -> PendingSpeech? {
            let saved = defaults.string(forKey: stepKey).flatMap(SetupProgress.init(rawValue:))
            if let saved {
                if requiresAccess(in: defaults, at: saved) {
                    defaults.set(SetupProgress.access.rawValue, forKey: stepKey)
                } else if saved == .practice {
                    if languageReady == nil { return PendingSpeech(step: saved, language: languageID) }
                    if languageReady == false { defaults.set(SetupProgress.language.rawValue, forKey: stepKey) }
                }
                return nil
            }
            defaults.removeObject(forKey: stepKey)
            let deferred = clearResolvedDeferrals(in: defaults)
            guard defaults.bool(forKey: completionKey) else { return nil }
            var outstanding = missing.subtracting(deferred)
            if canResumeWithManualCopy(in: defaults) { outstanding.remove("accessibility") }
            if !outstanding.isEmpty {
                let start: SetupProgress = outstanding == [languageDeferral] && microphone == .authorized ? .language : .access
                defaults.set(start.rawValue, forKey: stepKey)
            } else if languageReady == nil {
                return PendingSpeech(step: nil, language: languageID)
            }
            return nil
        }

        func rememberDeferrals(in defaults: UserDefaults) {
            var deferred = missing
            if Self.checkingOverride(in: defaults) { deferred.remove("accessibility") }
            defaults.set(Array(deferred), forKey: Self.deferredKey)
        }
    }

    struct PendingSpeech {
        let step: SetupProgress?
        let language: String

        func resolve(in defaults: UserDefaults, result: Readiness?) {
            guard let result, result.languageReady != nil, step?.rawValue == defaults.string(forKey: stepKey),
                  language == result.languageID else { return }
            result.prepareForLaunch(in: defaults)
        }
    }

    /// Owned by the app, independent of the lifetime of a particular window.
    /// If macOS stalls, leave the answer unknown and let normal preflight
    /// check the asset again when the user starts a recording.
    @MainActor final class Launch: ObservableObject {
        @Published private(set) var checking = false
        private var subscription: AnyCancellable?

        init(in defaults: UserDefaults, readiness: Readiness, inventory: AnyPublisher<Void, Never>,
             timeout: DispatchQueue.SchedulerTimeType.Stride = .seconds(5),
             recheck: @escaping () -> Readiness?, finished: @escaping () -> Void) {
            guard let pending = readiness.prepareForLaunch(in: defaults) else { return }
            checking = true
            subscription = inventory.first()
                .timeout(timeout, scheduler: DispatchQueue.main)
                .replaceEmpty(with: ())
                // @Published sends before assignment. Read the final model
                // after both properties and the engine have been updated.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    guard let self else { return }
                    pending.resolve(in: defaults, result: recheck())
                    self.checking = false
                    finished()
                }
        }
    }
    #endif

    /// The request belongs to setup, even if the underlying model is shared
    /// by several languages. A stale completion must never select a language.
    @MainActor final class Download: ObservableObject {
        @Published private(set) var task: Task<Void, Never>?
        var canFinish: Bool { task == nil }

        func start(_ operation: @escaping @MainActor () async -> Void, then finish: @escaping @MainActor () -> Void) {
            guard canFinish else { return }
            task = Task { [weak self] in
                guard !Task.isCancelled else { return }
                await operation()
                // Some providers finish writing files even after cancellation.
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                finish()
            }
        }

        func cancel() {
            task?.cancel()
            task = nil
        }
    }

    var previous: Self? {
        switch self {
        case .welcome: nil
        case .access: .welcome
        case .language: .access
        case .practice: .language
        }
    }

    func allowsAdvance(microphone: AVAuthorizationStatus, recording: Bool) -> Bool {
        !recording && (self != .access || microphone == .authorized)
    }

    // Manual copy is a separate, explicit action. Return must never opt out
    // of automatic paste just because the permission is still pending.
    func showsNextButton(microphone: AVAuthorizationStatus, access: DictationAccess) -> Bool {
        self != .access || (microphone == .authorized && access.approved)
    }

    // Advance on a new grant only. Back, replay and a pre-existing grant
    // should leave the user on the permissions page.
    func shouldContinueAfterGrant(from previous: Bool, to allowed: Bool, microphone: AVAuthorizationStatus) -> Bool {
        self == .access && !previous && allowed && microphone == .authorized
    }

    static func welcomeShortcut(_ name: String?) -> String {
        guard let name else { return "Set a shortcut in Settings after setup" }
        return "Use \(name) to dictate with automatic paste"
    }

    static func permitsPractice(_ provider: ModelProvider) -> Bool {
        switch provider {
        case .fluidAudio, .nativeApple, .whisper: true
        default: false
        }
    }
}

struct OnboardingView: View {
    let onFinish: () -> Void
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @EnvironmentObject private var whisper: WhisperModelManager
    @EnvironmentObject private var models: TranscriptionModelManager
    @EnvironmentObject private var ai: AIService
    @ObservedObject private var languages = DictationLanguageManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = SetupProgress.initialStep(defaults: .standard)
    @State private var language = DictationLanguageManager.shared.current
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var access = DictationAccess.read()
    @State private var downloadFailure: String?
    @StateObject private var download = SetupProgress.Download()
    @StateObject private var studio = PracticeSession()

    private var model: (any TranscriptionModel)? {
        guard let selected = languages.model(for: language),
              SetupProgress.permitsPractice(selected.provider) else { return nil }
        return selected
    }

    private var ready: Bool {
        guard let model, languages.isReady(language) else { return false }
        if let speech = model as? FluidAudioModel { return fluid.isFluidAudioModelDownloaded(speech) }
        return true
    }

    private var downloading: Bool {
        if !download.canFinish { return true }
        if let speech = model as? FluidAudioModel { return fluid.isFluidAudioModelDownloading(speech) }
        if let speech = model as? WhisperModel { return whisperProgress(speech) != nil }
        return languages.isDownloading(language)
    }

    private var canDownload: Bool {
        model is FluidAudioModel || model is WhisperModel || model?.provider == .nativeApple
    }

    private func whisperProgress(_ speech: WhisperModel) -> Double? {
        whisper.downloadProgress[speech.name + "_main"]
    }

    #if SILOQUY_REDESIGN
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    private var recordingShortcut: Shortcut? { shortcuts.recording }
    private var shortcutName: String? { recordingShortcut?.instructionWithSymbol }
    #else
    private var recordingShortcut: Shortcut? { ShortcutStore.shortcut(for: .primaryRecording) }
    private var shortcutName: String? {
        ShortcutStore.shortcut(for: .primaryRecording)?.displayString ?? "Record"
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 18)
            Group {
                switch step {
                case .welcome: introduction
                case .language: languageSetup
                case .access:
                    SetupAccessView(microphone: $microphone, access: $access, shortcutName: shortcutName,
                                    continueManually: advance, continuePending: continuePending)
                case .practice:
                    SetupPracticeView(studio: studio, gemma: ai.gemmaService, language: language,
                                      recordingShortcut: recordingShortcut, model: ready ? model : nil,
                                      automaticPaste: access.allowed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
            Spacer(minLength: 18)
            Rectangle().fill(Color.siloquyInk.opacity(0.14)).frame(height: 1)
            footer.padding(.vertical, 26)
        }
        .padding(.horizontal, 54)
        .padding(.top, 42)
        .foregroundStyle(Color.siloquyInk)
        .background(Color.siloquyPaper.ignoresSafeArea())
        // Keep Tab and Return working as the default action moves between steps.
        .focusEffectDisabled()
        .onAppear {
            models.refreshUsableModels()
            #if SILOQUY_REDESIGN
            if step != .practice {
                language = PendingSetupLanguage.resume(in: .standard, current: languages.current,
                                                       supported: languages.isTranscribable)
            }
            #endif
            refreshAccess()
            if step == .practice && !ready { go(to: .language) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccess()
            models.refreshUsableModels()
            Task { await languages.refreshInstalledAppleLocales() }
        }
        .onChange(of: access.approved) { previous, approved in
            #if SILOQUY_REDESIGN
            if approved { SetupProgress.Readiness.current(access: access).clearResolvedDeferrals(in: .standard) }
            #endif
            if step.shouldContinueAfterGrant(from: previous, to: approved, microphone: microphone) {
                advance()
            }
        }
        .task(id: checkingAccess) {
            // Keep the shortcut hint current after leaving Permissions.
            while checkingAccess && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if checkingAccess { refreshAccess() }
            }
        }
        .onDisappear {
            download.cancel()
            studio.discard()
        }
    }

    private var checkingAccess: Bool {
        guard step == .language || step == .practice, !access.allowed else { return false }
        #if SILOQUY_REDESIGN
        return access.awaitingKeystrokes || SetupProgress.Readiness.checkingOverride(in: .standard)
        #else
        return access.awaitingKeystrokes
        #endif
    }

    private func continuePending() {
        guard step == .access, download.canFinish else { return }
        refreshAccess()
        guard microphone == .authorized, access.pane == .protectionOverride else { return }
        #if SILOQUY_REDESIGN
        guard SetupProgress.Readiness.current(access: access).continuePendingOverride(in: .standard) else { return }
        #endif
        go(to: .language)
    }

    // Resolve an in-flight selection before changing pages. A successful
    // download still belongs to the user's language if a grant changes.
    private func refreshAccess() {
        access = .read()
        #if SILOQUY_REDESIGN
        let live = SetupProgress.Readiness.current(access: access)
        microphone = live.microphone
        let needsAccess = live.requiresAccess(in: .standard, at: step, downloading: !download.canFinish)
        #else
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        let needsAccess = download.canFinish && (step == .language || step == .practice) && microphone != .authorized
        #endif
        if needsAccess { go(to: .access) }
    }

    private var header: some View {
        HStack(spacing: 18) {
            SetupWordmark()
            Spacer()
            ForEach(SetupProgress.allCases, id: \.self) { item in
                let number = SetupProgress.allCases.firstIndex(of: item) ?? 0
                let current = SetupProgress.allCases.firstIndex(of: step) ?? 0
                if number > 0 {
                    Rectangle().fill(Color.siloquyInk.opacity(0.18)).frame(width: 28, height: 1)
                }
                HStack(spacing: 7) {
                    ZStack {
                        Circle().fill(number == current ? Color.siloquyInk : Color.siloquyInk.opacity(0.07))
                        if number < current {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        } else {
                            Text("\(number + 1)").font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .foregroundStyle(number == current ? Color.siloquyPaper : Color.siloquyInk)
                    .frame(width: 24, height: 24)
                    Text(item.title).font(.system(size: 13, weight: .medium))
                }
                .opacity(number > current ? 0.57 : 1)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(item == step ? .isSelected : [])
            }
        }
    }

    private var introduction: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Speak freely.")
                Text("Type less.").italic().foregroundStyle(Color.siloquyAccent)
                Text("Siloquy turns your speech into text where you’re typing. Let’s set up your microphone and choose a language.")
                    .font(.system(size: 17)).tracking(0).lineSpacing(4)
                    .foregroundStyle(Color.siloquyInk.opacity(0.76))
                    .padding(.top, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 64, weight: .medium, design: .serif))
            .tracking(-2.6)
            .frame(width: 380, alignment: .leading)
            VStack(spacing: 14) {
                SetupKeyArt(shortcut: recordingShortcut).frame(height: 324)
                HStack(spacing: 7) {
                    Image(systemName: "keyboard")
                    Text(SetupProgress.welcomeShortcut(shortcutName))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.siloquyInk.opacity(0.68))
            }
        }
    }

    private var languageSetup: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Which language do you speak?")
                .font(.system(size: 48, weight: .medium, design: .serif)).tracking(-1.6)
            Text("Start with the language you use most. You can add others in Languages.")
                .font(.system(size: 16)).foregroundStyle(Color.siloquyInk.opacity(0.76))
            HStack(spacing: 24) {
                languagePicker
                languageStatus
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .background(Color.siloquyInk.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
            Label("Speech recognition runs on this Mac. Once downloaded, it works offline.", systemImage: "internaldrive")
                .font(.system(size: 14)).foregroundStyle(Color.siloquyInk.opacity(0.75))
        }
    }

    private var languagePicker: some View {
        Menu {
            ForEach(DictationLanguage.available.filter { languages.isTranscribable($0) }) { option in
                Button {
                    guard download.canFinish else { return }
                    language = option
                    #if SILOQUY_REDESIGN
                    PendingSetupLanguage.remember(option, in: .standard)
                    #endif
                    downloadFailure = nil
                } label: {
                    if option == language { Label(option.nativeName, systemImage: "checkmark") }
                    else { Text(option.nativeName) }
                }
            }
        } label: {
            Label(language.nativeName, systemImage: "globe")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .font(.system(size: 16, weight: .semibold))
        .tracking(0)
        .controlSize(.large)
        .padding(.horizontal, 14)
        .frame(width: 295, height: 46)
        .background(Color.siloquyInk.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.siloquyInk.opacity(0.22)).allowsHitTesting(false))
        .accessibilityLabel("Dictation language")
        .accessibilityValue(language.nativeName)
        .disabled(downloading)
    }

    private var languageStatus: some View {
        Group {
            if let failure = downloadFailure {
                Text(failure).lineLimit(3)
            } else if ready {
                Label("\(model?.displayName ?? "") · On this Mac", systemImage: "checkmark.circle.fill")
            } else if let speech = model as? FluidAudioModel {
                if let status = fluid.downloadStatus(for: speech) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(speech.displayName)
                        ParakeetDownloadProgress(status: status)
                    }
                } else {
                    Text("\(speech.displayName) · \(speech.size) download")
                }
            } else if let speech = model as? WhisperModel {
                if let progress = whisperProgress(speech) {
                    ProgressView(value: progress).tint(.siloquyAccent)
                } else {
                    Text("Whisper \(speech.displayName) · \(speech.size) download")
                }
            } else if model?.provider == .nativeApple {
                Text(downloading ? "Downloading from Apple…" : "Download Apple Speech for this language")
            } else {
                Text("Speech recognition is unavailable for this language on this Mac.")
            }
        }
        .font(.system(size: 13, weight: .medium)).tracking(0)
        .foregroundStyle(Color.siloquyInk.opacity(0.72))
        .frame(width: 320, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 24) {
            if step != .welcome {
                Button { if download.canFinish, let previous = step.previous { go(to: previous) } } label: {
                    Label("Back", systemImage: "arrow.left")
                }
                .buttonStyle(.plain)
                .disabled(studio.isRecording || !download.canFinish)
            }
            #if SILOQUY_REDESIGN
            Button { step.guide.open() } label: {
                Label("Setup guide", systemImage: "book")
            }
            .buttonStyle(.link)
            .fixedSize()
            .disabled(studio.isRecording)
            .help("Open the guide for this step in your browser")
            #endif
            Spacer()
            if !download.canFinish {
                Button("Cancel download") {
                    download.cancel()
                    refreshAccess()
                }.buttonStyle(.plain)
            } else if step == .language || (step == .access && microphone != .authorized) {
                Button("Finish later", action: finish).buttonStyle(.plain)
            }
            if step.showsNextButton(microphone: microphone, access: access) {
                Button(action: advance) {
                    HStack(spacing: 16) {
                        Text(actionTitle)
                        Image(systemName: "arrow.right")
                    }
                }
                .buttonStyle(SetupAction())
                .keyboardShortcut(.defaultAction)
                .disabled(step == .language && (downloading || (!ready && !canDownload)))
                .disabled(!step.allowsAdvance(microphone: microphone, recording: studio.isRecording))
            }
        }
        .font(.system(size: 14, weight: .medium))
    }

    private var actionTitle: String {
        switch step {
        case .welcome: return "Get started"
        case .language:
            if let speech = model as? FluidAudioModel, let status = fluid.downloadStatus(for: speech) {
                switch status.phase {
                case .checking: return "Checking files…"
                case .downloading: return "Downloading…"
                case .preparing: return "Preparing…"
                }
            }
            if downloading { return "Downloading…" }
            if !ready { return downloadFailure == nil ? "Download & continue" : "Retry download" }
            return "Try dictation"
        case .access: return "Choose language"
        case .practice: return "Start using Siloquy"
        }
    }

    private func advance() {
        guard download.canFinish else { return }
        switch step {
        case .welcome: go(to: .access)
        case .language:
            guard ready else {
                guard !downloading else { return }
                downloadFailure = nil
                let requested = language
                let requestedModel = model
                download.start {
                    if let speech = requestedModel as? FluidAudioModel {
                        await fluid.downloadFluidAudioModel(speech)
                    } else if let speech = requestedModel as? WhisperModel {
                        await whisper.downloadModel(speech)
                    } else if requestedModel?.provider == .nativeApple {
                        await languages.download(requested)
                    }
                } then: {
                    models.refreshUsableModels()
                    defer { refreshAccess() }
                    guard requested == language, step == .language else { return }
                    guard requestedModel?.name == model?.name else {
                        downloadFailure = "The available models changed. Check the language and try again."
                        return
                    }
                    if ready {
                        chooseLanguage()
                    } else if let speech = requestedModel as? FluidAudioModel, let issue = fluid.setupGuidance(for: speech) {
                        downloadFailure = issue
                    } else {
                        downloadFailure = "Download didn’t finish. Check your connection and try again."
                    }
                }
                return
            }
            chooseLanguage()
        case .access:
            #if SILOQUY_REDESIGN
            let live = SetupProgress.Readiness.current()
            // A late grant or revocation must not silently change what the user chose.
            guard live.microphone == .authorized, live.accessibility == access.approved else {
                refreshAccess()
                return
            }
            live.recordAccessChoice(in: .standard)
            #endif
            guard microphone == .authorized else { return }
            go(to: .language)
        case .practice: finish()
        }
    }

    private func chooseLanguage() {
        guard let model, ready else { return }
        #if SILOQUY_REDESIGN
        guard !AudioTranscriptionManager.shared.isProcessingAudio, !languages.isPreparingOffline else {
            downloadFailure = "Finish the current audio or language task before continuing."
            return
        }
        #endif
        languages.enable(language)
        if languages.current != language || models.currentTranscriptionModel?.name != model.name {
            languages.select(language)
        }
        #if SILOQUY_REDESIGN
        guard languages.current == language, models.currentTranscriptionModel?.name == model.name else {
            downloadFailure = "Couldn’t switch to \(language.nativeName). Check the download and try again."
            return
        }
        PendingSetupLanguage.resolve(language, in: .standard)
        #endif
        refreshAccess()
        if step == .language { go(to: .practice) }
    }

    private func go(to destination: SetupProgress) {
        if step == .practice { studio.discard() }
        #if SILOQUY_REDESIGN
        if destination == .access { SetupProgress.Readiness.clearPendingOverride(in: .standard) }
        #endif
        UserDefaults.standard.set(destination.rawValue, forKey: SetupProgress.stepKey)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { step = destination }
    }

    private func finish() {
        guard download.canFinish else { return }
        #if SILOQUY_REDESIGN
        let live = SetupProgress.Readiness.current()
        if live.requiresAccess(in: .standard, at: step) {
            refreshAccess()
            return
        }
        // Only an explicit Finish later can defer a missing permission.
        if step != .practice { live.rememberDeferrals(in: .standard) }
        if step == .language, languages.isTranscribable(language) {
            // Let the user resume in Languages even after cancelling a download.
            // Enabling makes the row available without switching the recorder.
            if !languages.enabled.contains(language) { languages.enable(language) }
            if language == languages.current {
                PendingSetupLanguage.resolve(language, in: .standard)
            } else {
                PendingSetupLanguage.remember(language, in: .standard)
            }
        }
        SetupProgress.Readiness.clearPendingOverride(in: .standard)
        #endif
        studio.discard()
        let defaults = UserDefaults.standard
        for key in ["onboardingStarted", "onboardingPermissionIndex"] {
            defaults.removeObject(forKey: key)
        }
        onFinish()
    }
}
