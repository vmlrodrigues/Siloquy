#if SILOQUY_REDESIGN
import AppKit
import SwiftData

/// The only reliable copy may be in memory. Require an explicit choice
/// before copying and keep the words available after a failed copy.
@MainActor
enum UnsavedDictation {
    static func offer(_ text: String, title: String, copyLabel: String = "Copy") {
        decide(text, chooseCopy: { retry in
            let alert = NSAlert()
            alert.messageText = retry ? "Couldn’t copy the text. Try again." : title
            alert.informativeText = "This text may not be available in History. Copy it now to keep it."
            alert.addButton(withTitle: copyLabel)
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal() == .alertFirstButtonReturn
        }, copy: ClipboardManager.copyToClipboard)
    }

    static func decide(_ text: String, chooseCopy: (Bool) -> Bool, copy: (String) -> Bool) {
        var retry = false
        while chooseCopy(retry) {
            if copy(text) { return }
            retry = true
        }
    }
}

/// A failed translation has no automatic paste result. Only the person who
/// dictated can decide whether the original belongs in the destination.
struct TranslationRecovery {
    let original: String
    let input: String
    let action: CustomPrompt
    let sourceLanguage: DictationLanguage?
    let languageCode: String?
    var limit: WritingLimit?

    init?(requested: Bool, original: String, input: String, action: CustomPrompt?,
          sourceLanguage: DictationLanguage?, languageCode: String?) {
        guard requested, let action, action.isTranslation else { return nil }
        self.original = original
        self.input = input
        self.action = action
        self.sourceLanguage = sourceLanguage
        self.languageCode = languageCode
    }

    @MainActor static func openSetup() {
        WindowManager.shared.showMainWindow(at: ViewType.enhancement.rawValue)
    }

    @MainActor
    func offer(using service: AIEnhancementService, savedItem: Transcription?) {
        let available = service.getAIService()?.gemmaService.needsSetup == false
        let title = limit.map { "Nothing was pasted. \($0.advice)" }
            ?? (available ? "Translation failed. Nothing was pasted." : "Translation needs Gemma. Nothing was pasted.")
        guard let item = savedItem else {
            // The only copy must not expire in a toast. Release the recorder
            // and its working WAV before asking what to do with the words.
            Task { @MainActor in
                UnsavedDictation.offer(original, title: title, copyLabel: "Copy original")
                if !available && limit == nil { Self.openSetup() }
            }
            return
        }
        guard item.modelContext != nil, !item.isDeleted, item.historyRawText == original else { return }
        let expected = item.historyVersion
        let primary: (label: String, action: () -> Void)
        if limit != nil {
            // A second attempt would use exactly the same oversized input.
            primary = ("Copy original", {
                guard isCurrent(item, expected: expected) else { return }
                let copied = ClipboardManager.copyToClipboard(original)
                Task { @MainActor in
                    NotificationManager.shared.showNotification(
                        context: .recordingResult,
                        title: copied ? "Copied. Press ⌘V to paste." : "Couldn’t copy the dictation.",
                        type: copied ? .success : .error
                    )
                }
            })
        } else {
            primary = (available ? "Retry" : "Set up", {
                guard available else { Self.openSetup(); return }
                Task { @MainActor in
                    let result = await retryTranslation(using: service, item: item, expected: expected)
                    present(result, using: service, item: item)
                }
            })
        }
        // Keep the original in the transient notification only. In particular,
        // never fetch the latest History row, which may be unrelated or gone.
        NotificationManager.shared.showNotification(
            context: .recordingResult,
            title: title, type: .warning, duration: 12, actionButton: primary,
            secondaryButton: limit != nil && !DictationAccess.read().allowed ? nil : ("Paste original", {
                guard isCurrent(item, expected: expected) else { return }
                CursorPaster.pasteAtCursor(original)
            })
        )
    }

    @MainActor
    private func isCurrent(_ item: Transcription, expected: Transcription.HistoryVersion) -> Bool {
        item.modelContext != nil && !item.isDeleted && item.historyRawText == original && item.historyVersion == expected
    }

    enum RetryResult: Equatable {
        case saved(Transcription.HistoryVersion)
        case unsaved(String)
        case limited(WritingLimit)
        case failed
        case cancelled
    }

    @MainActor
    private func present(_ result: RetryResult, using service: AIEnhancementService, item: Transcription) {
        switch result {
        case .unsaved(let translated):
            UnsavedDictation.offer(translated, title: "Couldn’t save the translation in History.",
                                   copyLabel: "Copy translation")
        case .saved(let update):
            // Focus may have changed while Gemma ran. Require a fresh gesture.
            NotificationManager.shared.showNotification(
                context: .recordingResult,
                title: "Translation ready.", type: .success, duration: 12,
                actionButton: ("Paste translation", {
                    guard isCurrent(item, expected: update), let text = update.text else { return }
                    CursorPaster.pasteAtCursor(text)
                })
            )
        case .limited(let reason):
            var recovery = self
            recovery.limit = reason
            recovery.offer(using: service, savedItem: item)
        case .failed:
            offer(using: service, savedItem: item)
        case .cancelled:
            break
        }
    }

    @MainActor
    func retryTranslation(using service: AIEnhancementService, item: Transcription,
                          expected: Transcription.HistoryVersion) async -> RetryResult {
        guard !Task.isCancelled, isCurrent(item, expected: expected) else { return .cancelled }
        if let limit { return .limited(limit) }
        let (translated, duration, name): (String, TimeInterval, String?)
        do {
            (translated, duration, name) = try await service.enhance(
                input, transcriptionLanguageCode: languageCode, prompt: action, sourceLanguage: sourceLanguage
            )
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled, isCurrent(item, expected: expected) else { return .cancelled }
            if let reason = error as? WritingLimit { return .limited(reason) }
            return .failed
        }
        guard !Task.isCancelled else { return .cancelled }
        let update = Transcription.HistoryVersion(
            text: translated, model: GemmaService.e4b.displayName, prompt: name,
            duration: duration, languageID: sourceLanguage?.id
        )
        do {
            // A deleted or edited row supersedes this request. Only a
            // failed save should surface the translated text for copying.
            guard try item.replaceHistoryVersion(expected, with: update, raw: original, files: .shared) else {
                return .cancelled
            }
            return .saved(update)
        } catch {
            return .unsaved(translated)
        }
    }
}
#endif
