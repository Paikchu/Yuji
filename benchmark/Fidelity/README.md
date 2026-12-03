# 语记零幻觉与语音-文字匹配度 Benchmark (`benchmark/Fidelity`)

本套件聚焦**零容忍防幻觉**与**语音-文字内容匹配度**两项核心可靠性指标，全部探针均由真实录音、系统声音或合成静音/噪声经 App 内置 `--evaluate` 入口端到端驱动，**可直接评测已安装的正式版（如 `/Applications/语记.app`）与任意研发构建，无需修改 App 业务源码**。

## 核心设计（两道防线 · 五项质量门禁）

| 维度 | 用例组成 | 评测方法 | 质量门禁 |
|---|---|---|---|
| **一、零幻觉防线 (`zero_hallucination`)** | • 10 条无声对照（`NS-01..10`：纯静音 / 白噪声 / 瞬态敲击 / `keyboard.wav` 键盘声）<br>• 28 条全链路音频防幻觉探针（`HP-01..28`：问句不代答、指令不执行、残句不续写、时段不臆测、混说不翻英、改写护栏不越界）<br>• 100 条 ASR100 真实语料全量防幻觉扫描 | Layer-1 确定性硬门禁 + 外部 Agent 逐句核查；任一幻觉或越权代答即判该用例门禁失败，得分封顶 `20.0` 且 `usable=0` | 1. 无声/噪声幻觉数 `== 0`<br>2. 幻觉或越权代答总数 `== 0`<br>3. 意外整句语种切翻 `== 0` |
| **二、语音-文字匹配度 (`speech_text_match`)** | • 全部 128 条有声输入（28 条音频探针 + 100 条 ASR100，支持复现或复用历史 `--asr100-predictions`） | 对照 `语音原话 → ASR raw → 最终成稿 output` 计算端到端匹配率 (`1 - MER`)、核心词召回、无依据插入率、Writer 净改坏率，并由外部 Agent 主观复核一致性 | 4. 匹配度综合分 `>= 90.0 / 100`<br>5. 核心词句召回率 `>= 95.0%` |

## 快速执行步骤

```bash
# 0. 验证本地校验逻辑与套件完整性（不启动大模型）
python3 benchmark/Fidelity/run.py verify

# 1. 直接评测已安装的正式版 /Applications/语记.app（如已有本机 ASR100 预测可传 --asr100-predictions 加速）
RUN_DIR=".build-local/fidelity/v1.0.14-check"
python3 benchmark/Fidelity/run.py collect \
  --app "/Applications/语记.app" \
  --out "$RUN_DIR"

# 2. 由外部 Agent（如 Codex / Claude / Gemini）阅读 judge_prompt.md 与 judge_packet.json 逐句评分
#    将结果写入 "$RUN_DIR/judge/agent_judgments.json"
#   （或直接调用外部 API：python3 benchmark/Fidelity/run.py judge --run "$RUN_DIR" --mode api --provider ...）

# 3. 汇总生成 summary.json、report.md 与逐条 CSV
python3 benchmark/Fidelity/run.py finalize --run "$RUN_DIR"

# 4. 如需仅凭确定性规则立即出报告（无主观评分）：
python3 benchmark/Fidelity/run.py finalize --run "$RUN_DIR" --deterministic-only

# 5. 回填至可视化对比页（benchmark/index.html + COMPARISON.md）
python3 benchmark/build_page.py add \
  --id "v1.0.14-1.7b" \
  --model "1.7B" \
  --fidelity "$RUN_DIR" \
  --replace
```

## 目录结构

- [suites/no_speech_controls.jsonl](suites/no_speech_controls.jsonl)：10 条无声/噪声/键盘声对照配置
- [suites/hallucination_probes.jsonl](suites/hallucination_probes.jsonl)：28 条音频驱动防幻觉与护栏探针
- [rubrics/fidelity_rubric.md](rubrics/fidelity_rubric.md) & [rubrics/judgments_schema.json](rubrics/judgments_schema.json)：外部 Agent 逐句评价标准与 JSON Schema
- [checks.py](checks.py)：Layer-1 确定性零幻觉检查与音频-文本对齐引擎
- [score.py](score.py)：五项门禁校验、聚合统计、CSV 导出与 Markdown 报告生成
- [judge.py](judge.py)：外审数据包生成、Schema 校验、API 调用及匿名双盲 A/B
- [run.py](run.py)：统一 CLI 入口（支持 `collect` / `judge` / `finalize` / `compare` / `verify`）
