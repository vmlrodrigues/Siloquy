import SwiftUI

extension Color {
    static let ember = Color(red: 1, green: 0.405, blue: 0.19)
    static let ink = Color(red: 0.13, green: 0.116, blue: 0.106)
    static let paper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.105, green: 0.096, blue: 0.09, alpha: 1)
            : UIColor(red: 0.988, green: 0.975, blue: 0.954, alpha: 1)
    })
    static let card = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.16, green: 0.148, blue: 0.137, alpha: 1) : .white
    })
}

extension Font {
    static let editorial = Font.system(.largeTitle, design: .serif, weight: .bold)
}

struct EmberMark: View {
    var body: some View {
        HStack(spacing: 2.6) {
            ForEach([10, 20, 28, 18, 8], id: \.self) { height in
                Capsule().frame(width: 3.5, height: CGFloat(height))
            }
        }
        .rotationEffect(.degrees(12))
        .foregroundStyle(Color.ember)
        .frame(width: 30, height: 30)
    }
}

struct Signature: View {
    var body: some View {
        HStack(spacing: 10) {
            EmberMark().accessibilityHidden(true)
            Text("Siloquy").font(.system(.title3, design: .rounded, weight: .bold)).tracking(-0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Decorative lines move only while recording. They never imply a measured input level.
struct EmberWave: View {
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion || !active)) { timeline in
            let time = active && !reduceMotion ? timeline.date.timeIntervalSinceReferenceDate * 3 : 0
            Canvas { canvas, size in
                for i in 0...23 {
                    let u = Double(i) / 23
                    var path = Path()
                    for step in 0...160 {
                        let t = Double(step) / 160
                        let amplitude = pow(sin(t * .pi), 1.65)
                        let angle = t * 9.2 + u * 3.2 + time
                        let y = sin(angle) * (0.69 + 0.3 * cos(10 * t + u * 3.8 + time / 2))
                        let p = CGPoint(x: t * size.width, y: (0.5 + 0.49 * amplitude * y) * size.height)
                        if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    canvas.stroke(path, with: .linearGradient(
                        Gradient(colors: [.clear, .ember.opacity(0.67), .ember, .ember.opacity(0.67), .clear]),
                        startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 0.95)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct PrimaryAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.ember.gradient, in: Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct ActionRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint)
                .frame(width: 26, height: 25)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct RecordControl: View {
    @EnvironmentObject private var model: DictationViewModel
    var practice = false
    var body: some View {
        let recording = model.session.recording
        ZStack {
            EmberWave(active: recording).frame(height: 155)
            Button {
                Task { await model.toggle(practice: practice) }
            } label: {
                ZStack {
                    Circle().fill(Color.paper).frame(width: 112, height: 112)
                    Circle().strokeBorder(Color.ember.opacity(0.28), lineWidth: 1.5).frame(width: 112, height: 112)
                    Circle().fill(Color.ember.gradient).frame(width: 94, height: 94)
                    if model.session.canToggle {
                        Image(systemName: recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 36, weight: .medium)).foregroundStyle(Color.ink)
                    } else { ProgressView().tint(.ink).controlSize(.large) }
                }
            }
            .buttonStyle(.plain)
            .disabled(!model.session.canToggle || model.preparing)
            .accessibilityLabel(recording ? "Stop dictation" : "Start dictation")
            .accessibilityIdentifier(practice ? "practice" : "record")
        }
        .sensoryFeedback(.start, trigger: recording) { _, now in now }
        // A normal stop may still need seconds to transcribe. Only the copy
        // completion should signal that it's time to paste.
        .sensoryFeedback(.stop, trigger: recording) { _, now in practice && !now }
    }
}

struct SessionLabel: View {
    @EnvironmentObject private var model: DictationViewModel
    var body: some View {
        HStack {
            switch model.session.phase {
            case .starting: Text("Starting…")
            case .recording:
                Text("Tap to stop")
                Text(model.session.startTime, style: .timer).monospacedDigit().fixedSize()
            case .transcribing: Text("Transcribing…")
            case .refining: Text("Refining…")
            case .finishing: Text("Finishing…")
            case .idle: Text("Tap to dictate")
            }
        }.font(.headline)
        if model.nearingLimit {
            Text(model.session.source == .practice
                 ? "Practice ends at \(NanoRecordingLimit.stopTime)."
                 : "At \(NanoRecordingLimit.stopTime), the original will be saved to History without copying.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

struct OpenSettings: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
    }
}
