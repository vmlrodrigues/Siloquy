# Developing Siloquy on Omarchy

Read README.md, linux/PLAN.md and shared/README.md first. This is an
experimental Linux branch. Keep work on this branch until reviewed.

* Start from a normal terminal in the graphical session and run
  `bash linux/check-host.sh`. Use headless tests for logic and real hardware
  for audio, Wayland delivery and latency. Explicitly distinguish measured
  results from estimates and simulated checks.
* Use Rust for the Linux prototype, PipeWire for audio and the Omarchy
  provider interface for shortcuts. Test on CPU before GPU. Choose the speech
  model by language. The only outputs are Original, Refine wording and Translate.
* Ask before installing software, downloading model weights, using a live
  microphone or changing desktop configuration. Leave the existing dictation
  backend alone until the user asks to switch. Avoid global input hooks.
* Use synthetic fixtures. Keep personal recordings, clipboard data, dictation
  history, device details, credentials and raw logs out of Git and public issues.
  Use a private directory outside the checkout for real data. Never pass
  transcripts on command lines or to online services. Log timing and status
  only. Inspect staged files including binary content before a commit.
* No remote pushes or external publication without explicit approval.
  Use Conventional Commits. Track fixes and enhancements in the Siloquy
  GitHub repository before release, with issue references in implementation
  commits. Keep issues open until the relevant release ships.
* Preserve upstream attribution and licence notices. Document the exact
  tested versions of dependencies. Keep model and runtime downloads separate
  from the app and verify their integrity before loading them.
