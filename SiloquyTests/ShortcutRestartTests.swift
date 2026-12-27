#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct ShortcutRestartTests {
    @Test func neverQuitWhenRecoveredOrWhenTheHelperCannotStart() {
        var events = [String]()
        func attempt(needed: Bool, fails: Bool) -> ShortcutRestart.Blocker? {
            ShortcutRestart.perform(stillNeeded: { needed }, check: { nil }, schedule: {
                events.append("schedule")
                if fails { throw CocoaError(.fileNoSuchFile) }
            }, quit: { events.append("quit") })
        }
        #expect(attempt(needed: false, fails: false) == nil)
        #expect(events.isEmpty)
        #expect(attempt(needed: true, fails: true) == .launch)
        #expect(events == ["schedule"])
        #expect(attempt(needed: true, fails: false) == nil)
        #expect(events == ["schedule", "schedule", "quit"])
    }

    @Test func protectsActiveWorkAndUnsavedTranscripts() {
        let cases: [ShortcutRestart.Blocker] = [.recording, .results, .files, .models]
        for item in cases {
            let result = ShortcutRestart.perform(stillNeeded: { true }, check: {
                ShortcutRestart.blocker(recording: item == .recording, temporaryResults: item == .results,
                                        files: item == .files, models: item == .models)
            }, schedule: { Issue.record("Scheduled a restart during work") }, quit: { Issue.record("Quit during work") })
            #expect(result == item)
        }
        #expect(ShortcutRestart.blocker(recording: false, temporaryResults: false, files: false, models: false) == nil)
    }

    @Test nonisolated func helperWaitsForExitAndPassesTheExactBundlePath() throws {
        // A harmless process stands in for the old instance. Never open
        // or terminate an app, even if the production command changes.
        let old = Process()
        old.executableURL = URL(fileURLWithPath: "/bin/cat")
        let input = Pipe()
        old.standardInput = input
        old.standardOutput = FileHandle.nullDevice
        try old.run()
        var inputClosed = false
        defer {
            if !inputClosed { input.fileHandleForWriting.closeFile() }
            old.waitUntilExit()
        }
        let url = URL(fileURLWithPath: "/Applications/Someone’s 'Dev' $HOME & Test.app")
        let process = ShortcutRestart.relauncher(bundle: url, pid: old.processIdentifier)
        var arguments = try #require(process.arguments)
        try #require(arguments.count == 5)
        #expect(arguments.suffix(2) == [String(old.processIdentifier), url.path])
        #expect(!arguments[1].contains(url.path))
        try #require(arguments[1].hasSuffix("exec /usr/bin/open \"$2\""))
        arguments[1] = arguments[1].replacingOccurrences(of: "/usr/bin/open", with: "/bin/echo")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        Thread.sleep(forTimeInterval: 0.2)
        #expect(process.isRunning)
        input.fileHandleForWriting.closeFile()
        inputClosed = true
        old.waitUntilExit()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        #expect(String(decoding: bytes, as: UTF8.self) == url.path + "\n")
    }
}
#endif
