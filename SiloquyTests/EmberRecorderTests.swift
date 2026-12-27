#if SILOQUY_REDESIGN
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct EmberRecorderTests {
    @Test(arguments: ["", "This is a longer sentence to check live captions while Gemma is unavailable."])
    func unavailableTranslationIsExplicitInBothRecorders(_ words: String) throws {
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let action = CustomPrompt.translation(to: pt)
        let output = EmberOutput(source: .english, prompt: action, needsSetup: true)
        #expect(output.label == "Unavailable")
        #expect(output.description.contains("Translation needs Gemma"))
        #expect(output.description.contains("Original"))
        #expect(EmberOutput(source: .english, prompt: nil, needsSetup: true).warning == nil)
        #expect(EmberOutput(source: .english, prompt: action).warning == nil)
        for placement in [EmberPlacement.floating, .notch(cameraWidth: 140, menuHeight: 32)] {
            let view = EmberSurface(placement: placement, state: .recording, output: output, words: words) {
                EmberWaveform(input: nil)
            } duration: { Text("1:23:45") } button: {
                EmberOutputLabel(output: output, highlighted: false)
            }
            let required = NSHostingController(rootView: view).sizeThatFits(in: placement.panelSize)
            #expect(required.width == placement.width(expanded: true))
            #expect(required.height > placement.rowHeight)
            #expect(required.height <= placement.panelSize.height - 2 * EmberPlacement.shadowMargin)
        }
    }

    @Test func timeFreezesButProvisionalWordsClearAtStop() {
        let readout = RecorderReadout()
        let start = ContinuousClock.now
        readout.transition(to: .starting, now: start - .seconds(2))
        readout.transition(to: .recording, now: start)
        #expect(readout.elapsed(at: start + .milliseconds(850)) == "0:00")
        #expect(readout.elapsed(at: start + .seconds(61)) == "1:01")
        readout.transcript = "Meet on Tuesday"
        readout.transition(to: .transcribing, now: start + .seconds(3673))
        #expect(readout.transcript.isEmpty)
        readout.transition(to: .enhancing, now: start + .seconds(3681))
        #expect(readout.elapsed(at: start + .seconds(3700)) == "1:01:13")
        #expect(readout.transcript.isEmpty)
        readout.transition(to: .idle)
        #expect(readout.transcript.isEmpty)
        #expect(readout.elapsed() == "0:00")
        readout.transition(to: .recording)
        readout.transcript = "Cancelled sample"
        readout.transition(to: .busy)
        #expect(readout.transcript.isEmpty)
    }

    @Test func allTranslationDirectionsFitWithoutShrinkingOrClipping() {
        for source in DictationLanguage.available {
            for target in DictationLanguage.available where source != target {
                let output = EmberOutput(source: source, prompt: .translation(to: target))
                let button = Button(action: {}) {
                    EmberOutputLabel(output: output, highlighted: false)
                }.buttonStyle(.plain)
                // A fitting surface can still truncate its button. Measure the
                // actual, unconstrained button against the space to the right.
                let ideal = NSHostingController(rootView: button).sizeThatFits(in: CGSize(width: 300, height: 100))
                for placement in [EmberPlacement.floating, .notch(cameraWidth: 180, menuHeight: 32)] {
                    for expanded in [false, true] {
                        let width = placement.width(expanded: expanded, output: output)
                        let wing = (width - placement.gap) / 2 - (placement.isNotch ? EmberPlacement.shoulder : 0)
                        #expect(ideal.width + EmberPlacement.outputTrailingInset <= wing, "\(output.label)")
                        #expect(width + 2 * EmberPlacement.shadowMargin <= placement.panelSize.width)
                    }
                }
            }
        }
    }

    @Test func reducedMotionStillDistinguishesSilenceFromSignal() {
        let quiet = AudioMeter(averagePower: 0, peakPower: 0)
        let speech = AudioMeter(averagePower: 0.4, peakPower: 0.6)
        let invalid = AudioMeter(averagePower: .nan, peakPower: .infinity)
        let rest = EmberWaveform(input: quiet, reduceMotion: true).opacity
        #expect(rest > 0)
        #expect(EmberWaveform(input: speech, reduceMotion: true).opacity > rest)
        #expect(EmberWaveform(input: invalid, reduceMotion: true).opacity == rest)
        #expect(EmberWaveform(input: quiet).opacity == 1)
    }

    @Test func liveTextHandlesRevisionsWhitespaceAndLongTakes() {
        #expect(EmberCaption.tail(" \n\t ").isEmpty)
        #expect(EmberCaption.tail("Um,\n  next\tFriday?") == "Um, next Friday?")
        let text = String(repeating: "Another sentence. ", count: 500) + "This Friday at noon."
        let visible = EmberCaption.tail(text)
        #expect(visible.count <= 200)
        let parts = EmberCaption.split(visible)
        #expect(parts.latest == "Friday at noon.")
        #expect(parts.earlier + parts.latest == visible)
        #expect(EmberCaption.split("Olá 🇵🇹").latest == "Olá 🇵🇹")
        #expect(EmberCaption.split("Can we meet on Thursday?").latest == "meet on Thursday?")
        #expect(EmberCaption.split("Can we meet next week?").latest == "meet next week?")
    }

    @Test func outputReflectsLiveChoiceAndTranslationDirection() throws {
        let portugal = try #require(DictationLanguage.named("pt-PT"))
        let brazil = try #require(DictationLanguage.named("pt-BR"))
        let original = EmberOutput(source: .english, prompt: nil)
        #expect(original.label == "Original")
        #expect(original.status(for: .recording) == nil)
        #expect(original.status(for: .transcribing) == "Transcribing")
        #expect(EmberOutput(source: portugal, prompt: nil).label.contains(portugal.flag))
        let refine = EmberOutput(source: .english, prompt: PredefinedPrompts.refinePrompt())
        #expect(refine.label == "Refine")
        #expect(refine.status(for: .enhancing) == "Refining")
        let translate = EmberOutput(source: .english, prompt: .translation(to: portugal))
        #expect(translate.label == "EN → PT")
        #expect(translate.status(for: .enhancing) == "Translating")
        #expect(EmberOutput(source: .english, prompt: .translation(to: brazil)).label == "EN → PT-BR")
        #expect(EmberOutput(source: brazil, prompt: .translation(to: portugal)).label == "PT-BR → PT")
        #expect(EmberOutput(source: portugal, prompt: .translation(to: .english)).label == "PT → EN")
    }

    @Test func meterRespondsToInputAndHandlesSilence() {
        let silence = AudioMeter(averagePower: 0, peakPower: 0)
        let loud = AudioMeter(averagePower: 1, peakPower: 1)
        let invalid = AudioMeter(averagePower: .nan, peakPower: .infinity)
        #expect(EmberWaveform.profile.count == 5)
        for index in EmberWaveform.profile.indices {
            let rest = EmberWaveform.height(at: index, input: silence)
            #expect(EmberWaveform.height(at: index, input: invalid) == rest)
            #expect(EmberWaveform.height(at: index, input: loud) > rest)
            #expect(EmberWaveform.height(at: index, input: loud) == EmberWaveform.profile[index])
        }
    }

    @Test func cameraAndMenuClearanceUseTheSameGeometryAsThePanel() {
        for camera in [CGFloat(0), 164, 218] {
            let notch = EmberPlacement.notch(cameraWidth: camera, menuHeight: 44)
            #expect(notch.rowHeight > 44)
            #expect(notch.gap >= camera)
            let usable = notch.width(expanded: false) - 2 * EmberPlacement.shoulder
            #expect(usable >= camera + 2 * 100)
            #expect(notch.panelSize.width >= notch.width(expanded: true) + 2 * EmberPlacement.shadowMargin)
        }
    }

    @Test func shortAndLongCaptionsFitTheSamePanel() {
        for placement in [EmberPlacement.floating, .notch(cameraWidth: 180, menuHeight: 32)] {
            let output = EmberOutput(source: .english, prompt: nil)
            func size(_ text: String) -> CGSize {
                let view = EmberSurface(placement: placement, state: .recording, output: output, words: text) {
                    EmberWaveform(input: nil)
                } duration: {
                    Text("1:03:00")
                } button: {
                    Button(action: {}) {
                        EmberOutputLabel(output: output, highlighted: false)
                    }.buttonStyle(.plain)
                }
                return NSHostingController(rootView: view).sizeThatFits(in: placement.panelSize)
            }
            let compact = size("")
            let single = size("Shall we meet on Friday?")
            let long = size(EmberCaption.tail(String(repeating: "Sample words. ", count: 60)))
            #expect(compact.width == placement.width(expanded: false))
            #expect(compact.height == placement.rowHeight)
            #expect(single.width == placement.width(expanded: true))
            #expect(single.height > compact.height)
            #expect(long.width == single.width)
            #expect(long.height > single.height)
            #expect(long.height <= placement.panelSize.height - 2 * EmberPlacement.shadowMargin)
        }
    }
}
#endif
