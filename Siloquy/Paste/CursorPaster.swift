import Foundation
import AppKit
import os

class CursorPaster {
    private typealias ClipboardItemSnapshot = [(NSPasteboard.PasteboardType, Data)]
    private typealias ClipboardSnapshot = [ClipboardItemSnapshot]
    private static let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "CursorPaster")

    enum PasteResult: Equatable {
        case commandPosted
        case commandNotPosted
        case manualCopy(String)

        var didPostPasteCommand: Bool {
            self == .commandPosted
        }

        var manualCopyReason: String {
            if case let .manualCopy(reason) = self { return reason }
            return "Couldn’t paste automatically."
        }
    }

    private static let prePasteDelay: TimeInterval = 0.10
    private static let pasteShortcutEventDelay: TimeInterval = 0.01
    private static let minimumClipboardRestoreDelay: TimeInterval = 0.25

    #if SILOQUY_REDESIGN
    @MainActor private static let restoration = Restoration()

    /// Only the most recent owner can restore. A second paste inherits the
    /// first snapshot unless another app (or the user) changed the clipboard.
    @MainActor final class Restoration {
        private var pending: (id: String, count: Int, original: ClipboardSnapshot)?
        var hasPendingSnapshot: Bool { pending != nil }

        func prepare(_ text: String, on board: NSPasteboard, id: String) -> Bool {
            let count = board.changeCount
            let original: ClipboardSnapshot
            if let pending, CursorPaster.pasteboardStillOwnedByPasteSession(
                board, changeCount: pending.count, sessionID: pending.id
            ) {
                original = pending.original
            } else {
                original = CursorPaster.snapshotClipboard(from: board)
            }
            guard board.changeCount == count else { return false }
            let item = NSPasteboardItem()
            guard item.setString(text, forType: .string),
                  item.setString(id, forType: ClipboardManager.pasteSessionType) else { return false }
            ClipboardManager.markTransient(item)
            board.clearContents()
            guard board.writeObjects([item]) else {
                pending = nil
                if board.pasteboardItems?.isEmpty != false { write(original, to: board) }
                return false
            }
            pending = (id, board.changeCount, original)
            return true
        }

        func restore(on board: NSPasteboard, id: String? = nil) {
            guard let pending, id == nil || pending.id == id else { return }
            self.pending = nil
            guard CursorPaster.pasteboardStillOwnedByPasteSession(
                board, changeCount: pending.count, sessionID: pending.id
            ) else { return }
            board.clearContents()
            write(pending.original, to: board)
        }

        private func write(_ snapshot: ClipboardSnapshot, to board: NSPasteboard) {
            if !snapshot.isEmpty { board.writeObjects(CursorPaster.pasteboardItems(from: snapshot)) }
        }
    }

    @MainActor static func restoreBeforeQuit() {
        restoration.restore(on: .general)
    }

    // Dictation decides how to offer Copy after the final History save.
    // History and Paste Last still offer Copy immediately.
    @MainActor static func deliverDictation(_ text: String, shouldCancel: () -> Bool) async -> PasteResult {
        await performPasteSession(text, offerCopy: false, shouldCancel: shouldCancel)
    }
    #endif

    static func pasteAtCursor(_ text: String) {
        Task {
            let pasteTask = await MainActor.run {
                startPasteAtCursor(text)
            }
            _ = await pasteTask.value
        }
    }

    @MainActor
    @discardableResult
    static func startPasteAtCursor(_ text: String) -> Task<PasteResult, Never> {
        Task { @MainActor in
            await performPasteSession(text)
        }
    }

    @MainActor
    static func pasteAtCursorAndWaitUntilPosted(_ text: String) async -> PasteResult {
        await startPasteAtCursor(text).value
    }

    @MainActor
    private static func performPasteSession(_ text: String, offerCopy: Bool = true,
                                            shouldCancel: () -> Bool = { false }) async -> PasteResult {
        func failed(_ reason: String) -> PasteResult {
            guard !shouldCancel() else { return .commandNotPosted }
            guard offerCopy else { return .manualCopy(reason) }
            offerManualCopy(text, reason: reason, context: .recording)
            return .commandNotPosted
        }
        guard !shouldCancel() else { return .commandNotPosted }
        return await withPasteAccess(.read(), denied: failed) {
            await prepareAndPost(text, shouldCancel: shouldCancel, failed: failed)
        }
    }

    // Leave the clipboard untouched until the user explicitly chooses Copy.
    @MainActor
    static func withPasteAccess(_ access: DictationAccess, denied: (String) -> PasteResult,
                                perform: () async -> PasteResult) async -> PasteResult {
        guard access.allowed else {
            return denied(access.limited ? "Limited access prevents automatic paste." : "Automatic paste is off.")
        }
        return await perform()
    }

    @MainActor
    private static func prepareAndPost(_ text: String, shouldCancel: () -> Bool,
                                       failed: (String) -> PasteResult) async -> PasteResult {
        let pasteboard = NSPasteboard.general
        let shouldRestoreClipboard = UserDefaults.standard.bool(forKey: "restoreClipboardAfterPaste")
        let sessionID = UUID().uuidString
        #if SILOQUY_REDESIGN
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .commandNotPosted }
        let prepared = shouldRestoreClipboard
            ? restoration.prepare(text, on: pasteboard, id: sessionID)
            : ClipboardManager.copyToClipboard(text)
        #else
        let originalChangeCount = pasteboard.changeCount
        let savedContents = shouldRestoreClipboard ? snapshotClipboard(from: pasteboard) : []
        let prepared = pasteboard.changeCount == originalChangeCount && ClipboardManager.setClipboard(
            text,
            transient: shouldRestoreClipboard,
            sessionID: shouldRestoreClipboard ? sessionID : nil
        )
        #endif
        guard prepared else {
            logger.error("Failed to prepare clipboard for paste")
            return failed("Couldn’t prepare the clipboard.")
        }

        let preparedChangeCount = pasteboard.changeCount
        await wait(prePasteDelay)

        #if SILOQUY_REDESIGN
        func stillCurrent() -> Bool {
            guard !shouldCancel(), !Task.isCancelled, pasteboard.changeCount == preparedChangeCount else { return false }
            return !shouldRestoreClipboard || pasteboard.string(forType: ClipboardManager.pasteSessionType) == sessionID
        }
        guard stillCurrent() else {
            restoration.restore(on: pasteboard, id: sessionID)
            return failed("Clipboard changed before paste.")
        }
        let pasteResult = await pasteFromClipboard(whileCurrent: stillCurrent)
        guard pasteResult.didPostPasteCommand else {
            restoration.restore(on: pasteboard, id: sessionID)
            return failed("Couldn’t paste automatically.")
        }
        #else
        guard pasteboard.changeCount == preparedChangeCount else {
            return failed("Clipboard changed before paste.")
        }
        let pasteResult = await pasteFromClipboard()
        if !pasteResult.didPostPasteCommand {
            offerManualCopy(text, reason: "Couldn’t paste automatically.")
        }
        #endif
        if shouldRestoreClipboard {
            #if SILOQUY_REDESIGN
            let delay = max(UserDefaults.standard.double(forKey: "clipboardRestoreDelay"), minimumClipboardRestoreDelay)
            Task { @MainActor in
                await wait(min(60, delay))
                restoration.restore(on: pasteboard, id: sessionID)
            }
            #else
            scheduleClipboardRestore(
                savedContents,
                changeCount: preparedChangeCount,
                sessionID: sessionID,
                on: pasteboard
            )
            #endif
        }

        return pasteResult
    }

    @MainActor
    static func offerManualCopy(_ text: String, reason: String, rawFallback: Bool = false,
                                context: NotificationManager.Context = .general) {
        NotificationManager.shared.showNotification(
            context: context,
            title: reason,
            type: rawFallback ? .warning : .info,
            duration: 10,
            actionButton: (rawFallback ? "Copy original" : "Copy", {
                let copied = ClipboardManager.copyToClipboard(text)
                Task { @MainActor in
                    NotificationManager.shared.showNotification(
                        context: context,
                        title: copied ? "Copied. Press ⌘V to paste." : "Couldn’t copy the dictation.",
                        type: copied ? .success : .error
                    )
                }
            })
        )
    }

    private static func snapshotClipboard(from pasteboard: NSPasteboard) -> ClipboardSnapshot {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                if let data = item.data(forType: type) {
                    return (type, data)
                }
                return nil
            }
        }
    }

    #if !SILOQUY_REDESIGN
    private static func scheduleClipboardRestore(
        _ savedContents: ClipboardSnapshot,
        changeCount: Int,
        sessionID: String,
        on pasteboard: NSPasteboard
    ) {
        let delay = max(
            UserDefaults.standard.double(forKey: "clipboardRestoreDelay"),
            minimumClipboardRestoreDelay
        )

        Task { @MainActor in
            await wait(delay)
            guard pasteboardStillOwnedByPasteSession(pasteboard, changeCount: changeCount, sessionID: sessionID) else {
                return
            }
            pasteboard.clearContents()
            if !savedContents.isEmpty {
                pasteboard.writeObjects(pasteboardItems(from: savedContents))
            }
        }
    }

    #endif

    private static func pasteboardStillOwnedByPasteSession(
        _ pasteboard: NSPasteboard,
        changeCount: Int,
        sessionID: String
    ) -> Bool {
        pasteboard.changeCount == changeCount &&
            pasteboard.string(forType: ClipboardManager.pasteSessionType) == sessionID
    }

    private static func pasteboardItems(from snapshot: ClipboardSnapshot) -> [NSPasteboardItem] {
        snapshot.map { itemSnapshot in
            let item = NSPasteboardItem()
            for (type, data) in itemSnapshot {
                item.setData(data, forType: type)
            }
            return item
        }
    }


    // Posts Cmd+V via CGEvent without modifying the active input source.
    @MainActor
    private static func pasteFromClipboard(whileCurrent: () -> Bool = { true }) async -> PasteResult {
        guard DictationAccess.read().allowed else {
            logger.error("macOS did not allow simulated keystrokes for paste")
            return .commandNotPosted
        }

        let source = CGEventSource(stateID: .privateState)
        #if SILOQUY_REDESIGN
        guard let key = Shortcut.commandPasteKey() else { return .commandNotPosted }
        #else
        let key: UInt16 = 0x09
        #endif

        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) else {
            logger.error("Failed to create Cmd+V keyboard events")
            return .commandNotPosted
        }

        cmdDown.flags = .maskCommand
        vDown.flags   = .maskCommand
        vUp.flags     = .maskCommand

        #if SILOQUY_REDESIGN
        return await postPaste(whileCurrent: whileCurrent,
                               commandDown: { cmdDown.post(tap: .cghidEventTap) },
                               pasteDown: { vDown.post(tap: .cghidEventTap) },
                               pasteUp: { vUp.post(tap: .cghidEventTap) },
                               commandUp: { cmdUp.post(tap: .cghidEventTap) })
        #else
        cmdDown.post(tap: .cghidEventTap)
        await wait(pasteShortcutEventDelay)
        vDown.post(tap: .cghidEventTap)
        await wait(pasteShortcutEventDelay)
        vUp.post(tap: .cghidEventTap)
        await wait(pasteShortcutEventDelay)
        cmdUp.post(tap: .cghidEventTap)

        return .commandPosted
        #endif
    }

    #if SILOQUY_REDESIGN
    @MainActor static func postPaste(whileCurrent: () -> Bool, commandDown: () -> Void,
                                     pasteDown: () -> Void, pasteUp: () -> Void,
                                     commandUp: () -> Void) async -> PasteResult {
        guard whileCurrent() else { return .commandNotPosted }
        commandDown()
        defer { commandUp() }
        await wait(pasteShortcutEventDelay)
        // A user copy or a newer dictation can win during the Command-down delay.
        guard whileCurrent() else { return .commandNotPosted }
        pasteDown()
        await wait(pasteShortcutEventDelay)
        pasteUp()
        await wait(pasteShortcutEventDelay)
        return .commandPosted
    }
    #endif

    private static func wait(_ seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        let nanoseconds = UInt64(seconds * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
    }
}
