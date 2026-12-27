#if LOCAL_BUILD && SILOQUY_REDESIGN
import AVFoundation
import SwiftUI

/// This entry point deliberately skips the main app's stores, services and
/// global keys, so the installed copy can keep handling daily dictation.
struct ParakeetTrialApp: App {
    var body: some Scene {
        Window("Siloquy Dev · Test Parakeet", id: "parakeet-trial") {
            ParakeetTrialView { NSApp.terminate(nil) }
        }
        .windowResizability(.contentSize)
    }
}

enum TrialLanguage: String, CaseIterable {
    case english = "English", portuguese = "Português"

    var code: String { self == .english ? "en" : "pt" }
    var variants: [ParakeetTrial.Variant] {
        self == .english ? [.english, .original, .revised] : [.original, .revised]
    }
    var example: String {
        switch self {
        case .english: "Could you review the merge request before Friday? There’s a conflict in the front end."
        case .portuguese: "Podes rever o merge request antes de sexta-feira? Há um conflito no front-end."
        }
    }
}

private extension ParakeetTrial.Variant {
    var label: String {
        switch self {
        case .english: "Parakeet V2"
        case .original: "Parakeet V3"
        case .revised: "Parakeet V3 · Revised"
        }
    }
}

@MainActor
final class ParakeetTrialSession: ObservableObject {
    typealias Variant = ParakeetTrial.Variant
    enum State: Equatable { case ready, requesting, recording, comparing, denied }
    struct Result {
        let text: String
        let milliseconds: Double?
    }

    @Published private(set) var language = TrialLanguage.english
    @Published private(set) var state = State.ready
    @Published private(set) var results = [TrialLanguage: [Variant: Result]]()
    @Published private(set) var preparing: Variant?
    @Published private(set) var unavailable = Set<Variant>()
    @Published private(set) var seconds: TimeInterval = 0
    @Published private(set) var level = 0.0
    @Published private(set) var message: String?

    private let trial: ParakeetTrial
    private let recorder = ParakeetTrialRecorder()
    private var warmup: Task<Void, Never>?
    private var work: Task<Void, Never>?

    init(trial: ParakeetTrial? = nil) {
        // make local places the .app in .dist. Keep the candidate outside the
        // bundle and the active model directories, including across rebuilds.
        let directory = Bundle.main.bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/ParakeetTrial", isDirectory: true)
        self.trial = trial ?? ParakeetTrial(testDirectory: directory)
        if trial == nil && !ParakeetTrial.hasCandidate(testDirectory: directory) {
            unavailable.insert(.revised)
        }
    }

    var idle: Bool { state == .ready || state == .denied }
    var variants: [Variant] { language.variants.filter { !unavailable.contains($0) } }

    var summary: String? {
        guard let rows = results[language], let original = rows[.original], let revised = rows[.revised],
              original.milliseconds != nil, revised.milliseconds != nil else { return nil }
        if original.text.isEmpty && revised.text.isEmpty { return "Neither V3 version detected speech." }
        return original.text == revised.text ? "Both V3 versions matched." : "Differences between the V3 versions are underlined."
    }

    /// Compare the two V3 conversions. English V2 stays an independent reference.
    func transcript(_ variant: Variant, _ text: String) -> AttributedString {
        let other: Variant = variant == .original ? .revised : .original
        guard variant != .english, let peer = results[language]?[other],
              peer.milliseconds != nil, results[language]?[variant]?.milliseconds != nil,
              text != peer.text else { return AttributedString(text) }
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let changes = tokens.difference(from: peer.text.split(whereSeparator: \.isWhitespace))
        var output = AttributedString(text)
        for change in changes.insertions {
            guard case .insert(let index, _, _) = change,
                  let range = Range(tokens[index].startIndex..<tokens[index].endIndex, in: output) else { continue }
            output[range].underlineStyle = .single
            output[range].font = .system(size: 15, weight: .semibold)
        }
        return output
    }

    func prepare() {
        guard warmup == nil else { return }
        warmup = Task { [weak self] in
            guard let self else { return }
            for variant in Variant.allCases {
                guard !Task.isCancelled else { return }
                guard !unavailable.contains(variant) else { continue }
                preparing = variant
                do { try await trial.prepare(variant) }
                catch {
                    if Task.isCancelled { return }
                    unavailable.insert(variant)
                }
            }
            preparing = nil
        }
    }

    func select(_ next: TrialLanguage) {
        guard idle, next != language else { return }
        language = next
        message = nil
    }

    func record() {
        guard idle, !variants.isEmpty else { return }
        state = .requesting
        message = nil
        work = Task { [weak self] in
            guard let self else { return }
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard allowed else { state = .denied; return }
            do {
                try recorder.start()
                state = .recording
                seconds = 0
                while !Task.isCancelled && recorder.isRecording {
                    seconds = recorder.seconds
                    level = min(1, max(0, (Double(recorder.power) + 54) / 54))
                    try await Task.sleep(for: .milliseconds(70))
                }
                if !Task.isCancelled { stop() }
            } catch is CancellationError {
                return
            } catch {
                recorder.cancel()
                message = "Couldn’t start recording. Check your Mac’s sound input and try again."
                state = .ready
            }
        }
    }

    func stop() {
        guard state == .recording else { return }
        work?.cancel()
        do {
            let samples = try recorder.stop()
            guard samples.count >= 3_200 else { throw CocoaError(.fileReadCorruptFile) }
            state = .comparing
            work = Task { [weak self] in await self?.compare(samples) }
        } catch {
            message = "No audio captured. Try speaking for a little longer."
            state = .ready
        }
    }

    func compare(_ samples: [Float]) async {
        guard !Task.isCancelled else { return }
        state = .comparing
        results[language] = [:]
        await warmup?.value
        guard !Task.isCancelled else { return }
        // Serial decoding keeps timings independent. Do not make a fresh
        // recording for a second model or send anything through Gemma.
        for variant in variants {
            guard !Task.isCancelled else { return }
            let result: Result
            do {
                let decoded = try await trial.transcribe(samples, variant: variant, language: language.code)
                result = Result(text: decoded.text, milliseconds: decoded.milliseconds)
            } catch {
                if Task.isCancelled { return }
                result = Result(text: "Couldn’t transcribe this take.", milliseconds: nil)
            }
            guard !Task.isCancelled else { return }
            results[language, default: [:]][variant] = result
        }
        state = .ready
    }

    func clear() {
        guard idle else { return }
        results.removeAll()
        message = nil
    }

    func cancel() {
        work?.cancel()
        recorder.cancel()
        state = .ready
        message = nil
    }

    func close() {
        cancel()
        warmup?.cancel()
        warmup = nil
        preparing = nil
        results.removeAll()
    }
}

struct ParakeetTrialView: View {
    let close: () -> Void
    @StateObject private var session = ParakeetTrialSession()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                SetupWordmark()
                Spacer()
                Picker("Language", selection: Binding(get: { session.language }, set: session.select)) {
                    ForEach(TrialLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 224)
                .disabled(!session.idle)
            }
            VStack(alignment: .leading, spacing: 6) {
                WorkspaceTitle("Test Parakeet")
                Text("Record once and compare the transcripts. Your audio stays in memory and out of History.")
                    .font(.system(size: 15)).foregroundStyle(Color.siloquySecondaryInk)
            }
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Say anything, or try this").font(.callout.weight(.semibold))
                    Text("“\(session.language.example)”")
                        .font(.system(size: 17, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                recordButton
            }
            .padding(20)
            .background(Color.siloquyInk.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
            status.frame(minHeight: 24)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(session.language.variants, id: \.self) { variant in
                        Divider()
                        row(variant)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack {
                Text("Times show transcription after recording, excluding model loading.")
                    .foregroundStyle(Color.siloquySecondaryInk)
                Spacer()
                if !session.results.isEmpty {
                    Button("Clear", action: session.clear).disabled(!session.idle)
                }
                Button("Done") {
                    session.close()
                    close()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 24)
        .frame(width: 780, height: 636)
        .foregroundStyle(Color.siloquyInk)
        .background(Color.siloquyPaper.ignoresSafeArea())
        .tint(Color.siloquyAccent)
        .onAppear { session.prepare() }
        .onDisappear { session.close() }
    }

    @ViewBuilder private var recordButton: some View {
        if session.state == .recording {
            Button(action: session.stop) { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(SetupAction())
        } else {
            Button(action: session.record) {
                Label(session.results[session.language] == nil ? "Record" : "Record again", systemImage: "mic.fill")
            }
            .buttonStyle(SetupAction())
            .disabled(!session.idle || session.variants.isEmpty)
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            if session.state == .recording {
                EmberWaveform(input: AudioMeter(averagePower: session.level, peakPower: session.level),
                              reduceMotion: reduceMotion)
                Text("Recording · \(Int(session.seconds)) / 30 sec").monospacedDigit()
                Button("Discard", action: session.cancel).buttonStyle(.link)
            } else if session.state == .denied {
                Text("Allow Siloquy Dev in System Settings → Privacy & Security → Microphone, then retry.")
            } else if let message = session.message {
                Text(message)
            } else if session.state == .requesting {
                Text("Waiting for microphone access…")
            } else if session.state == .comparing || session.preparing != nil {
                ProgressView().controlSize(.small)
                if let loading = session.preparing {
                    Text("Preparing \(loading.label)…")
                } else {
                    Text("Transcribing the same recording…")
                }
            } else if session.variants.isEmpty {
                Text("Check the downloaded models in Siloquy Dev → Languages.")
            } else if let summary = session.summary {
                Label(summary, systemImage: "text.justify.left")
            } else {
                Label("Mac’s default microphone · Up to 30 seconds", systemImage: "mic")
            }
            Spacer()
        }
        .font(.system(size: 14)).foregroundStyle(Color.siloquySecondaryInk)
    }

    private func row(_ variant: ParakeetTrial.Variant) -> some View {
        let result = session.results[session.language]?[variant]
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(variant.label).font(.system(size: 15, weight: .semibold))
                Text(variant == .english ? "English default" :
                        variant == .revised ? "8-bit conversion" : "Original · 6-bit")
                    .font(.callout).foregroundStyle(Color.siloquySecondaryInk)
            }
            .frame(width: 166, alignment: .leading)
            Group {
                if session.unavailable.contains(variant) {
                    switch variant {
                    case .english: Text("Download English in Languages to test V2.")
                    case .original: Text("Original V3 unavailable. New downloads include only the revised version.")
                    case .revised: Text("Download a V3 language or check Model updates.")
                    }
                } else if let result {
                    Text(result.text.isEmpty ? AttributedString("No words detected.") : session.transcript(variant, result.text))
                        .textSelection(.enabled)
                        .foregroundStyle(Color.siloquyInk)
                } else {
                    Text(session.state == .comparing ? "Waiting for transcript…" : "Your transcript will appear here.")
                }
            }
            .font(.system(size: 15)).foregroundStyle(Color.siloquySecondaryInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let ms = result?.milliseconds {
                Text("\(Int(ms.rounded())) ms").font(.system(.callout, design: .monospaced))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 15)
    }
}
#endif
