# First native feasibility tests

Target [Omarchy 4.6.3](https://github.com/omacom/omarchy/releases/tag/v4.6.3)
as a reference. Identify the installed version and verify its provider
interface locally. Start on Apple silicon Linux, then test x86-64.
The first milestone is useful offline dictation. A full desktop UI comes
after the tests below.

## 1. Verify the machine can hear speech

Run `bash linux/check-host.sh` at the repository root, from the desktop user's
terminal. Check free space for the chosen models, staging, builds and recovery.
Inventory Rust, Cargo, CMake, a C++ compiler, PipeWire headers, pkg-config
and binutils. Defer GTK and packaging dependencies until needed.

* With permission, test a ten-second synthetic sentence on the default input.
  Inspect the signal and listen back locally. Test mute, suspend, a cold boot
  and an external mic. A [reported M1 issue](https://github.com/omacom/omarchy/issues/17602)
  can leave the built-in input almost silent. Rule this out before blaming
  a recogniser.
* Capture through [PipeWire](https://docs.pipewire.org/page_streams.html).
  Follow the desktop's default source, including the mapped Apple microphone.
  Downmix once and provide 16 kHz mono audio for recognition. Close the mic
  when idle. No screen capture or collection of unrelated desktop audio.
* Keep sample data private and temporary. Never open existing personal
  recordings for a benchmark.

## 2. Prove safe delivery without a model

Use the fixed text “Olá, já revi o código. Tack!” in a local editor and
a local browser form with submission disabled. Start with manual preview.
Test direct entry through the [Wayland virtual keyboard](https://wayland.app/protocols/virtual-keyboard-unstable-v1)
using [wtype](https://github.com/atx/wtype) over standard input, with all
modifiers released. Check exact Unicode, one insertion, no submission and
an unchanged clipboard. Test a second keyboard layout and multiple recordings
without reloading the page.

Repeat with a changed window, browser tab and field, screen lock, cancelled
job, missing target and a pending second dictation. A window ID alone cannot
identify the target field. Never send Return, Tab or executable control input.
Default to a recoverable preview in terminals and uncertain destinations.
Do not attempt to retype a partially delivered result. Do not overwrite the
clipboard as a silent fallback. A successful process exit does not prove
that the intended field received any text.

## 3. Benchmark one recogniser at a time

Implement a small Rust command under `linux/` that accepts a local test
clip. Keep the desktop and network out of the benchmark. Start with the
[transcribe.cpp 0.6.0 release](https://github.com/handy-computer/transcribe.cpp/releases/tag/v0.6.0)
and [Rust bindings](https://docs.rs/transcribe-cpp/latest/transcribe_cpp/).
Pin compatible versions and the Cargo lockfile. Verify the exact downloaded
files. Try CPU first with [the shared catalogue](../shared/models.json).
Start with English v2. Next try Portuguese v3 with both writing variants.

* **ARM64** — The [Aurora kernel](https://github.com/omacom/omarchy-pkgs/blob/e0d31f18a56afbaf4c291368147902b0144fc642/pkgbuilds/linux-aurora/config#L463)
  uses 16 KiB pages. Verify the actual page size and check every executable
  and shared library using `readelf -lW`. [Asahi's alignment guide](https://asahilinux.org/docs/sw/broken-software/)
  explains the minimum LOAD alignment. The inspected transcribe.cpp ARM64
  CPU/Vulkan libraries had at least 64 KiB alignment. Test real inference
  and memory mapping on the target.
* **Intel** — Avoid an unconditional AVX2 or build-host CPU requirement.
  The x86-64 release contains separate Ivy Bridge and Haswell modules.
  Test dispatch on older processors and a modern system. A worker failure
  must leave the app responsive without repeated restarts.
* Use short utterances, one-minute clips and a longer paragraph. Compare cold
  and warm starts, real-time factor, peak memory, swap, energy and
  stop-to-visible-text latency. Report by architecture. Check transcript
  accuracy by hand for names, numbers, negation, restarts and mixed-language
  technical terms. Keep sample text and recorded voices out of reports.
* After the first trial, qualify v3 for Dutch, Swedish, Russian, French,
  German, Italian and Spanish. Evaluate Whisper large-v3-turbo for Afrikaans
  and Ukrainian. The shared writing templates have broader coverage than
  the initial speech tests.

## 4. Measure writing quality and cost

Use the [LiteRT-LM 0.21.0 native C API](https://github.com/google-ai-edge/LiteRT-LM/releases/tag/v0.21.0)
as the first candidate. Its `litert_lm_c_api-1.2.0.zip` contains Linux
ARM64 and x86-64 libraries. The inspected copies had 2 MiB load alignment.
These are file checks only. Load the pinned E4B model and perform a complete
decode on the target before promising support.

Use an isolated worker with private pipes. Apply the [shared writing contract](../shared/README.md).
Time loading, first token and full completion separately. Compare default
speech with speech plus refinement and a Portuguese-to-English translation.
Try low-memory eviction before GPU or multi-token prediction. A missing,
damaged or slow writing model must leave basic dictation usable. Retain
the original and offer Retry. Verify the entire workflow with networking
disconnected after model setup.

## 5. Integrate without disrupting an existing provider

Follow the [Omarchy dictation contract](https://github.com/omacom/omarchy/blob/v4.6.3/manual/11-text-extraction-dictation.md).
Test with a disposable configuration and mock providers first. Only select
Siloquy for real with explicit approval after a successful local trial.

| Executable | Contract |
| --- | --- |
| `siloquy` | App and CLI. [Hyprland checks this name](https://github.com/omacom/omarchy/blob/v4.6.3/default/hypr/bindings/dictation.lua) before enabling shortcuts. |
| `omarchy-dictation-siloquy` | Acknowledge start, stop and toggle promptly. Stop succeeds when idle or unavailable. Propagate other errors. |
| `omarchy-install-dictation-siloquy` | Reuse existing setup. Save the previous selection. Switch only when the user accepts and the backend is ready. |

Use an unprivileged user service with a private Unix socket under
`$XDG_RUNTIME_DIR`. The [dispatcher](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-dictation)
and [selector](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-dictation-use)
share a lock. Keep inference asynchronous. A switch sends the old provider
a normal stop. Prevent late delivery from the old recording. Confirm that a
cancelled setup or failed stop preserves the prior selection.

Respect the active desktop shortcuts. Fresh installs use Right Alt to hold
and Alt + Space to toggle. Legacy F9, Super + Ctrl + X and AltGr layouts
need separate checks. Avoid capturing global keys independently. Show
Original and Refine wording in a non-focusing recorder. Keep setup recordings
out of History. Choose a language, show download and verification progress,
then offer an optional writing model while Original remains usable.

Offer a reversible [menu extension](https://github.com/omacom/omarchy/blob/v4.6.3/docs/menu.md)
for Setup → Defaults → Dictation. The selector command is
`omarchy default dictation siloquy`. Follow the
[stock installer pattern](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-install-dictation-hex)
for activation and reload. On removal restore the prior provider only if
Siloquy is still selected, leave other settings alone and remove just the
Siloquy menu entry. Test the rollback on a fresh login.

## Decision and follow-up

For a warm ten-second English clip, aim for visible recording feedback in
150 ms and a 95th percentile below two seconds from stop to Original on
the first ARM machine. The benchmarks are still pending. Compare
against Voxtype and Hex on the same hardware. Any unintended submission,
wrong target, duplicate or clipboard change blocks automatic delivery for
that path. Before a beta, run at least 100 trials per supported app class,
including cancellation and rapid restarts.

If the tests justify development, proceed to GTK 4, private SQLite history,
retention and recovery. Package as signed Arch packages for architectures
that pass native tests. Verify signatures against a trusted fingerprint.
Test upgrade, downgrade, uninstall and provider restoration. Offer an
[Omarchy Package Repository submission](https://github.com/omacom/omarchy-pkgs#contribute-a-package)
and a separate menu proposal after user testing and approval. Keep macOS
updates separate. A Linux-only release must leave the Mac download link
and update feed working.
