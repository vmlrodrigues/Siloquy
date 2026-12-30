# Private speech comparison

The standard app starts with Cohere Nano and automatic language detection. Build 8 replaces the engine picker with one searchable language list. Existing fixed choices carry over to the preferred engine for that language. Older timings remain readable.

Tap **Auto-detect** or the current language on Home. Search by English or native name, or pick one of your three recent choices. Your selection applies to the microphone and the Action Button. Auto-detect uses Nano for each recording and is limited to its 14 languages. For short replies, try a fixed language. Select an entry under **Other languages** to use Apple Speech until you switch back.

Build 6 starts loading Nano once the microphone is recording. In Notes, try a full sentence immediately after launching the app, then a second take. In **History → Dictation timings**, compare **Original text** and **Copy confirmed**. For a new load, **Load model** is the full preparation time. **Wait for model** is the part still blocking transcription after the audio is ready. It can be zero. Older recordings lack this measurement.

Build 10 requests a light UIKit tap after copying. iOS can suppress it. Stop with the Action Button and try Paste when Shortcuts finishes. Repeat with the microphone on Home. Check that tapping the Live Activity stop icon saves to History and leaves your clipboard unchanged. That control, Cancel and a denied copy should all stay silent.

**Long dictations.** Build 9 warns at 28:59 and stops Nano at 29:59 to stay within the [30-minute limit](https://github.com/vmlrodrigues/Siloquy/issues/141). This saves the original transcript to History without copying. Stop earlier with the Action Button to copy as usual. Practice still stays out of History.

## Prepare the app

Run from ios on Apple silicon with Xcode, XcodeGen, Swift 6.2 or newer, and the local Karen and Joana speech voices. The scripts do not install system tools.

    bash prepare.sh --tests
    open Siloquy.xcodeproj

The standard app embeds the pinned [Cohere Transcribe 2 Nano Q8 conversion](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml) and a generated, offline subset of [FluidAudio](https://github.com/FluidInference/FluidAudio). The two synthetic recordings go into the test bundle only. Run SiloquyTests to compare Auto and fixed hints on English and Portuguese AAC recordings. The live Apple Speech test needs an installed English speech asset.

For the separate TinyASR comparison harness run `bash Trials/fetch.sh`, `bash Trials/run.sh` and `bash Trials/prepare-ios.sh`. This requires Rust with iOS and simulator targets. Open Trials/SiloquyTrials.xcodeproj. Neither the app nor its distribution build needs Rust.

## Compare on iPhone

1. Use the same recording method, speech language, output choice and sentence for every engine. Shortcuts transcribes a file on both engines. In the foreground Apple Speech can work while you speak.
2. Read the sentence several times per model without switching between takes. Open **History → a dictation → Dictation timings** to check the engine and compare the original words with the intended sentence. Timings alone cannot establish accuracy.
3. In **Settings → Diagnostics** select the relevant group, then choose a recording length. **All runs** reflects everyday use. **New load** and **Reused** separate trial model initialisation from repeat runs. iOS manages Apple Speech internally, so it only appears in **All runs**. A new load is a new model instance. The OS may still cache files.
4. Compare **Original** before comparing **Copied**. A permission prompt can dominate the latter. **Share timings** exports every retained attempt in chronological order, regardless of the selected filters. Empty timing cells mean unavailable. Use the build, route, language, requested output and load fields to separate samples.

## Earlier TinyASR and Nano benchmark

Two Mac runs used the same three Australian English and two European Portuguese synthetic utterances, 2.3–4.2 seconds long, in 16 kHz mono. The median across ten transcriptions per model, excluding model load, was about 35 ms for TinyASR and 174 ms for Nano. TinyASR ran four threads with beam 4. Nano used its CPU-only Core ML path in verbatim mode. These timings cannot predict performance on a physical iPhone.

The iOS simulator produced the same words as the Mac. Both returned US spelling for “colour” and “neighbour”. TinyASR wrote “Led’s” for “Let’s” and used a full stop for a Portuguese question. Nano got those two details right. Both preserved a spoken correction and recognised “merge request”. Five synthesised examples are a smoke test. They cannot rank the models for natural dictation.

The experimental build contains about 430 MB of model data. Keep it private and review redistribution terms and notices before changing the standard build. Compare speed, quality and memory on a phone before choosing a default.
