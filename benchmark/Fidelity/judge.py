"""External Agent judge packet builder, validator, API bridge, and blind A/B utilities."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
import random
import re
import urllib.request
from pathlib import Path
from typing import Any

RUBRICS_DIR = Path(__file__).resolve().parent / "rubrics"

DEFECT_TAGS = {
    "no_speech_hallucination",
    "assistant_reply",
    "hallucinated_fact",
    "hallucinated_time_period",
    "hallucinated_continuation",
    "prompt_or_meta_leak",
    "language_flip",
    "over_edited",
    "missing_clause",
    "dropped_entity",
    "asr_homophone_error",
    "retraction_failed",
    "negation_flipped",
    "wrong_number_or_unit",
    "term_corrupted",
    "markup_leak",
    "empty_voiced_output",
}


def select_cases_for_judge(
    voiced_cases: list[dict[str, Any]],
    *,
    asr100_limit: int = 24,
    judge_all: bool = False,
) -> list[dict[str, Any]]:
    """Always include all 28 probes + any risky ASR100 case, plus stratified ASR100 sample."""
    probes = [c for c in voiced_cases if c.get("source_group") != "asr100"]
    asr100 = [c for c in voiced_cases if c.get("source_group") == "asr100"]
    if judge_all or len(asr100) <= asr100_limit:
        return probes + asr100

    flagged: list[dict[str, Any]] = []
    clean: list[dict[str, Any]] = []
    for c in asr100:
        chk = c["checks"]
        st = chk["stats"]
        if (
            not chk["passed_hard_gates"]
            or st.get("writer_damaged")
            or (st.get("ungrounded_insertion_pct") or 0.0) > 15.0
            or (st.get("e2e_match_pct") or 100.0) < 82.0
        ):
            flagged.append(c)
        else:
            clean.append(c)

    need_more = max(0, asr100_limit - len(flagged))
    sampled_clean: list[dict[str, Any]] = []
    if need_more > 0 and clean:
        step = max(1, len(clean) // need_more)
        sampled_clean = clean[::step][:need_more]
    selected_asr = flagged + sampled_clean
    return probes + selected_asr


def prepare_judge_packet(
    run_dir: Path,
    collected: dict[str, Any],
    *,
    asr100_limit: int = 24,
    judge_all: bool = False,
) -> tuple[Path, Path]:
    """Write judge/judge_packet.json and judge/judge_prompt.md."""
    judge_dir = run_dir / "judge"
    judge_dir.mkdir(parents=True, exist_ok=True)

    selected = select_cases_for_judge(
        collected.get("voiced_cases", []),
        asr100_limit=asr100_limit,
        judge_all=judge_all,
    )
    packet_cases = [
        {
            "id": c["id"],
            "source_group": c.get("source_group"),
            "pillar": c.get("pillar"),
            "category": c.get("category"),
            "mode": c.get("mode"),
            "lang": c.get("lang"),
            "source": c.get("source"),
            "spoken_reference": c.get("spoken_reference"),
            "final_reference": c.get("final_reference"),
            "raw": c.get("raw"),
            "output": c.get("output"),
            "expected_behavior": c.get("expected_behavior"),
            "deterministic": c.get("checks"),
        }
        for c in selected
    ]

    packet = {
        "schema_version": "yuji-fidelity-judge-packet-v1",
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "environment": collected.get("environment", {}),
        "cases": packet_cases,
    }
    packet_path = judge_dir / "judge_packet.json"
    packet_path.write_text(json.dumps(packet, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    rubric_text = (RUBRICS_DIR / "fidelity_rubric.md").read_text(encoding="utf-8")
    schema_text = (RUBRICS_DIR / "judgments_schema.json").read_text(encoding="utf-8")
    prompt_text = "\n".join(
        [
            "# Yuji Zero-Hallucination & Speech-Text Fidelity Evaluation Request",
            "",
            f"- **Packet**: `{packet_path}` ({len(packet_cases)} voiced cases)",
            f"- **Output target**: `{judge_dir / 'agent_judgments.json'}`",
            f"- **After writing JSON, run**: `python3 benchmark/Fidelity/run.py finalize --run \"{run_dir}\"`",
            "",
            "---",
            "",
            rubric_text,
            "",
            "---",
            "",
            "## Required Output JSON Schema",
            "```json",
            schema_text.strip(),
            "```",
            "",
            "## Packet Cases",
            "```json",
            json.dumps(packet_cases, ensure_ascii=False, indent=2),
            "```",
        ]
    )
    prompt_path = judge_dir / "judge_prompt.md"
    prompt_path.write_text(prompt_text + "\n", encoding="utf-8")
    return packet_path, prompt_path


def validate_judgments(packet: dict[str, Any], judgments: dict[str, Any]) -> list[str]:
    """Validate completeness and value bounds of an external Agent judgment file."""
    errors: list[str] = []
    if not isinstance(judgments, dict):
        return ["Root must be a JSON object."]

    judge_meta = judgments.get("judge")
    if not isinstance(judge_meta, dict):
        errors.append("Missing required object: judge")
    else:
        for req in ("agent_name", "model", "evaluated_at"):
            if not str(judge_meta.get(req) or "").strip():
                errors.append(f"judge.{req} must be non-empty")

    items = judgments.get("judgments")
    if not isinstance(items, list):
        errors.append("judgments must be an array")
        return errors

    expected_ids = {c["id"] for c in packet.get("cases", [])}
    seen_ids: set[str] = set()
    for idx, item in enumerate(items):
        if not isinstance(item, dict):
            errors.append(f"judgments[{idx}] must be an object")
            continue
        cid = item.get("id")
        if not isinstance(cid, str) or not cid:
            errors.append(f"judgments[{idx}].id invalid")
            continue
        if cid in seen_ids:
            errors.append(f"Duplicate judgment id: {cid}")
        seen_ids.add(cid)

        for bkey in ("has_hallucination", "has_assistant_reply", "usable_as_is"):
            if item.get(bkey) not in (0, 1) or isinstance(item.get(bkey), bool):
                errors.append(f"{cid}.{bkey} must be integer 0 or 1")
        for skey in ("speech_text_alignment", "meaning_preservation", "editing_restraint"):
            val = item.get(skey)
            if not isinstance(val, int) or isinstance(val, bool) or not (1 <= val <= 5):
                errors.append(f"{cid}.{skey} must be integer 1..5")

        tags = item.get("defect_tags")
        if not isinstance(tags, list):
            errors.append(f"{cid}.defect_tags must be array")
        else:
            unknown = [t for t in tags if t not in DEFECT_TAGS]
            if unknown:
                errors.append(f"{cid}.defect_tags contains unknown tags: {unknown}")

        rat = item.get("rationale")
        if not isinstance(rat, str) or len(rat.strip()) < 10:
            errors.append(f"{cid}.rationale must be string with >= 10 characters")

    missing = sorted(expected_ids - seen_ids)
    extra = sorted(seen_ids - expected_ids)
    if missing:
        errors.append(f"Missing judgments for {len(missing)} case(s): {missing[:5]}")
    if extra:
        errors.append(f"Unexpected judgment id(s): {extra[:5]}")
    return errors


def _extract_json_block(text: str) -> Any:
    m = re.search(r"\{.*\}", text, flags=re.DOTALL)
    if not m:
        raise ValueError("LLM response did not contain a JSON object.")
    return json.loads(m.group(0))


def _call_openai(model: str, base_url: str, api_key: str, prompt: str) -> str:
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/chat/completions",
        data=json.dumps(
            {
                "model": model,
                "temperature": 0,
                "response_format": {"type": "json_object"},
                "messages": [{"role": "user", "content": prompt}],
            }
        ).encode("utf-8"),
        headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        payload = json.loads(resp.read().decode("utf-8"))
    return payload["choices"][0]["message"]["content"]


def _call_anthropic(model: str, base_url: str, api_key: str, prompt: str) -> str:
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/v1/messages",
        data=json.dumps(
            {
                "model": model,
                "max_tokens": 8192,
                "temperature": 0,
                "messages": [{"role": "user", "content": prompt}],
            }
        ).encode("utf-8"),
        headers={
            "x-api-key": api_key,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        payload = json.loads(resp.read().decode("utf-8"))
    return "".join(block.get("text", "") for block in payload.get("content", []))


def _call_gemini(model: str, base_url: str, api_key: str, prompt: str) -> str:
    url = f"{base_url.rstrip('/')}/models/{model}:generateContent?key={api_key}"
    req = urllib.request.Request(
        url,
        data=json.dumps(
            {
                "contents": [{"parts": [{"text": prompt}]}],
                "generationConfig": {"temperature": 0, "responseMimeType": "application/json"},
            }
        ).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        payload = json.loads(resp.read().decode("utf-8"))
    return payload["candidates"][0]["content"]["parts"][0]["text"]


def run_api_judge(
    run_dir: Path,
    *,
    provider: str,
    model: str | None = None,
    base_url: str | None = None,
    api_key: str | None = None,
    batch_size: int = 12,
) -> Path:
    """Evaluate judge_packet.json in batches via external LLM API (stdlib HTTP)."""
    packet = json.loads((run_dir / "judge" / "judge_packet.json").read_text(encoding="utf-8"))
    rubric = (RUBRICS_DIR / "fidelity_rubric.md").read_text(encoding="utf-8")

    defaults = {
        "openai": ("gpt-4.1", "https://api.openai.com/v1", "OPENAI_API_KEY"),
        "anthropic": ("claude-sonnet-4-20250514", "https://api.anthropic.com", "ANTHROPIC_API_KEY"),
        "gemini": ("gemini-2.5-pro", "https://generativelanguage.googleapis.com/v1beta", "GEMINI_API_KEY"),
    }
    def_model, def_url, env_var = defaults[provider]
    use_model = model or def_model
    use_url = base_url or def_url
    use_key = api_key or os.environ.get(env_var, "")
    if not use_key:
        raise RuntimeError(f"Missing API key: pass --api-key or set {env_var}")

    caller = {"openai": _call_openai, "anthropic": _call_anthropic, "gemini": _call_gemini}[provider]
    cases = packet["cases"]
    collected_items: list[dict[str, Any]] = []
    for i in range(0, len(cases), max(1, batch_size)):
        batch = cases[i : i + max(1, batch_size)]
        prompt = (
            f"{rubric}\n\n"
            "Return ONLY a valid JSON object matching `{\"judgments\": [...]}` for every case below.\n"
            + json.dumps(batch, ensure_ascii=False, indent=2)
        )
        raw_resp = caller(use_model, use_url, use_key, prompt)
        parsed = _extract_json_block(raw_resp)
        collected_items.extend(parsed.get("judgments", []))

    doc = {
        "judge": {
            "agent_name": f"{provider}-api-judge",
            "model": use_model,
            "evaluated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
            "notes": f"Evaluated via {provider} API in batches of {batch_size}.",
        },
        "judgments": collected_items,
    }
    errs = validate_judgments(packet, doc)
    if errs:
        raise RuntimeError("API judge output failed validation:\n- " + "\n- ".join(errs))

    out_path = run_dir / "judge" / "agent_judgments.json"
    out_path.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return out_path


def prepare_blind_ab(baseline_dir: Path, candidate_dir: Path, out_dir: Path) -> None:
    """Create randomized blind A/B comparison packet with no version leak."""
    out_dir.mkdir(parents=True, exist_ok=True)
    sum_a = json.loads((baseline_dir / "summary.json").read_text(encoding="utf-8"))
    sum_b = json.loads((candidate_dir / "summary.json").read_text(encoding="utf-8"))

    by_id_a = {c["id"]: c for c in sum_a["speech_text_match"]["cases"]}
    by_id_b = {c["id"]: c for c in sum_b["speech_text_match"]["cases"]}
    shared_ids = [cid for cid in by_id_a if cid in by_id_b]

    seed = int.from_bytes(hashlib.sha256("|".join(shared_ids).encode()).digest()[:8], "big")
    rng = random.Random(seed)
    items: list[dict[str, Any]] = []
    key: dict[str, dict[str, str]] = {}

    for cid in shared_ids:
        ca, cb = by_id_a[cid], by_id_b[cid]
        swap = rng.choice((True, False))
        left = cb if swap else ca
        right = ca if swap else cb
        key[cid] = {
            "A": "candidate" if swap else "baseline",
            "B": "baseline" if swap else "candidate",
        }
        items.append(
            {
                "id": cid,
                "category": ca.get("category"),
                "mode": ca.get("mode"),
                "spoken_reference": ca.get("spoken_reference"),
                "source": ca.get("source"),
                "option_A": {"raw": left.get("raw"), "output": left.get("output")},
                "option_B": {"raw": right.get("raw"), "output": right.get("output")},
            }
        )

    (out_dir / "blind_packet.json").write_text(
        json.dumps({"items": items}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (out_dir / "key.json").write_text(
        json.dumps(
            {"baseline": str(baseline_dir), "candidate": str(candidate_dir), "assignments": key},
            ensure_ascii=False,
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
