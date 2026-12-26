# Siloquy on Omarchy

Decision brief · 26 December 2026 · Mac baseline `b5685850` · [Omarchy 4.6.3](https://github.com/omacom/omarchy/releases/tag/v4.6.3)

**Build a small native Linux app in Rust and let Omarchy handle the recording keys.**
Keep SwiftUI on the Mac. Share the parts that decide what the user gets. Use the
Apple silicon MacBook Pro as the primary Linux machine and the 2013 Intel MacBook
Pro as a second compatibility target. Start with one week of experiments before
committing to a full port.

The first milestone is a real sentence spoken offline, inserted once into the
intended editor, with the clipboard still intact. The next is a Portuguese
sentence refined or translated on the same computer. A tester must be able to
switch back to their previous dictation app in one step.

[Hardware and setup](#where-to-develop-and-test) · [Desktop integration](#the-omarchy-integration) ·
[Architecture](#what-to-build) · [Model evidence](#what-the-linux-binaries-tell-us) ·
[Keeping both apps aligned](#keeping-mac-and-linux-in-step) · [Signing and rollback](#installation-trust-and-rollback) ·
[Community](#getting-into-omarchy) · [Milestones](#delivery-plan-and-stop-conditions)

## Why another dictation app?

The [Omarchy manual](https://omarchy.org/manual/text-extraction-dictation/)
lists three choices under **Setup → Defaults → Dictation**. Fresh installs
select Superwhisper. All three have a local option.

| Choice | What people can already do |
| --- | --- |
| [Superwhisper](https://superwhisper.com/blog/omarchy) | Start immediately in the cloud or download a local model. |
| [Voxtype](https://voxtype.io/docs/PARAKEET) | Run Parakeet and configure [external processing](https://voxtype.io/news/), with substantial control over how text is delivered. |
| [Hex](https://anoma.ly/hex/) | Dictate locally with Parakeet or Whisper and transcribe meetings. |

**The pitch** is a writer's workflow that works offline. Choose the language you
speak. Get your words as spoken, refine this one sentence, or write it in another
language. Siloquy picks the models, remembers your preference per language and
keeps the original recoverable when something goes wrong. No account, model
picker, prompt editing or external server. Demonstrate this side by side with
Voxtype and Hex before asking for a place in the default menu.

### How the first minute should feel

1. **Hear yourself.** Show a live level meter, the actual input name and an
   immediate way to try another mic. Explain when the input is silent.
2. **Choose your language.** Show download size, transferred bytes, verification
   and loading separately. Resume interrupted downloads. Only say *Ready* after
   a test transcription succeeds.
3. **Try a sentence.** Use the Record button in a private test field before
   taking over any shortcut. Keep this recording out of History. Then offer
   **Use Siloquy for dictation**, naming the current provider and the way back.
4. **Start using Siloquy.** Offer optional writing tools in the background.
   Give people a reason to wait by offering to compare Original and Refined in
   place. Keep Original usable while Gemma downloads. Show a clear reason if
   writing tools are unavailable. Never silently pass a failed translation off
   as a success.

## Where to develop and test

| Machine | Role | First check |
| --- | --- | --- |
| Current macOS workstation | Keep using the private Mac beta. Edit here and run Linux builds over SSH on the target if convenient. | [Try Omarchy](https://github.com/omacom/try-omarchy#what-you-get) is an optional ARM VM for clean installation and UI checks. Its clipboard is shared and it lacks Vulkan. Use synthetic text. |
| M1 family MacBook Pro | Primary native development, daily use and ARM64 release testing. | Confirm model, RAM, OS and microphone. Test again after a cold boot and sleep. |
| 2013 Intel MacBook Pro | Verify x86-64 packaging, older CPUs, memory pressure and battery behaviour. | Identify Early or Late 2013. Try the live environment first. Test graphics, Wi-Fi, sound, mic, keyboard and wake before committing the disk. |

**Apple silicon.** If Linux is already installed, identify it before changing
anything. A Fedora Asahi machine can run the engine tests. Omarchy integration
needs Omarchy with Hyprland. The discontinued *Omarchy Mac* and the current
*Omarchy for Apple Silicon* have different upgrade paths. For a fresh M1/M2
installation, use the [official Mac installer](https://omarchy.org/manual/mac-support/)
from macOS 15 or later, with a verified external backup, power and internet.
It makes room alongside macOS and guides you through Recovery. Save the disk
encryption password. The generic ARM ISO is for other hardware.

Check the reported 24 GB. The [13-inch M1](https://support.apple.com/en-au/111893)
shipped with 8 or 16 GB. [M1 Pro/Max](https://support.apple.com/en-us/111902)
configurations differ, and [the 13-inch M2](https://support.apple.com/en-au/111869)
offered 24 GB. All are eligible for the Apple silicon route. Plan for 8 GB by
loading speech first and unloading idle writing models. On a 16 GB or larger
machine, try both warm and measure actual memory use before setting defaults.

**Check the mic before debugging AI.** A [13-inch M1 report on Omarchy 4.6.0](https://github.com/omacom/omarchy/issues/17602#issuecomment-7881869810)
describes near silence after a cold boot. This is model and version specific.
Speak for ten seconds and check the input meter and playback. Repeat with a
USB mic if silent. Keep kernel changes outside Siloquy. Use the default
[PipeWire source](https://docs.pipewire.org/page_streams.html), including
Omarchy's [stereo mapping of the Apple mic](https://github.com/omacom/omarchy-mac-pkgs/blob/2f8081d2c6e7db10c43233060b6ef442e2939923/omarchy-mac/README.md).
Downmix once to 16 kHz mono. Check device changes, Bluetooth, mute and unplug.

**Intel.** Use the verified [x86-64 USB image](https://github.com/omacom/omarchy-iso#readme)
and hold Option at boot to select EFI Boot. Choose **Just try** if offered,
using Space at the installer prompt. Stop before installation if unavailable.
The [Intel Mac instructions](https://github.com/omacom/omarchy/blob/v4.6.3/manual/44-mac-support.md#intel-macs)
describe a disk wipe. Back up and verify recovery first. Don't assume the
generic PC dual-boot instructions apply. This specific laptop remains untested.

Use [Apple's identifiers](https://support.apple.com/en-ie/108052) to distinguish
Early 2013 (`MacBookPro10,1/10,2`) from Late 2013 (`11,1/11,2/11,3`).
The [Ivy Bridge and Haswell difference](https://everymac.com/systems/apple/macbook_pro/macbook-pro-retina-display-faq/differences-between-macbook-pro-retina-display-early-2013-late-2013.html)
matters. [Ivy Bridge lacks AVX2 and FMA](https://gcc.gnu.org/onlinedocs/gcc/x86-Options.html).
Use runtime CPU selection throughout and test a real decode on the older CPU.
A generic x86-64 label alone has [failed users before](https://github.com/omacom/omarchy/issues/16798).
Aim for speech first. Leave Gemma off if the laptop swaps or struggles to
respond. Qualify a modern x86-64 machine separately before a broad launch.

### First session on Linux

These checks read local status. Keep device names and session details private.

```sh
cat /etc/os-release
uname -m
getconf PAGESIZE
free -h
df -h "$HOME"
test ! -r /sys/class/dmi/id/product_name || cat /sys/class/dmi/id/product_name
lscpu | grep -Ei 'model name|flags|architecture'
omarchy-version
omarchy-hw-platform
omarchy default dictation
wpctl status
command -v omarchy-dictation omarchy-dictation-use omarchy-default-dictation
```

Use [Install → Development](https://omarchy.org/manual/development-tools/) for
Rust. Pin the toolchain and Cargo.lock in the Linux project. Check for Git,
base-devel, CMake, Ninja, Clang, pkg-config, PipeWire headers, GTK 4, SQLite,
binutils and GnuPG in the target repositories. Add `wtype` for the insertion
experiment. Build natively as a normal user. Package in a clean environment
with the target repositories. Keep signing keys off the build machines.

## The Omarchy integration

Omarchy explicitly [supports third-party providers](https://github.com/omacom/omarchy/blob/v4.6.3/manual/11-text-extraction-dictation.md).
An upstream change is unnecessary for the first beta. Ship three executable
names on PATH. One binary can implement all three.

| Name | Behaviour |
| --- | --- |
| `siloquy` | Open the app or send a local command. [Hyprland checks for this exact name](https://github.com/omacom/omarchy/blob/v4.6.3/default/hypr/bindings/dictation.lua) before enabling shortcuts. |
| `omarchy-dictation-siloquy` | Accept `start`, `stop` and `toggle`. Acknowledge once accepted. Return nonzero on failure. An idle or unavailable provider must accept stop. |
| `omarchy-install-dictation-siloquy` | Reuse existing configuration, run setup as the user, then activate only after a successful trial and consent. |

* Offer a reversible [user menu entry](https://github.com/omacom/omarchy/blob/v4.6.3/docs/menu.md)
  under `setup.default.dictation.siloquy` in
  `~/.config/omarchy/extensions/omarchy-menu.jsonc`. Match the
  [stock entries](https://github.com/omacom/omarchy/blob/v4.6.3/default/omarchy/omarchy-menu.jsonc#L202-L205)
  with action `omarchy-default-dictation siloquy` and a check against
  `omarchy-default-dictation`. Preserve existing comments and custom rows.
  Never change system-owned menu files or silently replace someone's selection.
* The user command `omarchy default dictation siloquy` launches the
  [setup helper](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-default-dictation).
  Record the previous choice. Finish with `omarchy-dictation-use siloquy`
  and `omarchy-restart-hyprctl` as in the [Hex installer](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-install-dictation-hex).
  Re-read the selection to verify success. Restore the previous choice if
  activation fails after the switch.
* Fresh installs hold **Right Alt** (usually Right Option on a Mac keyboard)
  or toggle with **Alt + Space**. Older bindings may use **F9** and
  **Super + Ctrl + X**. Show the active mapping. Preserve AltGr. Right Option
  already records here. Offer refinement through the recorder and an optional
  configurable action. Avoid stealing Super + number workspace keys or Escape
  from the active editor. Test a recording-only binding before promising
  double Escape. Never require raw keyboard device access.
* The [dispatcher](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-dictation)
  and [switcher](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-dictation-use)
  share a lock with a five-second acquisition timeout. A switch sends the old
  provider an ordinary stop. Stop audio promptly, do inference asynchronously
  and invalidate pending delivery when the provider changes. Never wait on
  model loading while holding the dispatcher.

**Verified here.** Ran the three tagged shell scripts for selection, switching
and dispatch on macOS with a disposable config, mock adapters, terminal and
lock. Six checks passed. Cancellation and a failed previous stop preserved the
old choice. Selection, all three actions, error propagation and switching back
worked. Real locking, keyboard events, audio and insertion still need Linux.

## What to build

**Rust for the Linux application and service. GTK 4 for the window.** Of the
257 Swift files under `Siloquy/`, 197 directly import at least one of AppKit,
SwiftUI, SwiftData, FluidAudio, AVFoundation, Carbon, CoreML, Cocoa,
ApplicationServices or Metal. Some of those files also contain reusable logic.
A Swift build on Linux still needs new audio, UI, shortcuts,
inference and storage integrations. A web view would also need that native
work and add another runtime on the Intel laptop. Keep the tested Mac path.

| Component | Design |
| --- | --- |
| Linux session | One unprivileged user service. A private Unix socket below `$XDG_RUNTIME_DIR/siloquy` accepts a small set of typed commands from the same user. No HTTP listener. Check the graphical session and Wayland environment on each login. |
| Desktop | [GTK 4 with Rust](https://gtk-rs.org/gtk4-rs/stable/latest/book/) for setup, Home, Languages, Writing Tools, History and Settings. A small non-focusing recorder shows input level, recording state, language, output and Cancel. Test with Retina scaling, the notch, light and dark themes. |
| Audio and jobs | Open the mic only while recording. Process audio off the real-time callback. Associate every frame, inference result and insertion with a recording ID. A cancelled or superseded job cannot paste or contribute to the next recording. |
| Inference | Load the selected speech model once. Start a separate writing worker on demand. Pass audio and text over private pipes. Isolate native crashes, cap retries and free idle models under pressure. Never put dictation in argv, logs, crash reports or notification bodies. |
| Storage | Separate XDG config, private data, downloadable models and runtime files. SQLite with versioned migrations and restrictive permissions. Mirror retention, audio deletion, failed-paste recovery and dictionary behaviour. Keep live history and settings local to each OS. |

### Treat insertion as the first serious risk

1. Use a hard-coded multilingual sentence before downloading any model. Start
   with a private preview and explicit Copy. Prototype [Wayland virtual keyboard](https://wayland.app/protocols/virtual-keyboard-unstable-v1)
   through [wtype over stdin](https://github.com/atx/wtype). Wait for held
   modifiers to clear. Exercise accent marks, punctuation, long text and
   non-Latin scripts. Check [known XWayland and Electron issues](https://voxtype.io/news/).
   Avoid displacing an existing [input method](https://wayland.app/protocols/input-method-unstable-v2).
2. Capture the starting target identity without recording window titles.
   Recheck provider, session, focus and job immediately before insertion.
   Same-window tab and field changes can escape a window check. If a target
   is uncertain, the screen locks, or a sensitive field is detected, keep
   the result for explicit delivery. Start with manual delivery in terminals
   and unverified clients. Never inject Return, Tab or control sequences that
   could submit a form or run a shell command.
3. Evaluate compatibility paste only as an explicit choice. Omarchy's
   [emoji helper](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-menu-emoji-insert)
   uses a sensitive clipboard offer. Its [history service](https://github.com/omacom/omarchy/blob/v4.6.3/shell/plugins/clipboard/capture.sh)
   filters that signal and [universal paste](https://github.com/omacom/omarchy/blob/v4.6.3/default/hypr/bindings/clipboard.lua)
   understands terminal shortcuts. This still changes the clipboard. Other
   managers can retain it. Prefer manual Copy if preservation is uncertain.
   Never overwrite a newer copy or retry automatically after partial insertion.
4. Test native GTK, Firefox, Chromium/Helium, Electron/VS Code, a terminal,
   XWayland and an input method, with at least two keyboard layouts. Use a
   local form with event capture. Verify text, focus, no submit, clipboard
   contents and history independently. A successful command exit alone cannot
   establish that the field received the text.

### Choose models by language

Follow the [Mac language policy](../../Siloquy/Models/DictationLanguage.swift).
Use [transcribe.cpp with Rust bindings](https://docs.rs/transcribe-cpp/latest/transcribe_cpp/)
first. It supports both [Parakeet variants](https://github.com/handy-computer/transcribe.cpp/blob/v0.6.0/docs/models/parakeet.md).
Pin the native library and bindings together. Compare a local ONNX reference
if accuracy or speed disappoints. Don't reuse a FluidAudio model directory
on Linux.

| Rollout | Recognition | Qualification |
| --- | --- | --- |
| First sentence | English → Parakeet TDT v2 Q8, about 730 MB | Match punctuation, names, corrections and numbers against the Mac. |
| First multilingual trial | European and Brazilian Portuguese → v3 Q8, about 740 MB total | One shared model. Keep locale and writing style separate. v3 auto-detects speech and cannot guarantee dialect. |
| Next | Dutch, Swedish and Russian → v3 | Include Swedish spoken with English technical terms. Validate with native speakers. |
| Apple Speech languages | Spanish, French, German and Italian → v3 | This is the Mac fallback. Compare quality per language before enabling. |
| Remaining Mac languages | Afrikaans and Ukrainian → Whisper large-v3-turbo | Start with the current Mac policy. Verify the Linux format, runtime and memory separately. |

Use [Gemma 4 E4B](../../Siloquy/Services/AIEnhancement/GemmaService.swift)
for optional Refine wording and Translate. Try the identical pinned model,
the same prompt and output filters using Google's Linux C API in a separate
worker. Start on CPU. Test GPU acceleration and multi-token prediction only
after measuring quality, energy, latency, device recovery and cancellation.
Apple's macOS acceleration path does not carry across. Omarchy's
[MLX Parakeet experiment](https://github.com/joshuaswarren/omarchy-mlx/blob/27418efff155b3d2c0fc605f9a281aee5decee63/docs/parakeet.md)
still calls out qualification work. If LiteRT fails, compare
[Google's Q4 GGUF](https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf)
through llama.cpp internally. That changes the model artefact and requires
fresh evaluation. Keep a single user-facing recommendation.

Download once per model on demand. Check space for staging and rollback.
Pin the revision, byte count and SHA-256, resume a partial transfer only if
it is the same revision, verify before atomic rename, then run a short
inference test. Keep a working previous revision until its replacement passes.
Recheck files after restart. Offer Repair when a model is missing. Keep the
original available after a worker error, with Retry and Use original actions.

### What the Linux binaries tell us

I verified the published SHA-256 digests and inspected the ELF headers inside
these release archives in memory on macOS. The results narrow down the
dependencies to test. Speed and accuracy still need measurement on Linux.

| Release artefact | Observed |
| --- | --- |
| [transcribe.cpp 0.6.0](https://github.com/handy-computer/transcribe.cpp/releases/tag/v0.6.0) Linux aarch64 CPU/Vulkan | All 12 ELF libraries have minimum load alignment 64 KiB. |
| Same release, Linux x86-64 CPU/Vulkan | Contains separate x64, Ivy Bridge and Haswell CPU modules. Use [dynamic backends and a conservative base](https://github.com/handy-computer/transcribe.cpp/blob/v0.6.0/bindings/rust/sys/build.rs). Avoid global AVX2 or build-host optimisation. |
| [LiteRT-LM 0.21.0](https://github.com/google-ai-edge/LiteRT-LM/releases/tag/v0.21.0), `litert_lm_c_api-1.2.0.zip` | Contains `lib/linux_arm64/liblitert-lm.so` and `lib/linux_x86_64/liblitert-lm.so`, both with 2 MiB load alignment, plus headers. A native app can test this route without bundling Python. |

The [Aurora kernel](https://github.com/omacom/omarchy-pkgs/blob/e0d31f18a56afbaf4c291368147902b0144fc642/pkgbuilds/linux-aurora/config#L463)
uses 16 KiB pages. Check the actual page size and every packaged executable
and dependency with `readelf -lW` on target. [Correct alignment](https://asahilinux.org/docs/sw/broken-software/)
is necessary. Model mapping, other dependencies, CPU selection and a full
decode still need native testing.

<details>
<summary>Candidate download pins for the first benchmark</summary>

Speech pins come from the model publishers' file metadata. The Gemma pin
comes from the beta. Verify the downloaded bytes independently during the
trial. Weights were not downloaded for this investigation.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| [parakeet-tdt-0.6b-v2-Q8_0.gguf](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v2-gguf/tree/58239cf6d0ecb0af921e7936c1e5e0a8dba91dbb) | 729,574,912 | `f0d0e99cebb6d3b83f1f7069b82b5d3c2e39a54545b0da039cb4bafd9c4e5caa` |
| [parakeet-tdt-0.6b-v3-Q8_0.gguf](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf/tree/d8d8c32cb2017c57e5307767343e97870f8a7f53) | 739,508,576 | `5859f77944efcd8eafa23a6350731960b2b55b2203df51f319665c807d802cc7` |
| [gemma-4-E4B-it.litertlm](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/tree/f254b5ba6e36f7d89cc7892e268e9877bc20f0a0) | 3,659,530,240 | `0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0` |

</details>

## Keeping Mac and Linux in step

Use **one repository, one product specification and separate release schedules**.
Leave the Mac project where it is. Start a short-lived Linux branch from the
tested checkpoint and put the Cargo workspace under `linux/`. Merge in small
steps once the redesign is reviewed. The existing [iOS prototype](../../ios/README.md)
is independent. Keep it out of the critical path.

| Share under `shared/` | Keep platform-specific |
| --- | --- |
| Versioned locale IDs, output choices, language fallbacks, model download metadata and capability flags | Runtime, model format and acceleration for each OS and CPU |
| Prompt text, [English spelling](../../Siloquy/Models/EnglishVariant.swift), translation intent and expected filtering | Native controls, permissions, audio, default shortcuts, text insertion and update flow |
| Synthetic test cases for dictionary, cancellation, retries, retention, stats, import/export and output numbering | SwiftData and SQLite files, user settings and history. No automatic transfer of personal data |

Begin by writing fixtures against the existing Swift behaviour. Extract
versioned JSON and text resources incrementally with a comparison test before
switching the Mac to read them. Use a shared change checklist and one work
item per user outcome with Mac, Linux, help and test checkboxes. Test shared
changes on both platforms. Track intentional exceptions, their reason and
review date. Revisit a portable Rust library only when duplicated rules prove
costly. Keep Rust out of the Mac build until then.

**A good first cross-platform test** starts with English, Dutch and Swedish.
Refine remains available with English alone. Adding languages assigns stable
translation slots even when the current language changes. Selecting Dutch
leaves the Dutch target inactive. A one-off change applies to exactly one
dictation. A failed translation retains Original. Preserve a saved Australian
spelling preference across restart and upgrade. These tests check intent and
state independently of keyboard layout and probabilistic model output.

**Private handoff.** A [Git bundle](https://git-scm.com/docs/git-bundle)
moves the branch without publishing. The following is a one-way handoff
from the Mac into a clean clone which already has `v0.18.0`. Transfer the
bundle over a trusted private connection. It contains committed changes only.

```sh
# Mac, from the project root
git bundle create ../siloquy-private.bundle v0.18.0..codex/siloquy-dev-redesign

# Linux, from the receiving clone with the transferred bundle one level up
git bundle verify ../siloquy-private.bundle
git fetch ../siloquy-private.bundle refs/heads/codex/siloquy-dev-redesign
git switch -c linux/omarchy-prototype FETCH_HEAD
```

After that, work in the Linux checkout remotely or exchange incremental
bundles. Keep one authoritative branch for each active change. No signing
keys, private builds, preferences or dictations belong in Git.

## Installation, trust and rollback

1. **Private build.** Start with an Arch `PKGBUILD` and a clean native build
   for each tested architecture. Produce a versioned `.pkg.tar.zst` for
   `aarch64` or `x86_64`. The Apple [hardware identifier](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-hw-platform)
   is `aarch64-apple`, while the package architecture is `aarch64`.
   Install executables, user service, desktop entry, icon, licences and
   offline help. First-run setup owns model downloads and user configuration.
2. **Sign.** Use a dedicated OpenPGP release key with a protected signing
   subkey, offline recovery material and a published full fingerprint. Sign
   the package, source archive and checksums on a trusted signer. Keep private
   keys out of build jobs. [makepkg](https://man.archlinux.org/man/makepkg.8.en)
   supports `--sign --key` on a trusted host. Arch package trust is independent
   of the Mac Developer ID and Sparkle keys.
3. **Verify and install.** Send the public key, matching source, package and
   detached signature privately. Confirm the full fingerprint by a separate
   trusted channel. Verify with [gpgv](https://man.archlinux.org/man/gpgv.1.en)
   using a dedicated keyring containing only that verified public key. Use
   `sudo pacman -U "$package"` after verification, with `package` set to the
   verified local file path. Respect [LocalFileSigLevel](https://man.archlinux.org/man/pacman.conf.5).
   If local trust is required, review and provision the verified key using
   [pacman-key](https://man.archlinux.org/man/pacman-key.8). Never disable
   signature checks. Verify that the installation process rejects a modified
   package and an unknown key.
4. **Roll back.** Let people revert providers immediately through Setup →
   Defaults → Dictation. Keep a previous signed package plus a pre-upgrade,
   consistent database and settings backup. Stop the service before replacing
   binaries. Test both downgrade and re-upgrade, including new dictations.
   Preserve post-upgrade entries separately before restoring any older snapshot.
   Test against current libraries because rolling updates can break old packages.
5. **Uninstall.** If Siloquy is still selected, restore the prior installed
   provider before removing our adapter. If it is gone, offer the remaining
   providers. Leave any later choice alone. Stop and disable our user unit,
   remove only our menu entry, reload bindings and remove the package. Offer
   a separate explicit action for deleting personal history and models.
   Verify after login that no dead shortcut or stale service remains.

Keep [GPLv3](../../LICENSE), VoiceInk attribution and notices. Supply matching
source and build instructions with each distributed build. Review every
redistributed native library and model. Credit NVIDIA and the converters
for [v2](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v2-gguf) and
[v3](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf), including
the [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) licence and
conversion details. Retain applicable [Gemma E4B](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm)
Apache 2.0 notices. Keep large weights out of the package.

**Protect Mac updates.** [The website](../../docs/index.html) and
[README](../../README.md) link to `releases/latest/download/Siloquy.dmg`.
A Linux-only GitHub release marked Latest could break both. Reserve `vX.Y.Z`,
`VERSION`, `appcast.xml` and [the Mac publish target](../../Makefile) for macOS.
Use Linux-only tags such as `linux-v0.1.0` with a separate changelog and
[explicitly set `--latest=false`](https://cli.github.com/manual/gh_release_create).
Keep the Linux package watcher restricted to stable Linux tags. Before any
Linux publication, move Mac downloads to a platform-specific verified link
or enforce a check that the latest Mac DMG still resolves. Use pacman for
Linux updates. Do not create release tags for private tests.

## Getting into Omarchy

1. **Win testers first.** With approval, show a short [Show and tell](https://github.com/omacom/omarchy/discussions)
   demo. Disconnect the network after setup. Speak English, refine one
   sentence, translate Portuguese, recover the original and switch back.
   Publish actual chip, RAM, latency, memory and known limitations. Invite
   Portuguese, Dutch and Swedish speakers plus a modern x86-64 tester.
2. **Submit one package to the [Omarchy Package Repository](https://github.com/omacom/omarchy-pkgs#contribute-a-package).**
   It accepts direct recipes and supports both architectures. Fork from
   `master`, use `bin/add-package siloquy --local --scaffold`, pin sources
   and checksums, vendor the verified public key with `validpgpkeys`,
   configure `.omarchy/package.json` and `release/owners.json`. Run
   `bin/build --package siloquy` and the `--arch aarch64` variant for the
   architectures claimed. Include native installation and rollback evidence.
   Maintainers control acceptance. Their build and publishing pipeline signs
   packages and manages promotion through edge, rc and stable.
3. **Propose a fourth menu item separately.** Discuss interest before the PR.
   Coordinate ownership of wrapper files so the distro and the package never
   install the same path. Cover setup, selection, removal including the parent
   visibility condition, curated metadata, translations, docs and dispatch
   tests. Follow the [PR template](https://github.com/omacom/omarchy/blob/v4.6.3/.github/pull_request_template.md)
   with before/after screenshots, a short recording and observed results.
   The private menu extension remains useful if a stock entry is declined.
4. **Optional later channels.** The [AUR requires x86-64 support](https://wiki.archlinux.org/title/AUR_submission_guidelines#Rules_of_submission).
   Consider it after x86 testing. A [shell plugin](https://omarchy.org/manual/shell-plugins/)
   could offer a small status widget if users request one. The core app can
   ship independently of the plugin marketplace.

## Delivery plan and stop conditions

Planning estimates for one experienced developer with both machines available.
These exclude upstream review, OS installation, external testing and waiting
for driver fixes. Re-estimate after the first week.

| Stage | Effort | Evidence before moving on |
| --- | --- | --- |
| 1. Feasibility | 3–5 days | Real mic and USB fallback, English v2 and Portuguese v3, fixed text into two editors, provider switch and undo, E4B smoke test. Record failures before UI work. |
| 2. Daily dictation | 1–2 weeks | User service, keyboard handling, recorder, cancellation, downloads, recovery and a signed private ARM package. Make the Intel speech test part of this stage. |
| 3. Writing and parity | 2–3 weeks | Setup and help, per-language output, refinement, translation, history, retries, retention, dictionary and stats. Track file transcription and remaining languages explicitly until qualified. |
| 4. Distribution | 1–2 weeks | Clean installs on supported hardware, upgrade, rollback, uninstall, signatures, evidence from a modern x86-64 tester and an optional upstream proposal. |

**Proposed acceptance tests**

* Use licensed or newly recorded test clips with consent. Include short and
  long speech, accents, restarts, mixed languages, technical terms, names,
  dates and numbers. Keep personal history out of source, logs and CI.
* Time cold and warm runs separately. Measure key-to-record, stop-to-visible
  text, refinement time, peak memory, idle CPU, swapping and battery impact.
  Aim for warm recording feedback under 150 ms and a 95th percentile below
  two seconds from stop to Original for ten seconds of speech on the M1.
  Report Intel independently. Compare identical audio with the Mac beta,
  Voxtype and Hex. Review meaning and spelling alongside word error rate.
* Run at least 100 deliveries per supported app class including focus
  changes, cancellation and rapid restarts. Any wrong-target delivery,
  duplicate, unexpected clipboard change or submitted command blocks
  automatic insertion for that path. Keep manual recovery available.
* Interrupt the network mid-download, fill storage, corrupt a model, kill a
  worker, switch provider during refinement, sleep mid-recording and reopen
  offline. Test deletion, retention and rollback with synthetic history.
  Verify no microphone stream when idle and no outbound traffic during offline
  dictation. If either model fails, say which capability is unavailable.

**Decision after week one.** Proceed with a private beta if the M1 can hear,
transcribe and deliver reliably offline. Keep Intel support provisional until
its own tests pass. If direct insertion is unreliable, decide whether a
manual-copy trial is useful before spending time on the remaining UI. If the
speech and writing experience offers no practical improvement over the
existing providers, revisit the case for maintaining a separate Linux app.
