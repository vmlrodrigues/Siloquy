# Siloquy for iOS — Change Log

The iOS companion app. The macOS app's changelog lives in [CHANGES.md](https://github.com/vmlrodrigues/Siloquy/blob/main/CHANGES.md).

---

### 1.0.0 — local development

- Build 11 sets the iPhone app and Live Activity extension to 1.0.0 for the first external beta.
- Settings explains the GPLv3 source licence and the separate permission for official TestFlight builds. The matching source package includes the offline decoder and its Apache licence.

### 0.2.0 — private development

- Build 10 includes Cohere Nano by default. Auto-detect works in 14 languages, with Apple Speech for additional languages. Existing language choices carry over.
- After copying, the app requests one light tap. Settings includes the offline privacy policy and open-source licences. Local TestFlight preparation verifies the archive and signed IPA and keeps matching source.

- Build 9 keeps [language changes](https://github.com/vmlrodrigues/Siloquy/issues/149) queued while you dictate. The expanded Dynamic Island shows Auto or your fixed language. The Action Button guide follows your selection, and searching for Mandarin finds Chinese.
- The private trial [warns before Nano’s limit](https://github.com/vmlrodrigues/Siloquy/issues/141) and automatically saves the original to History at 29:59. The clipboard stays untouched.
- Siloquy [manages Apple Speech reservations](https://github.com/vmlrodrigues/Siloquy/issues/150) and offers a ten-minute retry if missing speech files prevent recovery of an interrupted recording.
- Build 8 [unifies language selection](https://github.com/vmlrodrigues/Siloquy/issues/149) in the private trial. Auto-detect covers 14 languages. Choose any other supported language manually and Siloquy switches to Apple Speech.
- Build 7 adds a [searchable language picker](https://github.com/vmlrodrigues/Siloquy/issues/149) to Home, setup and Settings. Choose Auto-detect or any of Nano’s 14 languages in the private trial. Apple Speech shows the regions available on your iPhone and asks before downloading speech files.
- Build 6 [simplifies the recording indicator](https://github.com/vmlrodrigues/Siloquy/issues/147). Press the Action Button again to copy, or tap the stop icon to save to History without copying.
- In the private trial, [Nano starts loading while you speak](https://github.com/vmlrodrigues/Siloquy/issues/148). Dictation timings show how long you still waited for the model.
- Build 5 tries a [lighter copy cue](https://github.com/vmlrodrigues/Siloquy/issues/144) in the private trial. The checkmark still means that copying completed.
- Guided setup, private practice and a signed Action Button shortcut for standard-keyboard dictation.
- Original and Refine wording across recording routes. Search History and copy either version.
- Clearer Lock Screen controls, session isolation and temporary recording cleanup.
- [Action Button fixes](https://github.com/vmlrodrigues/Siloquy/issues/140) cover interrupted sessions, rapid presses, copy confirmation, setup readiness and History retention during background use.
- Build 4 adds [language switching on Home](https://github.com/vmlrodrigues/Siloquy/issues/146). The private trial defaults to Cohere Nano with automatic language detection. Choose English or Portuguese to pin a language. Apple Speech keeps its regional setting.
- The [private trial](https://github.com/vmlrodrigues/Siloquy/issues/145) compares Apple Speech with Cohere Nano. Build 3 removes TinyASR from the app and keeps prior results readable.
- Build 2 adds [per-dictation timings](https://github.com/vmlrodrigues/Siloquy/issues/142), model comparisons, failure details and a private CSV export in Settings → Diagnostics.
- Build 3 restores the [ready-to-paste vibration](https://github.com/vmlrodrigues/Siloquy/issues/144) after the shortcut confirms a copy or Siloquy copies on the recording screen.

---

### 0.1.3 — 2026-07-18

#### Changed
- New app icon, matching the redesigned macOS app.

---

### 0.1.2 — 2026-07-05

#### Fixed
- Action Button background dictation could intermittently fail to start recording
  (~1 in 4 presses), needing a re-press. The recorder now pre-arms the microphone
  and re-activates the audio session between retries, rather than retrying against
  the same half-ready session. Start failures now also record the audio route,
  permission, and hardware-ready state, to pinpoint any remaining cases.

---

### 0.1.1 — 2026-06-29

First complete TestFlight build of the Siloquy iOS companion app.

#### Added
- On-device dictation: record, transcribe with SpeechAnalyzer, refine with
  Apple Foundation Models, and copy the result — entirely on-device, no network.
- Action Button background dictation: start and stop a recording straight from
  the Action Button without launching the app, with a Dynamic Island Live
  Activity showing live status. The cleaned text lands on the clipboard via a
  companion Shortcut.
- Dictation history with tap-to-copy.
- First-run onboarding covering Action Button and Shortcut setup, plus a
  designed launch screen.

#### Requirements
- iPhone 15 Pro or later, iOS 26, with Apple Intelligence enabled.
