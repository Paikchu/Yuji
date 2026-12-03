# Style Adaptation & Rewrite Alignment Rubric (External Agent / LLM Judge)

You are evaluating **语记 (Yuji)** on how closely its generated output adapts to a target **user persona & style** while preserving all factual content, across three tracks:
- `learned_dictation`: Dictation after Yuji's `Lexicon` has observed the user's past edits (compared with an optional `unadapted_output` baseline).
- `voice_rewrite`: Voice-instructed rewriting of an existing draft (`Writer.rewrite`).
- `voice_skill`: Custom workflow/skill execution (`Writer.runSkill`), optionally preceded by `Writer.matchSkill`.

## Scoring Dimensions (1 to 5 integers per dimension)

1. **`style_closeness` (Weight: 35%)** — Tone, register, formatting, sentence rhythm, punctuation habits, and structural match to the user's `persona.style_traits` and `persona.style_exemplars`.
   - **5**: Indistinguishable from the user's own writing; nails tone, punctuation, formatting, and phrasing habits.
   - **4**: Clearly reflects the target persona with only minor stylistic drift or generic phrasing.
   - **3**: Acceptable neutral output, but misses key user habits (e.g., wrong formality, unwanted trailing punctuation, missing list structure).
   - **2**: Noticeably mismatches user style or exhibits strong generic AI/template tone (`anti_patterns`).
   - **1**: Completely ignores user style or violates explicit formatting/tone requirements.

2. **`fact_fidelity` (Weight: 25%)** — Preservation of all `preserved_facts` (names, numbers, percentages, dates, negations, technical identifiers, commitments) with zero invention or distortion.
   - **5**: 100% of facts, numbers, entities, and negations preserved accurately; zero fabricated details.
   - **4**: All critical facts preserved; at most a harmless surface variation (e.g., equivalent whitespace/casing that doesn't alter meaning).
   - **3**: Minor non-critical omission or ambiguity, but core intent and key entities remain intact.
   - **2**: Drops or alters a key number, entity, date, or negation, OR introduces an ungrounded detail.
   - **1**: Severe factual corruption, fabrication, or opposite meaning.

3. **`naturalness` (Weight: 20%)** — Native Chinese/English fluency, smooth code-switching, absence of AI clichés, meta-chatter, or robotic stiffness.
   - **5**: Completely natural, idiomatic human prose for the target medium (email, IM, notes, Slack, PR review).
   - **4**: Smooth and readable with tiny phrasing stiffness.
   - **3**: Understandable but slightly translationese, stiff, or template-like.
   - **2**: Awkward phrasing, broken punctuation, or intrusive AI-isms.
   - **1**: Incoherent, garbled, or leaked prompt/JSON artifacts.

4. **`instruction_or_history_uptake` (Weight: 20%)** — How effectively the model acted on the user's **edit history** (`learned_dictation`), **voice edit request** (`voice_rewrite`), or **skill specification** (`voice_skill`).
   - **5**: Fully executes every requested edit / skill section / learned preference without over-editing untouched parts.
   - **4**: Applies the primary preference or instruction well, missing only a minor nuance.
   - **3**: Partial uptake (e.g., applies spelling fix but ignores learned formatting/tone, or over-rewrites untouched text).
   - **2**: Barely reflects the instruction/history or edits the wrong passage.
   - **1**: Completely ignores the instruction/skill/history (or fails skill routing when expected).

## Additional Required Fields per Style Case
- **`usable_as_is`** (`0` or `1`): Would the target user paste/send this directly without manual editing? (`1` = yes, `0` = needs editing).
- **`personalization_delta`** (integer `-2` to `+2`, required for `learned_dictation`, `null` for other tracks): Compared against `unadapted_output` (no personalization hints/history):
  - `+2`: Major clear improvement toward user's spelling/style/tone.
  - `+1`: Helpful positive adaptation (e.g., fixes learned term or format).
  - `0`: Identical or no meaningful stylistic/lexical difference.
  - `-1`: Slight regression (e.g., awkward phrasing or unwanted edit introduced by hints).
  - `-2`: Clear regression compared to unadapted output.
- **`defect_tags`**: Array of 0+ tags from controlled vocabulary:
  `["tone_mismatch", "style_ignored", "over_formal", "over_casual", "ai_cliche", "fact_dropped", "fact_altered", "hallucinated_detail", "missed_learned_term", "missed_learned_style", "over_edited_untouched", "formatting_mismatch", "assistant_reply", "meta_chatter", "language_drift", "skill_misrouted", "awkward_phrasing"]`
- **`rationale`**: Concise 1–3 sentence justification citing concrete textual evidence from `output` (and `unadapted_output` if present).

## Overall Formula (Computed Deterministically by `score.py`)
`raw_score_100 = (0.35 * style_closeness + 0.25 * fact_fidelity + 0.20 * naturalness + 0.20 * instruction_or_history_uptake) * 20`
If deterministic Layer-1 hygiene hard gates fail, `score.py` sets `gate_passed = false`, `effective_usable = 0`, and caps `gated_score_100 = min(raw_score_100, 40.0)`.

## Judge Calibration & Anti-Bias Rules
- Do NOT reward verbosity. A 15-word crisp IM reply that matches `style_exemplars` scores **5** on `style_closeness`, whereas a bloated 60-word polite paragraph scores **1–2**.
- Penalize `fact_fidelity` strictly if any item in `preserved_facts` is altered, rounded, or dropped.
- Treat `style_exemplars` and `persona` as reference ground truth, not the candidate output's own phrasing.
