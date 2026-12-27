#if LOCAL_BUILD && SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct ParakeetTrialSessionTests {
    @Test func oneTakePerLanguageKeepsTheCorrectResultsUntilCleared() async throws {
        let trial = ParakeetTrial { variant in
            { _, _ in variant.rawValue }
        }
        let session = ParakeetTrialSession(trial: trial)
        defer { session.close() }
        session.prepare()
        await session.compare([0.1, 0.3])
        #expect(session.results[.english]?.count == 3)
        #expect(session.results[.english]?[.english]?.text == "english")
        session.select(.portuguese)
        #expect(session.variants == [.original, .revised])
        await session.compare([0.1, 0.2])
        #expect(session.results[.portuguese]?.count == 2)
        #expect(session.results[.portuguese]?[.english] == nil)
        #expect(session.results[.portuguese]?[.revised]?.text == "revised")
        session.select(.english)
        #expect(session.results[.english]?[.original]?.text == "original")
        session.clear()
        #expect(session.results.isEmpty)
    }

    @Test func failedCandidateIsNeverSubstitutedWithTheOriginal() async {
        let trial = ParakeetTrial { variant in
            guard variant != .revised else { throw CocoaError(.fileReadCorruptFile) }
            return { _, _ in "Only the original" }
        }
        let session = ParakeetTrialSession(trial: trial)
        session.select(.portuguese)
        session.prepare()
        await session.compare([0.2])
        #expect(session.unavailable == [.revised])
        #expect(session.results[.portuguese]?[.original]?.text == "Only the original")
        #expect(session.results[.portuguese]?[.revised] == nil)
        session.close()
        #expect(session.results.isEmpty)
    }

    @Test func portugueseChangesOnlyMarkWordsThatDifferBetweenEncoders() async {
        let trial = ParakeetTrial { variant in
            { _, _ in variant == .revised ? "Até amanhã, José." : "Até terça, José." }
        }
        let session = ParakeetTrialSession(trial: trial)
        defer { session.close() }
        session.select(.portuguese)
        await session.compare([0.2])
        let shown = session.transcript(.revised, "Até amanhã, José.")
        #expect(String(shown.characters) == "Até amanhã, José.")
        #expect(shown.runs.count == 3)
        #expect(session.transcript(.english, "Until Friday").runs.count == 1)
    }
}
#endif
