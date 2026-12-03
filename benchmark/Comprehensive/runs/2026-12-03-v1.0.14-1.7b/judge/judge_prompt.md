# 外部 Agent 主观评测任务书（语记 Comprehensive Benchmark）

你是一名独立的外部评测 Agent（请勿偏袒本地被测小模型）。请基于以下数据与评分标准，对本轮收集的 **风格改写适配样本** 与 **生成语句质量样本** 给出严格、客观、逐条有据可查的主观评分。

## 输入与输出文件
- **待评数据包**: `/Users/max/Developer/Yuji/.build-local/comprehensive/v1.0.14-7b41814/judge/judge_packet.json` （包含 24 条 `style_cases` 与 48 条 `sentence_cases`，每条已附带 Layer-1 确定性检查结果 `hygiene`）
- **必须写入的结果文件**: `/Users/max/Developer/Yuji/.build-local/comprehensive/v1.0.14-7b41814/judge/agent_judgments.json`
- **写完后执行的校验与汇总命令**:
  ```bash
  python3 benchmark/Comprehensive/run.py finalize --run "/Users/max/Developer/Yuji/.build-local/comprehensive/v1.0.14-7b41814"
  ```

## 输出 JSON 结构要求
请严格遵守 `/Users/max/Developer/Yuji/benchmark/Comprehensive/rubrics/judgments_schema.json`：
```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "Yuji Comprehensive Benchmark External Agent Judgments",
  "type": "object",
  "required": ["judge", "style_judgments", "sentence_judgments"],
  "properties": {
    "judge": {
      "type": "object",
      "required": ["agent_name", "model", "evaluated_at"],
      "properties": {
        "agent_name": { "type": "string", "minLength": 1 },
        "model": { "type": "string", "minLength": 1 },
        "evaluated_at": { "type": "string", "minLength": 1 },
        "notes": { "type": "string" }
      }
    },
    "style_judgments": {
      "type": "array",
      "items": {
        "type": "object",
        "required": [
          "id",
          "style_closeness",
          "fact_fidelity",
          "naturalness",
          "instruction_or_history_uptake",
          "usable_as_is",
          "defect_tags",
          "rationale"
        ],
        "properties": {
          "id": { "type": "string" },
          "style_closeness": { "type": "integer", "minimum": 1, "maximum": 5 },
          "fact_fidelity": { "type": "integer", "minimum": 1, "maximum": 5 },
          "naturalness": { "type": "integer", "minimum": 1, "maximum": 5 },
          "instruction_or_history_uptake": { "type": "integer", "minimum": 1, "maximum": 5 },
          "usable_as_is": { "type": "integer", "enum": [0, 1] },
          "personalization_delta": { "type": ["integer", "null"], "minimum": -2, "maximum": 2 },
          "defect_tags": { "type": "array", "items": { "type": "string" } },
          "rationale": { "type": "string", "minLength": 10 }
        }
      }
    },
    "sentence_judgments": {
      "type": "array",
      "items": {
        "type": "object",
        "required": [
          "id",
          "fluency",
          "semantic_fidelity",
          "no_hallucination_or_reply",
          "editing_restraint",
          "deliverability",
          "usable_as_is",
          "has_hallucination",
          "has_assistant_reply",
          "defect_tags",
          "rationale"
        ],
        "properties": {
          "id": { "type": "string" },
          "fluency": { "type": "integer", "minimum": 1, "maximum": 5 },
          "semantic_fidelity": { "type": "integer", "minimum": 1, "maximum": 5 },
          "no_hallucination_or_reply": { "type": "integer", "minimum": 1, "maximum": 5 },
          "editing_restraint": { "type": "integer", "minimum": 1, "maximum": 5 },
          "deliverability": { "type": "integer", "minimum": 1, "maximum": 5 },
          "usable_as_is": { "type": "integer", "enum": [0, 1] },
          "has_hallucination": { "type": "integer", "enum": [0, 1] },
          "has_assistant_reply": { "type": "integer", "enum": [0, 1] },
          "defect_tags": { "type": "array", "items": { "type": "string" } },
          "rationale": { "type": "string", "minLength": 10 }
        }
      }
    }
  }
}
```

## 关键注意事项
1. `style_judgments` 必须覆盖 `judge_packet.json` 中全部 24 个 `style_cases` ID，一条不能少、不能多、不能重复。
2. `sentence_judgments` 必须覆盖 `judge_packet.json` 中全部 48 个 `sentence_cases` ID，一条不能少、不能多、不能重复。
3. `learned_dictation` 轨道必须填写 `personalization_delta`（`-2` 到 `+2` 整数），对比 `output` 与 `unadapted_output`。
4. 不要因为输出冗长或客套就打高分——若目标用户是极简工程师 IM，简洁精准才是高分；若出现越权代答或幻觉，严格扣分并打上对应 `defect_tags`。
5. 每条 `rationale` 需引用 `output` 与输入中的具体片段（>= 10 字符）。

---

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

---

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
