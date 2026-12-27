import SwiftUI

struct MiniRecorderView<S: RecorderStateProvider & ObservableObject>: View {
    @ObservedObject var stateProvider: S
    #if SILOQUY_REDESIGN
    let recorder: Recorder
    @EnvironmentObject private var windowManager: MiniWindowManager

    var body: some View {
        if windowManager.isVisible {
            EmberRecorder(state: stateProvider.recordingState, readout: stateProvider.recorderReadout,
                          recorder: recorder, placement: .floating)
                .padding(.bottom, EmberPlacement.shadowMargin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
    #else
    @ObservedObject var recorder: Recorder
    @EnvironmentObject var windowManager: MiniWindowManager
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @AppStorage("showLiveTextPreview") private var showLiveTextPreview = false

    // MARK: - Layout Constants

    private let controlBarHeight: CGFloat = 40
    private let compactWidth: CGFloat = 144
    private let expandedWidth: CGFloat = 300
    private let compactCornerRadius: CGFloat = 20
    private let expandedCornerRadius: CGFloat = 14

    // true when live transcript is streaming in during recording
    private var hasLiveTranscript: Bool {
        showLiveTextPreview
            && stateProvider.recordingState == .recording
            && !stateProvider.partialTranscript.isEmpty
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            RecorderPromptButton(buttonSize: 22, state: stateProvider.recordingState)

            RecorderStatusDisplay(
                currentState: stateProvider.recordingState,
                audioMeter: recorder.audioMeter,
                isTranslation: enhancementService.recorderPrompt?.isTranslation ?? false
            )
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .frame(height: controlBarHeight)
    }

    private var transcriptSection: some View {
        VStack(spacing: 0) {
            if hasLiveTranscript {
                LiveTranscriptView(text: stateProvider.partialTranscript)
                Divider().background(Color.white.opacity(0.15))
            }
        }
    }

    var body: some View {
        if windowManager.isVisible {
            VStack(spacing: 0) {
                transcriptSection
                controlBar
            }
            .frame(width: hasLiveTranscript ? expandedWidth : compactWidth)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: hasLiveTranscript ? expandedCornerRadius : compactCornerRadius, style: .continuous))
            .animation(.easeInOut(duration: 0.3), value: hasLiveTranscript)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
    #endif
}
