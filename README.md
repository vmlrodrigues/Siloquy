# Siloquy for Omarchy

**Feasibility study.** The first milestone is a sentence dictated offline into
an editor, exactly once, with the clipboard unchanged. This branch contains
the host check, model references, writing prompts and evaluation plan. The
Linux application and installer are still to come.

## Start on Omarchy

From a terminal in your normal graphical session, run the following commands.

```sh
git clone --single-branch --no-tags --branch linux/omarchy-prototype https://github.com/vmlrodrigues/Siloquy.git Siloquy-Omarchy
cd Siloquy-Omarchy
bash linux/check-host.sh
```

The check inventories the desktop, default input, CPU, memory, disk and build
tools. It runs without sudo. It leaves settings and the current dictation
provider intact. It never records audio or downloads anything. Finding a
default input confirms that PipeWire sees a source. A separate microphone
test is still necessary.

For a development session, open this directory in Codex and use this prompt.

> Read AGENTS.md and linux/PLAN.md. Run the host check and summarise what
> matters for this machine. Start with the first two feasibility tests. Keep
> my existing dictation provider and shortcuts working. Ask before installing
> packages, downloading weights or starting a microphone recording. Keep
> work local until I approve a push.

## What's here

| File | Purpose |
| --- | --- |
| [Feasibility plan](linux/PLAN.md) | Native ARM64 and x86-64 tests, Omarchy integration, success criteria and rollback |
| [Model catalogue](shared/models.json) | Candidate speech and writing models pinned to revisions, byte counts and SHA-256 digests |
| [Writing prompts](shared/writing.json) | E4B refinement and translation prompts, regional English conventions and transcript wrapper |
| [Shared behaviour](shared/README.md) | How to apply these resources and compare behaviour with macOS |
| [Development guidance](AGENTS.md) | Scope, privacy, testing and contribution conventions |

For the macOS project see [Siloquy on main](https://github.com/vmlrodrigues/Siloquy/tree/main).
This branch starts with an independent history so it can be cloned on its own.
Keep Linux changes under `linux/` and portable files under `shared/`. To
integrate later, review those directories individually with the main project.
Keep platform-specific setup and release instructions separate.

## Licence and acknowledgements

Siloquy is a fork of [VoiceInk](https://github.com/Beingpax/VoiceInk) by
[Prakash Joshi Pax](https://github.com/Beingpax). This work is distributed
under [GPLv3](LICENSE). The writing templates are adapted from Siloquy's
published [v0.18.0 source](https://github.com/vmlrodrigues/Siloquy/tree/v0.18.0/Siloquy/Models).
The referenced models and runtime libraries are separate downloads with their
own licences. No model weights or third-party runtimes are bundled here.
