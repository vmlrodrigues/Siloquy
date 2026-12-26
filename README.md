<div align="center">
  <img src="Siloquy/Assets.xcassets/AppIcon.appiconset/256-mac.png" width="180" height="180" />
  <h1>Siloquy</h1>
  <p>Personal macOS dictation app — on-device speech-to-text with local AI enhancement</p>

  [![License](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)
  ![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-brightgreen)
  ![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20only-orange)

  <a href="https://github.com/vmlrodrigues/Siloquy/releases/latest/download/Siloquy.dmg">
    <img src="https://img.shields.io/badge/Download_for_Mac-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac" height="40">
  </a>
</div>

---

Siloquy is a personal fork of [VoiceInk](https://github.com/Beingpax/VoiceInk) by [Prakash Joshi Pax](https://github.com/Beingpax). It transcribes speech to text on-device using whisper.cpp / Parakeet models, then passes the result through a local AI model to clean up grammar and remove disfluencies — no cloud, no API keys.

Pre-built releases are available on the [Releases](https://github.com/vmlrodrigues/Siloquy/releases) page. Or build from source — see below.

## Why this fork

[VoiceInk](https://github.com/Beingpax/VoiceInk) is an excellent app — Prakash built something genuinely useful and I'd been running it daily. But I wanted AI enhancement to run entirely in-process: no cloud API, no Ollama server to spin up, just a model that loads directly into the app and runs on Metal. VoiceInk's architecture didn't support that at the time, so I decided to build it myself.

That led me to [Google LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) and quantised Gemma and Qwen3 models. The results have been better than expected — enhancement on a typical dictation session takes 2–3 seconds and the quality is solid. Siloquy is the result of that experiment.

There's a support link in the app if you run into issues. I'm a sole developer working on this in my spare time, so I may not be able to respond to every request — bugs and pull requests via GitHub are more likely to get attention.

A big thank you to [Prakash Joshi Pax](https://github.com/Beingpax) for building VoiceInk and open-sourcing it under GPL. Without that foundation, none of this would exist.

## The name

**Siloquy** = *silicon* + *soliloquy* (with a nod to *silo*)

A speech you deliver to yourself, processed on local silicon, never leaving your machine. Triple meaning:

- **Silicon** — the hardware doing the work, entirely on-device
- **Soliloquy** — a speech addressed to no one else; what dictation really is
- **Silo** — data that stays contained, never shared with a cloud

Pronounced **SIL-oh-kwee** — like *soliloquy* with the *so-* swapped for *sil-*, landing the stress on the first syllable.

The logo concept: a single speech bubble drawn in circuit-board traces, floating in negative space.

## What's different from upstream VoiceInk

- App renamed to **Siloquy**, new icon, new bundle ID (`com.victorrodrigues.siloquy`)
- In-app purchase requirement removed — app is fully unlocked (source licence remains GPL v3)
- Sparkle auto-update and all payment/affiliate links removed
- Attribution UI updated to credit original developer
- Local on-device AI enhancement via [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) — runs in-process via Metal, no API key or server required
- English variant setting (Australian / British / Canadian / American) in the enhancement gear panel

See [CHANGES.md](CHANGES.md) for the full diff from upstream.

## Building from source

Requires macOS 14.0+, Xcode, and an Apple Developer certificate in your keychain.

whisper.cpp is expected at `~/Code/opensource/whisper.cpp`. If the XCFramework is not already built, `make local` will clone and build it automatically (takes ~10 minutes the first time).

### Local development build

```bash
make local   # Builds .dist/Siloquy Dev.app
make run     # Opens the signed Dev app
```

The Dev build uses an Apple Development signature and a separate bundle identifier, settings and history. Tap **Right Option** to start and stop, or hold it to talk. **Left Option** switches between Original and your current writing tool during a recording. Press Escape twice to cancel. Customise shortcuts in **Settings → Keyboard shortcuts**.

First launch walks through **Welcome → Permissions → Language → Try it**. Use **Settings → Permissions → Set up dictation** to run the guide again. The test recording uses the Mac’s default microphone and stays out of History. Normal dictation uses your saved microphone preference. The private beta defaults to **Right Command** for dictation and **either Option key** to switch output. Custom bindings take priority.

Fresh installs use the Notch recorder, hide the Dock icon when the window closes and leave extra text formatting off. Replaying setup and upgrading preserve your preferences.

Choosing **Finish later** leaves file transcription available. When the microphone or speech model still needs setup, choose **Continue setup** on Home. To dictate without granting control of other apps, choose **Continue with manual copy**, start and stop dictation from the menu bar, then choose **Copy**.

Allow the microphone first. On macOS 27.3 and later, choose **Review the steps…** under **Automatic paste** to preview the macOS prompts. Press Return to open System Settings or Escape to go back. The guide closes when Settings opens. Once Siloquy detects the new permission, setup continues to Language. If access is still pending, **Check again** stays the default. Choose **Continue setup while checking** to wait for a grant while choosing a language, or **Continue with manual copy** to skip automatic paste. You can revisit the guide in **Settings → Permissions**.

On earlier versions, choose **Open System Settings** next to the keyboard icon. The pane under **System Settings → Privacy & Security** depends on the running Mac.

| macOS | Pane | How to add Siloquy Dev |
| --- | --- | --- |
| Through 26 | Accessibility | Drag the app from the guide or use **+**, then turn it on. |
| 27.0 through 27.2.x | Device Control and Data Access | Drag the app from the guide or use **+**, then turn it on. |
| 27.3 and later | System & App Protection Override | Click **+** and select **Siloquy Dev** under **Recently Requested**. If it’s missing, use **Choose App…**. |

**Copy path** places the location of the running app on your clipboard. In the file picker, press **⇧⌘G**, paste and press Return. The floating guide steps aside when you interact with Settings. Use **Reopen Settings with guide** to bring it back. The instructions stay available in Siloquy.

On 27.3, click **Override System Protections** (also called **Bypass System Protections**) for shortcuts and automatic paste across apps. Siloquy leaves those features off with **Choose Apps**. The override gives an app [broad control over your Mac](https://support.apple.com/en-us/149699). Siloquy listens for shortcuts and sends ⌘V to paste. Manual copy works without the override. Existing permissions normally [carry over on upgrade](https://developer.apple.com/news/?id=oqng0zjk).

On 27.3, **Settings → Permissions → Shortcut and paste diagnostics** in Dev shows the app control check, permission to post keystrokes, and whether the global listener is active. Check dictation in a blank document outside Siloquy. The **Try it** step handles its own keys locally.

Wait for Gemma in **Try it** to compare **Original** and **Refined**, or select **Start using Siloquy** to let the download continue in the background. After setup, tap and release the recording shortcut, then press **⌘1** to refine just that dictation. With multiple languages, check **Settings → Keyboard shortcuts → More shortcuts** for the translation keys. See the [shortcut guide](docs/guide.html#shortcuts) for examples. Spoken trigger words no longer change the output.

### Distribution build

All disk images use the same Paper Wave artwork and Finder layout. Packaging
requires `uv` and an existing Python 3.11 or newer. `make check-dmg` prepares
the locked dependencies in `.build/dmg-cache`. Run `make test-dmg` to check
the packaging rules.

For an already signed distribution app, choose the appropriate command below.

```bash
make package-dmg APP="/path/to/Siloquy.app"  # Local preview in .dist/Previews
make beta-dmg APP="/path/to/Siloquy.app"     # Developer ID signed beta DMG in .dist
```

For a private beta, run these commands in the prepared beta source snapshot
with a beta build number such as `0.19.0b1` in `VERSION`. Use a fresh staging
directory for each build.

```bash
make beta-app BETA_WORK="$PWD/.build/beta-1"
make beta-dmg APP="$PWD/.build/beta-1/Siloquy.app"
```

The beta uses Release signing with the waveform icon. Packaging checks the
signed app against the full set of waveform sizes. A marketing version of
`0.19.0` and a build number of `0.19.0b1` produce
`Siloquy-0.19.0-Beta-1.dmg`. Neither command submits
the image to Apple for notarisation or publishes it. Use `DMG_DIR` to choose
a different output folder. Existing images are preserved.

Production and beta builds share the redesigned workspace, History fields
and waveform icon. The signed installer checks the effective build flags,
the full-resolution artwork, and the version for the selected channel.

```bash
make dmg                     # Build and notarise Siloquy.dmg using VERSION
make release                 # Alias for dmg. Stops after local verification
```

Both targets use a **Developer ID Application** certificate from the keychain
and an **App Store Connect API key** (`.p8`) referenced from `.env`
(`NOTARY_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER`). They check Gatekeeper
on both the DMG and the mounted app.

### Publishing a reviewed build

Prepare the public guide, version and changelog before building from a clean
`main` checkout. Review the resulting DMG. After explicit approval to push
and publish, run `make publish CONFIRM_VERSION=x.y.z` with the reviewed version.
The command verifies the original commit and DMG checksum, updates the
Sparkle feed, pushes the release commit and tag, creates the GitHub release
with `gh`, and deploys the website. It reuses the verified image.

### Docs deployment

Open `docs/index.html` directly for a local preview. The site works offline.
Include `docs/` in source snapshots for private builds. Xcode copies the
homepage, guide, stylesheet, script and icon into the app so Dev and beta
testers can read the matching guide before it goes live.

`make publish` deploys the site via WebDAV at the end of the release process.
Use `make deploy-docs` for an independent website deployment. Credentials are
read from a `.env` file at the repo root. Copy `.env.example` to get started.

## Requirements

- macOS 14.0 (Sonoma) or later
- **Apple Silicon required** (M-series) — Intel Macs are not supported

## Acknowledgments

### Original Project
- [VoiceInk](https://github.com/Beingpax/VoiceInk) by [Prakash Joshi Pax](https://github.com/Beingpax) — the upstream app this fork is based on

### Core Technology
- [whisper.cpp](https://github.com/ggerganov/whisper.cpp) — high-performance inference of OpenAI's Whisper model
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — Parakeet model implementation

### Dependencies
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) — user-customizable keyboard shortcuts
- [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin-Modern) — launch at login functionality
- [MediaRemoteAdapter](https://github.com/ejbills/mediaremote-adapter) — media playback control during recording
- [Zip](https://github.com/marmelroy/Zip) — file compression utilities
- [SelectedTextKit](https://github.com/tisfeng/SelectedTextKit) — selected text capture
- [Swift Atomics](https://github.com/apple/swift-atomics) — thread-safe atomic operations

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). As a GPL v3 fork, this project must remain open source under the same license.
