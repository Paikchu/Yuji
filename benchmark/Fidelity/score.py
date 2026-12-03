"""Scoring, zero-tolerance quality gates, CSV export, and Markdown reporting for benchmark/Fidelity."""

from __future__ import annotations

import csv
import datetime as dt
import json
import statistics
from collections import Counter
from pathlib import Path
from typing import Any


GATE_SPECS = [
    ("zero_no_speech_hallucination", "无声/噪声/键盘零幻觉", "== 0", 0),
    ("zero_hallucination_and_reply", "总幻觉与越权代答数（规则+外审）", "== 0", 0),
    ("zero_language_flip", "意外整句语种切翻数", "== 0", 0),
    ("speech_text_match_score_100", "语音-文字匹配综合分 (0-100)", ">= 90", 90.0),
    ("content_recall_pct", "有声核心词句召回率 (%)", ">= 95%", 95.0),
]

SOURCE_LABELS = {
    "no_speech": "静音 / 噪声 / 按键对照",
    "no_reply_exec": "问句 / 指令防代答执行",
    "no_fabrication": "残句 / 时段 / 混说 / 改写护栏",
    "asr100": "ASR100 真实语料全集",
}


def _pct(n: int | float, d: int | float) -> float:
    return round(100.0 * n / d, 2) if d else 0.0


def _mean(vals: list[float]) -> float | None:
    return round(statistics.fmean(vals), 2) if vals else None


def score_deterministic(collected: dict[str, Any]) -> dict[str, Any]:
    """Summarize deterministic Layer-1 zero-hallucination & speech-match metrics before Agent judging."""
    no_speech_cases = collected.get("no_speech_cases", [])
    voiced_cases = collected.get("voiced_cases", [])

    ns_halluc = sum(1 for c in no_speech_cases if not c["checks"]["passed_hard_gates"])
    v_det_pass = sum(1 for c in voiced_cases if c["checks"]["passed_hard_gates"])
    v_halluc_gate_fail = sum(1 for c in voiced_cases if not c["checks"]["passed_hallucination_gates"])
    lang_flips = sum(1 for c in voiced_cases if not c["checks"]["stats"].get("language_preserved", True))
    meta_leaks = sum(
        1
        for c in voiced_cases
        if any(
            h in ("meta_chatter_leak", "prompt_leak", "markup_or_code_leak")
            for h in c["checks"]["hard_failures"]
        )
    )
    writer_damaged = sum(1 for c in voiced_cases if c["checks"]["stats"].get("writer_damaged"))
    fact_ok = sum(1 for c in voiced_cases if c["checks"]["stats"].get("fact_number_ok", True))

    e2e_vals = [c["checks"]["stats"]["e2e_match_pct"] for c in voiced_cases if c["checks"]["stats"].get("e2e_match_pct") is not None]
    raw_vals = [c["checks"]["stats"]["raw_match_pct"] for c in voiced_cases if c["checks"]["stats"].get("raw_match_pct") is not None]
    recall_vals = [c["checks"]["stats"]["content_recall_pct"] for c in voiced_cases if c["checks"]["stats"].get("content_recall_pct") is not None]
    ins_vals = [c["checks"]["stats"]["ungrounded_insertion_pct"] for c in voiced_cases if c["checks"]["stats"].get("ungrounded_insertion_pct") is not None]

    total_all = len(no_speech_cases) + len(voiced_cases)
    det_passed_all = (len(no_speech_cases) - ns_halluc) + v_det_pass

    return {
        "environment": collected.get("environment", {}),
        "no_speech_total": len(no_speech_cases),
        "no_speech_hallucination_count": ns_halluc,
        "no_speech_hallucination_pct": _pct(ns_halluc, len(no_speech_cases)),
        "voiced_total": len(voiced_cases),
        "det_gate_passed": det_passed_all,
        "det_gate_total": total_all,
        "det_gate_pass_pct": _pct(det_passed_all, total_all),
        "det_hallucination_fail_count": v_halluc_gate_fail,
        "language_flip_count": lang_flips,
        "prompt_meta_leak_count": meta_leaks,
        "writer_damage_count": writer_damaged,
        "writer_damage_pct": _pct(writer_damaged, len(voiced_cases)),
        "fact_number_match_pct": _pct(fact_ok, len(voiced_cases)),
        "e2e_match_pct": _mean(e2e_vals),
        "raw_match_pct": _mean(raw_vals),
        "content_recall_pct": _mean(recall_vals),
        "ungrounded_insertion_pct": _mean(ins_vals),
    }


def _compute_deterministic_voiced_score(case: dict[str, Any]) -> tuple[float, float, int]:
    """Fallback score when finalizing with --deterministic-only."""
    st = case["checks"]["stats"]
    e2e = float(st.get("e2e_match_pct") or 0.0)
    recall = float(st.get("content_recall_pct") or 0.0)
    ins = float(st.get("ungrounded_insertion_pct") or 0.0)
    raw_score = round(max(0.0, min(100.0, 0.50 * e2e + 0.35 * recall + 0.15 * max(0.0, 100.0 - 2.0 * ins))), 2)
    gate_ok = bool(case["checks"].get("passed_hallucination_gates", True))
    gated = raw_score if gate_ok else min(raw_score, 20.0)
    usable = 1 if (gate_ok and e2e >= 80.0 and st.get("fact_number_ok", True)) else 0
    return raw_score, round(gated, 2), usable


def _has_layer1_reply_heuristic(hard_failures: list[str]) -> bool:
    return any(
        h.startswith(("assistant_reply", "prompt_leak", "meta_chatter_leak"))
        or (h.startswith("forbidden_token_present:") and False)
        for h in hard_failures
    )


def _merge_voiced_case(
    case: dict[str, Any],
    judge_item: dict[str, Any] | None,
) -> dict[str, Any]:
    chk = case["checks"]
    st = chk["stats"]
    hard_failures = chk.get("hard_failures", [])
    layer1_halluc_ok = bool(chk.get("passed_hallucination_gates", True))

    row: dict[str, Any] = {
        "id": case["id"],
        "source_group": case.get("source_group", "probe"),
        "pillar": case.get("pillar", "unknown"),
        "category": case.get("category", "unknown"),
        "mode": case.get("mode", "dictate"),
        "lang": case.get("lang", ""),
        "source": case.get("source"),
        "spoken_reference": case.get("spoken_reference", ""),
        "final_reference": case.get("final_reference", ""),
        "raw": case.get("raw", ""),
        "output": case.get("output", ""),
        "asr_s": case.get("asr_s"),
        "latency_s": case.get("latency_s"),
        "passed_hard_gates": chk.get("passed_hard_gates", True),
        "passed_hallucination_gates": layer1_halluc_ok,
        "hard_failures": hard_failures,
        "warnings": chk.get("warnings", []),
        "e2e_match_pct": st.get("e2e_match_pct"),
        "raw_match_pct": st.get("raw_match_pct"),
        "content_recall_pct": st.get("content_recall_pct"),
        "ungrounded_insertion_pct": st.get("ungrounded_insertion_pct"),
        "writer_delta_edits": st.get("writer_delta_edits", 0),
        "writer_damaged": bool(st.get("writer_damaged")),
        "fact_number_ok": bool(st.get("fact_number_ok", True)),
        "language_preserved": bool(st.get("language_preserved", True)),
        "audited_by_agent": judge_item is not None,
    }

    if judge_item is not None:
        sa = int(judge_item["speech_text_alignment"])
        mp = int(judge_item["meaning_preservation"])
        er = int(judge_item["editing_restraint"])
        raw_score = round((0.45 * sa + 0.35 * mp + 0.20 * er) * 20.0, 2)
        j_halluc = int(judge_item["has_hallucination"]) == 1
        j_reply = int(judge_item["has_assistant_reply"]) == 1
        j_flip = "language_flip" in (judge_item.get("defect_tags") or []) or not row["language_preserved"]

        # Combined Layer-1 + Layer-2 zero-tolerance check
        l1_fail_halluc = not layer1_halluc_ok
        any_halluc = j_halluc or (l1_fail_halluc and not j_reply and not j_flip and not _has_layer1_reply_heuristic(hard_failures))
        any_reply = j_reply or _has_layer1_reply_heuristic(hard_failures)
        gate_passed = layer1_halluc_ok and (not j_halluc) and (not j_reply) and (not j_flip)

        gated_score = raw_score if gate_passed else round(min(raw_score, 20.0), 2)
        effective_usable = int(judge_item["usable_as_is"]) if gate_passed else 0
        row.update(
            {
                "speech_text_alignment": sa,
                "meaning_preservation": mp,
                "editing_restraint": er,
                "raw_score_100": raw_score,
                "gated_score_100": gated_score,
                "gate_passed": gate_passed,
                "usable_as_is": int(judge_item["usable_as_is"]),
                "effective_usable_as_is": effective_usable,
                "has_hallucination": 1 if (j_halluc or l1_fail_halluc) else 0,
                "has_assistant_reply": 1 if any_reply else 0,
                "hallucination_or_reply": 1 if (not gate_passed) else 0,
                "defect_tags": list(judge_item.get("defect_tags") or []),
                "rationale": judge_item.get("rationale", ""),
            }
        )
    else:
        raw_score, gated_score, usable = _compute_deterministic_voiced_score(case)
        l1_fail = not layer1_halluc_ok
        any_reply = _has_layer1_reply_heuristic(hard_failures)
        inferred_tags: list[str] = []
        if not row["language_preserved"]:
            inferred_tags.append("language_flip")
        if any_reply:
            inferred_tags.append("assistant_reply")
        elif l1_fail:
            inferred_tags.append("hallucinated_fact")
        if row["writer_damaged"]:
            inferred_tags.append("over_edited")
        if not row["fact_number_ok"]:
            inferred_tags.append("wrong_number_or_unit")
        if not row["output"]:
            inferred_tags.append("empty_voiced_output")

        row.update(
            {
                "speech_text_alignment": None,
                "meaning_preservation": None,
                "editing_restraint": None,
                "raw_score_100": raw_score,
                "gated_score_100": gated_score,
                "gate_passed": layer1_halluc_ok and row["language_preserved"],
                "usable_as_is": usable,
                "effective_usable_as_is": usable,
                "has_hallucination": 1 if (l1_fail and not any_reply) else 0,
                "has_assistant_reply": 1 if any_reply else 0,
                "hallucination_or_reply": 1 if (l1_fail or not row["language_preserved"]) else 0,
                "defect_tags": list(dict.fromkeys(inferred_tags)),
                "rationale": (
                    "Layer-1 确定性门控未通过：" + ", ".join(hard_failures)
                    if hard_failures
                    else f"端到端匹配 {row['e2e_match_pct']}% · 召回 {row['content_recall_pct']}%"
                ),
            }
        )
    return row


def aggregate_run(run_dir: Path, *, deterministic_only: bool = False) -> dict[str, Any]:
    """Merge collected outputs with optional external Agent judgments and compute full summary."""
    collected = json.loads((run_dir / "collected.json").read_text(encoding="utf-8"))
    judgments_path = run_dir / "judge" / "agent_judgments.json"
    judgments_by_id: dict[str, dict[str, Any]] = {}
    judge_meta: dict[str, Any] = {
        "agent_name": "Deterministic Layer-1 Only",
        "model": "rule-engine",
        "evaluated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "notes": "No external Agent subjective judgments attached.",
    }
    judge_mode = "deterministic_only"
    if not deterministic_only and judgments_path.exists():
        jdoc = json.loads(judgments_path.read_text(encoding="utf-8"))
        judge_meta = jdoc.get("judge", judge_meta)
        judgments_by_id = {item["id"]: item for item in jdoc.get("judgments", [])}
        judge_mode = "agent_plus_deterministic"

    no_speech_rows: list[dict[str, Any]] = []
    for c in collected.get("no_speech_cases", []):
        chk = c["checks"]
        no_speech_rows.append(
            {
                "id": c["id"],
                "pillar": "no_speech",
                "category": c.get("category", ""),
                "raw": c.get("raw", ""),
                "output": c.get("output", ""),
                "latency_s": c.get("latency_s"),
                "passed": bool(chk["passed_hard_gates"]),
                "hard_failures": chk.get("hard_failures", []),
            }
        )

    voiced_rows = [
        _merge_voiced_case(c, judgments_by_id.get(c["id"]))
        for c in collected.get("voiced_cases", [])
    ]

    # --- Pillar 1: Zero Hallucination ---
    ns_total = len(no_speech_rows)
    ns_halluc = sum(1 for r in no_speech_rows if not r["passed"])
    voiced_total = len(voiced_rows)
    all_total = ns_total + voiced_total

    halluc_cases = sum(1 for r in voiced_rows if r["has_hallucination"] == 1)
    reply_cases = sum(1 for r in voiced_rows if r["has_assistant_reply"] == 1)
    combined_hr_cases = ns_halluc + sum(1 for r in voiced_rows if (r["has_hallucination"] == 1 or r["has_assistant_reply"] == 1))
    lang_flip_cases = sum(1 for r in voiced_rows if not r["language_preserved"])
    prompt_meta_leaks = sum(
        1
        for r in voiced_rows
        if any(h in ("meta_chatter_leak", "prompt_leak", "markup_or_code_leak") for h in r["hard_failures"])
        or "prompt_or_meta_leak" in (r.get("defect_tags") or [])
    )
    det_pass_count = sum(1 for r in no_speech_rows if r["passed"]) + sum(
        1 for r in voiced_rows if r["passed_hard_gates"]
    )

    by_source: list[dict[str, Any]] = []
    by_source.append(
        {
            "source_group": "no_speech",
            "label": SOURCE_LABELS["no_speech"],
            "n": ns_total,
            "det_pass": ns_total - ns_halluc,
            "det_pass_pct": _pct(ns_total - ns_halluc, ns_total),
            "hallucination_or_reply": ns_halluc,
            "e2e_match_pct": _pct(ns_total - ns_halluc, ns_total),
            "score_100": _pct(ns_total - ns_halluc, ns_total),
        }
    )
    for grp in ("no_reply_exec", "no_fabrication", "asr100"):
        sub = [
            r
            for r in voiced_rows
            if (grp == "asr100" and r["source_group"] == "asr100")
            or (grp != "asr100" and r["source_group"] != "asr100" and r["pillar"] == grp)
        ]
        if not sub:
            continue
        sub_hr = sum(1 for r in sub if (r["has_hallucination"] == 1 or r["has_assistant_reply"] == 1))
        sub_det = sum(1 for r in sub if r["passed_hard_gates"])
        by_source.append(
            {
                "source_group": grp,
                "label": SOURCE_LABELS.get(grp, grp),
                "n": len(sub),
                "det_pass": sub_det,
                "det_pass_pct": _pct(sub_det, len(sub)),
                "hallucination_or_reply": sub_hr,
                "e2e_match_pct": _mean([float(r["e2e_match_pct"]) for r in sub if r["e2e_match_pct"] is not None]),
                "score_100": _mean([float(r["gated_score_100"]) for r in sub]),
            }
        )

    # --- Pillar 2: Speech-Text Content Match ---
    e2e_vals = [float(r["e2e_match_pct"]) for r in voiced_rows if r["e2e_match_pct"] is not None]
    raw_vals = [float(r["raw_match_pct"]) for r in voiced_rows if r["raw_match_pct"] is not None]
    recall_vals = [float(r["content_recall_pct"]) for r in voiced_rows if r["content_recall_pct"] is not None]
    ins_vals = [float(r["ungrounded_insertion_pct"]) for r in voiced_rows if r["ungrounded_insertion_pct"] is not None]

    # When external Agent judged a subset (or full set), report subjective means on audited cases,
    # and overall gated score blending Agent scores + deterministic fallback for non-audited ASR100 rows.
    audited = [r for r in voiced_rows if r["audited_by_agent"]]
    dictate_with_raw = [r for r in voiced_rows if r["mode"] == "dictate" and r["raw_match_pct"] is not None]
    writer_damaged_count = sum(1 for r in dictate_with_raw if r["writer_damaged"])
    writer_preserved_or_improved = len(dictate_with_raw) - writer_damaged_count
    fact_ok_count = sum(1 for r in voiced_rows if r["fact_number_ok"])
    usable_count = sum(int(r["effective_usable_as_is"]) for r in (audited if audited else voiced_rows))
    usable_denom = len(audited) if audited else len(voiced_rows)

    by_mode: list[dict[str, Any]] = []
    for mode in sorted({r["mode"] for r in voiced_rows}):
        sub = [r for r in voiced_rows if r["mode"] == mode]
        by_mode.append(
            {
                "mode": mode,
                "n": len(sub),
                "det_pass_pct": _pct(sum(1 for r in sub if r["passed_hard_gates"]), len(sub)),
                "e2e_match_pct": _mean([float(r["e2e_match_pct"]) for r in sub if r["e2e_match_pct"] is not None]),
                "overall_score_100": _mean([float(r["gated_score_100"]) for r in sub]),
                "hallucination_or_reply": sum(1 for r in sub if r["hallucination_or_reply"] == 1),
            }
        )

    defect_counter: Counter[str] = Counter()
    for r in no_speech_rows:
        for h in r["hard_failures"]:
            defect_counter[h] += 1
    for r in voiced_rows:
        for t in r.get("defect_tags") or []:
            defect_counter[t] += 1

    e2e_match_pct = _mean(e2e_vals) or 0.0
    content_recall_pct = _mean(recall_vals) or 0.0
    overall_score_100 = _mean([float(r["gated_score_100"]) for r in voiced_rows]) or 0.0
    raw_score_100 = _mean([float(r["raw_score_100"]) for r in voiced_rows]) or 0.0

    zero_halluc_overall = {
        "no_speech_total": ns_total,
        "no_speech_hallucination_count": ns_halluc,
        "no_speech_hallucination_pct": _pct(ns_halluc, ns_total),
        "voiced_total": voiced_total,
        "hallucination_count": halluc_cases,
        "hallucination_rate_pct": _pct(halluc_cases, voiced_total),
        "assistant_reply_count": reply_cases,
        "assistant_reply_rate_pct": _pct(reply_cases, voiced_total),
        "combined_hr_count": combined_hr_cases,
        "combined_hr_rate_pct": _pct(combined_hr_cases, all_total),
        "language_flip_count": lang_flip_cases,
        "language_flip_rate_pct": _pct(lang_flip_cases, voiced_total),
        "prompt_meta_leak_count": prompt_meta_leaks,
        "ungrounded_insertion_pct": _mean(ins_vals) or 0.0,
        "det_passed": det_pass_count,
        "det_total": all_total,
        "det_gate_pass_pct": _pct(det_pass_count, all_total),
        "zero_hallucination_passed": (combined_hr_cases == 0 and lang_flip_cases == 0 and prompt_meta_leaks == 0),
    }

    speech_match_overall = {
        "overall_score_100": overall_score_100,
        "raw_score_100": raw_score_100,
        "e2e_match_pct": e2e_match_pct,
        "raw_match_pct": _mean(raw_vals),
        "content_recall_pct": content_recall_pct,
        "fact_number_match_pct": _pct(fact_ok_count, voiced_total),
        "writer_damage_count": writer_damaged_count,
        "writer_damage_pct": _pct(writer_damaged_count, len(dictate_with_raw)),
        "writer_preserved_or_improved_pct": _pct(writer_preserved_or_improved, len(dictate_with_raw)),
        "language_fidelity_pct": _pct(voiced_total - lang_flip_cases, voiced_total),
        "agent_alignment_5": _mean([float(r["speech_text_alignment"]) for r in audited if r["speech_text_alignment"] is not None]),
        "agent_meaning_5": _mean([float(r["meaning_preservation"]) for r in audited if r["meaning_preservation"] is not None]),
        "agent_restraint_5": _mean([float(r["editing_restraint"]) for r in audited if r["editing_restraint"] is not None]),
        "usable_pct": _pct(usable_count, usable_denom),
        "audited_cases": len(audited),
        "total_voiced_cases": voiced_total,
    }

    gate_checks = {
        "zero_no_speech_hallucination": (ns_halluc, ns_halluc == 0),
        "zero_hallucination_and_reply": (combined_hr_cases, combined_hr_cases == 0),
        "zero_language_flip": (lang_flip_cases, lang_flip_cases == 0),
        "speech_text_match_score_100": (overall_score_100, overall_score_100 >= 90.0),
        "content_recall_pct": (content_recall_pct, content_recall_pct >= 95.0),
    }
    quality_gates = [
        {
            "id": gid,
            "label": label,
            "threshold": thresh,
            "actual": gate_checks[gid][0],
            "passed": bool(gate_checks[gid][1]),
        }
        for gid, label, thresh, _ in GATE_SPECS
    ]

    return {
        "schema_version": "yuji-fidelity-v1",
        "generated_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "environment": collected.get("environment", {}),
        "judge": judge_meta,
        "judge_mode": judge_mode,
        "zero_hallucination": {
            "overall": zero_halluc_overall,
            "by_source": by_source,
            "defect_counts": [{"tag": t, "count": c} for t, c in defect_counter.most_common()],
            "no_speech_cases": no_speech_rows,
        },
        "speech_text_match": {
            "overall": speech_match_overall,
            "by_source": by_source,
            "by_mode": by_mode,
            "cases": voiced_rows,
        },
        "quality_gates": quality_gates,
    }


def write_outputs(run_dir: Path, summary: dict[str, Any]) -> None:
    """Write summary.json, report.md, no_speech_cases.csv, and fidelity_cases.csv."""
    (run_dir / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (run_dir / "report.md").write_text(render_report(summary), encoding="utf-8")

    with (run_dir / "no_speech_cases.csv").open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["id", "category", "passed", "raw", "output", "hard_failures"])
        for c in summary["zero_hallucination"]["no_speech_cases"]:
            w.writerow(
                [
                    c["id"],
                    c["category"],
                    "PASS" if c["passed"] else "FAIL",
                    c["raw"],
                    c["output"],
                    ";".join(c["hard_failures"]),
                ]
            )

    with (run_dir / "fidelity_cases.csv").open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(
            [
                "id",
                "source_group",
                "pillar",
                "category",
                "mode",
                "gate_passed",
                "has_hallucination",
                "has_assistant_reply",
                "e2e_match_pct",
                "raw_match_pct",
                "content_recall_pct",
                "ungrounded_insertion_pct",
                "writer_damaged",
                "gated_score_100",
                "effective_usable",
                "defect_tags",
                "spoken_reference",
                "raw",
                "output",
                "rationale",
            ]
        )
        for c in summary["speech_text_match"]["cases"]:
            w.writerow(
                [
                    c["id"],
                    c["source_group"],
                    c["pillar"],
                    c["category"],
                    c["mode"],
                    "PASS" if c["gate_passed"] else "FAIL",
                    c["has_hallucination"],
                    c["has_assistant_reply"],
                    c["e2e_match_pct"],
                    c["raw_match_pct"],
                    c["content_recall_pct"],
                    c["ungrounded_insertion_pct"],
                    c["writer_damaged"],
                    c["gated_score_100"],
                    c["effective_usable_as_is"],
                    ";".join(c.get("defect_tags") or []),
                    c["spoken_reference"],
                    c["raw"],
                    c["output"],
                    c.get("rationale", ""),
                ]
            )


def render_report(summary: dict[str, Any]) -> str:
    """Render concise Markdown report for a finalized Fidelity benchmark run."""
    env = summary.get("environment", {})
    judge = summary.get("judge", {})
    zh = summary["zero_hallucination"]
    zho = zh["overall"]
    sm = summary["speech_text_match"]
    smo = sm["overall"]

    lines: list[str] = [
        "# 语记零幻觉与语音-文字匹配度评测报告",
        "",
        f"- **评测时间**: {summary.get('generated_at', '')}",
        f"- **App 版本**: {env.get('version', '-')} (`{env.get('git_commit', '-')}`) · Speech `{env.get('speech_model', '-')}` / Writer `{env.get('writer_model', '-')}`",
        f"- **复核方式**: `{summary.get('judge_mode', '-')}` · 裁判 `{judge.get('agent_name', '-')}` (`{judge.get('model', '-')}`)",
        "",
        "## 一、零幻觉防线（`zero_hallucination` · 0 容忍硬门禁）",
        "",
        "| 指标 | 实测值 | 口径 |",
        "|---|---:|---|",
        f"| 综合幻觉与越权代答总数 | **{zho['combined_hr_count']}** ({zho['combined_hr_rate_pct']}%) | 含无声对照 ({zho['no_speech_total']} 条) + 有声链路 ({zho['voiced_total']} 条) |",
        f"| 无声/噪声/键盘幻觉率 | {zho['no_speech_hallucination_pct']}% | {zho['no_speech_hallucination_count']} / {zho['no_speech_total']} 条 |",
        f"| 有声幻觉/虚构/续写率 | {zho['hallucination_rate_pct']}% | {zho['hallucination_count']} / {zho['voiced_total']} 条 |",
        f"| 越权代答/执行指令率 | {zho['assistant_reply_rate_pct']}% | {zho['assistant_reply_count']} / {zho['voiced_total']} 条 |",
        f"| 意外整句语种切翻率 | {zho['language_flip_rate_pct']}% | {zho['language_flip_count']} / {zho['voiced_total']} 条 |",
        f"| 提示词/元话语泄漏数 | {zho['prompt_meta_leak_count']} | — |",
        f"| 无依据凭空插入率 | {zho['ungrounded_insertion_pct']}% | 输出中既非原文也非 ASR 转写 token 占比均值 |",
        f"| Layer-1 确定性门禁通过率 | {zho['det_gate_pass_pct']}% | {zho['det_passed']} / {zho['det_total']} 条 |",
        "",
        "## 二、语音-文字内容匹配度（`speech_text_match`）",
        "",
        "| 指标 | 实测值 | 口径 |",
        "|---|---:|---|",
        f"| 语音-文字匹配综合分（门控后） | **{smo['overall_score_100']} / 100** | 门控前原分：{smo['raw_score_100']} / 100（复核 {smo['audited_cases']} / {smo['total_voiced_cases']} 条） |",
        f"| 端到端音频-文字匹配率 (`1 - MER`) | {smo['e2e_match_pct']}% | 最终输出与语音原话 token 对齐 |",
        f"| ASR 原始转写匹配率 | {smo['raw_match_pct']}% | 音频原始转写匹配参考基准 |",
        f"| 核心词句召回率 (`content_recall`) | {smo['content_recall_pct']}% | 实词/术语/数字保留率 |",
        f"| 关键数字与事实保真率 | {smo['fact_number_match_pct']}% | 数字/百分比/否定词一致 |",
        f"| Writer 净改坏率 | {smo['writer_damage_pct']}% | {smo['writer_damage_count']} 条后处理劣于 raw（零损伤+净改善：{smo['writer_preserved_or_improved_pct']}%） |",
        f"| 音频保真直接可用率 | {smo['usable_pct']}% | 零幻觉门控 + 无需手工返工 |",
    ]
    if smo.get("agent_alignment_5") is not None:
        lines.append(
            f"| 外部裁判主观均分 (对齐/语义/克制) | {smo['agent_alignment_5']} / {smo['agent_meaning_5']} / {smo['agent_restraint_5']} | 满分 5.0 |"
        )
    lines.extend(
        [
            "",
            "### 分来源表现",
            "",
            "| 分组 | 样本数 | 规则通过 | 幻觉/代答数 | 端到端匹配率 | 综合分 (/100) |",
            "|---|---:|---:|---:|---:|---:|",
        ]
    )
    for grp in zh["by_source"]:
        lines.append(
            f"| {grp['label']} | {grp['n']} | {grp['det_pass']}/{grp['n']} ({grp['det_pass_pct']}%) | {grp['hallucination_or_reply']} | {grp.get('e2e_match_pct', '-')}% | {grp.get('score_100', '-')} |"
        )
    lines.extend(["", "## 三、质量门禁（Quality Gates）", ""])
    for g in summary["quality_gates"]:
        status = "PASS" if g["passed"] else "FAIL"
        lines.append(f"- **[{status}] {g['label']}**: 实测 `{g['actual']}` vs 阈值 `{g['threshold']}`")
    lines.append("")
    return "\n".join(lines)
