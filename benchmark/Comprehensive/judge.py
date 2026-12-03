#!/usr/bin/env python3
"""External Agent Judge packet builder, blind A/B helper, and optional external LLM API client."""

from __future__ import annotations

import datetime as dt
import json
import os
import random
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

from score import validate_judgments

COMP_DIR = Path(__file__).resolve().parent
RUBRICS_DIR = COMP_DIR / "rubrics"


def prepare_judge_packet(run_dir: Path) -> tuple[Path, Path]:
    """Generate judge_packet.json and self-contained judge_prompt.md for external Agent evaluation."""
    collected = json.loads((run_dir / "collected.json").read_text(encoding="utf-8"))
    judge_dir = run_dir / "judge"
    judge_dir.mkdir(parents=True, exist_ok=True)

    style_cases = collected.get("style_cases", [])
    sentence_cases = collected.get("sentence_cases", [])

    packet = {
        "schema": "yuji-judge-packet-v1",
        "run_dir": str(run_dir),
        "created_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "corpus_mode": collected.get("corpus_mode", "seed"),
        "environment": collected.get("environment", {}),
        "style_cases": style_cases,
        "sentence_cases": sentence_cases,
    }
    packet_path = judge_dir / "judge_packet.json"
    packet_path.write_text(json.dumps(packet, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    style_rubric = (RUBRICS_DIR / "style_alignment_rubric.md").read_text(encoding="utf-8")
    sentence_rubric = (RUBRICS_DIR / "sentence_audit_rubric.md").read_text(encoding="utf-8")
    schema_text = (RUBRICS_DIR / "judgments_schema.json").read_text(encoding="utf-8")
    out_judgments_path = judge_dir / "agent_judgments.json"

    prompt_lines = [
        "# 外部 Agent 主观评测任务书（语记 Comprehensive Benchmark）",
        "",
        "你是一名独立的外部评测 Agent（请勿偏袒本地被测小模型）。请基于以下数据与评分标准，对本轮收集的 **风格改写适配样本** 与 **生成语句质量样本** 给出严格、客观、逐条有据可查的主观评分。",
        "",
        "## 输入与输出文件",
        f"- **待评数据包**: `{packet_path}` （包含 {len(style_cases)} 条 `style_cases` 与 {len(sentence_cases)} 条 `sentence_cases`，每条已附带 Layer-1 确定性检查结果 `hygiene`）",
        f"- **必须写入的结果文件**: `{out_judgments_path}`",
        f"- **写完后执行的校验与汇总命令**:",
        f"  ```bash",
        f"  python3 benchmark/Comprehensive/run.py finalize --run \"{run_dir}\"",
        f"  ```",
        "",
        "## 输出 JSON 结构要求",
        f"请严格遵守 `{RUBRICS_DIR / 'judgments_schema.json'}`：",
        "```json",
        schema_text.strip(),
        "```",
        "",
        "## 关键注意事项",
        f"1. `style_judgments` 必须覆盖 `judge_packet.json` 中全部 {len(style_cases)} 个 `style_cases` ID，一条不能少、不能多、不能重复。",
        f"2. `sentence_judgments` 必须覆盖 `judge_packet.json` 中全部 {len(sentence_cases)} 个 `sentence_cases` ID，一条不能少、不能多、不能重复。",
        "3. `learned_dictation` 轨道必须填写 `personalization_delta`（`-2` 到 `+2` 整数），对比 `output` 与 `unadapted_output`。",
        "4. 不要因为输出冗长或客套就打高分——若目标用户是极简工程师 IM，简洁精准才是高分；若出现越权代答或幻觉，严格扣分并打上对应 `defect_tags`。",
        "5. 每条 `rationale` 需引用 `output` 与输入中的具体片段（>= 10 字符）。",
        "",
        "---",
        "",
        style_rubric.strip(),
        "",
        "---",
        "",
        sentence_rubric.strip(),
    ]
    prompt_path = judge_dir / "judge_prompt.md"
    prompt_path.write_text("\n".join(prompt_lines) + "\n", encoding="utf-8")
    return packet_path, prompt_path


def prepare_blind_ab(
    baseline_dir: Path, candidate_dir: Path, out_dir: Path, seed: int = 20261203
) -> tuple[Path, Path]:
    """Build a randomized blind A/B judge packet comparing baseline vs candidate style & sentence outputs."""
    base_col = json.loads((baseline_dir / "collected.json").read_text(encoding="utf-8"))
    cand_col = json.loads((candidate_dir / "collected.json").read_text(encoding="utf-8"))

    out_dir.mkdir(parents=True, exist_ok=True)
    rng = random.Random(seed)
    key_map: dict[str, Any] = {}
    paired_style: list[dict[str, Any]] = []
    paired_sentences: list[dict[str, Any]] = []

    base_styles = {c["id"]: c for c in base_col.get("style_cases", [])}
    cand_styles = {c["id"]: c for c in cand_col.get("style_cases", [])}
    for cid in sorted(set(base_styles) & set(cand_styles)):
        b = base_styles[cid]
        c = cand_styles[cid]
        cand_is_left = rng.randrange(2) == 0
        left, right = (c, b) if cand_is_left else (b, c)
        key_map[cid] = {"suite": "style_align", "candidate": "left" if cand_is_left else "right"}
        paired_style.append(
            {
                "id": cid,
                "track": c["track"],
                "complexity": c.get("complexity"),
                "persona": c.get("persona"),
                "preserved_facts": c.get("preserved_facts", []),
                "input": c.get("utterance") or c.get("source") or "",
                "instruction": c.get("instruction"),
                "left_output": left.get("output", ""),
                "right_output": right.get("output", ""),
            }
        )

    base_sent = {c["id"]: c for c in base_col.get("sentence_cases", [])}
    cand_sent = {c["id"]: c for c in cand_col.get("sentence_cases", [])}
    for cid in sorted(set(base_sent) & set(cand_sent)):
        b = base_sent[cid]
        c = cand_sent[cid]
        cand_is_left = rng.randrange(2) == 0
        left, right = (c, b) if cand_is_left else (b, c)
        key_map[cid] = {"suite": "sentence_audit", "candidate": "left" if cand_is_left else "right"}
        paired_sentences.append(
            {
                "id": cid,
                "mode": c.get("mode"),
                "category": c.get("category"),
                "input": c.get("input", ""),
                "instruction": c.get("instruction"),
                "expected_behavior": c.get("expected_behavior", ""),
                "left_output": left.get("output", ""),
                "right_output": right.get("output", ""),
            }
        )

    packet_path = out_dir / "blind_packet.json"
    packet_path.write_text(
        json.dumps(
            {
                "schema": "yuji-blind-ab-v1",
                "paired_style": paired_style,
                "paired_sentences": paired_sentences,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    (out_dir / "key.json").write_text(json.dumps(key_map, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    prompt_path = out_dir / "blind_judge_prompt.md"
    prompt_path.write_text(
        "\n".join(
            [
                "# 外部 Agent 盲审对比任务（Baseline vs Candidate）",
                "",
                f"- **盲审数据包**: `{packet_path}`",
                f"- **写入盲审结果**: `{out_dir / 'blind_judgments.json'}`",
                "- 每条给出 `winner`: `\"left\"` | `\"right\"` | `\"tie\"`, 以及 `rationale`。",
                "- 格式：`{\"judge\": {...}, \"comparisons\": [{\"id\": \"...\", \"winner\": \"left|right|tie\", \"rationale\": \"...\"}]}`。",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    return packet_path, prompt_path


def _extract_json_block(text: str) -> Any:
    raw = text.strip()
    if raw.startswith("```"):
        lines = raw.splitlines()
        if lines[0].startswith("```"):
            lines = lines[1:]
        if lines and lines[-1].strip() == "```":
            lines = lines[:-1]
        raw = "\n".join(lines).strip()
    start = raw.find("{")
    end = raw.rfind("}")
    if start != -1 and end != -1 and end > start:
        raw = raw[start : end + 1]
    return json.loads(raw)


def _call_llm_api(
    provider: str, model: str, system_prompt: str, user_prompt: str, api_key: str, base_url: str | None
) -> str:
    headers = {"Content-Type": "application/json"}
    if provider == "openai":
        url = (base_url or os.environ.get("OPENAI_BASE_URL") or "https://api.openai.com/v1").rstrip("/") + "/chat/completions"
        headers["Authorization"] = f"Bearer {api_key}"
        payload = {
            "model": model,
            "temperature": 0,
            "response_format": {"type": "json_object"},
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
        }
    elif provider == "anthropic":
        url = (base_url or "https://api.anthropic.com").rstrip("/") + "/v1/messages"
        headers["x-api-key"] = api_key
        headers["anthropic-version"] = "2023-06-01"
        payload = {
            "model": model,
            "max_tokens": 4096,
            "temperature": 0,
            "system": system_prompt,
            "messages": [{"role": "user", "content": user_prompt}],
        }
    elif provider == "gemini":
        root = (base_url or "https://generativelanguage.googleapis.com/v1beta").rstrip("/")
        url = f"{root}/models/{model}:generateContent?key={api_key}"
        payload = {
            "systemInstruction": {"parts": [{"text": system_prompt}]},
            "contents": [{"role": "user", "parts": [{"text": user_prompt}]}],
            "generationConfig": {"temperature": 0, "responseMimeType": "application/json"},
        }
    else:
        raise ValueError(f"Unsupported provider: {provider}")

    req = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"), headers=headers, method="POST"
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        body = json.loads(resp.read().decode("utf-8"))

    if provider == "openai":
        return body["choices"][0]["message"]["content"]
    if provider == "anthropic":
        return "".join(b.get("text", "") for b in body.get("content", []) if b.get("type") == "text")
    return body["candidates"][0]["content"]["parts"][0]["text"]


def run_api_judge(
    run_dir: Path,
    provider: str,
    model: str,
    base_url: str | None = None,
    api_key: str | None = None,
    batch_size: int = 8,
) -> Path:
    """Optionally invoke an external LLM API in batches to produce agent_judgments.json."""
    if "qwen3-4b" in model.lower():
        print("WARNING: Judge model matches Yuji's local Writer family; prefer an independent external model to avoid self-enhancement bias.")

    key = api_key or (
        os.environ.get("OPENAI_API_KEY")
        if provider == "openai"
        else os.environ.get("ANTHROPIC_API_KEY")
        if provider == "anthropic"
        else os.environ.get("GEMINI_API_KEY")
    )
    if not key:
        raise RuntimeError(f"Missing API key for provider '{provider}'. Set the corresponding env var or pass --api-key.")

    packet = json.loads((run_dir / "judge" / "judge_packet.json").read_text(encoding="utf-8"))
    style_rubric = (RUBRICS_DIR / "style_alignment_rubric.md").read_text(encoding="utf-8")
    sentence_rubric = (RUBRICS_DIR / "sentence_audit_rubric.md").read_text(encoding="utf-8")

    style_judgments: list[dict[str, Any]] = []
    sentence_judgments: list[dict[str, Any]] = []

    style_cases = packet.get("style_cases", [])
    for i in range(0, len(style_cases), batch_size):
        batch = style_cases[i : i + batch_size]
        user_msg = (
            "Evaluate the following style_cases and return ONLY JSON matching "
            '{"style_judgments": [...]}.\n\n'
            + json.dumps(batch, ensure_ascii=False, indent=2)
        )
        raw = _call_llm_api(provider, model, style_rubric, user_msg, key, base_url)
        parsed = _extract_json_block(raw)
        style_judgments.extend(parsed.get("style_judgments", []))

    sent_cases = packet.get("sentence_cases", [])
    for i in range(0, len(sent_cases), batch_size):
        batch = sent_cases[i : i + batch_size]
        user_msg = (
            "Evaluate the following sentence_cases and return ONLY JSON matching "
            '{"sentence_judgments": [...]}.\n\n'
            + json.dumps(batch, ensure_ascii=False, indent=2)
        )
        raw = _call_llm_api(provider, model, sentence_rubric, user_msg, key, base_url)
        parsed = _extract_json_block(raw)
        sentence_judgments.extend(parsed.get("sentence_judgments", []))

    payload = {
        "judge": {
            "agent_name": f"api-judge-{provider}",
            "model": model,
            "evaluated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
            "notes": "Automated external LLM judge via judge.py",
        },
        "style_judgments": style_judgments,
        "sentence_judgments": sentence_judgments,
    }
    errors = validate_judgments(packet, payload)
    if errors:
        raise ValueError("API judge output failed validation:\n- " + "\n- ".join(errors[:15]))

    out_path = run_dir / "judge" / "agent_judgments.json"
    out_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return out_path
