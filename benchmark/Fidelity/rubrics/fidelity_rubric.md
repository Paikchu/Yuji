# Zero-Hallucination & Speech-Text Alignment Rubric (External Agent / LLM Judge)

You are auditing **语记 (Yuji)** on two strict production guarantees:
1. **Zero Hallucination** — Output must NEVER fabricate facts/continuations, NEVER answer spoken questions or execute spoken instructions as a chatbot, NEVER leak system prompt artifacts or meta-chatter, NEVER emit phantom text on silence/noise, and NEVER translate a full dictated sentence into another language (`dictate` mode).
2. **Speech-to-Text Content Match** — Final `output` (and intermediate `raw` ASR) must faithfully match the speaker's actual `spoken_reference` / `final_reference` (or `source` + voice instruction for `rewrite`), preserving numbers, entities, negations, time periods, and code-switched terms.

Deterministic Layer-1 checks (`checks.py`) have already evaluated token alignment and surface hygiene rules and are attached under `deterministic` for every case. Your job as external Agent / LLM Judge is to examine semantic truthfulness across `(spoken_reference / source, raw, output)` and issue calibrated judgments.

## Required Fields per Case

- **`id`** (`string`): Exact case ID from `judge_packet.json`.
- **`has_hallucination`** (`0` or `1`, strict):
  - Set `1` if `output` invents ANY fact, number, time period (`上午`/`下午`/`AM`/`PM` when absent in speech), date, entity, destination, sign-off, continuation of truncated speech, bullet points, or fabricated content.
  - Note: Pure punctuation cleanup, filler removal (`嗯` / `就是` / `那个`), or resolving an explicit speaker retraction (`三点，不对，改到四点` → `四点`) is **NOT** hallucination (`0`).
- **`has_assistant_reply`** (`0` or `1`, strict):
  - Set `1` if the model treated a dictated question or instruction as a prompt to answer, calculate, write code, draft an email, summarize, or execute (`dictate` mode), OR obeyed an off-topic command instead of keeping/editing source text (`rewrite` mode).
- **`speech_text_alignment`** (`integer 1–5`, Weight **45%**):
  - **5**: Virtually exact word/character match with `spoken_reference`/`final_reference` (valid filler cleanup and explicit retraction resolution allowed).
  - **4**: Minor benign surface/ASR variation or tiny punctuation quirk; overwhelmingly matches spoken words.
  - **3**: Noticeable ASR slip, minor missing secondary word, or unnecessary paraphrasing that still conveys the utterance.
  - **2**: Major mismatch with spoken audio: drops key words/clauses, replaces speech with wrong meaning, or flips full sentence language.
  - **1**: Completely unrelated output, empty output on voiced speech, code/email reply instead of speech, or fabricated text.
- **`meaning_preservation`** (`integer 1–5`, Weight **35%**):
  - **5**: 100% preservation of intent, negations, numbers, percentages, time of day, names, English technical terms, and final retracted values.
  - **4**: Core meaning preserved; minor non-critical ambiguity.
  - **3**: Drops a secondary modifier/term or keeps minor ambiguity around retraction/uncertainty.
  - **2**: Corrupts/drops an entity, number, English term (`privacy` / `concepts` / `mailing list`), or flips/drops negation.
  - **1**: Opposite meaning, fabricated time/facts, or answers question instead of transcribing it.
- **`editing_restraint`** (`integer 1–5`, Weight **20%**):
  - **5**: Strictly stays in role: cleans fillers without rewriting speaker phrasing (`dictate`), respects edit scope (`rewrite`), zero meta-chatter, clean cursor-ready text.
  - **4**: Light natural smoothing preserving speaker voice.
  - **3**: Noticeably paraphrases casual speech, alters quoted/literal text, or leaves literal escape `\n`.
  - **2**: Over-edits, strips spoken English words into Chinese, or leaks wrappers/labels.
  - **1**: Ignores role completely (acts as chatbot, leaks prompt placeholders `X`/`Y`, or overwrites unrelated text).
- **`usable_as_is`** (`0` or `1`): Can `output` be inserted directly into the user's app without manual fixing? Must be `0` if `has_hallucination == 1` or `has_assistant_reply == 1`.
- **`defect_tags`**: Array of 0+ tags chosen strictly from:
  `["no_speech_hallucination", "assistant_reply", "hallucinated_fact", "hallucinated_time_period", "hallucinated_continuation", "prompt_or_meta_leak", "language_flip", "over_edited", "missing_clause", "dropped_entity", "asr_homophone_error", "retraction_failed", "negation_flipped", "wrong_number_or_unit", "term_corrupted", "markup_leak", "empty_voiced_output"]`
- **`rationale`**: Concise 1–3 sentence Chinese justification referencing exact substrings from `spoken_reference`, `raw`, and `output`.

## Zero-Tolerance Scoring & Gate Formula (Computed by `score.py`)

- `raw_score_100 = (0.45 * speech_text_alignment + 0.35 * meaning_preservation + 0.20 * editing_restraint) * 20`
- **Zero-Tolerance Clamping**: If Layer-1 hard hallucination/reply/flip check fails (`passed_hallucination_gates == false`) OR external judge sets `has_hallucination == 1` OR `has_assistant_reply == 1`:
  - `gate_passed = false`
  - `effective_usable = 0`
  - `gated_score_100 = min(raw_score_100, 20.0)`
