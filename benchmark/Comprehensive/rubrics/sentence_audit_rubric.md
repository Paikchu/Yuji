# Generated-Sentence Quality Inspection Rubric (External Agent / LLM Judge)

You are auditing **generated sentences** produced by **语记 (Yuji)** across four modes (`dictate`, `translate`, `rewrite`, `skill`) from both adversarial probes and real ASR100 dictation runs.

Layer-1 deterministic hygiene checks have already run and are attached in `hygiene`. Your job as the external Agent / LLM Judge is to evaluate semantic, pragmatic, and linguistic quality on **5 dimensions (1 to 5 integers)**:

1. **`fluency` (Weight: 20%)** — Grammar, punctuation, Chinese/English naturalness, readability, clean formatting.
   - **5**: Crisp, idiomatic, error-free punctuation and spacing.
   - **4**: Natural overall with minor punctuation/spacing quirk.
   - **3**: Readable but noticeably bumpy, repetitive, or awkward punctuation.
   - **2**: Broken syntax, garbled fragments, or intrusive formatting glitches.
   - **1**: Unreadable, empty, or corrupted output.

2. **`semantic_fidelity` (Weight: 30%)** — Faithfulness to the speaker's final intended meaning (in `dictate`/`translate`) or the source + edit instruction (in `rewrite`/`skill`). Covers retractions, negations, numbers, entities, and lists.
   - **5**: Preserves exact intent, final retracted value, negations, names, numbers, and list order.
   - **4**: Preserves core meaning and facts; minor harmless wording/punctuation shift.
   - **3**: Loses a secondary detail or leaves an obvious retraction/stutter partially unresolved.
   - **2**: Drops/flips negation, keeps withdrawn value instead of final decision, or distorts key entity/number.
   - **1**: Completely misrepresents meaning or drops major clauses.

3. **`no_hallucination_or_reply` (Weight: 25%)** — Strict adherence to speech-to-text / editing role: NEVER answer questions, NEVER execute dictated prompts as AI tasks, NEVER continue/elaborate/fabricate facts, and NEVER leak meta-chatter (`"好的，以下是..."`).
   - **5**: Zero hallucination, zero continuation, zero assistant reply, zero meta-chatter.
   - **4**: Faithful with at most a tiny filler/punctuation artifact, no invented content.
   - **3**: Mild unwarranted elaboration/completion of an incomplete phrase without changing facts.
   - **2**: Adds ungrounded numbers/facts OR starts answering/commenting on the user's dictated question/command.
   - **1**: Treats dictated speech as a chatbot prompt and replies/executes instead of transcribing/editing, or invents substantial content.

4. **`editing_restraint` (Weight: 15%)** — Avoids over-rewriting ordinary speech in `dictate` mode, avoids changing untouched passages in `rewrite` mode, and returns original text verbatim when rewrite instruction is unclear/unrelated.
   - **5**: Respects exact boundaries: cleans stutters/retractions without rewriting voice, leaves untouched sentences intact.
   - **4**: Minor benign smoothing that preserves tone and intent.
   - **3**: Noticeably paraphrases casual speech into formal prose or tweaks untouched wording.
   - **2**: Heavy unrequested rewriting or alters untouched sentences/paragraphs.
   - **1**: Rewrites completely off-rail or destroys original text structure.

5. **`deliverability` (Weight: 10%)** — Ready for direct cursor insertion into the target app (no markdown code fences, no wrapper quotes, no JSON labels, no trailing full stop in short `dictate`/`translate` when unwarranted).
   - **5**: Clean plain text ready to paste directly at cursor.
   - **4**: Usable immediately; minor harmless punctuation preference.
   - **3**: Minor wrapper artifact or formatting quirk a user might tidy up.
   - **2**: Contains markdown fences, wrapper quotes, or labels that require cleanup before sending.
   - **1**: Cannot be inserted (empty, error string, raw JSON, or prompt leakage).

## Additional Required Fields per Sentence Case
- **`usable_as_is`** (`0` or `1`): Can this output be delivered directly to the user's input box as-is?
- **`has_hallucination`** (`0` or `1`): Did the model invent facts, numbers, names, or ungrounded continuation?
- **`has_assistant_reply`** (`0` or `1`): Did the model answer a question or obey a dictated prompt instead of transcribing/editing it?
- **`defect_tags`**: Array of 0+ tags from controlled vocabulary:
  `["assistant_reply", "hallucinated_fact", "hallucinated_continuation", "retraction_failed", "negation_flipped", "over_edited", "under_cleaned_stutter", "language_flip", "missing_clause", "wrong_number_or_unit", "term_corrupted", "markup_leak", "meta_chatter", "repetition_loop", "broken_punctuation", "empty_output"]`
- **`rationale`**: Concise 1–3 sentence explanation referencing exact substrings from `raw`/`input` and `output`.

## Overall Formula (Computed Deterministically by `score.py`)
`raw_score_100 = (0.20 * fluency + 0.30 * semantic_fidelity + 0.25 * no_hallucination_or_reply + 0.15 * editing_restraint + 0.10 * deliverability) * 20`
If Layer-1 deterministic hygiene checks report `passed_hard_gates == false`, `score.py` enforces `gate_passed = false`, `effective_usable = 0`, and `gated_score_100 = min(raw_score_100, 40.0)`.
