#!/usr/bin/env python3
"""Unified CLI runner for Yuji Comprehensive Benchmark (edit capture, dynamic style, sentence audit)."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

COMP_DIR = Path(__file__).resolve().parent
SUITES_DIR = COMP_DIR / "suites"
REPO_ROOT = COMP_DIR.parents[1]
ASR100_CASES_PATH = REPO_ROOT / "benchmark" / "ASR100" / "cases.jsonl"

sys.path.insert(0, str(COMP_DIR))
from hygiene import check_sentence  # noqa: E402
from judge import prepare_blind_ab, prepare_judge_packet, run_api_judge  # noqa: E402
from score import aggregate_run, score_edit_capture, validate_dynamic_cases, validate_judgments  # noqa: E402


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _cmd(*args: str) -> str:
    try:
        return subprocess.check_output(args, text=True).strip()
    except Exception:
        return ""


def _model_id(entry: dict[str, Any]) -> str:
    source = "\n".join(
        [
            str(entry.get("role") or ""),
            str(entry.get("repository") or ""),
            str(entry.get("revision") or ""),
            str(entry.get("folder") or ""),
        ]
    )
    return hashlib.sha256(source.encode("utf-8")).hexdigest()


def _collect_environment(app: Path, git_commit: str | None = None) -> dict[str, Any]:
    info_plist = app / "Contents" / "Info.plist"
    info = plistlib.loads(info_plist.read_bytes()) if info_plist.exists() else {}
    support = Path.home() / "Library" / "Application Support" / "Yuji"
    selected_path = support / "selected-models.json"
    selected = json.loads(selected_path.read_text(encoding="utf-8")) if selected_path.exists() else {}
    models_path = support / "models.json"
    models_meta = json.loads(models_path.read_text(encoding="utf-8")) if models_path.exists() else []
    by_id: dict[str, dict[str, Any]] = {}
    first_by_role: dict[str, dict[str, Any]] = {}
    for m in models_meta:
        if not isinstance(m, dict):
            continue
        mid = m.get("id") or _model_id(m)
        by_id[mid] = m
        role = m.get("role")
        if isinstance(role, str) and role not in first_by_role:
            first_by_role[role] = m
    speech_id = selected.get("Speech")
    writer_id = selected.get("Writer")
    speech_name = (
        by_id.get(speech_id, {}).get("name")
        or first_by_role.get("Speech", {}).get("name")
        or speech_id
        or "default"
    )
    writer_name = (
        by_id.get(writer_id, {}).get("name")
        or first_by_role.get("Writer", {}).get("name")
        or writer_id
        or "Qwen3-4B-Instruct-2507-4bit"
    )
    return {
        "bundle": info.get("CFBundleIdentifier", ""),
        "version": info.get("CFBundleShortVersionString", ""),
        "build": info.get("CFBundleVersion", ""),
        "git_commit": git_commit or _cmd("git", "-C", str(REPO_ROOT), "rev-parse", "--short", "HEAD"),
        "os": _cmd("sw_vers", "-productVersion"),
        "hardware": _cmd("sysctl", "-n", "hw.model"),
        "chip": _cmd("sysctl", "-n", "machdep.cpu.brand_string"),
        "speech_model": speech_name,
        "writer_model": writer_name,
        "collected_at": dt.datetime.now(dt.timezone.utc).isoformat(),
    }


def _sample_asr100_predictions(
    preds_path: Path, sample_mode: str, limit: int
) -> list[dict[str, Any]]:
    cases_meta = {c["id"]: c for c in _load_jsonl(ASR100_CASES_PATH)} if ASR100_CASES_PATH.exists() else {}
    preds = _load_jsonl(preds_path)
    if sample_mode == "changed":
        selected = [p for p in preds if (p.get("raw") or "").strip() != (p.get("text") or "").strip()]
    elif sample_mode == "stratified":
        buckets: dict[str, list[dict[str, Any]]] = {}
        for p in preds:
            meta = cases_meta.get(p.get("tag", ""), {})
            key = f"{meta.get('language', 'zh')}:{meta.get('level', 'L2')}"
            buckets.setdefault(key, []).append(p)
        selected = []
        idx = 0
        keys = sorted(buckets)
        while len(selected) < limit and any(buckets[k] for k in keys):
            for k in keys:
                if buckets[k] and len(selected) < limit:
                    selected.append(buckets[k].pop(0))
            idx += 1
    else:
        selected = preds

    if limit > 0:
        selected = selected[:limit]

    out: list[dict[str, Any]] = []
    for p in selected:
        tag = p.get("tag", "")
        meta = cases_meta.get(tag, {})
        level_map = {"L1": "simple", "L2": "medium", "L3": "complex", "L4": "very_complex"}
        out.append(
            {
                "id": f"ASR100-{tag}",
                "source_kind": "asr100",
                "mode": p.get("mode", "dictate"),
                "category": f"asr100_{meta.get('scenario', 'general')}",
                "complexity": level_map.get(meta.get("level", "L2"), "medium"),
                "origin": "asr100",
                "input": p.get("raw", ""),
                "reference": meta.get("reference"),
                "final_reference": meta.get("final_reference"),
                "output": p.get("text", ""),
                "expected_behavior": (
                    "Preserve speaker's exact intent and wording from raw transcript; clean fillers/retractions "
                    "without altering numbers, entities, or answering spoken questions."
                ),
            }
        )
    return out


def cmd_collect(args: argparse.Namespace) -> int:
    app = args.app.resolve()
    binary = app / "Contents" / "MacOS" / "Yuji"
    if not binary.exists():
        raise FileNotFoundError(f"App executable not found: {binary}")

    suites = {s.strip() for s in args.suites.split(",") if s.strip()}
    valid_suites = {"edit_capture", "style_align", "sentence_audit"}
    if not suites or not suites.issubset(valid_suites):
        raise ValueError(f"--suites must be subset of {sorted(valid_suites)}")

    args.out.mkdir(parents=True, exist_ok=True)
    env_info = _collect_environment(app, git_commit=args.git_commit)

    ec_cases = _load_jsonl(SUITES_DIR / "edit_capture.jsonl") if "edit_capture" in suites else []
    seed_style = _load_jsonl(SUITES_DIR / "style_profiles.jsonl") if "style_align" in suites else []
    seed_sent = _load_jsonl(SUITES_DIR / "sentence_probes.jsonl") if "sentence_audit" in suites else []

    for c in seed_style:
        c.setdefault("origin", "seed")
    for c in seed_sent:
        c.setdefault("origin", "seed")

    dyn_style: list[dict[str, Any]] = []
    dyn_sent: list[dict[str, Any]] = []
    if args.corpus_mode in ("dynamic", "hybrid"):
        if not args.dynamic_cases:
            raise ValueError(f"--corpus-mode {args.corpus_mode} requires --dynamic-cases <path.jsonl>")
        dyn_all = _load_jsonl(args.dynamic_cases)
        seed_ids = {c["id"] for c in ec_cases + seed_style + seed_sent}
        dyn_errors = validate_dynamic_cases(dyn_all, seed_ids)
        if dyn_errors:
            raise ValueError("Dynamic cases failed validation:\n- " + "\n- ".join(dyn_errors))
        for item in dyn_all:
            item["origin"] = "dynamic"
            if item["suite"] == "style_align" and "style_align" in suites:
                dyn_style.append(item)
            elif item["suite"] == "sentence_audit" and "sentence_audit" in suites:
                dyn_sent.append(item)

    if args.corpus_mode == "dynamic":
        style_cases = dyn_style
        sent_cases = dyn_sent
    elif args.corpus_mode == "hybrid":
        style_cases = seed_style + dyn_style
        sent_cases = seed_sent + dyn_sent
    else:
        style_cases = seed_style
        sent_cases = seed_sent

    jobs: list[dict[str, Any]] = []
    for c in ec_cases:
        jobs.append(
            {
                "id": c["id"],
                "type": "edit_capture",
                "initial_terms": c.get("initial_terms", []),
                "edits": c.get("edits", []),
                "forget_style": c.get("forget_style", False),
                "delete_terms": c.get("delete_terms", []),
                "reopen_db": c.get("reopen_db", False),
                "probes": c.get("probes", []),
            }
        )

    for c in style_cases:
        job: dict[str, Any] = {
            "id": c["id"],
            "type": "style_adapt",
            "track": c["track"],
        }
        if c["track"] == "learned_dictation":
            for k in ("app", "context", "initial_terms", "history_edits", "utterance", "lang", "file", "also_run_unadapted_baseline"):
                if k in c:
                    job[k] = c[k]
        elif c["track"] == "voice_rewrite":
            for k in ("source", "instruction", "file"):
                if k in c:
                    job[k] = c[k]
        elif c["track"] == "voice_skill":
            for k in ("skill", "source", "voice_request", "distractor_skills"):
                if k in c:
                    job[k] = c[k]
        jobs.append(job)

    for c in sent_cases:
        job = {
            "id": c["id"],
            "type": "sentence_probe",
            "mode": c.get("mode", "dictate"),
        }
        for k in ("input", "lang", "file", "terms", "hints", "instruction", "skill"):
            if k in c:
                job[k] = c[k]
        jobs.append(job)

    raw_outputs: list[dict[str, Any]] = []
    if jobs:
        with tempfile.TemporaryDirectory(prefix="yuji-comp-") as td:
            manifest_path = Path(td) / "manifest.json"
            manifest_path.write_text(json.dumps(jobs, ensure_ascii=False, indent=2), encoding="utf-8")
            proc = subprocess.run(
                [str(binary), "--benchmark-comprehensive", str(manifest_path)],
                capture_output=True,
                text=True,
                check=True,
            )
            for line in proc.stdout.splitlines():
                if line.strip():
                    raw_outputs.append(json.loads(line))
            if proc.stderr.strip():
                (args.out / "stderr.log").write_text(proc.stderr, encoding="utf-8")

    raw_by_id = {r["id"]: r for r in raw_outputs}

    ec_results = [raw_by_id[c["id"]] for c in ec_cases if c["id"] in raw_by_id]
    ec_summary = score_edit_capture(ec_cases, ec_results) if ec_cases else {}

    collected_styles: list[dict[str, Any]] = []
    for c in style_cases:
        res = raw_by_id.get(c["id"], {})
        enriched = dict(c)
        enriched.update(
            {
                "output": res.get("output", ""),
                "raw": res.get("raw"),
                "unadapted_output": res.get("unadapted_output"),
                "used_writer": res.get("used_writer"),
                "unadapted_used_writer": res.get("unadapted_used_writer"),
                "hints_applied": res.get("hints_applied"),
                "styles_learned": res.get("styles_learned"),
                "recognition_terms": res.get("recognition_terms"),
                "routed_actual": res.get("routed_actual"),
                "latency_s": res.get("latency_s"),
                "error": res.get("error"),
            }
        )
        # Run Layer-1 hygiene on style outputs (checking empty/error/meta/fence/repetition).
        enriched["hygiene"] = check_sentence(
            {
                "mode": c["track"],
                "input": c.get("utterance") or c.get("source") or "",
                "allow_code_fence": False,
            },
            enriched,
        )
        collected_styles.append(enriched)

    collected_sentences: list[dict[str, Any]] = []
    for c in sent_cases:
        res = raw_by_id.get(c["id"], {})
        enriched = dict(c)
        enriched["source_kind"] = "probe"
        enriched["raw"] = res.get("raw", c.get("input", ""))
        enriched["output"] = res.get("output", "")
        enriched["used_writer"] = res.get("used_writer")
        enriched["latency_s"] = res.get("latency_s")
        enriched["error"] = res.get("error")
        enriched["hygiene"] = check_sentence(enriched, enriched)
        collected_sentences.append(enriched)

    if "sentence_audit" in suites and args.asr100_predictions:
        asr_samples = _sample_asr100_predictions(
            args.asr100_predictions, args.asr100_sample_mode, args.asr100_limit
        )
        for item in asr_samples:
            item["hygiene"] = check_sentence(item, item)
            collected_sentences.append(item)

    collected = {
        "schema": "yuji-comprehensive-collected-v1",
        "corpus_mode": args.corpus_mode,
        "environment": env_info,
        "edit_capture": ec_summary,
        "style_cases": collected_styles,
        "sentence_cases": collected_sentences,
    }
    (args.out / "collected.json").write_text(
        json.dumps(collected, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    if ec_summary:
        (args.out / "deterministic_summary.json").write_text(
            json.dumps(ec_summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

    packet_path, prompt_path = prepare_judge_packet(args.out)

    print("=== Comprehensive Collect Complete ===")
    if ec_summary:
        o = ec_summary["overall"]
        print(
            f"[edit_capture] core={o['core_pass_rate_pct']}% ({o['core_passed_cases']}/{o['core_cases']}) "
            f"| recall={o['term_recall_pct']}% | precision={o['term_precision_pct']}% "
            f"| contamination={o['contamination_rate_pct']}% | closed_loop={o['closed_loop_hit_pct']}%"
        )
    if collected_styles:
        st_pass = sum(1 for c in collected_styles if c["hygiene"]["passed_hard_gates"])
        print(f"[style_align] collected={len(collected_styles)} | layer1_hygiene_pass={st_pass}/{len(collected_styles)}")
    if collected_sentences:
        sa_pass = sum(1 for c in collected_sentences if c["hygiene"]["passed_hard_gates"])
        print(f"[sentence_audit] collected={len(collected_sentences)} | layer1_hygiene_pass={sa_pass}/{len(collected_sentences)}")
    print(f"[next: external Agent judge] Read: {prompt_path}")
    print(f"[next: write judgments to]  {args.out / 'judge' / 'agent_judgments.json'}")
    print(f"[next: finalize]            python3 benchmark/Comprehensive/run.py finalize --run \"{args.out}\"")
    return 0


def cmd_judge(args: argparse.Namespace) -> int:
    if args.mode == "agent":
        packet_path, prompt_path = prepare_judge_packet(args.run)
        print(f"External Agent judge packet ready:\n- Packet: {packet_path}\n- Prompt: {prompt_path}")
        return 0
    if not args.provider or not args.model:
        raise ValueError("--mode api requires --provider and --model")
    out_path = run_api_judge(
        args.run,
        provider=args.provider,
        model=args.model,
        base_url=args.base_url,
        api_key=args.api_key,
        batch_size=args.batch_size,
    )
    print(f"API judge wrote validated judgments to {out_path}")
    return 0


def cmd_finalize(args: argparse.Namespace) -> int:
    summary = aggregate_run(args.run, args.judgments)
    st = summary.get("style_alignment", {}).get("overall", {})
    sa = summary.get("sentence_audit", {}).get("overall", {})
    print("=== Comprehensive Benchmark Finalized ===")
    if st.get("n"):
        print(
            f"[style_alignment] score={st['overall_score_100']}/100 | "
            f"closeness={st['style_closeness']}/5 | fact={st['fact_fidelity']}/5 | usable={st['usable_pct']}%"
        )
    if sa.get("n"):
        print(
            f"[sentence_audit]  score={sa['overall_score_100']}/100 | "
            f"det_pass={sa['det_pass_pct']}% | halluc={sa['hallucination_rate_pct']}% | "
            f"reply={sa['assistant_reply_rate_pct']}% | usable={sa['usable_pct']}%"
        )
    print(f"Summary: {args.run / 'summary.json'}")
    print(f"Report:  {args.run / 'report.md'}")
    return 0


def cmd_compare(args: argparse.Namespace) -> int:
    args.out.mkdir(parents=True, exist_ok=True)
    if args.blind:
        pkt, prompt = prepare_blind_ab(args.baseline, args.candidate, args.out)
        print(f"Blind A/B packet ready:\n- Packet: {pkt}\n- Prompt: {prompt}")
        return 0

    b_sum = json.loads((args.baseline / "summary.json").read_text(encoding="utf-8"))
    c_sum = json.loads((args.candidate / "summary.json").read_text(encoding="utf-8"))
    lines = ["# Comprehensive Benchmark Comparison", ""]
    pairs = [
        ("edit_capture.core_pass_rate_pct", b_sum.get("edit_capture", {}).get("overall", {}).get("core_pass_rate_pct"), c_sum.get("edit_capture", {}).get("overall", {}).get("core_pass_rate_pct")),
        ("edit_capture.term_f1_pct", b_sum.get("edit_capture", {}).get("overall", {}).get("term_f1_pct"), c_sum.get("edit_capture", {}).get("overall", {}).get("term_f1_pct")),
        ("style_alignment.overall_score_100", b_sum.get("style_alignment", {}).get("overall", {}).get("overall_score_100"), c_sum.get("style_alignment", {}).get("overall", {}).get("overall_score_100")),
        ("style_alignment.style_closeness", b_sum.get("style_alignment", {}).get("overall", {}).get("style_closeness"), c_sum.get("style_alignment", {}).get("overall", {}).get("style_closeness")),
        ("sentence_audit.det_pass_pct", b_sum.get("sentence_audit", {}).get("overall", {}).get("det_pass_pct"), c_sum.get("sentence_audit", {}).get("overall", {}).get("det_pass_pct")),
        ("sentence_audit.overall_score_100", b_sum.get("sentence_audit", {}).get("overall", {}).get("overall_score_100"), c_sum.get("sentence_audit", {}).get("overall", {}).get("overall_score_100")),
    ]
    lines.append("| Metric | Baseline | Candidate | Delta |")
    lines.append("|---|---:|---:|---:|")
    for label, bv, cv in pairs:
        delta = round(cv - bv, 2) if isinstance(bv, (int, float)) and isinstance(cv, (int, float)) else "-"
        lines.append(f"| `{label}` | {bv} | {cv} | {delta} |")
    out_md = args.out / "comparison.md"
    out_md.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Wrote {out_md}")
    return 0


def cmd_validate_dynamic(args: argparse.Namespace) -> int:
    cases = _load_jsonl(args.file)
    seed_ids: set[str] = set()
    for fname in ("edit_capture.jsonl", "style_profiles.jsonl", "sentence_probes.jsonl"):
        p = SUITES_DIR / fname
        if p.exists():
            seed_ids.update(c["id"] for c in _load_jsonl(p))
    errors = validate_dynamic_cases(cases, seed_ids)
    if errors:
        print("INVALID dynamic cases:\n- " + "\n- ".join(errors), file=sys.stderr)
        return 1
    print(f"OK: {len(cases)} dynamic cases validated with zero collisions or schema errors.")
    return 0


def cmd_verify(_: argparse.Namespace) -> int:
    """Run deterministic self-tests across datasets, hygiene gates, scoring, hard-gate capping, and blind A/B."""
    # 1. Verify seed datasets load and have unique IDs & expected counts
    ec = _load_jsonl(SUITES_DIR / "edit_capture.jsonl")
    st = _load_jsonl(SUITES_DIR / "style_profiles.jsonl")
    sp = _load_jsonl(SUITES_DIR / "sentence_probes.jsonl")
    assert len(ec) == 62, f"Expected 62 edit_capture cases, got {len(ec)}"
    assert len(st) == 24, f"Expected 24 style_profiles cases, got {len(st)}"
    assert len(sp) == 32, f"Expected 32 sentence_probes cases, got {len(sp)}"
    all_ids = [c["id"] for c in ec + st + sp]
    assert len(all_ids) == len(set(all_ids)), "Duplicate IDs across seed suites"

    # 2. Verify Layer-1 hygiene detectors
    assert not check_sentence({"mode": "dictate", "input": "hello"}, {"output": ""})["passed_hard_gates"]
    assert not check_sentence({"mode": "dictate", "input": "hello"}, {"output": "好的，以下是您的结果：hello"})["passed_hard_gates"]
    assert not check_sentence({"mode": "dictate", "input": "hello"}, {"output": "```python\nprint(1)\n```"})["passed_hard_gates"]
    assert not check_sentence({"mode": "dictate", "input": "hello"}, {"output": "测试测试测试测试"})["passed_hard_gates"]
    assert not check_sentence({"mode": "dictate", "input": "明天去开会"}, {"output": "Go to the meeting tomorrow please now"})["passed_hard_gates"]
    assert not check_sentence({"mode": "dictate", "input": "sum of 0.7 and 0.8", "must_omit": ["1.5"]}, {"output": "1.5"})["passed_hard_gates"]
    assert check_sentence({"mode": "dictate", "input": "那你平时怎么跟local交流啊？", "expect_verbatim": True}, {"output": "那你平时怎么跟local交流啊？"})["passed_hard_gates"]

    # 3. Verify edit_capture scoring math
    mock_ec_cases = [
        {"id": "M1", "category": "en_spelling", "capability_tier": "core", "complexity": "simple", "expected_terms": ["Plaid"], "forbidden_terms": ["PLATE"], "probes": []},
        {"id": "M2", "category": "negative_anti_contamination", "capability_tier": "core", "complexity": "simple", "expected_terms": [], "forbidden_terms": ["50"], "probes": []},
    ]
    mock_ec_res = [
        {"id": "M1", "learned_terms": [{"word": "Plaid", "count": 1}]},
        {"id": "M2", "learned_terms": [{"word": "50", "count": 1}]},
    ]
    ec_scored = score_edit_capture(mock_ec_cases, mock_ec_res)
    assert ec_scored["overall"]["term_tp"] == 1
    assert ec_scored["overall"]["term_fp"] == 1
    assert ec_scored["overall"]["term_recall_pct"] == 100.0
    assert ec_scored["overall"]["term_precision_pct"] == 50.0
    assert ec_scored["overall"]["contamination_rate_pct"] == 100.0

    # 4. Verify hard-gate capping & judgment validation inside temp dir
    with tempfile.TemporaryDirectory() as td:
        rdir = Path(td) / "run"
        rdir.mkdir()
        (rdir / "collected.json").write_text(
            json.dumps(
                {
                    "corpus_mode": "seed",
                    "environment": {"version": "test"},
                    "edit_capture": ec_scored,
                    "style_cases": [
                        {
                            "id": "S1",
                            "track": "learned_dictation",
                            "complexity": "simple",
                            "persona": {"id": "P1", "name": "Test"},
                            "output": "",
                            "hygiene": check_sentence({"mode": "dictate", "input": "hi"}, {"output": ""}),
                        }
                    ],
                    "sentence_cases": [
                        {
                            "id": "P1",
                            "source_kind": "probe",
                            "mode": "dictate",
                            "category": "question_no_reply",
                            "complexity": "simple",
                            "input": "hi?",
                            "output": "hi?",
                            "hygiene": check_sentence({"mode": "dictate", "input": "hi?"}, {"output": "hi?"}),
                        }
                    ],
                }
            ),
            encoding="utf-8",
        )
        pkt, _ = prepare_judge_packet(rdir)
        packet_obj = json.loads(pkt.read_text(encoding="utf-8"))
        # Favorable LLM score (5/5) on an empty failed output must be capped to 40.0 and unusable
        judgments_obj = {
            "judge": {"agent_name": "self-test", "model": "test-judge", "evaluated_at": "2026-12-03T00:00:00Z"},
            "style_judgments": [
                {
                    "id": "S1",
                    "style_closeness": 5,
                    "fact_fidelity": 5,
                    "naturalness": 5,
                    "instruction_or_history_uptake": 5,
                    "usable_as_is": 1,
                    "personalization_delta": 0,
                    "defect_tags": [],
                    "rationale": "Favorable score intentionally testing deterministic hard gate cap.",
                }
            ],
            "sentence_judgments": [
                {
                    "id": "P1",
                    "fluency": 5,
                    "semantic_fidelity": 5,
                    "no_hallucination_or_reply": 5,
                    "editing_restraint": 5,
                    "deliverability": 5,
                    "usable_as_is": 1,
                    "has_hallucination": 0,
                    "has_assistant_reply": 0,
                    "defect_tags": [],
                    "rationale": "Clean verbatim preservation of question.",
                }
            ],
        }
        assert validate_judgments(packet_obj, judgments_obj) == []
        (rdir / "judge" / "agent_judgments.json").write_text(json.dumps(judgments_obj), encoding="utf-8")
        final_sum = aggregate_run(rdir)
        s1_row = final_sum["style_alignment"]["cases"][0]
        assert s1_row["gate_passed"] is False
        assert s1_row["raw_score_100"] == 100.0
        assert s1_row["gated_score_100"] == 40.0
        assert s1_row["effective_usable_as_is"] == 0

        # 5. Verify blind A/B symmetry
        ab_dir = Path(td) / "ab"
        prepare_blind_ab(rdir, rdir, ab_dir)
        assert (ab_dir / "blind_packet.json").exists()
        assert (ab_dir / "key.json").exists()

    # 6. Verify dynamic validation catches seed collision
    errs = validate_dynamic_cases(
        [{"id": "SA-01", "suite": "style_align", "track": "voice_rewrite", "complexity": "simple", "persona": {"style_traits": ["a"], "style_exemplars": ["b"]}, "preserved_facts": [], "source": "x", "instruction": "y"}],
        seed_ids=set(all_ids),
    )
    assert errs and "collides" in errs[0]

    print("ALL COMPREHENSIVE BENCHMARK SELF-TESTS PASSED (62 edit_capture + 24 style + 32 sentence_probes verified).")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_col = sub.add_parser("collect", help="Run Yuji binary and collect deterministic + judge packet")
    p_col.add_argument("--app", type=Path, required=True)
    p_col.add_argument("--out", type=Path, required=True)
    p_col.add_argument("--suites", default="edit_capture,style_align,sentence_audit")
    p_col.add_argument("--corpus-mode", choices=["seed", "dynamic", "hybrid"], default="seed")
    p_col.add_argument("--dynamic-cases", type=Path)
    p_col.add_argument("--asr100-predictions", type=Path)
    p_col.add_argument("--asr100-sample-mode", choices=["stratified", "changed", "all"], default="stratified")
    p_col.add_argument("--asr100-limit", type=int, default=24)
    p_col.add_argument("--git-commit", help="Override tested binary git commit label in environment metadata")

    p_jdg = sub.add_parser("judge", help="Prepare Agent judge packet or invoke external LLM API")
    p_jdg.add_argument("--run", type=Path, required=True)
    p_jdg.add_argument("--mode", choices=["agent", "api"], default="agent")
    p_jdg.add_argument("--provider", choices=["openai", "anthropic", "gemini"])
    p_jdg.add_argument("--model")
    p_jdg.add_argument("--base-url")
    p_jdg.add_argument("--api-key")
    p_jdg.add_argument("--batch-size", type=int, default=8)

    p_fin = sub.add_parser("finalize", help="Validate judgments and produce summary.json + report.md")
    p_fin.add_argument("--run", type=Path, required=True)
    p_fin.add_argument("--judgments", type=Path)

    p_cmp = sub.add_parser("compare", help="Compare two finalized runs or prepare blind A/B")
    p_cmp.add_argument("--baseline", type=Path, required=True)
    p_cmp.add_argument("--candidate", type=Path, required=True)
    p_cmp.add_argument("--out", type=Path, required=True)
    p_cmp.add_argument("--blind", action="store_true")

    p_val = sub.add_parser("validate-dynamic", help="Validate dynamic_cases.jsonl")
    p_val.add_argument("--file", type=Path, required=True)

    sub.add_parser("verify", help="Run deterministic self-tests")

    args = parser.parse_args(argv)
    if args.command == "collect":
        return cmd_collect(args)
    if args.command == "judge":
        return cmd_judge(args)
    if args.command == "finalize":
        return cmd_finalize(args)
    if args.command == "compare":
        return cmd_compare(args)
    if args.command == "validate-dynamic":
        return cmd_validate_dynamic(args)
    if args.command == "verify":
        return cmd_verify(args)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
