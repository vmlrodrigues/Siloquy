# Siloquy for iPhone

1.0.0 build 11 · local development. [iPhone MVP](https://github.com/vmlrodrigues/Siloquy/issues/139) · [Action Button review](https://github.com/vmlrodrigues/Siloquy/issues/140)

## Licence

The original iPhone code and assets are available under [GNU GPL version 3](../LICENSE). The [iPhone licence notice](LICENCE.txt) separately authorises official builds through TestFlight. Your GPL rights are unchanged. The Mac app keeps its existing licence.

[FluidAudio](https://github.com/FluidInference/FluidAudio/tree/7e73ea3099706a21cf06e478c4440d1e9cdd0830), [Cohere Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) and its [Core ML conversion](https://huggingface.co/FluidInference/cohere-transcribe-2.0-nano-coreml/tree/e7abe35295a4d6e7cea3d8c81655f7223f10b31f) retain the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0). See Settings → Open-source licences for offline copies of the notices.

Before including outside contributions in an official beta, confirm that the contributor has granted compatible rights for both the public source and TestFlight distribution. A GPL-only contribution needs separate permission for that distribution route.

## Dictate in another app

1. Open Siloquy. Choose a speech language, allow the microphone and wait for offline speech to be ready. Try a sentence in practice. The practice result stays out of History and off the clipboard.
2. Tap **Get shortcut** and choose **Shortcuts** in the share sheet. Review **Dictate with Siloquy** and tap **Add Shortcut**. You can return to this guide under Settings → Action Button. It includes manual setup instructions.
3. In iPhone Settings → Action Button → Shortcut, choose **Dictate with Siloquy**. The separate **Record in Siloquy** action opens the app.
4. In a blank note, press and hold the Action Button. Allow the shortcut to run if asked. Wait for Listening or the waveform, then say “Pick up milk”. Unlike practice, this saves to History and replaces the clipboard on approval.
5. Press and hold again. iOS may display your words. Choose **Allow Once** for the test or **Always Allow** to skip future copy prompts. Siloquy requests a brief vibration when Shortcuts confirms the copy. If you don’t feel it, wait for the shortcut to finish and check the latest result in Siloquy. Tap the cursor and choose **Paste**. Keep the standard keyboard.

To save a dictation without changing the clipboard, tap the **stop icon** on the Lock Screen or in the expanded Dynamic Island. You can copy the text later from History.

You can also tap the microphone in Siloquy, speak, then tap stop to copy. If you leave while recording in the app, Siloquy tries to finish and save to History. Leaving practice cancels it.

**Switching languages.** Tap the language above the microphone on Home. Search by English or native name, then tap a language to use it for both the microphone and the Action Button. Apple Speech lists the languages and regions your iPhone supports. It asks before downloading offline files and keeps your current language until the new one is ready.

**Auto-detect** recognises one of 14 languages per recording. Choose a specific language to keep it fixed. Siloquy uses Cohere Nano for these 14 languages. For **Other languages**, choose a language or region manually to use Apple Speech. The same setting applies to the Action Button. Your last three choices appear under **Recent**.

Expand the Dynamic Island while recording to check the language. **Auto** means detection is on. **PT**, for example, means Portuguese is fixed. If speech files finish downloading while you’re speaking, the new language takes effect after you finish. A newer choice takes precedence.

If an interrupted recording needs missing speech files, open Home. Choose **Download and retry** within ten minutes to save the text to History, or **Discard audio** to remove it immediately. You can keep dictating in the meantime.

**Original** is the default. **Refine wording** uses Apple Intelligence when available and keeps the original transcript. Change it on Home or in Settings. It applies to both recording routes. Open a changed result in History to switch versions.

**Upgrading from 0.1.x?** Background dictation used to attempt refinement automatically. Choose **Refine wording** on Home to keep that behaviour. Your old **Siloquy Paste** shortcut can still use Background Dictation. Only the new workflow confirms copying back to Siloquy. To get that feedback, import **Dictate with Siloquy** and select it in Action Button settings. Keep the old shortcut until you’ve tested the new one.

## Compare dictations

In **History**, open a recent dictation and tap **Dictation timings** to see the model that produced it. The link appears for new, measured results. Practice and older entries have no timings.

In **Settings → Diagnostics**, compare typical waits for the same recording method, language, output choice and build. **Original** measures the wait after Stop for the transcript. **Refined** includes the writing step. **Copied** includes any time spent approving the shortcut. Neither Siloquy nor the shortcut can verify that you pasted the result in another app.

Open an attempt to investigate a slow result or a failure. The comparison uses medians of confirmed copies. Saved-only, interrupted, failed and unconfirmed attempts and fallbacks stay visible separately. **Share timings** exports all retained attempts to a CSV without words, audio, identifiers, dates or event messages. **Clear diagnostics** removes timings and events without deleting dictations.

## Troubleshooting

- If the button opens Siloquy, check which shortcut is assigned. Use the one you imported.
- If recording won’t start, check Microphone and Live Activities under Siloquy → Settings. Open the app to prepare the speech files again if iOS removed them.
- If nothing was copied, tap **Copy** on the latest result or in History. You may still have your previous clipboard item. Check the shortcut’s **Details → Privacy** in Shortcuts if access was denied.
- A second press during startup cancels the attempt if iOS delivers it. After an interruption check History for any recovered text. Recovery depends on the temporary audio being readable. **Cancel recording** discards the take.
- A regional speech language can be unavailable on a particular device. Choose a supported variant. A region selection does not guarantee regional spelling.
- History contains text. Swipe left to delete an item. Retention defaults to one month. Shortening retention or clearing History asks for confirmation. Clipboard contents are separate.

## Build locally

Use Xcode with the iOS 26 SDK or later, Swift 6.2 or later, XcodeGen and Python 3. The project and per-target Info.plists are generated. If you downloaded the source ZIP, extract the entire archive and open a terminal in its `ios` directory. Keep the top-level `LICENSE` file in place.

    bash prepare.sh
    open Siloquy.xcodeproj

Choose the Siloquy scheme and an iPhone simulator. The source archive includes the exact NanoRuntime package and Apache licence in `ios/ThirdParty/NanoRuntime`. A repository checkout generates this subset from the pinned FluidAudio revision. On first preparation, [fetch.sh](Trials/fetch.sh) retrieves the Nano Q8 weights and vocabulary separately and checks [their hashes](Trials/weights.sha256). Auto-detect works offline. Other languages may need an Apple Speech download. Recording works independently of Apple Intelligence. The Action Button requires an iPhone equipped with one.

To run your own copy on a phone, use your own development team and unique app and widget bundle identifiers in `project.yml`. Keep the widget identifier prefixed by the app identifier. Update the app identifier in the [shortcut generator](Shortcuts/generate.py), follow the [shortcut signing instructions](Shortcuts/README.md) and rerun preparation. Alternatively, create the shortcut manually in Shortcuts. The supplied signed workflow targets the official app. Signing credentials and provisioning profiles are excluded from the source ZIP. Its export settings are placeholders for maintainers.

Run `bash prepare.sh --tests` to generate synthetic English and Portuguese samples using the Karen and Joana voices. Then run the Siloquy scheme’s tests on an iPhone simulator in English. The UI walkthroughs use an isolated, in-memory store and simulate capture for practice and recording. The standard Shortcuts test ends before import. Run `python3 -B Shortcuts/test_workflow.py` to check the conditional, local copy and confirmation parameters. The older iOS 27 Foundation Models benchmark has its own SiloquyBench scheme. Private fixtures are excluded from generated projects.

The [comparison harness](Trials/README.md) is separate. The run-device script installs on a paired phone. The [TestFlight preparation script](testflight.sh) produces a local distribution IPA and a matching source snapshot. Submission requires a separate action. Maintainers can find the release checklist in the repository under `ios/Distribution/TestFlight.md`.

To verify the source ZIP, put its companion `.sha256` file in the same folder and run `shasum -a 256 -c Siloquy-iPhone-1.0.0-11-Source.zip.sha256` there. After preparing the extracted project, run `python3 -B Distribution/snapshot.py /path/to/Siloquy-iPhone-1.0.0-11-Source.zip --check` from `ios` to compare the source files, including the decoder, with the archive.

See [architecture and the hardware checklist](ARCHITECTURE.md) before testing on a phone.
