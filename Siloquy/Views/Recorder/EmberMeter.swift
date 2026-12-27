#if SILOQUY_REDESIGN
import SwiftUI

struct EmberMeter: View {
    @ObservedObject var recorder: Recorder
    let state: RecordingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state == .recording {
            EmberWaveform(input: recorder.audioMeter, reduceMotion: reduceMotion)
        } else if reduceMotion {
            EmberWaveform(input: nil)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                EmberWaveform(input: nil)
                    .opacity(0.7 + 0.25 * sin(context.date.timeIntervalSinceReferenceDate * 4))
            }
        }
    }
}

/// Siloquy's five strokes, driven by the already smoothed average and peak
/// microphone levels. Silence collapses the mark instead of faking activity.
struct EmberWaveform: View {
    let input: AudioMeter?
    var reduceMotion = false
    static let profile: [CGFloat] = [9, 17, 24, 15, 8]

    // Keep the strokes stationary with Reduce Motion. Their brightness follows
    // the smoothed microphone level so a muted mic still looks quiet.
    var opacity: Double {
        guard reduceMotion, let input else { return 1 }
        let level = input.averagePower.isFinite ? input.averagePower : 0
        return 0.35 + 0.65 * min(1, max(0, level * 2))
    }

    static func height(at index: Int, input: AudioMeter?) -> CGFloat {
        let height = profile[index]
        guard let input else { return height }
        let average = input.averagePower.isFinite ? input.averagePower : 0
        let peak = input.peakPower.isFinite ? input.peakPower : 0
        let level = index.isMultiple(of: 2) ? peak : average
        return 3.5 + (height - 3.5) * CGFloat(min(1, max(0, level * 1.35)))
    }

    var body: some View {
        HStack(spacing: 2.2) {
            ForEach(Self.profile.indices, id: \.self) { index in
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 1, green: 0.70, blue: 0.46),
                                                  .ember, Color(red: 0.98, green: 0.34, blue: 0.12)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 3.4, height: Self.height(at: index, input: reduceMotion ? nil : input))
            }
        }
        .rotationEffect(.degrees(12))
        .shadow(color: Color.ember.opacity(0.24), radius: 4)
        .opacity(opacity)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }
}
#endif
