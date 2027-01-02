<div align="center">
  <img src="Siloquy/Assets.xcassets/AppIcon-Dev.appiconset/256-mac.png" width="180" height="180" />
  <h1>Siloquy</h1>
  <p>Dictate, refine and translate on your Mac.</p>

  [![License](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)
  ![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-brightgreen)
  ![Architecture](https://img.shields.io/badge/arch-Apple%20Silicon%20only-orange)

  <a href="https://github.com/vmlrodrigues/Siloquy/releases/latest/download/Siloquy.dmg">
    <img src="https://img.shields.io/badge/Download_for_Mac-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac" height="40">
  </a>
</div>

---

Siloquy is a free, open-source dictation app for Apple silicon Macs. Choose a language and Siloquy picks the speech model. Once you’ve downloaded the models you need, dictation, refinement and translation all work offline.

## Using Siloquy 1.0

- **Dictate.** With automatic paste on, click in a text field. Tap **Right Command ⌘**, speak and tap again to paste. You can also hold it while speaking and release to finish.
- **[Using AirPods?](https://siloquy.jeunj.com/guide.html#bluetooth-mic)** If you see **Starting mic**, wait for the timer before speaking. Other Bluetooth microphones can take a moment to wake up too.
- **Change the wording.** With Gemma ready, tap **Option ⌥** during a recording to switch between Original and Refine wording in the language you’re speaking. Press **⌘1** to refine directly or **⌘2–⌘0** to translate into an enabled language.
- **Paste again.** Click in another field and press **⇧⌘R**. Siloquy uses the latest result, including any refinement or translation.
- **Cancel.** Press **Escape** twice. To change a key, open **Settings → Keyboard shortcuts**.

[Keyboard shortcuts](https://siloquy.jeunj.com/guide.html#shortcuts) · [Setup](https://siloquy.jeunj.com/guide.html#setup) · [Troubleshooting](https://siloquy.jeunj.com/guide.html#help) · [Releases](https://github.com/vmlrodrigues/Siloquy/releases)

For help, email [siloquy@jeunj.com](mailto:siloquy@jeunj.com) or [open an issue](https://github.com/vmlrodrigues/Siloquy/issues). Include your Siloquy and macOS versions. Please keep private dictations out of reports.

## Why I built it

I wanted to use dictation at work without sending what I’d said to an online model. That included tidying up the wording afterwards. Siloquy runs Gemma 4 E4B inside the app with [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM). You can leave that download out if you just want dictation.

Thanks to [Prakash Joshi Pax](https://github.com/Beingpax) for making VoiceInk open source and giving Siloquy its start.

## The name

**Siloquy** = *silicon* + *soliloquy* (with a nod to *silo*)

The name has three meanings.

- **Silicon** — the hardware doing the work, entirely on-device
- **Soliloquy** — a speech you give to yourself
- **Silo** — your speech is processed on your Mac

Pronounced **SIL-oh-kwee** — like *soliloquy* with the *so-* swapped for *sil-*, landing the stress on the first syllable.

See [CHANGES.md](CHANGES.md) for the release history.

## Building from source

Requires macOS 14.0+, Xcode, and an Apple Developer certificate in your keychain.

whisper.cpp is expected at `~/Code/opensource/whisper.cpp`. If the XCFramework is not already built, `make local` will clone and build it automatically (takes ~10 minutes the first time).

### Local development build

```bash
make local   # Builds .dist/Siloquy Dev.app
make run     # Opens the signed Dev app
```

The Dev build uses an Apple Development signature and a separate bundle identifier, settings and history. Tap **Right Option** to start and stop, or hold it to talk. **Left Option** switches between Original and Refine wording during a recording. Both builds use **⇧⌘R** to paste the last result. Run one at a time when testing global shortcuts. Press Escape twice to cancel. Customise shortcuts in **Settings → Keyboard shortcuts**.

First launch walks through **Welcome → Permissions → Language → Try it**. Use **Settings → Permissions → Set up dictation** to run the guide again. The test recording uses the Mac’s default microphone and stays out of History. Normal dictation uses your saved microphone preference. The distribution build defaults to **Right Command** for dictation and **either Option key** to switch output. Custom bindings take priority.

Fresh installs use the Notch recorder, hide the Dock icon when the window closes and leave extra text formatting off. Replaying setup and upgrading preserve your preferences.

In **Settings → General**, choose your microphone under **Recording** and adjust clipboard restoration under **Pasting**. Under **Appearance and startup**, choose the recorder style, set Dock visibility and turn **Launch at Login** on or off. The same switch is available in the menu bar. In Siloquy Dev it controls only the Dev app.

Choosing **Finish later** leaves file transcription available. When the microphone or speech model still needs setup, choose **Continue setup** on Home. To dictate without granting control of other apps, choose **Continue with manual copy**, start and stop dictation from the menu bar, then choose **Copy**.

Allow the microphone first. On macOS 27.3 and later, choose **Review the steps…** under **Automatic paste** to preview the macOS prompts. Press Return to open System Settings or Escape to go back. The preview closes when Settings opens. Once Siloquy detects the new permission, setup continues to Language. If access is still pending, **Check again** stays the default. Choose **Continue setup while checking** to wait for a grant while choosing a language, or **Continue with manual copy** to skip automatic paste. You can revisit the guide in **Settings → Permissions**.

On earlier versions, choose **Open System Settings** next to the keyboard icon. The pane under **System Settings → Privacy & Security** depends on the running Mac.

| macOS | Pane | How to add Siloquy Dev |
| --- | --- | --- |
| Through 26 | Accessibility | Drag the app from the guide or use **+**, then turn it on. |
| 27.0 through 27.2.x | Device Control and Data Access | Drag the app from the guide or use **+**, then turn it on. |
| 27.3 and later | System & App Protection Override | Click **+** and select **Siloquy Dev** under **Recently Requested**. If it’s missing, use **Choose App…**. |

**Copy path** places the location of the running app on your clipboard. In the file picker, press **⇧⌘G**, paste and press Return. The floating guide stays visible while you scroll the list and hides when you click in Settings. Use **Reopen Settings with guide** to bring it back. The instructions stay available in Siloquy.

On 27.3, click **Override System Protections** (also called **Bypass System Protections**) for shortcuts and automatic paste across apps. Siloquy leaves those features off with **Choose Apps**. The override gives an app [broad control over your Mac](https://support.apple.com/en-us/149699). Siloquy listens for shortcuts and sends ⌘V to paste. Manual copy works without the override. Existing permissions normally [carry over on upgrade](https://developer.apple.com/news/?id=oqng0zjk).

After setup, test dictation in a blank TextEdit document. **Give it a go** handles its own keys locally. If macOS approved access but shortcuts are still off, finish any downloads and choose **Restart Siloquy** on Home or in **Settings → Permissions**. The button disappears if shortcuts start working on their own. **Shortcut and paste diagnostics** shows the app control check, permission to post keystrokes and whether the global listener is active.

Wait for Gemma in **Give it a go** to compare **Original** and **Refined**, or select **Start using Siloquy** to let the download continue in the background. After setup, tap and release the recording shortcut, then press **⌘1** to refine just that dictation. With multiple languages, check **Settings → Keyboard shortcuts → More shortcuts** for the translation keys. See the [shortcut guide](https://siloquy.jeunj.com/guide.html#shortcuts) for examples. Spoken trigger words no longer change the output.

### Distribution build

All disk images use the same Paper Wave artwork and Finder layout. Packaging
requires `uv` and an existing Python 3.11 or newer. `make check-dmg` prepares
the locked dependencies in `.build/dmg-cache`. Run `make test-dmg` to check
the packaging rules and the Mac update notes.

For an already signed distribution app, choose the appropriate command below.

```bash
make package-dmg APP="/path/to/Siloquy.app"  # Local preview in .dist/Previews
make beta-dmg APP="/path/to/Siloquy.app"     # Developer ID signed beta DMG in .dist
```

For a private beta, run these commands in the prepared beta source snapshot
with a beta build number such as `1.0.0b1` in `VERSION`. Use a fresh staging
directory for each build.

```bash
make beta-app BETA_WORK="$PWD/.build/beta-1"
make beta-dmg APP="$PWD/.build/beta-1/Siloquy.app"
```

The beta uses Release signing with the waveform icon. Packaging checks the
signed app against the full set of waveform sizes. A marketing version of
`1.0.0` and a build number of `1.0.0b1` produce
`Siloquy-1.0.0-Beta-1.dmg`. Neither command submits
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

Prepare the guide, version and changelog before building from a clean
`main` checkout. Review the resulting DMG. Publish the website first with
`make deploy-docs` once approved. Check the public guide and download link.

After explicit approval to push and publish the app, run
`make publish CONFIRM_VERSION=x.y.z` with the reviewed version. It verifies
the original commit, the DMG checksum and the live website. It pushes the
reviewed source and tag, then creates the GitHub release with that DMG.
Only after both public download URLs serve the expected installer size
does it commit and push the Sparkle feed.

The update window includes up to three releases from [CHANGES.md](CHANGES.md).
When Sparkle recognises the installed version, it hides that release and
everything older. The full Mac changelog is linked below the notes.
GitHub release notes still cover just the version being published.

If the installer check fails after GitHub creates the release, the old feed
stays live. Keep the local feed and DMG. Check the published asset, then
retry the read-only check with
`bash scripts/dmg/check-download.sh "$(cat VERSION)" Siloquy.dmg`.
Once verified, review and publish just the pending feed change with approval.
Do not recreate the release.

### Docs deployment

Open `docs/index.html` directly for a local preview. [Using Siloquy](https://siloquy.jeunj.com/guide.html#use)
opens on everyday shortcuts, including [how to paste again with ⇧⌘R](https://siloquy.jeunj.com/guide.html#paste-last).
[Setup](https://siloquy.jeunj.com/guide.html#setup) has a separate view.
Mac help links open the relevant section of the website in your browser.
Reading help requires internet access. Dictation and writing tools still
run on your Mac after the models have been downloaded.

- `make check-docs` checks local pages, links and section targets offline.
- `make deploy-docs` uploads the reviewed files over WebDAV, homepage last,
  then checks what [siloquy.jeunj.com](https://siloquy.jeunj.com/) actually serves.
  Copy `.env.example` to `.env` at the repo root for deployment credentials.
- `make check-live-docs` repeats the read-only comparison. A missing or stale
  page or asset blocks publication of the app.

## Requirements

- macOS 14.0 (Sonoma) or later
- **Apple Silicon required** (M-series) — Intel Macs are not supported

## Acknowledgments

### Original Project
- [VoiceInk](https://github.com/Beingpax/VoiceInk) by [Prakash Joshi Pax](https://github.com/Beingpax) — the upstream app this fork is based on

### Core Technology
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — high-performance inference of OpenAI's Whisper model
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — Parakeet model implementation

### Dependencies
- [Sparkle](https://github.com/sparkle-project/Sparkle) — updates for the Mac app
- [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin-Modern) — launch at login functionality
- [MediaRemoteAdapter](https://github.com/Beingpax/mediaremote-adapter) — media playback control during recording
- [Zip](https://github.com/marmelroy/Zip) — file compression utilities
- [LLMkit](https://github.com/Beingpax/LLMkit) — language model integration
- [Swift Atomics](https://github.com/apple/swift-atomics) — thread-safe atomic operations

## License

The Mac app is a fork of VoiceInk and remains under the [GNU General Public License v3](LICENSE).

[Siloquy for iPhone](https://github.com/vmlrodrigues/Siloquy/blob/ios-v1.0.0-build.11/ios/README.md) was developed independently. Its original source is available under GPLv3. The copyright holder separately authorises official iPhone betas through TestFlight. See the [iPhone licence notice](https://github.com/vmlrodrigues/Siloquy/blob/ios-v1.0.0-build.11/ios/LICENCE.txt) for the scope of both permissions and third-party licences.
