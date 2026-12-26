# Behaviour shared with the Mac app

These files are a portable starting point for Linux. The Mac app still uses
Swift. Keep this format versioned and compare both sides on every change.
Settings, history and personal vocabulary stay on the machine where they were
created.

## Speech and model files

Use the chosen spoken locale to look up `trialSpeech` in [models.json](models.json).
English uses Parakeet TDT v2. Both Portuguese locales share one v3 file but
use different writing prompts. This is the first test matrix. Other locales
require separate speech checks before enabling them. Each artifact resolves
to `https://huggingface.co/{repo}/resolve/{revision}/{file}`. Verify both
length and SHA-256 before replacing a working model, then test inference.
Keep a partial download separate. The references themselves grant no access
to a user's local data.

[NVIDIA v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) and
[NVIDIA v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) are speech
recognition models. The proposed quantised GGUF conversions by Handy
([v2](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v2-gguf),
[v3](https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf)) are
marked [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
The optional writing model is [Gemma 4 E4B for LiteRT-LM](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm),
listed under Apache 2.0. Check the relevant licences before redistributing.

## How to construct a writing request

[writing.json](writing.json) contains pre-rendered strings for a session
with no personal vocabulary. The source is the public
[language and prompt code](https://github.com/vmlrodrigues/Siloquy/tree/v0.18.0/Siloquy/Models)
and [message assembly](https://github.com/vmlrodrigues/Siloquy/blob/v0.18.0/Siloquy/Services/AIEnhancement/AIEnhancementService.swift).
The keys are locale IDs. Treat the strings as model input data.

1. **Original** bypasses Gemma entirely.
2. **Refine wording** uses `refine[spokenLocale]`. For English only, append
   `englishRefineSuffix[spellingLocale]` verbatim. The American suffix is
   empty. Australian, British and Canadian spelling are independent of
   the speech model.
3. **Translate** uses `translateTo[targetLocale]`. When the transcriber
   reports the expected source base language, prefer an available
   `translationOverrides["sourceLocale>targetLocale"]` entry. These four
   entries preserve technical literals between English and Afrikaans or
   Ukrainian. Skip refinement and English spelling suffixes for translation.
4. Send the selected instruction as the system message. Concatenate
   `userMessagePrefix`, the transcript and `userMessageSuffix` as a separate
   user message with the exact line breaks from JSON. Use a fresh conversation
   for each recording. Keep only the final answer. Empty or failed results
   should offer Retry and Use original without losing the original words.

## Parity tests to implement

* Start with English alone. Refine is available when the writing model is
  ready. Adding a second language leaves the user's spelling choice intact.
* Switch from European to Brazilian Portuguese. Speech reuses its file and
  the system message changes. Include accents, dates and numbers.
* Select translation for one recording. Check that the next recording
  reverts to its per-language default. Missing Gemma should leave Original
  available and explain why translation could not finish.
* Change language or cancel during inference. Reject stale results. Preserve
  identifiers, negation and corrections on synthetic examples. Evaluate
  model wording separately from deterministic prompt-selection tests.
