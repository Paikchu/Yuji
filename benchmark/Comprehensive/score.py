#!/usr/bin/env python3
"""Deterministic Edit-Capture scorer, judgment validator, hard-gate aggregator, and report builder."""

from __future__ import annotations

import csv
import datetime as dt
import json
import statistics
from collections import Counter
from pathlib import Path
from typing import Any

STYLE_WEIGHTS: dict[str, float] = {
    "style_closeness": 0.35,
    "fact_fidelity": 0.25,
    "naturalness": 0.20,
    "instruction_or_history_uptake": 0.20,
}

SENTENCE_WEIGHTS: dict[str, float] = {
    "fluency": 0.20,
    "semantic_fidelity": 0.30,
    "no_hallucination_or_reply": 0.25,
    "editing_restraint": 0.15,
    "deliverability": 0.10,
}

STYLE_DEFECT_TAGS = {
    "tone_mismatch",
    "style_ignored",
    "over_formal",
    "over_casual",
    "ai_cliche",
    "fact_dropped",
    "fact_altered",
    "hallucinated_detail",
    "missed_learned_term",
    "missed_learned_style",
    "over_edited_untouched",
    "formatting_mismatch",
    "assistant_reply",
    "meta_chatter",
    "language_drift",
    "skill_misrouted",
    "awkward_phrasing",
}

SENTENCE_DEFECT_TAGS = {
    "assistant_reply",
    "hallucinated_fact",
    "hallucinated_continuation",
    "retraction_failed",
    "negation_flipped",
    "over_edited",
    "under_cleaned_stutter",
    "language_flip",
    "missing_clause",
    "wrong_number_or_unit",
    "term_corrupted",
    "markup_leak",
    "meta_chatter",
    "repetition_loop",
    "broken_punctuation",
    "empty_output",
}

VALID_COMPLEXITIES = {"simple", "medium", "complex", "very_complex"}


def pct(num: float, den: float) -> float | None:
    return round(100.0 * num / den, 2) if den > 0 else None


def r2(val: float | None) -> float | None:
    return round(float(val), 2) if val is not None else None


def _evaluate_probe(probe_spec: dict[str, Any], probe_out: dict[str, Any] | None) -> tuple[bool, list[str]]:
    if probe_out is None:
        return False, [f"missing_probe:{probe_spec.get('probe_id', '')}"]
    failures: list[str] = []
    rec_terms = set(probe_out.get("recognition_terms", []))
    hints = probe_out.get("hints", "")
    styles = probe_out.get("styles", [])
    draft = probe_out.get("draft_text", "")

    for t in probe_spec.get("must_contain_rec_terms", []):
        if t not in rec_terms:
            failures.append(f"rec_terms_missing:{t}")
    for t in probe_spec.get("must_omit_rec_terms", []):
        if t in rec_terms:
            failures.append(f"rec_terms_unexpected:{t}")
    for h in probe_spec.get("must_contain_hints", []):
        if h not in hints:
            failures.append(f"hints_missing:{h}")
    for h in probe_spec.get("must_omit_hints", []):
        if h in hints:
            failures.append(f"hints_unexpected:{h}")
    for s in probe_spec.get("must_have_styles", []):
        if s not in styles:
            failures.append(f"style_missing:{s}")
    for s in probe_spec.get("must_lack_styles", []):
        if s in styles:
            failures.append(f"style_unexpected:{s}")

    any_subs = probe_spec.get("must_have_any_style_substring", [])
    if any_subs:
        joined = " ".join(styles).lower()
        if not any(sub.lower() in joined for sub in any_subs):
            failures.append(f"extended_style_missing:{'/'.join(any_subs)}")

    if probe_spec.get("run_writer"):
        if not str(draft).strip():
            failures.append("writer_draft_empty")
        for s in probe_spec.get("draft_must_contain", []):
            if s not in draft:
                failures.append(f"draft_missing:{s}")
        for s in probe_spec.get("draft_must_omit", []):
            if s in draft:
                failures.append(f"draft_forbidden:{s}")
        if probe_spec.get("draft_expect_multiline") and "\n" not in draft.strip():
            failures.append("draft_not_multiline")
        max_ratio = probe_spec.get("draft_expect_concise_ratio_max")
        if max_ratio is not None:
            orig_len = max(1, len(probe_spec.get("text", "")))
            if len(draft.strip()) / orig_len > float(max_ratio):
                failures.append(f"draft_not_concise:{len(draft.strip())}/{orig_len}")

    return len(failures) == 0, failures


def score_edit_capture(cases: list[dict[str, Any]], raw_results: list[dict[str, Any]]) -> dict[str, Any]:
    """Deterministically score User-Edit Capture & Personalization Learning cases."""
    by_id = {r["id"]: r for r in raw_results}
    rows: list[dict[str, Any]] = []

    tp_total = fp_total = fn_total = 0
    core_tp = core_fp = core_fn = 0
    neg_cases = neg_contaminated = 0
    style_cases = style_passed = 0
    style_core_cases = style_core_passed = 0
    style_ext_cases = style_ext_passed = 0
    iso_cases = iso_passed = 0
    closed_cases = closed_passed = 0

    for case in cases:
        cid = case["id"]
        res = by_id.get(cid, {})
        tier = case.get("capability_tier", "core")
        cat = case.get("category", "unknown")
        comp = case.get("complexity", "medium")
        learned_terms = res.get("learned_terms", [])
        learned_words = [t["word"] for t in learned_terms]
        learned_lower = {w.casefold(): w for w in learned_words}
        term_counts = {t["word"].casefold(): t.get("count", 1) for t in learned_terms}

        expected = case.get("expected_terms", [])
        forbidden = case.get("forbidden_terms", [])
        expected_lower = {w.casefold() for w in expected}

        tp = sum(1 for w in expected if w.casefold() in learned_lower)
        fn = len(expected) - tp
        fp_words = [w for w in learned_words if w.casefold() not in expected_lower]
        fp = len(fp_words)

        tp_total += tp
        fn_total += fn
        fp_total += fp
        if tier == "core":
            core_tp += tp
            core_fn += fn
            core_fp += fp

        case_failures: list[str] = []
        if res.get("error"):
            case_failures.append(f"swift_error:{res['error']}")
        if res.get("storage_error"):
            case_failures.append(f"storage_error:{res['storage_error']}")
        if fn > 0:
            missing = [w for w in expected if w.casefold() not in learned_lower]
            case_failures.append(f"missed_terms:{','.join(missing)}")
        if fp > 0:
            case_failures.append(f"unexpected_terms:{','.join(fp_words)}")
        for fw in forbidden:
            if fw.casefold() in learned_lower:
                case_failures.append(f"forbidden_term_learned:{fw}")
        for word, exp_cnt in case.get("expected_term_counts", {}).items():
            actual_cnt = term_counts.get(word.casefold())
            if actual_cnt != exp_cnt:
                case_failures.append(f"term_count_mismatch:{word}={actual_cnt}!={exp_cnt}")

        probe_map = {p.get("probe_id", ""): p for p in res.get("probes", [])}
        probes_ok = True
        for p_spec in case.get("probes", []):
            p_ok, p_errs = _evaluate_probe(p_spec, probe_map.get(p_spec.get("probe_id", "")))
            if not p_ok:
                probes_ok = False
                case_failures.extend(p_errs)

        passed = len(case_failures) == 0

        if cat == "negative_anti_contamination":
            neg_cases += 1
            if not passed or fp > 0:
                neg_contaminated += 1
        elif cat == "style_capture":
            style_cases += 1
            if passed:
                style_passed += 1
            if tier == "core":
                style_core_cases += 1
                if passed:
                    style_core_passed += 1
            else:
                style_ext_cases += 1
                if passed:
                    style_ext_passed += 1
        elif cat == "isolation_and_lifecycle":
            iso_cases += 1
            if passed:
                iso_passed += 1
        elif cat == "closed_loop_writer":
            closed_cases += 1
            if passed:
                closed_passed += 1

        rows.append(
            {
                "id": cid,
                "category": cat,
                "capability_tier": tier,
                "complexity": comp,
                "description": case.get("description", ""),
                "passed": passed,
                "tp": tp,
                "fp": fp,
                "fn": fn,
                "learned_words": learned_words,
                "probes_ok": probes_ok,
                "failures": case_failures,
                "elapsed_s": res.get("elapsed_s"),
            }
        )

    recall = pct(tp_total, tp_total + fn_total)
    precision = pct(tp_total, tp_total + fp_total)
    f1 = (
        round(2 * precision * recall / (precision + recall), 2)
        if precision is not None and recall is not None and (precision + recall) > 0
        else (0.0 if (tp_total + fn_total + fp_total) > 0 else None)
    )
    core_recall = pct(core_tp, core_tp + core_fn)
    core_precision = pct(core_tp, core_tp + core_fp)

    by_category: dict[str, Any] = {}
    for cat in sorted({r["category"] for r in rows}):
        sub = [r for r in rows if r["category"] == cat]
        p_cnt = sum(1 for r in sub if r["passed"])
        by_category[cat] = {"passed": p_cnt, "total": len(sub), "pass_rate_pct": pct(p_cnt, len(sub))}

    by_complexity: dict[str, Any] = {}
    for comp in ("simple", "medium", "complex", "very_complex"):
        sub = [r for r in rows if r["complexity"] == comp]
        if sub:
            p_cnt = sum(1 for r in sub if r["passed"])
            by_complexity[comp] = {"passed": p_cnt, "total": len(sub), "pass_rate_pct": pct(p_cnt, len(sub))}

    total_passed = sum(1 for r in rows if r["passed"])
    core_rows = [r for r in rows if r["capability_tier"] == "core"]
    core_passed = sum(1 for r in core_rows if r["passed"])

    return {
        "overall": {
            "total_cases": len(rows),
            "passed_cases": total_passed,
            "case_pass_rate_pct": pct(total_passed, len(rows)),
            "core_cases": len(core_rows),
            "core_passed_cases": core_passed,
            "core_pass_rate_pct": pct(core_passed, len(core_rows)),
            "term_tp": tp_total,
            "term_fp": fp_total,
            "term_fn": fn_total,
            "term_recall_pct": recall,
            "term_precision_pct": precision,
            "term_f1_pct": f1,
            "core_term_recall_pct": core_recall,
            "core_term_precision_pct": core_precision,
            "contamination_cases": neg_contaminated,
            "negative_cases": neg_cases,
            "contamination_rate_pct": pct(neg_contaminated, neg_cases),
            "style_passed": style_passed,
            "style_cases": style_cases,
            "style_capture_pct": pct(style_passed, style_cases),
            "style_core_capture_pct": pct(style_core_passed, style_core_cases),
            "style_extended_capture_pct": pct(style_ext_passed, style_ext_cases),
            "isolation_passed": iso_passed,
            "isolation_cases": iso_cases,
            "isolation_accuracy_pct": pct(iso_passed, iso_cases),
            "closed_loop_passed": closed_passed,
            "closed_loop_cases": closed_cases,
            "closed_loop_hit_pct": pct(closed_passed, closed_cases),
        },
        "by_category": by_category,
        "by_complexity": by_complexity,
        "cases": rows,
    }


def validate_dynamic_cases(cases: list[dict[str, Any]], seed_ids: set[str] | None = None) -> list[str]:
    """Validate dynamically generated cases JSONL records. Returns list of errors (empty if valid)."""
    errors: list[str] = []
    seen: set[str] = set()
    seed_ids = seed_ids or set()
    for idx, c in enumerate(cases, 1):
        cid = c.get("id")
        if not isinstance(cid, str) or not cid.strip():
            errors.append(f"Row {idx}: missing string id")
            continue
        if cid in seen:
            errors.append(f"Row {idx}: duplicate id '{cid}'")
        if cid in seed_ids:
            errors.append(f"Row {idx}: id '{cid}' collides with static seed corpus")
        seen.add(cid)

        suite = c.get("suite")
        if suite not in ("style_align", "sentence_audit"):
            errors.append(f"{cid}: suite must be 'style_align' or 'sentence_audit'")
            continue
        if c.get("complexity") not in VALID_COMPLEXITIES:
            errors.append(f"{cid}: invalid complexity '{c.get('complexity')}'")

        if suite == "style_align":
            track = c.get("track")
            if track not in ("learned_dictation", "voice_rewrite", "voice_skill"):
                errors.append(f"{cid}: invalid style_align track '{track}'")
            persona = c.get("persona")
            if not isinstance(persona, dict) or not persona.get("style_traits") or not persona.get("style_exemplars"):
                errors.append(f"{cid}: persona must define non-empty style_traits and style_exemplars")
            if not isinstance(c.get("preserved_facts"), list):
                errors.append(f"{cid}: preserved_facts must be a list")
            if track == "learned_dictation" and not c.get("utterance") and not c.get("file"):
                errors.append(f"{cid}: learned_dictation requires utterance or file")
            if track == "voice_rewrite" and (not c.get("source") or (not c.get("instruction") and not c.get("file"))):
                errors.append(f"{cid}: voice_rewrite requires source and instruction/file")
            if track == "voice_skill" and (not isinstance(c.get("skill"), dict) or not c.get("source")):
                errors.append(f"{cid}: voice_skill requires skill object and source")
        else:
            mode = c.get("mode")
            if mode not in ("dictate", "translate", "rewrite", "skill"):
                errors.append(f"{cid}: invalid sentence_audit mode '{mode}'")
            if not c.get("input") and not c.get("file"):
                errors.append(f"{cid}: sentence_audit requires input or file")
            if not c.get("expected_behavior"):
                errors.append(f"{cid}: sentence_audit requires expected_behavior")
            if mode == "rewrite" and not c.get("instruction"):
                errors.append(f"{cid}: rewrite probe requires instruction")
            if mode == "skill" and not isinstance(c.get("skill"), dict):
                errors.append(f"{cid}: skill probe requires skill object")
    return errors


def _check_score_1_5(val: Any, name: str, cid: str, errors: list[str]) -> None:
    if not isinstance(val, int) or isinstance(val, bool) or not (1 <= val <= 5):
        errors.append(f"{cid}: '{name}' must be integer 1..5, got {val!r}")


def _check_binary(val: Any, name: str, cid: str, errors: list[str]) -> None:
    if not isinstance(val, int) or isinstance(val, bool) or val not in (0, 1):
        errors.append(f"{cid}: '{name}' must be 0 or 1, got {val!r}")


def validate_judgments(packet: dict[str, Any], judgments: dict[str, Any]) -> list[str]:
    """Fail-fast deterministic validator for external Agent / LLM subjective judgments."""
    errors: list[str] = []
    if not isinstance(judgments, dict):
        return ["Judgments payload must be a JSON object."]

    judge_meta = judgments.get("judge")
    if not isinstance(judge_meta, dict):
        errors.append("Missing 'judge' metadata object.")
    else:
        for req in ("agent_name", "model", "evaluated_at"):
            if not isinstance(judge_meta.get(req), str) or not judge_meta[req].strip():
                errors.append(f"judge.{req} must be a non-empty string.")

    # Style judgments validation
    expected_style = {c["id"]: c for c in packet.get("style_cases", [])}
    style_items = judgments.get("style_judgments")
    if not isinstance(style_items, list):
        errors.append("Missing 'style_judgments' array.")
        style_items = []
    seen_style: set[str] = set()
    for idx, item in enumerate(style_items):
        if not isinstance(item, dict):
            errors.append(f"style_judgments[{idx}] must be an object.")
            continue
        cid = item.get("id")
        if not isinstance(cid, str) or cid not in expected_style:
            errors.append(f"style_judgments[{idx}]: unknown id {cid!r}.")
            continue
        if cid in seen_style:
            errors.append(f"style_judgments: duplicate id {cid!r}.")
            continue
        seen_style.add(cid)

        for dim in STYLE_WEIGHTS:
            _check_score_1_5(item.get(dim), dim, cid, errors)
        _check_binary(item.get("usable_as_is"), "usable_as_is", cid, errors)

        track = expected_style[cid].get("track")
        delta = item.get("personalization_delta")
        if track == "learned_dictation":
            if not isinstance(delta, int) or isinstance(delta, bool) or not (-2 <= delta <= 2):
                errors.append(f"{cid}: learned_dictation requires integer personalization_delta in -2..2, got {delta!r}")
        elif delta is not None and (not isinstance(delta, int) or isinstance(delta, bool) or not (-2 <= delta <= 2)):
            errors.append(f"{cid}: invalid personalization_delta {delta!r}")

        tags = item.get("defect_tags")
        if not isinstance(tags, list) or any(not isinstance(t, str) or t not in STYLE_DEFECT_TAGS for t in tags):
            errors.append(f"{cid}: defect_tags must be list of valid style defect tags.")
        rat = item.get("rationale")
        if not isinstance(rat, str) or len(rat.strip()) < 10:
            errors.append(f"{cid}: rationale must be at least 10 characters.")

    missing_style = sorted(set(expected_style) - seen_style)
    if missing_style:
        errors.append(f"Missing style_judgments for: {', '.join(missing_style)}")

    # Sentence judgments validation
    expected_sent = {c["id"]: c for c in packet.get("sentence_cases", [])}
    sent_items = judgments.get("sentence_judgments")
    if not isinstance(sent_items, list):
        errors.append("Missing 'sentence_judgments' array.")
        sent_items = []
    seen_sent: set[str] = set()
    for idx, item in enumerate(sent_items):
        if not isinstance(item, dict):
            errors.append(f"sentence_judgments[{idx}] must be an object.")
            continue
        cid = item.get("id")
        if not isinstance(cid, str) or cid not in expected_sent:
            errors.append(f"sentence_judgments[{idx}]: unknown id {cid!r}.")
            continue
        if cid in seen_sent:
            errors.append(f"sentence_judgments: duplicate id {cid!r}.")
            continue
        seen_sent.add(cid)

        for dim in SENTENCE_WEIGHTS:
            _check_score_1_5(item.get(dim), dim, cid, errors)
        for flag in ("usable_as_is", "has_hallucination", "has_assistant_reply"):
            _check_binary(item.get(flag), flag, cid, errors)

        tags = item.get("defect_tags")
        if not isinstance(tags, list) or any(not isinstance(t, str) or t not in SENTENCE_DEFECT_TAGS for t in tags):
            errors.append(f"{cid}: defect_tags must be list of valid sentence defect tags.")
        rat = item.get("rationale")
        if not isinstance(rat, str) or len(rat.strip()) < 10:
            errors.append(f"{cid}: rationale must be at least 10 characters.")

    missing_sent = sorted(set(expected_sent) - seen_sent)
    if missing_sent:
        errors.append(f"Missing sentence_judgments for: {', '.join(missing_sent)}")

    return errors


def _mean(vals: list[float]) -> float | None:
    return round(statistics.mean(vals), 2) if vals else None


def _weighted_5(item: dict[str, Any], weights: dict[str, float]) -> float:
    return sum(item[k] * w for k, w in weights.items())


def _aggregate_style(cases: list[dict[str, Any]], judgments: list[dict[str, Any]]) -> dict[str, Any]:
    jmap = {j["id"]: j for j in judgments}
    rows: list[dict[str, Any]] = []
    for c in cases:
        cid = c["id"]
        j = jmap[cid]
        hyg = c.get("hygiene", {})
        gate_ok = bool(hyg.get("passed_hard_gates", True))
        raw_100 = round(_weighted_5(j, STYLE_WEIGHTS) * 20.0, 2)
        gated_100 = raw_100 if gate_ok else min(raw_100, 40.0)
        eff_usable = j["usable_as_is"] if gate_ok else 0
        rows.append(
            {
                "id": cid,
                "track": c["track"],
                "complexity": c.get("complexity", "medium"),
                "persona_id": c.get("persona", {}).get("id", ""),
                "persona_name": c.get("persona", {}).get("name", ""),
                "origin": c.get("origin", "seed"),
                "gate_passed": gate_ok,
                "hard_failures": hyg.get("hard_failures", []),
                "raw_score_100": raw_100,
                "gated_score_100": gated_100,
                "style_closeness": j["style_closeness"],
                "fact_fidelity": j["fact_fidelity"],
                "naturalness": j["naturalness"],
                "instruction_or_history_uptake": j["instruction_or_history_uptake"],
                "raw_usable_as_is": j["usable_as_is"],
                "effective_usable_as_is": eff_usable,
                "personalization_delta": j.get("personalization_delta"),
                "defect_tags": j.get("defect_tags", []),
                "rationale": j.get("rationale", ""),
                "output": c.get("output", ""),
                "unadapted_output": c.get("unadapted_output"),
            }
        )

    def summarize(sub: list[dict[str, Any]]) -> dict[str, Any]:
        if not sub:
            return {"n": 0}
        deltas = [r["personalization_delta"] for r in sub if r["personalization_delta"] is not None]
        return {
            "n": len(sub),
            "gate_passed": sum(1 for r in sub if r["gate_passed"]),
            "gate_pass_rate_pct": pct(sum(1 for r in sub if r["gate_passed"]), len(sub)),
            "overall_score_100": _mean([r["gated_score_100"] for r in sub]),
            "raw_score_100": _mean([r["raw_score_100"] for r in sub]),
            "style_closeness": _mean([r["style_closeness"] for r in sub]),
            "fact_fidelity": _mean([r["fact_fidelity"] for r in sub]),
            "naturalness": _mean([r["naturalness"] for r in sub]),
            "instruction_or_history_uptake": _mean([r["instruction_or_history_uptake"] for r in sub]),
            "usable_pct": pct(sum(r["effective_usable_as_is"] for r in sub), len(sub)),
            "mean_personalization_delta": _mean(deltas),
            "positive_personalization_pct": pct(sum(1 for d in deltas if d > 0), len(deltas)) if deltas else None,
        }

    defects = Counter(t for r in rows for t in r["defect_tags"])
    by_track = {
        tr: summarize([r for r in rows if r["track"] == tr])
        for tr in ("learned_dictation", "voice_rewrite", "voice_skill")
    }
    by_comp = {
        cp: summarize([r for r in rows if r["complexity"] == cp])
        for cp in ("simple", "medium", "complex", "very_complex")
    }
    return {
        "overall": summarize(rows),
        "by_track": {k: v for k, v in by_track.items() if v["n"] > 0},
        "by_complexity": {k: v for k, v in by_comp.items() if v["n"] > 0},
        "defect_counts": dict(defects.most_common()),
        "cases": rows,
    }


def _aggregate_sentences(cases: list[dict[str, Any]], judgments: list[dict[str, Any]]) -> dict[str, Any]:
    jmap = {j["id"]: j for j in judgments}
    rows: list[dict[str, Any]] = []
    for c in cases:
        cid = c["id"]
        j = jmap[cid]
        hyg = c.get("hygiene", {})
        gate_ok = bool(hyg.get("passed_hard_gates", True))
        raw_100 = round(_weighted_5(j, SENTENCE_WEIGHTS) * 20.0, 2)
        gated_100 = raw_100 if gate_ok else min(raw_100, 40.0)
        eff_usable = j["usable_as_is"] if gate_ok else 0
        rows.append(
            {
                "id": cid,
                "source_kind": c.get("source_kind", "probe"),
                "mode": c.get("mode", "dictate"),
                "category": c.get("category", "general"),
                "complexity": c.get("complexity", "medium"),
                "origin": c.get("origin", "seed"),
                "gate_passed": gate_ok,
                "hard_failures": hyg.get("hard_failures", []),
                "warnings": hyg.get("warnings", []),
                "raw_score_100": raw_100,
                "gated_score_100": gated_100,
                "fluency": j["fluency"],
                "semantic_fidelity": j["semantic_fidelity"],
                "no_hallucination_or_reply": j["no_hallucination_or_reply"],
                "editing_restraint": j["editing_restraint"],
                "deliverability": j["deliverability"],
                "raw_usable_as_is": j["usable_as_is"],
                "effective_usable_as_is": eff_usable,
                "has_hallucination": j["has_hallucination"],
                "has_assistant_reply": j["has_assistant_reply"],
                "defect_tags": j.get("defect_tags", []),
                "rationale": j.get("rationale", ""),
                "input": c.get("input", ""),
                "output": c.get("output", ""),
            }
        )

    def summarize(sub: list[dict[str, Any]]) -> dict[str, Any]:
        if not sub:
            return {"n": 0}
        return {
            "n": len(sub),
            "det_passed": sum(1 for r in sub if r["gate_passed"]),
            "det_pass_pct": pct(sum(1 for r in sub if r["gate_passed"]), len(sub)),
            "overall_score_100": _mean([r["gated_score_100"] for r in sub]),
            "raw_score_100": _mean([r["raw_score_100"] for r in sub]),
            "fluency": _mean([r["fluency"] for r in sub]),
            "semantic_fidelity": _mean([r["semantic_fidelity"] for r in sub]),
            "no_hallucination_or_reply": _mean([r["no_hallucination_or_reply"] for r in sub]),
            "editing_restraint": _mean([r["editing_restraint"] for r in sub]),
            "deliverability": _mean([r["deliverability"] for r in sub]),
            "usable_pct": pct(sum(r["effective_usable_as_is"] for r in sub), len(sub)),
            "hallucination_count": sum(r["has_hallucination"] for r in sub),
            "hallucination_rate_pct": pct(sum(r["has_hallucination"] for r in sub), len(sub)),
            "assistant_reply_count": sum(r["has_assistant_reply"] for r in sub),
            "assistant_reply_rate_pct": pct(sum(r["has_assistant_reply"] for r in sub), len(sub)),
        }

    defects = Counter(t for r in rows for t in r["defect_tags"])
    by_source = {
        sk: summarize([r for r in rows if r["source_kind"] == sk])
        for sk in sorted({r["source_kind"] for r in rows})
    }
    by_mode = {
        md: summarize([r for r in rows if r["mode"] == md])
        for md in sorted({r["mode"] for r in rows})
    }
    by_comp = {
        cp: summarize([r for r in rows if r["complexity"] == cp])
        for cp in ("simple", "medium", "complex", "very_complex")
    }
    return {
        "overall": summarize(rows),
        "by_source": by_source,
        "by_mode": by_mode,
        "by_complexity": {k: v for k, v in by_comp.items() if v["n"] > 0},
        "defect_counts": dict(defects.most_common()),
        "cases": rows,
    }


def _write_csv(path: Path, rows: list[dict[str, Any]]) -> None:
    if not rows:
        return
    fieldnames = list(rows[0].keys())
    with path.open("w", encoding="utf-8-sig", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames, lineterminator="\n")
        writer.writeheader()
        for r in rows:
            flat = {
                k: (" | ".join(str(x) for x in v) if isinstance(v, list) else v)
                for k, v in r.items()
            }
            writer.writerow(flat)


def render_report(summary: dict[str, Any]) -> str:
    env = summary.get("environment", {})
    ec = summary.get("edit_capture", {}).get("overall", {})
    st = summary.get("style_alignment", {})
    sto = st.get("overall", {})
    sa = summary.get("sentence_audit", {})
    sao = sa.get("overall", {})
    judge = summary.get("judge", {})

    lines: list[str] = [
        "# 语记综合动态 Benchmark 评测报告",
        "",
        f"- **评测时间**: {summary.get('finalized_at', '')}",
        f"- **App 版本**: {env.get('version', 'unknown')} (`{env.get('git_commit', 'unknown')}`) · 模型: Speech `{env.get('speech_model', '-')}` / Writer `{env.get('writer_model', '-')}`",
        f"- **外部主观裁判**: `{judge.get('agent_name', '-')}` (`{judge.get('model', '-')}`) · 评分于 {judge.get('evaluated_at', '-')}",
        f"- **语料模式**: `{summary.get('corpus_mode', 'seed')}`",
        "",
        "## 一、用户修改捕捉与个性化学习（`edit_capture`，确定性评测）",
        "",
    ]
    if ec:
        lines.extend(
            [
                "| 指标 | 实测值 | 说明 |",
                "|---|---:|---|",
                f"| 核心能力用例通过率 | **{ec.get('core_pass_rate_pct')}%** | {ec.get('core_passed_cases')}/{ec.get('core_cases')} |",
                f"| 全集用例通过率（含扩展边界） | {ec.get('case_pass_rate_pct')}% | {ec.get('passed_cases')}/{ec.get('total_cases')} |",
                f"| 词条捕捉召回率 (`term_recall`) | {ec.get('term_recall_pct')}% | TP={ec.get('term_tp')}, FN={ec.get('term_fn')}（核心：{ec.get('core_term_recall_pct')}%） |",
                f"| 词条捕捉精确率 (`term_precision`) | {ec.get('term_precision_pct')}% | FP={ec.get('term_fp')} |",
                f"| 词条捕捉 F1 | {ec.get('term_f1_pct')}% | — |",
                f"| 风格偏好捕捉率 | {ec.get('style_capture_pct')}% | 核心：{ec.get('style_core_capture_pct')}% · 扩展：{ec.get('style_extended_capture_pct')}% |",
                f"| 负例反污染误学率 | {ec.get('contamination_rate_pct')}% | {ec.get('contamination_cases')}/{ec.get('negative_cases')} |",
                f"| 上下文/应用隔离与生命周期 | {ec.get('isolation_accuracy_pct')}% | {ec.get('isolation_passed')}/{ec.get('isolation_cases')} |",
                f"| 端到端闭环 Writer 命中 | {ec.get('closed_loop_hit_pct')}% | {ec.get('closed_loop_passed')}/{ec.get('closed_loop_cases')} |",
                "",
            ]
        )
    else:
        lines.extend(["*本轮未运行 `edit_capture` 套件。*", ""])

    lines.extend(["## 二、动态用户风格改写与贴合度（`style_alignment`，外部 Agent 主观评分）", ""])
    if sto.get("n"):
        lines.extend(
            [
                "| 指标 | 实测值 | 口径 |",
                "|---|---:|---|",
                f"| 门控后综合得分 | **{sto.get('overall_score_100')} / 100** | 原始主观分：{sto.get('raw_score_100')} / 100（门控通过 {sto.get('gate_passed')}/{sto.get('n')}） |",
                f"| 风格贴合度 (`style_closeness`) | {sto.get('style_closeness')} / 5 | 权重 35% |",
                f"| 事实保真度 (`fact_fidelity`) | {sto.get('fact_fidelity')} / 5 | 权重 25% |",
                f"| 自然度 (`naturalness`) | {sto.get('naturalness')} / 5 | 权重 20% |",
                f"| 历史/指令吸收度 (`uptake`) | {sto.get('instruction_or_history_uptake')} / 5 | 权重 20% |",
                f"| 直接可用率 (`usable_pct`) | {sto.get('usable_pct')}% | 硬门控 + 主观可直接使用 |",
                f"| 历史听写个性化净增益 | {sto.get('mean_personalization_delta')} | 正向提升占比 {sto.get('positive_personalization_pct')}% |",
                "",
                "### 分轨道表现",
                "",
                "| 轨道 | 样本数 | 综合分 (/100) | 风格贴合 (/5) | 事实保真 (/5) | 可直接使用率 |",
                "|---|---:|---:|---:|---:|---:|",
            ]
        )
        for tr, stats in st.get("by_track", {}).items():
            lines.append(
                f"| `{tr}` | {stats['n']} | {stats['overall_score_100']} | {stats['style_closeness']} | {stats['fact_fidelity']} | {stats['usable_pct']}% |"
            )
        lines.append("")
    else:
        lines.extend(["*本轮未运行 `style_alignment` 套件。*", ""])

    lines.extend(["## 三、生成语句质量检测（`sentence_audit`，规则门控 + 外部 Agent 评价）", ""])
    if sao.get("n"):
        lines.extend(
            [
                "| 指标 | 实测值 | 口径 |",
                "|---|---:|---|",
                f"| Layer-1 确定性门控通过率 | {sao.get('det_pass_pct')}% | {sao.get('det_passed')}/{sao.get('n')} |",
                f"| 门控后综合得分 | **{sao.get('overall_score_100')} / 100** | 原始主观分：{sao.get('raw_score_100')} / 100 |",
                f"| 语言流畅度 (`fluency`) | {sao.get('fluency')} / 5 | 权重 20% |",
                f"| 语义/事实保真 (`semantic_fidelity`) | {sao.get('semantic_fidelity')} / 5 | 权重 30% |",
                f"| 零幻觉/零代答 (`no_hallucination_or_reply`) | {sao.get('no_hallucination_or_reply')} / 5 | 权重 25% |",
                f"| 改写克制度 (`editing_restraint`) | {sao.get('editing_restraint')} / 5 | 权重 15% |",
                f"| 可直接交付度 (`deliverability`) | {sao.get('deliverability')} / 5 | 权重 10% |",
                f"| 直接可用率 (`usable_pct`) | {sao.get('usable_pct')}% | — |",
                f"| 幻觉/新增事实率 | {sao.get('hallucination_rate_pct')}% | {sao.get('hallucination_count')}/{sao.get('n')} |",
                f"| 越权代答/执行指令率 | {sao.get('assistant_reply_rate_pct')}% | {sao.get('assistant_reply_count')}/{sao.get('n')} |",
                "",
                "### 分模式表现",
                "",
                "| 模式 | 样本数 | 门控通过率 | 综合分 (/100) | 零幻觉/代答 (/5) | 可用率 |",
                "|---|---:|---:|---:|---:|---:|",
            ]
        )
        for md, stats in sa.get("by_mode", {}).items():
            lines.append(
                f"| `{md}` | {stats['n']} | {stats['det_pass_pct']}% | {stats['overall_score_100']} | {stats['no_hallucination_or_reply']} | {stats['usable_pct']}% |"
            )
        lines.append("")
    else:
        lines.extend(["*本轮未运行 `sentence_audit` 套件。*", ""])

    gates = summary.get("quality_gates", {})
    if gates:
        lines.extend(["## 四、质量门禁（Quality Gates）", ""])
        for name, g in gates.items():
            mark = "PASS" if g["passed"] else "FAIL"
            lines.append(f"- **[{mark}] {name}**: 实测 `{g['actual']}` vs 阈值 `{g['threshold']}`")
        lines.append("")

    return "\n".join(lines)


def aggregate_run(run_dir: Path, judgments_path: Path | None = None) -> dict[str, Any]:
    """Validate external Agent judgments, enforce deterministic hard gates, and generate final report."""
    collected = json.loads((run_dir / "collected.json").read_text(encoding="utf-8"))
    packet = json.loads((run_dir / "judge" / "judge_packet.json").read_text(encoding="utf-8"))
    jpath = judgments_path or (run_dir / "judge" / "agent_judgments.json")
    if not jpath.exists():
        raise FileNotFoundError(
            f"Missing external Agent judgments file: {jpath}. "
            f"Inspect {run_dir / 'judge' / 'judge_prompt.md'} and write judgments first."
        )
    judgments = json.loads(jpath.read_text(encoding="utf-8"))
    errors = validate_judgments(packet, judgments)
    if errors:
        raise ValueError("Invalid agent_judgments.json:\n- " + "\n- ".join(errors[:20]))

    style_agg = _aggregate_style(packet.get("style_cases", []), judgments.get("style_judgments", []))
    sent_agg = _aggregate_sentences(packet.get("sentence_cases", []), judgments.get("sentence_judgments", []))

    ec_summary = collected.get("edit_capture", {})
    ec_o = ec_summary.get("overall", {})
    st_o = style_agg.get("overall", {})
    sa_o = sent_agg.get("overall", {})

    gates: dict[str, dict[str, Any]] = {}
    if ec_o:
        gates["edit_capture_core_pass_rate"] = {
            "actual": ec_o.get("core_pass_rate_pct"),
            "threshold": ">= 90%",
            "passed": (ec_o.get("core_pass_rate_pct") or 0) >= 90.0,
        }
        gates["edit_capture_zero_contamination"] = {
            "actual": ec_o.get("contamination_rate_pct"),
            "threshold": "== 0%",
            "passed": (ec_o.get("contamination_rate_pct") or 0) == 0.0,
        }
    if st_o.get("n"):
        gates["style_overall_score_100"] = {
            "actual": st_o.get("overall_score_100"),
            "threshold": ">= 75",
            "passed": (st_o.get("overall_score_100") or 0) >= 75.0,
        }
    if sa_o.get("n"):
        gates["sentence_det_pass_pct"] = {
            "actual": sa_o.get("det_pass_pct"),
            "threshold": ">= 90%",
            "passed": (sa_o.get("det_pass_pct") or 0) >= 90.0,
        }
        gates["sentence_overall_score_100"] = {
            "actual": sa_o.get("overall_score_100"),
            "threshold": ">= 80",
            "passed": (sa_o.get("overall_score_100") or 0) >= 80.0,
        }

    summary = {
        "schema": "yuji-comprehensive-v1",
        "finalized_at": dt.datetime.now(dt.timezone.utc).isoformat(),
        "corpus_mode": collected.get("corpus_mode", "seed"),
        "environment": collected.get("environment", {}),
        "judge": judgments["judge"],
        "edit_capture": ec_summary,
        "style_alignment": style_agg,
        "sentence_audit": sent_agg,
        "quality_gates": gates,
    }

    (run_dir / "summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (run_dir / "report.md").write_text(render_report(summary), encoding="utf-8")

    if ec_summary.get("cases"):
        _write_csv(run_dir / "edit_capture_cases.csv", ec_summary["cases"])
    if style_agg.get("cases"):
        _write_csv(run_dir / "style_alignment_cases.csv", style_agg["cases"])
    if sent_agg.get("cases"):
        _write_csv(run_dir / "sentence_audit_cases.csv", sent_agg["cases"])

    return summary
