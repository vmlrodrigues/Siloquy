# Siloquy for iPhone · 1.0.0

The iOS app is a separate XcodeGen project. The original feasibility investigation is [#8](https://github.com/vmlrodrigues/Siloquy/issues/8). The current work is [#139](https://github.com/vmlrodrigues/Siloquy/issues/139).

## Recording routes

| Entry point | Audio | What happens on stop |
|---|---|---|
| Practice | Nano file or Apple stream | Preview only, discarded on exit |
| Home or legacy foreground intent | Nano file or Apple stream | Save and copy while active |
| Background Dictation | Temporary AAC, mono 16 kHz | Return text to the enclosing shortcut and save to History |
| Live Activity stop | Same background recording | Await transcription and save to History |

Cohere Nano uses file capture for all routes and emits text after stop. Apple Speech streams partial results in the app and drains final results at stop.

The app stores a single language choice. Auto-detect passes a nil hint to Nano for each recording. A fixed language uses Nano when supported, otherwise Apple Speech uses the chosen region. Build 7 regional preferences map to the matching base language for Nano. Shortcut checkpoints include the engine and hint for recovery. Earlier checkpoints use their saved hint or the legacy engine preference and region. Timings and CSV report the requested setting (`auto` or the selected language code) because the adapter returns no detected locale.

Setup, Home and Settings share the same picker. The Nano choices match the embedded decoder. Apple Speech supplies supported and installed locales at runtime. A confirmed download can survive dismissal by the Action Button. The current request commits after preparation and the next idle transition. Cancellation or a newer selection invalidates older completions. At the device’s reservation limit, release the least recently used unprotected Apple locales first. Protect active and recoverable languages.

Nano uses a timed recorder with a 29:59 hard stop and a one-minute advance warning. The extra second leaves room for AAC padding. An automatic stop saves the original transcript without refinement or clipboard changes. Practice remains ephemeral. A matching session ID guards delayed warnings and automatic stops.

**DictationViewModel** owns the shared audio session. It claims a new session before awaiting work. Only a matching recording can transition to transcription. The session remains occupied through refinement and activity dismissal. Each Live Activity carries the session ID, so a late stop from yesterday cannot finish today’s recording.

**ToggleBackgroundDictationIntent** adopts [AudioRecordingIntent](https://developer.apple.com/documentation/appintents/audiorecordingintent) and LiveActivityIntent. Background capture needs a visible Live Activity. The host starts it before arming the recorder, updates the timer when recording starts and deactivates the microphone before transcription. Activity removal and audio interruptions stop the recording. The widget’s StopDictationIntent awaits the app’s save through the host build of the shared source.

**Dictate with Siloquy** wraps the intent in a signed workflow. A start returns no text. A successful stop returns the result. The shortcut checks for a value before Copy to Clipboard (Local Only), then calls Confirm Dictation Copy with the same output. The final Nothing action suppresses the preview. Denying access stops the workflow before confirmation. The app only acknowledges a matching pending result, without reading the clipboard. A delayed callback after a relaunch can leave help visible. Confirmation means the copy action completed. Only the user can verify Paste in the destination.

The first press claims the session before asynchronous microphone setup. A second invocation during startup cancels the attempt. Unexpected stops attempt to save any available original text without copying. An explicit Cancel discards the take. The app cannot control whether Shortcuts delivers a rapid second press.

After a confirmed copy, Siloquy requests one light impact with UIKit. iOS can suppress it while another app is in front. Check the visual result independently and never retry with a stronger vibration.

## Storage and privacy

- The app never primes the microphone at launch. Speech files are requested interactively. A background start fails with setup guidance if the assets are missing.
- An atomic, backup-excluded marker stores the session ID, date, engine, language and state. It contains no audio or transcript. On relaunch only the matching temporary AAC file is eligible for automatic recovery, for up to eight hours. A handled interruption or timed stop can leave a five-minute acknowledgement for a subsequent stop press.
- Missing Apple speech files can move one unfinished recording into a separate ten-minute retry window. Only an explicit retry can download files. Discard, successful retry, expiry or clearing History removes the retry. Expiry runs on a timer and is checked again on access after suspension or termination. iOS may purge temporary audio sooner. Other temporary recordings are removed after processing, failure or cancellation. History pruning runs on foreground entry, retention changes and saves from either recording route.
- The Live Activity carries a session ID, a short language indicator, stage, start time and optional recording limit warning. Diagnostics keep up to 300 local event lines without dictated text. SwiftData retains the original and any revision, using the existing schema. A failed store open leaves the disk store alone and lets the user copy text.
- The default is Original. Refinement uses the existing guided Foundation Models schema, refusal checks and retry threshold. An unavailable model, failed generation or empty output falls back to the original.
- The app can attempt to finish an in-app dictation when backgrounded. An OS process termination before completion can still lose an unfinished recording.

## Diagnostics

Build 2 adds [session timings](https://github.com/vmlrodrigues/Siloquy/issues/142). A session owns a monotonic timer from acceptance until completion. Startup ends when the recorder starts. Recording ends when Siloquy handles Stop. Both exclude any delay before iOS invokes the intent. The clock measures the active recording interval, not voiced seconds or audio sample count. Practice creates no timing record.

The wait from Stop includes finalising capture and any remaining wait for the model. File recognition and foreground Apple Speech finalisation have different boundaries, so the comparison groups by route, selected language, requested output and build. Build 6 queues Nano preparation once capture is confirmed. A quick stop awaits the same task. A cancelled take can leave weights ready for the next one. Switching engines cancels and invalidates the load. A failed preload gets one normal load attempt at transcription. Nano measures full model creation, the wait still blocking recognition once the audio has been decoded (`model_wait_ms`), and inference separately. Never add the full load time to the wait from Stop. Build 3 retains the TinyASR identifier to decode earlier attempts. Apple manages its own loading. A missing duration is unknown. Refinement includes any retry. A fallback and a successful but unchanged refinement have different outcomes.

The host records readiness for handoff after the Live Activity ends. The remaining wait includes bookkeeping, Shortcuts, any permission prompts and the confirmation callback. A foreground copy ends after the pasteboard write. Recovery cannot recover a monotonic start from an earlier process. A late or missing confirmation leaves an unconfirmed sample. A shortcut carrying the identical text of a newer pending result cannot be disambiguated by the current text-only callback.

The host writes at most 100 structured attempts to an atomic file in a backup-excluded Application Support directory. It uses file protection until first unlock. The exact SwiftData creation date links a History row to its timings. Deletion removes that link and sample, clearing History clears timings, and retention applies on load, foreground entry, changes and new attempts. Event log rotation is independent. Storage errors leave dictation usable. CSV sharing uses an explicit field list and omits dates, IDs, event lines, text and audio.

## Required hardware check before distribution

Use an unlocked iPhone with the Action Button, a blank note and non-sensitive sentences. Test a fresh install and an upgrade preserving an existing dictation and its retention setting.

1. Decline microphone access. Recover in Settings. Prepare the language on Wi-Fi and repeat offline. Remove Live Activities access, then restore it and retry.
2. Put a known word on the clipboard. Practice once and verify the word and History are untouched. Record from Home, stop, paste and compare. Try Cancel and silence.
3. Import the shortcut and assign the button. In Notes, test cold start, warm start, repeated cycles, immediate stop, a long pause and rapid presses. Check the first and last words, time to the timer and time to Paste. The previous clipboard should survive start, silence and failure. Confirm Local Only in the shortcut.
4. Deny the first copy and retrieve it from Home. Allow the next one and confirm no typing or Done prompt appears. With vibration enabled, check for one ready vibration after approval and a checkmark on the latest result. Check immediate Paste in Notes. Repeat twice with the same words. A start, pending approval, denial, cancellation, silence or tap on the Live Activity stop icon must give no ready signal. Check the expanded island shows the waveform, timer and stop icon while recording. Verify that the icon stops and saves to History without changing the clipboard. Dismiss the Live Activity, disconnect Bluetooth and interrupt with a call. Check the microphone indicator turns off, the previous clipboard survives and no old activity can terminate a new session. Repeat with a second Live Activity visible.
5. Compare Original and Refine wording, with and without Apple Intelligence. Inspect both versions, search, delete, shorten retention and relaunch. Check that the lock screen never reveals the text.
6. Repeat with Apple Speech and Nano. Measure cold and warm latency, peak memory, heat and background completion on real hardware. Try quiet speech, technical terms, code switching, regional spelling and deliberate repetition.

Hold distribution until these tests pass. The simulator cannot establish physical button behaviour, microphone startup, device memory pressure, Apple Speech quality or real cross-app paste.
