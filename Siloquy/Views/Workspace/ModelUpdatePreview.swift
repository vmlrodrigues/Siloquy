#if LOCAL_BUILD && SILOQUY_REDESIGN
import SwiftUI

/// Entered before VoiceInkApp.init so this can run alongside the installed
/// app without opening History, installing shortcuts or starting a speech engine.
struct ModelUpdatePreviewApp: App {
    var body: some Scene {
        Window("Siloquy Dev · Model updates", id: "model-update-preview") {
            ModelUpdatePreview(close: { NSApp.terminate(nil) })
        }
        .windowResizability(.contentSize)
    }
}

enum ModelUpdateScenario: String, CaseIterable, Identifiable {
    case both = "Both updates"
    case writing = "Gemma only"
    case dictation = "Parakeet only"
    case savedV3 = "English on V3"
    case unused = "Unused Parakeet"
    case loading = "Loading Gemma"
    case active = "Downloading"
    case concurrent = "Both downloading"
    case many = "Many languages"
    case busy = "Waiting for dictation"
    case checking = "Checking the download"
    case deferred = "Home after deferring"
    case mixed = "One installed"
    case network = "Connection lost"
    case storage = "Not enough space"
    case invalid = "Verification failed"
    case failedCheck = "Local check failed"
    case mixedCheck = "One check failed"
    case repair = "Gemma needs repair"
    case unavailable = "Model removed"
    case current = "Up to date"
    case none = "No eligible models"

    var id: Self { self }

    var models: [ModelUpdate] {
        switch self {
        case .dictation, .savedV3, .unused, .failedCheck: [.parakeet]
        case .writing, .storage: [.gemma]
        case .none: []
        default: ModelUpdate.allCases
        }
    }

    var speech: ModelUpdate.SpeechUsage {
        let enabled = DictationLanguage.available.filter {
            (self == .many && $0.id != "af-ZA") || $0 == .english ||
                (self != .unused && ["pt-PT", "sv-SE"].contains($0.id))
        }
        return .init(enabled: enabled) {
            $0 == .english && self != .savedV3 ? $0.requiredModelName : DictationLanguage.parakeetV3
        }
    }

    func initial(_ model: ModelUpdate) -> ModelUpdate.Phase {
        switch (self, model) {
        case (.loading, .gemma): .warmingUp
        case (.unavailable, .parakeet): .unavailable
        case (.active, .gemma), (.concurrent, .gemma), (.many, .gemma): .downloading(0.43)
        case (.concurrent, .parakeet), (.many, .parakeet): .downloading(0.68)
        case (.failedCheck, .parakeet), (.mixedCheck, .parakeet): .checkFailed
        case (.repair, .gemma): .needsRepair
        case (.busy, .parakeet): .waiting
        case (.checking, .gemma): .verifying
        case (.mixed, .parakeet), (.current, _): .installed
        case (.network, .parakeet): .failed(FluidAudioModelManager.revisionFailure(URLError(.networkConnectionLost)))
        case (.storage, .gemma): .failed("Gemma needs 5.8 GB free. Make space on this Mac and try again.")
        case (.invalid, .parakeet): .failed(FluidAudioModelManager.revisionFailure(CocoaError(.fileReadCorruptFile)))
        default: .available
        }
    }
}

struct ModelUpdatePreview: View {
    let close: () -> Void
    @State private var scenario: ModelUpdateScenario = .both
    @State private var phases = [ModelUpdate: ModelUpdate.Phase]()
    @State private var simulations = [ModelUpdate: Task<Void, Never>]()
    @State private var showingHome = false
    @State private var reviewed: ModelUpdateSelection?
    @State private var restored = false
    @State private var confirmRestore = false
    @State private var previewDestination: ModelUpdate?
    private var pending: [ModelUpdate] {
        scenario.models.filter { model in
            phase(model).appearsOnHome(inUse: model != .parakeet || scenario != .unused)
        }
    }
    private var displayed: [ModelUpdate] { reviewed?.includingRestoredParakeet(restored) ?? scenario.models }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("DEV PREVIEW").font(.system(size: 11, weight: .bold, design: .monospaced))
                Text("Simulated downloads").foregroundStyle(.secondary)
                Spacer()
                Picker("Scenario", selection: $scenario) {
                    ForEach(ModelUpdateScenario.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize().accessibilityLabel("Scenario")
                Button("Reset", action: reset)
            }
            .padding(.horizontal, 24).frame(height: 54)
            Divider()
            if showingHome {
                VStack(alignment: .leading, spacing: 24) {
                    WorkspaceTitle("Home")
                    if pending.isEmpty {
                        Text("No pending updates. Home won’t show a reminder.")
                    } else {
                        ModelUpdateLink(models: pending, phase: phase) {
                            reviewed = ModelUpdateSelection(models: pending)
                            restored = false
                            showingHome = false
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Close preview", action: close).keyboardShortcut(.cancelAction)
                    }
                }
                .padding(30)
                .background(Color.siloquyPaper)
            } else {
                ModelUpdatePanel(models: displayed, phase: phase, start: simulate,
                                 cancel: cancel, close: leavePanel, speech: scenario.speech,
                                 check: { phases[$0] = .available }, manage: { previewDestination = $0 }) {
                    if scenario == .busy && phase(.parakeet) == .waiting {
                        Button("Finish mock dictation") { phases[.parakeet] = .installed }
                    } else if scenario == .loading && phase(.gemma) == .warmingUp {
                        Button("Finish loading") { phases[.gemma] = .available }
                    } else if scenario == .concurrent || scenario == .many {
                        Button("Finish simulated updates") {
                            for model in displayed where phase(model).inProgress {
                                cancel(model)
                                phases[model] = .installed
                            }
                        }
                        .disabled(!displayed.contains { phase($0).inProgress })
                    } else if (scenario == .active || scenario == .checking) && phases[.gemma] == nil {
                        Button("Finish simulated update") { phases[.gemma] = .installed }
                    } else if phase(.parakeet) == .installed {
                        Button("Restore original Parakeet V3…") { confirmRestore = true }
                            .buttonStyle(.link)
                            .alert("Restore the original Parakeet V3?", isPresented: $confirmRestore) {
                                Button("Cancel", role: .cancel) {}
                                Button("Restore") {
                                    phases[.parakeet] = .available
                                    restored = true
                                }
                            } message: {
                                Text("This simulates switching back. No model files will change.")
                            }
                    }
                }
            }
        }
        .frame(width: 620)
        .focusEffectDisabled()
        .alert(item: $previewDestination) { model in
            Alert(title: Text(model.settingsName),
                  message: Text("In Siloquy this opens \(model.settingsName) to manage \(model.title)."))
        }
        .onChange(of: scenario) { reset() }
        .onDisappear { reset() }
    }

    private func leavePanel() {
        showingHome = true
    }

    private func phase(_ model: ModelUpdate) -> ModelUpdate.Phase {
        phases[model] ?? scenario.initial(model)
    }

    private func reset() {
        for task in simulations.values { task.cancel() }
        simulations.removeAll()
        phases.removeAll()
        reviewed = nil
        restored = false
        confirmRestore = false
        previewDestination = nil
        showingHome = scenario == .deferred
    }

    private func cancel(_ model: ModelUpdate) {
        simulations.removeValue(forKey: model)?.cancel()
        phases[model] = .available
    }

    private func simulate(_ model: ModelUpdate) {
        cancel(model)
        phases[model] = .downloading(0)
        simulations[model] = Task { @MainActor in
            do {
                for step in 1...40 {
                    try await Task.sleep(for: .milliseconds(90))
                    phases[model] = .downloading(Double(step) / 40)
                }
                phases[model] = .verifying
                try await Task.sleep(for: .seconds(1))
                phases[model] = .installed
                simulations[model] = nil
            } catch { return }
        }
    }
}
#endif
