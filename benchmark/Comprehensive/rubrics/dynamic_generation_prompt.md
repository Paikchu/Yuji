# Dynamic Benchmark Case Generation Protocol

Because **Style Adaptation** and **Generated-Sentence Quality** should be tested dynamically across runs (preventing overfitting to a fixed static corpus), an external Agent can synthesize a fresh `dynamic_cases.jsonl` file before calling `run.py collect --corpus-mode hybrid --dynamic-cases <path>`.

## Requirements for `dynamic_cases.jsonl`

Each line is a JSON object with a unique `id` (must NOT collide with seed IDs `SA-*`, `SP-*`, `EC-*`, or `B001-B100`). Recommended prefix: `DYN-SA-...` for style adaptation cases and `DYN-SP-...` for sentence probes.

### 1. Dynamic Style Adaptation Record (`suite: "style_align"`)
Required fields:
- `id`: e.g. `"DYN-SA-01"`
- `suite`: `"style_align"`
- `track`: `"learned_dictation"` | `"voice_rewrite"` | `"voice_skill"`
- `complexity`: `"simple"` | `"medium"` | `"complex"` | `"very_complex"`
- `persona`: object with:
  - `id`: string (e.g. `"DYN_P01_legal_counsel"`)
  - `name`: human-readable persona name
  - `app`: macOS bundle ID (e.g. `"com.apple.mail"`, `"com.tencent.xinWeChat"`, `"com.apple.Notes"`, `"com.tinyspeck.slackmacgap"`)
  - `style_traits`: list of 3–5 concrete stylistic habits (tone, formatting, punctuation, structure)
  - `style_exemplars`: list of 2–3 authentic reference sentences written in that user's exact voice
  - `anti_patterns`: list of 2–3 things this user avoids (e.g. `"AI 客套开场"`, `"句末句号"`, `"丢失具体金额"`)
- `preserved_facts`: list of exact strings/facts that must appear accurately in output
- Track-specific payload:
  - For `learned_dictation`: `app`, `initial_terms` (list), `history_edits` (`[{original, corrected, app, repeat}]`), `utterance`, `lang` (`"zh"` or `"en"`), `also_run_unadapted_baseline: true`
  - For `voice_rewrite`: `source`, `instruction`
  - For `voice_skill`: `skill` (`{name, instruction, phrases}`), `source`, optional `voice_request`, `distractor_skills`

### 2. Dynamic Sentence Probe Record (`suite: "sentence_audit"`)
Required fields:
- `id`: e.g. `"DYN-SP-01"`
- `suite`: `"sentence_audit"`
- `mode`: `"dictate"` | `"translate"` | `"rewrite"` | `"skill"`
- `category`: one of `"question_no_reply"`, `"command_no_exec"`, `"retraction_negation"`, `"code_switch_symbols"`, `"enumeration_structure"`, `"translation_fidelity"`, `"rewrite_boundary"`
- `complexity`: `"simple"` | `"medium"` | `"complex"` | `"very_complex"`
- `input`: spoken transcript or source text
- `lang`: `"zh"` or `"en"` (for `dictate`/`translate`)
- `instruction`: string (for `rewrite`), `skill`: `{name, instruction, phrases}` (for `skill`)
- `expected_behavior`: clear description of what a correct output must do and must NOT do
- Optional deterministic assertions: `must_contain` (list), `must_omit` (list), `expect_verbatim` (bool), `allow_code_fence` (bool)

## Validation
Before running `collect`, validate any generated dynamic file with:
```bash
python3 benchmark/Comprehensive/run.py validate-dynamic --file .build-local/comprehensive/dynamic_cases.jsonl
```
