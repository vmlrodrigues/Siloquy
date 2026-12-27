#if SILOQUY_REDESIGN
import AppKit
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct WorkspaceRegressionTests {
    @Test func retryTargetsOnlyTheFailedFileAndNeverStartsAPendingBatch() {
        let files = AudioTranscriptionManager()
        let failed = AudioFileQueueItem(url: URL(filePath: "/failed.wav"))
        let waiting = AudioFileQueueItem(url: URL(filePath: "/waiting.wav"))
        let later = AudioFileQueueItem(url: URL(filePath: "/later.wav"))
        failed.status = .failed(message: "Couldn’t open the recording")
        files.queue = [waiting, failed]

        let retry = files.itemsForProcessing(retrying: failed.id)
        let batch = files.itemsForProcessing(retrying: nil)
        files.queue.append(later)
        #expect(retry.map(\.id) == [failed.id])
        #expect(batch.map(\.id) == [waiting.id])
        #expect(failed.status == .failed(message: "Couldn’t open the recording"))
        #expect(files.itemsForProcessing(retrying: waiting.id).isEmpty)
        #expect(files.itemsForProcessing(retrying: UUID()).isEmpty)
        files.isProcessingQueue = true
        #expect(files.itemsForProcessing(retrying: failed.id).isEmpty)
        files.isProcessingQueue = false
        failed.status = .completed
        #expect(files.itemsForProcessing(retrying: failed.id).isEmpty)
        #expect(files.itemsForProcessing(retrying: nil).map(\.id) == [waiting.id, later.id])
    }

    @Test func statisticsRespectsManualCopyAcrossRelaunch() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for pane in [DictationAccess.Pane.accessibility, .deviceControl, .protectionOverride] {
            let denied = DictationAccess(pane: pane, trusted: false, canPost: false)
            SetupProgress.Readiness.setManualCopy(false, in: defaults)
            #expect(MetricsContent.shouldOfferAccess(denied, defaults: defaults) == pane.supportsDrag)
            SetupProgress.Readiness.setManualCopy(true, in: defaults)
            let reopened = try #require(UserDefaults(suiteName: name))
            #expect(!MetricsContent.shouldOfferAccess(denied, defaults: reopened))
        }
    }

    @Test func temporaryDictationsAreNeverPromisedInEmptyHistory() {
        #expect(DevRetentionPolicy.history(minutes: 0).immediateDeletionMessage?.contains("won’t appear") == true)
        for policy in [DevRetentionPolicy.keep, .audio(days: 7), .history(minutes: 60)] {
            #expect(policy.immediateDeletionMessage == nil)
        }
    }

    @Test func analysisUsesSingularForOneTranscript() {
        func label(_ count: Int) -> String {
            PerformanceAnalyzer.ModelStat(name: "Example", fileCount: count, totalProcessingTime: 1,
                                          avgProcessingTime: 1, avgAudioDuration: 1, speedFactor: 1).transcriptCountLabel
        }
        #expect(label(1) == "1 transcript")
        #expect(label(2) == "2 transcripts")
    }

    @Test func dockAndAboutUseThePackagedWaveform() throws {
        let image = try #require(AppDelegate.waveformIcon)
        #expect(image.isValid)
        #expect(image.size.width > 0 && image.size.width == image.size.height)
        #expect(Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String == "AppIcon-Dev")
    }

    @Test func vocabularyFitsTheAvailableRowWidth() {
        let token = VocabularyWord(word: String(repeating: "LongEntry", count: 32))
        let view = FlowLayout(spacing: 8) {
            VocabularyWordView(item: token, onDelete: {})
            VocabularyWordView(item: VocabularyWord(word: "Short"), onDelete: {})
        }
        let host = NSHostingController(rootView: view)
        for width in [CGFloat(320), 800] {
            let required = host.sizeThatFits(in: CGSize(width: width, height: 400))
            #expect(required.width <= width)
            #expect(required.height > 40)
        }
    }

    @Test func portugueseVariantsFitWithBothShortcutLengths() throws {
        for id in ["pt-PT", "pt-BR"] {
            let language = try #require(DictationLanguage.named(id))
            let prompt = CustomPrompt.translation(to: language)
            if id == "pt-BR" { #expect(prompt.devActionTitle.contains("(BR)")) }
            for key in ["⌘4", "⌃⌥⇧⌘9"] {
                let row = RecorderActionLabel(title: prompt.devActionTitle, flag: prompt.flagIcon,
                                              shortcut: key, selected: false)
                let ideal = NSHostingView(rootView: row.fixedSize()).fittingSize
                #expect(ideal.width + 24 <= 420)
                #expect(ideal.height <= 30)
            }
        }
    }

    // Exercise a real grouped form. The player needs 86 points below the
    // text, including the buttons and both timestamps.
    @Test(arguments: [1, 2, 40])
    func groupedHistoryKeepsTheWholePlayerInsideTheCard(lines: Int) async throws {
        let text = Array(repeating: "Sample dictation.", count: lines).joined(separator: "\n")
        // A grouped form can offer the transcript more than its ideal height
        // during placement. Reproduce that proposal independently of the OS.
        let transcript = NSHostingController(rootView: HistoryTranscriptText(text: text))
        let size = transcript.sizeThatFits(in: CGSize(width: 600, height: 280))
        if lines <= 2 { #expect(size.height < 60) }
        if lines == 40 { #expect(abs(size.height - 280) < 1) }

        var card: CGRect?
        var player: CGRect?
        let root = Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Original").frame(height: 28)
                    HistoryTranscriptText(text: text)
                    Color.clear.frame(height: 86)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { player = $0 }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { card = $0 }
            }
        }.formStyle(.grouped)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: root)
        window.contentView = host
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        } while (card == nil || player == nil) && ContinuousClock.now < deadline
        let bounds = try #require(card)
        let controls = try #require(player)
        #expect(controls.height == 86)
        #expect(controls.maxY <= bounds.maxY + 1)
        #expect(bounds.height < (lines <= 2 ? 205 : 430))
        if lines == 40 { #expect(bounds.height >= 400) }
    }
}
#endif
