#if SILOQUY_REDESIGN
import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import Testing
@testable import Siloquy

@MainActor
struct DevShortcutRecorderTests {
    private func event(_ code: Int, flags: NSEvent.ModifierFlags = [],
                       type: NSEvent.EventType = .keyDown, repeatKey: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                      isARepeat: repeatKey, keyCode: UInt16(code)))
    }

    @Test func cancellingAndInvalidInputPreserveTheOldBinding() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let recorder = ShortcutRecorderModel(settings: settings)
        defer { recorder.cancel() }
        let original = try #require(settings.shortcut(for: .primaryRecording))

        recorder.start(action: .primaryRecording)
        let escape = try event(kVK_Escape)
        #expect(recorder.handleRecordingEvent(escape))
        #expect(!recorder.isRecording)
        #expect(recorder.errorMessage == nil)
        #expect(settings.shortcut(for: .primaryRecording) == original)

        var invalid = try [event(kVK_ANSI_H, flags: [.shift, .command]),
                        event(kVK_ANSI_V, flags: .command), event(kVK_ANSI_LeftBracket, flags: .command),
                        event(kVK_ANSI_A)]
        #if LOCAL_BUILD
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICERCMDKEYMASK))
        invalid.append(try event(kVK_ANSI_R, flags: right))
        #endif
        for key in invalid {
            recorder.start(action: .primaryRecording)
            #expect(recorder.handleRecordingEvent(key))
            #expect(recorder.errorMessage != nil)
            #expect(!recorder.isRecording)
            #expect(settings.shortcut(for: .primaryRecording) == original)
            recorder.errorMessage = nil
        }
        #expect(!settings.hasOverrides)

        // The custom prompt editor no longer reserves Command-Return.
        recorder.start(action: .primaryRecording)
        let chord = try event(kVK_Return, flags: .command)
        #expect(recorder.handleRecordingEvent(chord))
        #expect(settings.shortcut(for: .primaryRecording) == .key(keyCode: UInt16(kVK_Return), modifierFlags: .command))
    }

    @Test func changeOneShortcutAtATimeAndSaveOnlyCompletedGestures() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let recorder = ShortcutRecorderModel(settings: settings)
        defer { recorder.cancel() }

        recorder.start(action: .secondaryRecording)
        let down = try event(kVK_RightControl, flags: .control, type: .flagsChanged)
        let up = try event(kVK_RightControl, type: .flagsChanged)
        #expect(recorder.handleRecordingEvent(down))
        #expect(!settings.hasOverrides)
        #expect(recorder.handleRecordingEvent(up))
        #expect(settings.shortcut(for: .secondaryRecording) == .modifierOnly(keyCode: UInt16(kVK_RightControl), modifierFlags: .control))

        recorder.start(action: .pasteLastTranscription)
        recorder.start(action: .pasteLastEnhancement)
        let repeated = try event(kVK_ANSI_R, flags: [.command, .shift], repeatKey: true)
        let key = try event(kVK_ANSI_R, flags: [.command, .shift])
        #expect(recorder.handleRecordingEvent(repeated))
        #expect(recorder.isRecording)
        #expect(recorder.handleRecordingEvent(key))
        #expect(!recorder.handleRecordingEvent(key))
        let reopened = DevShortcutSettings(defaults: defaults)
        #expect(reopened.shortcut(for: .pasteLastTranscription) == nil)
        #expect(reopened.shortcut(for: .pasteLastEnhancement) == .key(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.command, .shift]))
    }
}
#endif
