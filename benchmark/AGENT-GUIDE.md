# 语记 Benchmark Agent 执行指引

本指南面向在本地或 CI 中协作的 Coding Agent，用于在不破坏历史基线兼容性与评测探针的前提下，规范编译、运行、校验和记录语记的 Benchmark，并将每一轮的参数与实测结果回填到[版本参数与效果对比总账](COMPARISON.md)。

发版级的 5 轮正式对比与公开归档流程，继续以 [README.md](README.md) 与 [benchmark/ASR100/RUNBOOK.md](ASR100/RUNBOOK.md) 为准。

---

## 1. 不可破坏的评测契约与前置护栏

开始修改代码或执行评测前，必须确认以下约束未被破坏：

1. **严禁修改冻结的评测脚本与语料清单**
   以下文件参与 `benchmark/ASR100/compare.py` 与 `archive.py` 的摘要/指纹校验，不得改动：
   - `benchmark/ASR100/run.py`、`score.py`、`quality.py`、`intent.json`、`cases.jsonl`、`compare.py`、`functional.py`、`interaction.py`、`probe.c`、`retest.py`、`Segments.swift`
   - 若仅复现、重算或清理历史脏文件状态，注意不要提交 `benchmark/ASR100/baseline-v1.0.12/*.csv` 的 CRLF/LF 行尾变动。
2. **严禁修改旧版更新兼容清单**
   - `Support/models.lock.json` 与 `Support/YujiModels.json` 用于兼容老版本客户端更新与默认模型读取，不可改动。
3. **保留全部 10 处源码探针锚点且保持 `count == 1`**
   `functional.py` 与 `interaction.py` 会直接对源码做字符串替换插桩；`Segments.swift` 会将 `Sources/Audio.swift` 与 `Vendor/libfvad` 单独编译（因此 **`Sources/Audio.swift` 禁止引入 `MLX` 等 App 级模块依赖**）。提交代码或跑 Benchmark 前，先在仓库根目录运行校验：

   ```bash
   python3 - << 'PY'
   checks = [
     ("Sources/Audio.swift", "private var analyzed = 0"),
     ("Sources/Audio.swift", "samples.removeFirst(cut)"),
     ("Sources/Audio.swift", "samples.removeFirst(silence)"),
     ("Sources/Audio.swift", "func begin(_ stream: AudioStream, _ completion: @escaping (Error?) -> Void) {"),
     ("Sources/Target.swift", ") -> EditTarget? {\n    guard AXIsProcessTrusted()"),
     ("Sources/Session.swift", "let sourceText = raw.text"),
     ("Sources/Session.swift", "try await self.deliver(text, record: record, learn: mode)"),
     ("Sources/Session.swift", "delivery = try await DraftDelivery.deliver(text)"),
     ("Sources/Session.swift", "overlay.finish(delivery)"),
     ("Sources/Session.swift", "guard working == id else { return }"),
   ]
   for path, needle in checks:
     c = open(path).read().count(needle)
     print(f"{c} | {path} | {needle!r}")
     assert c == 1, f"Anchor mismatch: {path} {needle!r} count={c}"
   print("ALL ANCHORS OK")
   PY
   ```

4. **临时评测产物留在 `.build-local/`**
   `.build-local/` 已在 `.gitignore` 中忽略。所有开发期试跑、中间件与未定版数据均应写入 `.build-local/`，切勿将 `.build-local/` 下结果提交到 Git。

---

## 2. 环境、构建与模型状态准备

### 2.1 机器与依赖条件
- **硬件与供电**：Apple Silicon Mac，插交流电，串行执行测试（避免同时运行多个构建或大模型推理争抢 GPU / 内存）。同机比较必须与基线一致，跨机型请新建独立硬件基线。
- **Python / uv 环境**：
  - `benchmark/ASR100/retest.py` 自带 PEP 723 依赖头，可直接 `uv run --python 3.12.12 benchmark/ASR100/retest.py ...`。
  - 直接运行 `compare.py`、`score.py`、`functional.py`、`series.py` 等脚本时，需显式带上依赖：
    ```bash
    uv run --no-project --python 3.12.12 \
      --with-requirements benchmark/ASR100/requirements.txt \
      <脚本与参数>
    ```

### 2.2 构建与内置自检（跑 Benchmark 前必做）
从仓库根目录执行：

```bash
# 1. 打 Release 包（产出 dist/语记.app）
./script/build_and_run.sh --package

# 2. 内置 CLI 自检
"dist/语记.app/Contents/MacOS/Yuji" --check-pipeline
"dist/语记.app/Contents/MacOS/Yuji" --check-learning "$(mktemp -d)"
"dist/语记.app/Contents/MacOS/Yuji" --check-skill-matching Verification/SkillMatching.json

# 3. 独立更新与下载单测
swiftc -O -parse-as-library Sources/UpdateModels.swift Verification/UpdateChecks.swift -o /tmp/YujiUpdateChecks && /tmp/YujiUpdateChecks
swiftc -parse-as-library Sources/ModelDownload.swift Sources/NetworkRecovery.swift Verification/ModelDownloadChecks.swift -o /tmp/YujiDownloadChecks && /tmp/YujiDownloadChecks
```

### 2.3 核对与切换测试模型（关键：避免测错 Speech 模型）
`Support/ModelCatalog.json` 目前同时包含 `Qwen3-ASR-1.7B-4bit（高精度）` 与 `Qwen3-ASR-0.6B-4bit（轻量）`（以及文字模型 `Qwen3-4B-Instruct-2507-4bit`）。开跑前务必确认当前实际激活的模型：

```bash
# 查看已安装模型目录与当前选中模型
cat "$HOME/Library/Application Support/Yuji/selected-models.json"
python3 - << 'PY'
import json, os
mods = json.load(open(os.path.expanduser("~/Library/Application Support/Yuji/models.json")))
for m in mods:
    print(m.get("role"), "|", m.get("name"), "|", m.get("repository") or m.get("folder"), "|", m.get("revision"))
PY
```

如果需要通过命令行自动下载、校验（SHA-256 + `ModelProbe` 实际加载探针）并切换到指定模型，可执行：

```bash
# 按名称关键字安装并选中（例如 Qwen3-ASR-1.7B-4bit 或 Qwen3-ASR-0.6B-4bit）
"dist/语记.app/Contents/MacOS/Yuji" --install-model Qwen3-ASR-1.7B-4bit
```

也可以指定本次对比需要使用的 Speech / Writer 模型后，在 Benchmark 产出的 `environment.json` 里二次核对 `models.Speech` 与 `models.Writer` 的文件 SHA-256。

---

## 3. 分级 Benchmark 执行手册

### Level 1：开发期快速回归（单轮 ASR100，约 3–4 分钟）

每次调整 Prompt、切段逻辑、模型或内存参数后，先跑一轮 ASR100 并直接与 `v1.0.13` 官方基线对比：

```bash
RUN_ID="cand-$(date +%Y%m%d-%H%M%S)"
uv run --python 3.12.12 benchmark/ASR100/retest.py \
  --app "dist/语记.app" \
  --out ".build-local/asr100/runs/$RUN_ID" \
  --baseline "benchmark/ASR100/runs/2026-12-03-v1.0.13"
```

重点检查：
1. `.build-local/asr100/runs/$RUN_ID/comparison.md`：关注 `final_mer`、`facts_ok`、`terms_hit`、`peak_footprint` 与新增失败用例。
2. `.build-local/asr100/runs/$RUN_ID/cases.csv` / `用例与结果.csv`：重点抽查 `B045`、`B046`、`B048`、`B063`、`B074`、`B075`、`B076`、`B080`、`B091`、`B100` 等长句、改口、列举和抗扩写用例，以及 `B025`、`B084`、`B089` 的中英混说语种行为。

### Level 2：专项能力与公开中文语料（按需补充）

1. **ASCEND 真实自发中英混合对话（1,315 条，空词典）**：
   ```bash
   uv run --python 3.12.12 benchmark/ChineseASR/run.py \
     --set ascend \
     --app "dist/语记.app" \
     --cache ".build-local/benchmarks/cache" \
     --out ".build-local/benchmarks/cand-ascend"
   ```
   同样支持 `--set aishell`（7,176 条）；中断后用同一 `--out` 重跑会自动断点续接。
2. **Functional（词典提示、+5 dB 键盘干扰、静音/键盘负例、分段接缝）**：
   注意 `benchmark/ASR100/functional.py --source <tag>` 要求：
   - App 版本号 `v<CFBundleShortVersionString>` 必须与 `<tag>` 指向同一个 Git Commit；
   - 因此 **已打版或打过临时测试 tag** 后可直接运行：
     ```bash
     uv run --no-project --python 3.12.12 \
       --with-requirements benchmark/ASR100/requirements.txt \
       benchmark/ASR100/functional.py \
       --app "dist/语记.app" \
       --source "v<版本tag>" \
       --out ".build-local/asr100/runs/$RUN_ID/functional"
     ```
   - 若处于尚未打 tag 的本地开发提交，可通过 `"dist/语记.app/Contents/MacOS/Yuji" --evaluate <manifest.json>` 构造词典/接缝样本单独验证（如 `B046-B048-0ms / 800ms`），并配合第 1 节的 `Audio.swift` + `Segments.swift` 独立编译校验切段器兼容性。

### Level 3：发版级五轮交替归档

当准备发布正式版本并写入 `benchmark/ASR100/runs/<run_id>/` 与 `benchmark/ChineseASR/runs/<run_id>/` 时，严格按 [benchmark/README.md](README.md) 的五步流程执行（五轮交替 `series.py` + `functional.py` + `interaction.py` + `release_placement.py` + AISHELL-1/ASCEND 全集 + Whisper 对照 + `blind.py` + `archive.py`）。

### Level 4：综合能力与外部 Agent 主观评测（修改捕捉 · 风格改写 · 生成语句检测）

覆盖用户修改捕捉（62 条确定性评测）、动态用户风格改写贴合度（`learned_dictation` / `voice_rewrite` / `voice_skill`，24 条种子 + 动态扩展）以及生成语句质量检测（32 条探针 + ASR100 抽样，规则硬门控 + 外部 Agent 逐句审计）。完整说明见 [benchmark/Comprehensive/README.md](Comprehensive/README.md)。

1. **采集输出并生成待评数据包**：
   ```bash
   python3 benchmark/Comprehensive/run.py collect \
     --app "dist/语记.app" \
     --out ".build-local/comprehensive/$RUN_ID" \
     --asr100-predictions ".build-local/asr100/runs/$RUN_ID/predictions.jsonl" \
     --asr100-sample-mode stratified \
     --asr100-limit 24
   ```
   - 如需动态轮换测试集，先按 `benchmark/Comprehensive/rubrics/dynamic_generation_prompt.md` 生成 `dynamic_cases.jsonl`，经 `python3 benchmark/Comprehensive/run.py validate-dynamic --file ...` 校验后，追加 `--corpus-mode hybrid --dynamic-cases <path.jsonl>`。
2. **由外部 Agent 进行主观评分**：
   - 阅读 `.build-local/comprehensive/$RUN_ID/judge/judge_prompt.md` 与 `judge/judge_packet.json`，逐条填写风格评分（`style_closeness`, `fact_fidelity`, `naturalness`, `instruction_or_history_uptake`, `usable_as_is`, `personalization_delta`, `defect_tags`, `rationale`）与生成语句审计（`fluency`, `semantic_fidelity`, `no_hallucination_or_reply`, `editing_restraint`, `deliverability`, `usable_as_is`, `has_hallucination`, `has_assistant_reply`, `defect_tags`, `rationale`），写入 `.build-local/comprehensive/$RUN_ID/judge/agent_judgments.json`。
   - 或使用独立外部模型 API：`python3 benchmark/Comprehensive/run.py judge --run ".build-local/comprehensive/$RUN_ID" --mode api --provider openai --model <model>`。
3. **校验门控并产出最终报告**：
   ```bash
   python3 benchmark/Comprehensive/run.py finalize --run ".build-local/comprehensive/$RUN_ID"
   ```
   随后可在 `build_page.py add` 时附加 `--comprehensive ".build-local/comprehensive/$RUN_ID"` 一并写入总账。

---

## 4. 权限与环境边界处理

- `./script/check_input_fields.sh`、`benchmark/ASR100/interaction.py` 与 `release_placement.py` 需要运行进程/终端具备 macOS **辅助功能（Accessibility）** 权限（以及对应麦克风权限）。
- 在无 UI 辅助功能授权的终端 / SSH / CI 沙盒环境中运行上述脚本时，常见失败表现包括 `sandbox_extension_issue_file_to_process ... Operation not permitted` 或 `Focus the isolated AcceptanceHost editor first`。
- **禁止**尝试修改系统权限数据库或伪造焦点通过测试；遇到该边界时，应明确标为「因终端缺少辅助功能权限未执行 / 环境受限跳过」，并在授权终端手工补跑。

---

## 5. 结果提取与回填对比总账规范

跑完一轮 ASR100 后，用下方脚本直接提取与[版本参数与效果对比总账](COMPARISON.md)对齐的全部指标，禁止手算或估算未打印字段：

```bash
python3 - << 'PY'
import json
from pathlib import Path

run_dir = Path(".build-local/asr100/runs/<替换为你的run_id>")
s = json.load(open(run_dir / "summary.json"))
r = json.load(open(run_dir / "resources.json"))
o = s["overall"]
zh = s["language"]["zh"]
mx = s["language"]["mixed"]
print({
  "raw_acc_pct": round(o["accuracy_pct"], 2),
  "raw_mer_pct": round(o["mer_pct"], 2),
  "edits": f"{o['edits']}/{o['units']}",
  "exact": o["exact"],
  "zh_acc_pct": round(zh["accuracy_pct"], 2),
  "mixed_acc_pct": round(mx["accuracy_pct"], 2),
  "mixed_en_wer_pct": round(o["mixed_english_wer_pct"], 2),
  "aligned_zh_cer_pct": round(o["mixed_aligned"]["zh"]["pct"], 2),
  "aligned_en_wer_pct": round(o["mixed_aligned"]["en"]["pct"], 2),
  "final_mer_pct": round(o["final_mer_pct"], 2),
  "terms": f"{o['terms_hit']}/{o['terms_n']} ({o['term_recall_pct']:.2f}%)",
  "facts_ok": f"{o['facts_ok']}/{o['facts_cases']}",
  "literal_facts_ok": o["literal_facts_ok"],
  "term_changes": o["term_changes"],
  "slot_changes": o["slot_changes"],
  "writer_added_numbers": o["drafts_with_writer_added_numbers"],
  "asr_s": round(o["asr_s"], 2),
  "post_asr_s": round(o["model_s"] - o["asr_s"], 2),
  "weighted_rtf": round(o["weighted_rtf"], 3),
  "warm_p50_s": round(o["warm_p50_s"], 2),
  "warm_p95_s": round(o["warm_p95_s"], 2),
  "wall_s": round(r["wall_s"], 2),
  "cpu_s": round(r["cpu_s"], 2),
  "avg_cpu_pct": round(r["avg_cpu_pct"], 2),
  "peak_rss_gib": round(r["peak_rss_bytes"] / (1024**3), 2),
  "peak_footprint_gib": round(r["peak_footprint_bytes"] / (1024**3), 2),
})
PY
```

每次将显著变更合入 `main` 并完成评测后，请使用下方命令将新版本一键追加到 [data/benchmarks.json](data/benchmarks.json)，并自动同步刷新交互式对比页面 [index.html](index.html) 与 [COMPARISON.md](COMPARISON.md)：

```bash
python3 benchmark/build_page.py add \
  --id "v1.0.14-1.7b" \
  --name "v1.0.14 (1.7B)" \
  --commit "$(git rev-parse --short HEAD)" \
  --model "1.7B" \
  --rounds "1 轮" \
  --asr100 ".build-local/asr100/runs/<替换为你的run_id>"
```

若手动编辑过 [data/benchmarks.json](data/benchmarks.json)，请运行 `python3 benchmark/build_page.py` 重新生成页面，并以 `python3 benchmark/build_page.py validate` 确认同步无误。
