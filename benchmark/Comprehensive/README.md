# 语记综合动态 Benchmark（修改捕捉 · 风格改写 · 生成语句检测）

在既有 [ASR100 功能回归](../ASR100/README.md) 与 [公开中文识别基准](../ChineseASR/README.md) 之外，本套件新增三大核心评测维度，采用「**确定性硬门控 + 动态样本池 + 外部 Agent 主观裁判**」混合架构：

| 维度 | 评测目标 | 样本规模 | 评测机制 |
|---|---|---:|---|
| **1. 用户修改捕捉 (`edit_capture`)** | 评估 `Lexicon` / `Vocabulary` / `Writer` 从用户修改中捕捉拼写纠偏、同音词、格式偏好、反事实污染防护、上下文/应用隔离与闭环应用的能力 | 62 条 | 全确定性自动计分（TP/FP/FN、F1、污染率、隔离率、闭环命中率） |
| **2. 动态风格改写贴合度 (`style_alignment`)** | 评估历史纠偏学习听写（含无个性化基线对照）、语音指令改写、自定义技能在多类用户画像下的风格贴合度与事实保真度 | 24 条种子 + 动态扩展 | Layer-1 硬门控 + **外部 Agent / LLM 主观评分** |
| **3. 生成语句质量检测 (`sentence_audit`)** | 检测生成成稿是否存在越权代答、幻觉增写、复读循环、语言切换漂移、格式标签泄漏及过度改写 | 32 条探针 + ASR100 抽样 | Layer-1 零 token 硬门控 + **外部 Agent / LLM 逐句审计** |

## 标准三步工作流（外部 Agent 主观评测）

### 第 1 步：运行被测 App 并生成待评数据包
```bash
python3 benchmark/Comprehensive/run.py collect \
  --app "dist/语记.app" \
  --out ".build-local/comprehensive/cand-01" \
  --asr100-predictions "benchmark/ASR100/runs/2026-12-03-v1.0.13/predictions.jsonl" \
  --asr100-sample-mode stratified \
  --asr100-limit 24
```
- 支持 `--corpus-mode seed|dynamic|hybrid`：在动态轮换测试时，先按 [动态用例生成规范](rubrics/dynamic_generation_prompt.md) 生成 `dynamic_cases.jsonl`，用 `run.py validate-dynamic --file ...` 校验后传入 `--dynamic-cases`。

### 第 2 步：由外部 Agent 进行主观评分
1. 让独立的外部 Agent 阅读 `.build-local/comprehensive/cand-01/judge/judge_prompt.md` 与 `judge/judge_packet.json`。
2. 外部 Agent 按 [风格评分标准](rubrics/style_alignment_rubric.md) 与 [语句检测标准](rubrics/sentence_audit_rubric.md) 将结构化评分写入 `.build-local/comprehensive/cand-01/judge/agent_judgments.json`。
3. （可选）也可使用第三方独立模型 API 自动打分：
   ```bash
   python3 benchmark/Comprehensive/run.py judge --run ".build-local/comprehensive/cand-01" \
     --mode api --provider openai --model gpt-5
   ```

### 第 3 步：确定性门控校验与最终汇总
```bash
python3 benchmark/Comprehensive/run.py finalize --run ".build-local/comprehensive/cand-01"
```
产物包括 `summary.json`、`report.md`、`edit_capture_cases.csv`、`style_alignment_cases.csv`、`sentence_audit_cases.csv`。若任何样本未通过 Layer-1 确定性硬门控，汇总器会强制标记 `gate_passed=false`、`effective_usable=0` 并将该条分数封顶至 40 分，防止主观高分掩盖硬性故障。

## 汇总进版本对比总账

```bash
python3 benchmark/build_page.py add \
  --id "cand-comprehensive" \
  --name "Candidate" \
  --comprehensive ".build-local/comprehensive/cand-01"
```
