#if DEBUG && targetEnvironment(simulator)
import Foundation

extension DiagnosticSessions {
    /// Fabricated values for interface tests only. These are not benchmarks.
    func seedForUITests(multipleGroups: Bool) {
        let t = ContinuousClock.now
        let date = Date.now
        if multipleGroups {
            var refined = DictationTimer(id: UUID(), model: .apple, language: .british, route: .app,
                                         mode: .refined, now: t, date: date.addingTimeInterval(-720))
            refined.started(at: t + .milliseconds(150))
            refined.stopped(at: t + .seconds(6))
            refined.recognizing(at: t + .seconds(6))
            refined.rawReady(at: t + .milliseconds(6100))
            refined.refining(at: t + .milliseconds(6110))
            refined.refined(success: true, at: t + .milliseconds(6800))
            refined.saved(at: date.addingTimeInterval(-713))
            refined.copied(at: t + .milliseconds(6850))
            record(refined, stage: .ready, at: t + .seconds(7))
        }
        for i in 0..<9 {
            let engine = SpeechEngine.allCases[i % 3]
            let began = date.addingTimeInterval(Double(i - 9) * 60)
            let id = UUID()
            var timer = DictationTimer(id: id, model: engine, language: .australian, route: .shortcut,
                                       mode: .original, now: t, date: began)
            timer.started(at: t + .milliseconds(100))
            let stop = t + .milliseconds(10100 + (i % 3) * 200)
            timer.stopped(at: stop)
            let delay = 400 + (i % 3) * 200 + (i / 3) * 20
            if engine == .apple {
                timer.recognizing(at: stop + .milliseconds(50))
            } else {
                let load = i < 3 ? 0.25 : nil
                timer.recognized(loadTime: load, recognitionTime: Double(delay) / 1000 - (load ?? 0) - 0.05)
            }
            let text = stop + .milliseconds(delay)
            timer.rawReady(at: text)
            timer.saved(at: began.addingTimeInterval(11))
            record(timer, stage: .handoff, at: text + .milliseconds(40))
            confirm(id, at: text + .milliseconds(150))
        }
    }
}
#endif
