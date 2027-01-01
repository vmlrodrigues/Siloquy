#if SILOQUY_REDESIGN
import SwiftUI

/// The same recorder sits against the camera or floats above the Dock.
/// Only the meter subscribes to the microphone's high-frequency updates.
struct EmberRecorder: View {
    let state: RecordingState
    @ObservedObject var readout: RecorderReadout
    let recorder: Recorder
    let placement: EmberPlacement

    @EnvironmentObject private var enhancement: AIEnhancementService
    @EnvironmentObject private var gemma: GemmaService
    @ObservedObject private var languages = DictationLanguageManager.shared
    @AppStorage("showLiveTextPreview") private var showWords = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsPrompts = false
    @State private var buttonHovered = false
    @State private var menuHovered = false
    @State private var dismissal: Task<Void, Never>?

    var body: some View {
        if state != .idle && state != .busy {
            let prompt = enhancement.output(for: state)
            let output = EmberOutput(source: languages.current, prompt: prompt,
                                     needsSetup: state == .recording && prompt != nil && gemma.needsSetup)
            let words = showWords && state == .recording ? EmberCaption.tail(readout.transcript) : ""
            EmberSurface(placement: placement, state: state, output: output, words: words,
                         waitingForMic: readout.waitingForMic, reduceMotion: reduceMotion) {
                EmberMeter(recorder: recorder, state: state)
            } duration: {
                if state == .recording {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        timer
                    }
                } else if state != .starting {
                    timer
                }
            } button: {
                Button {
                    showsPrompts = true
                } label: {
                    EmberOutputLabel(output: output, highlighted: buttonHovered || showsPrompts)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Output for this dictation")
                .accessibilityValue(output.description)
                .onHover {
                    buttonHovered = $0
                    updateMenu()
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: words.isEmpty)
            // Anchor to the whole recorder so the popover clears both lines of text.
            .popover(isPresented: $showsPrompts, arrowEdge: placement.isNotch ? .bottom : .top) {
                EnhancementPromptPopover()
                    .environmentObject(enhancement)
                    .onHover {
                        menuHovered = $0
                        updateMenu()
                    }
            }
            .onChange(of: state) { _, new in
                if new != .recording { closeMenu() }
            }
            .onDisappear { closeMenu() }
        }
    }

    private var timer: some View {
        let elapsed = readout.elapsed()
        return Text(elapsed)
            .accessibilityLabel(state == .recording ? "Recording" : "Duration")
            .accessibilityValue(elapsed)
    }

    private func closeMenu() {
        dismissal?.cancel()
        dismissal = nil
        showsPrompts = false
        buttonHovered = false
        menuHovered = false
    }

    private func updateMenu() {
        dismissal?.cancel()
        guard state == .recording else { return }
        if buttonHovered || menuHovered {
            showsPrompts = true
        } else if showsPrompts {
            dismissal = Task { @MainActor in
                // Allow the pointer to cross the caption between the button and menu.
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { showsPrompts = false }
            }
        }
    }
}

extension Color {
    static let ember = Color(red: 1, green: 0.56, blue: 0.32)
}

private struct EmberMicSpinner: View {
    var body: some View {
        // Only advance the arc. A repeating view animation can also animate
        // the indicator's position as the recorder settles into its frame.
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            let turn = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85
            Circle().trim(from: 0, to: 0.74)
                .stroke(Color.ember, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(360 * turn))
        }
        .frame(width: 14, height: 14)
    }
}

struct EmberSurface<Meter: View, DurationLabel: View, OutputButton: View>: View {
    let placement: EmberPlacement
    let state: RecordingState
    let output: EmberOutput
    let words: String
    var waitingForMic = false
    var reduceMotion = false
    @ViewBuilder let meter: () -> Meter
    @ViewBuilder let duration: () -> DurationLabel
    @ViewBuilder let button: () -> OutputButton

    private var expanded: Bool { !words.isEmpty || output.warning != nil }

    @ViewBuilder private var indicator: some View {
        if state == .starting && waitingForMic {
            if reduceMotion {
                Image(systemName: "hourglass").foregroundStyle(Color.ember)
            } else {
                EmberMicSpinner()
            }
        } else {
            meter()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if expanded && !placement.isNotch { caption }
            controls
            if expanded && placement.isNotch { caption }
        }
        .frame(width: placement.width(expanded: expanded, output: output))
        .foregroundStyle(.white)
        .background { backdrop }
        .environment(\.colorScheme, .dark)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            HStack(spacing: 9) {
                indicator
                    .frame(width: 26, height: 26)
                    .accessibilityHidden(true)
                duration()
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.74)
            }
            .padding(.leading, placement.isNotch ? 18 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(width: placement.gap)

            Group {
                if let status = output.status(for: state, waitingForMic: waitingForMic) {
                    EmberStatusLabel(title: status)
                } else {
                    button()
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .padding(.trailing, EmberPlacement.outputTrailingInset)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, placement.isNotch ? EmberPlacement.shoulder : 0)
        .frame(height: placement.rowHeight)
        .padding(.bottom, expanded && !placement.isNotch ? 4 : 0)
    }

    private var caption: some View {
        Group {
            if let warning = output.warning {
                VStack(alignment: placement.isNotch ? .center : .leading, spacing: 4) {
                    Text(warning)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.ember)
                        .accessibilityHidden(true) // Included in the output button’s value.
                    if !words.isEmpty {
                        Text(verbatim: words)
                            .font(.system(size: 15))
                            .truncationMode(.head)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: placement.isNotch ? .center : .leading)
            } else {
                EmberCaption(words: words, centered: placement.isNotch)
            }
        }
        .padding(.horizontal, placement.isNotch ? EmberPlacement.shoulder + 16 : 17)
        .padding(.top, placement.isNotch ? 5 : 15)
        .padding(.bottom, placement.isNotch ? 15 : 6)
        .transition(.opacity)
    }

    @ViewBuilder private var backdrop: some View {
        if placement.isNotch {
            NotchShape(topCornerRadius: EmberPlacement.shoulder, bottomCornerRadius: expanded ? 21 : 16)
                .fill(.black)
                .shadow(color: .black.opacity(0.26), radius: 6, y: 4)
        } else {
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            shape
                .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.18, blue: 0.16),
                                              Color(red: 0.09, green: 0.085, blue: 0.08)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 7, y: 5)
                .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
        }
    }
}

struct EmberStatusLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Color.ember)
            .padding(.trailing, 5)
    }
}

struct EmberOutputLabel: View {
    let output: EmberOutput
    let highlighted: Bool

    var body: some View {
        let color: Color = output.prompt == nil ? .white : .ember
        HStack(spacing: 5) {
            Text(output.label).font(.system(size: 12.5, weight: .medium))
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                .opacity(0.8).accessibilityHidden(true)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(color.opacity(highlighted ? 0.23 : 0.12), in: Capsule())
        .contentShape(Capsule())
    }
}
#endif
