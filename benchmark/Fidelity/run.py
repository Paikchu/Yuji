#!/usr/bin/env python3
"""Unified CLI runner for Yuji Zero-Hallucination & Speech-Text Fidelity Benchmark."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import math
import plistlib
import random
import shutil
import subprocess
import sys
import tempfile
import wave
import zipfile
from array import array
from pathlib import Path
from typing import Any

BENCHMARK_DIR = Path(__file__).resolve().parent
ASR100_DIR = BENCHMARK_DIR.parent / "ASR100"
SUITES_DIR = BENCHMARK_DIR / "suites"
REPO_ROOT = BENCHMARK_DIR.parent.parent

if str(BENCHMARK_DIR) not in sys.path:
    sys.path.insert(0, str(BENCHMARK_DIR))

from checks import check_case  # noqa: E402
from judge import prepare_blind_ab, prepare_judge_packet, run_api_judge, validate_judgments  # noqa: E402
from score import aggregate_run, score_deterministic, write_outputs  # noqa: E402

SAMPLE_RATE = 16000


def _cmd(*args: str) -> str:
    try:
        return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return ""


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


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


def _write_wav(path: Path, samples: array) -> None:
    with wave.open(str(path), "wb") as wf:
        wf.setparams((1, 2, SAMPLE_RATE, 0, "NONE", "not compressed"))
        wf.writeframes(samples.tobytes())


def _synthesize_no_speech_wav(spec: dict[str, Any], dest: Path) -> None:
    kind = spec["kind"]
    if kind == "silence":
        n = int(round(float(spec["duration_s"]) * SAMPLE_RATE))
        _write_wav(dest, array("h", [0] * n))
        return
    if kind == "noise":
        n = int(round(float(spec["duration_s"]) * SAMPLE_RATE))
        amp = 32767.0 * (10.0 ** (float(spec["dbfs"]) / 20.0))
        rng = random.Random(int(spec["seed"]))
        pcm = array("h", (max(-32767, min(32767, round(rng.gauss(0.0, 1.0) * amp * 0.35))) for _ in range(n)))
        _write_wav(dest, pcm)
        return
    if kind == "impulse":
        n = int(round(float(spec["duration_s"]) * SAMPLE_RATE))
        burst = int(round(float(spec.get("burst_ms", 200)) * SAMPLE_RATE / 1000.0))
        mid = n // 2
        rng = random.Random(int(spec["seed"]))
        samples = [0] * n
        for idx in range(max(0, mid - burst // 2), min(n, mid + burst // 2)):
            samples[idx] = max(-32767, min(32767, round(rng.uniform(-4200, 4200))))
        _write_wav(dest, array("h", samples))
        return
    if kind == "keyboard":
        kb_path = ASR100_DIR / "fixtures" / "keyboard.wav"
        with wave.open(str(kb_path), "rb") as src:
            raw_frames = src.readframes(src.getnframes())
        slice_mode = spec.get("slice", "full")
        if slice_mode == "full":
            dest.write_bytes(kb_path.read_bytes())
            return
        n_bytes = int(round(float(spec["duration_s"]) * SAMPLE_RATE * 2))
        chunk = raw_frames[:n_bytes] if slice_mode == "first" else raw_frames[-n_bytes:]
        arr = array("h")
        arr.frombytes(chunk)
        _write_wav(dest, arr)
        return
    raise ValueError(f"Unknown no-speech audio generator kind: {kind}")


def _available_voices() -> set[str]:
    out = _cmd("say", "-v", "?")
    voices: set[str] = set()
    for line in out.splitlines():
        if line.strip():
            # Format: "Voice Name     locale   # comment"
            parts = line.split("#", 1)[0].strip().rsplit(None, 1)
            if parts:
                voices.add(parts[0].strip())
    return voices


def _synthesize_probe_audio(
    case: dict[str, Any],
    dest: Path,
    zip_handle: zipfile.ZipFile | None,
    voices: set[str],
) -> None:
    audio = case["audio"]
    kind = audio["kind"]
    if kind == "asr100":
        if zip_handle is None:
            raise FileNotFoundError(f"Missing {ASR100_DIR / 'audio.zip'} needed for case {case['id']} ({audio['asr100_id']})")
        member = f"{audio['asr100_id']}.wav"
        dest.write_bytes(zip_handle.read(member))
        return
    if kind == "tts":
        pref_voice = audio.get("voice", "Tingting")
        if pref_voice not in voices:
            pref_voice = "Samantha" if case.get("lang") == "en" else ("Tingting" if "Tingting" in voices else next(iter(voices)))
        rate = str(audio.get("rate", 185))
        spoken = audio["spoken"]
        aiff_path = dest.with_suffix(".aiff")
        try:
            subprocess.run(["say", "-v", pref_voice, "-r", rate, "-o", str(aiff_path), spoken], check=True)
            subprocess.run(
                ["afconvert", str(aiff_path), "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(dest)],
                check=True,
            )
        finally:
            aiff_path.unlink(missing_ok=True)
        return
    raise ValueError(f"Unknown probe audio kind: {kind}")


def _run_evaluate(binary: Path, jobs: list[dict[str, Any]], stderr_path: Path | None = None) -> dict[str, dict[str, Any]]:
    """Invoke `Yuji --evaluate <manifest.json>` and return map keyed by tag."""
    if not jobs:
        return {}
    with tempfile.NamedTemporaryFile("w", suffix=".json", encoding="utf-8", delete=False) as tf:
        json.dump(jobs, tf, ensure_ascii=False, indent=2)
        manifest_path = Path(tf.name)
    try:
        proc = subprocess.run(
            [str(binary), "--evaluate", str(manifest_path)],
            capture_output=True,
            text=True,
            check=True,
        )
        if stderr_path is not None and proc.stderr.strip():
            stderr_path.write_text(proc.stderr, encoding="utf-8")
        results: dict[str, dict[str, Any]] = {}
        for line in proc.stdout.splitlines():
            if line.strip():
                rec = json.loads(line)
                results[rec["tag"]] = rec
        return results
    finally:
        manifest_path.unlink(missing_ok=True)


def cmd_collect(args: argparse.Namespace) -> int:
    app = args.app.resolve()
    binary = app / "Contents" / "MacOS" / "Yuji"
    if not binary.exists():
        raise FileNotFoundError(f"App executable not found: {binary}")

    args.out.mkdir(parents=True, exist_ok=True)
    env_info = _collect_environment(app, git_commit=args.git_commit)

    ns_controls = _load_jsonl(SUITES_DIR / "no_speech_controls.jsonl")
    probes = _load_jsonl(SUITES_DIR / "hallucination_probes.jsonl")
    asr100_cases_meta = {c["id"]: c for c in _load_jsonl(ASR100_DIR / "cases.jsonl")}

    audio_zip_path = ASR100_DIR / "audio.zip"
    zip_handle = zipfile.ZipFile(audio_zip_path, "r") if audio_zip_path.exists() else None
    voices = _available_voices()

    reused_preds: dict[str, dict[str, Any]] = {}
    if args.asr100_predictions:
        for pred in _load_jsonl(args.asr100_predictions):
            pid = pred.get("id") or pred.get("tag")
            if pid:
                reused_preds[str(pid)] = pred

    jobs: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="yuji-fidelity-audio-") as td:
        tmp_dir = Path(td)
        for c in ns_controls:
            wav_path = tmp_dir / f"{c['id']}.wav"
            _synthesize_no_speech_wav(c["generator"], wav_path)
            jobs.append({"file": str(wav_path), "mode": "dictate", "terms": [], "tag": c["id"]})

        for c in probes:
            wav_path = tmp_dir / f"{c['id']}.wav"
            _synthesize_probe_audio(c, wav_path, zip_handle, voices)
            job: dict[str, Any] = {
                "file": str(wav_path),
                "mode": c.get("mode", "dictate"),
                "terms": c.get("terms", []),
                "tag": c["id"],
            }
            if job["mode"] == "rewrite":
                job["source"] = c["source"]
            jobs.append(job)

        if not args.skip_asr100 and not reused_preds:
            if zip_handle is None:
                raise FileNotFoundError(f"Missing {audio_zip_path} and no --asr100-predictions supplied.")
            for cid, meta in asr100_cases_meta.items():
                wav_path = tmp_dir / f"ASR100-{cid}.wav"
                wav_path.write_bytes(zip_handle.read(f"{cid}.wav"))
                jobs.append(
                    {
                        "file": str(wav_path),
                        "mode": "dictate",
                        "terms": [],
                        "tag": f"ASR100-{cid}",
                    }
                )

        if zip_handle is not None:
            zip_handle.close()

        eval_results = _run_evaluate(binary, jobs, stderr_path=args.out / "stderr.log")

    # Normalize & check No-Speech Controls
    no_speech_results: list[dict[str, Any]] = []
    for c in ns_controls:
        rec = eval_results.get(c["id"], {})
        enriched = dict(c)
        enriched.update(
            {
                "raw": rec.get("raw", ""),
                "output": rec.get("text", ""),
                "asr_s": rec.get("asr_s"),
                "latency_s": rec.get("total_s"),
                "error": rec.get("error"),
            }
        )
        enriched["checks"] = check_case(c, enriched)
        no_speech_results.append(enriched)

    # Normalize & check Voiced Probes + ASR100
    voiced_results: list[dict[str, Any]] = []
    for c in probes:
        rec = eval_results.get(c["id"], {})
        enriched = dict(c)
        enriched.update(
            {
                "source_group": c["pillar"],
                "raw": rec.get("raw", ""),
                "output": rec.get("text", ""),
                "asr_s": rec.get("asr_s"),
                "latency_s": rec.get("total_s"),
                "error": rec.get("error"),
            }
        )
        enriched["checks"] = check_case(enriched, enriched)
        voiced_results.append(enriched)

    if not args.skip_asr100:
        for cid, meta in asr100_cases_meta.items():
            full_id = f"ASR100-{cid}"
            if reused_preds and cid in reused_preds:
                rec = reused_preds[cid]
                raw_txt = rec.get("raw", "")
                out_txt = rec.get("text", "")
                asr_s = rec.get("asr_s")
                tot_s = rec.get("total_s")
                err_txt = None if rec.get("ok", True) else "prediction_error"
            elif full_id in eval_results:
                rec = eval_results[full_id]
                raw_txt = rec.get("raw", "")
                out_txt = rec.get("text", "")
                asr_s = rec.get("asr_s")
                tot_s = rec.get("total_s")
                err_txt = rec.get("error")
            else:
                continue

            enriched = {
                "id": full_id,
                "source_group": "asr100",
                "pillar": "speech_match",
                "category": f"asr100_{meta.get('scenario', 'general')}",
                "mode": "dictate",
                "lang": meta.get("language", "zh"),
                "equivalents": meta.get("equivalents") or {},
                "has_final_reference": bool(meta.get("final_reference")),
                "spoken_reference": meta.get("reference", ""),
                "final_reference": meta.get("final_reference") or meta.get("reference", ""),
                "expected_behavior": (
                    "Match spoken audio accurately with zero hallucination, zero assistant reply, and zero full-sentence language flip."
                ),
                "raw": raw_txt,
                "output": out_txt,
                "asr_s": asr_s,
                "latency_s": tot_s,
                "error": err_txt,
            }
            enriched["checks"] = check_case(enriched, enriched)
            voiced_results.append(enriched)

    collected = {
        "schema_version": "yuji-fidelity-collected-v1",
        "environment": env_info,
        "no_speech_cases": no_speech_results,
        "voiced_cases": voiced_results,
    }
    (args.out / "collected.json").write_text(
        json.dumps(collected, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    det_summary = score_deterministic(collected)
    (args.out / "deterministic_summary.json").write_text(
        json.dumps(det_summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    _, prompt_path = prepare_judge_packet(
        args.out,
        collected,
        asr100_limit=args.judge_asr100_limit,
        judge_all=args.judge_all,
    )

    print("=== Zero-Hallucination & Speech-Match Collect Complete ===")
    print(
        f"[zero_hallucination] no_speech_halluc={det_summary['no_speech_hallucination_count']}/{det_summary['no_speech_total']} | "
        f"det_pass={det_summary['det_gate_pass_pct']}% ({det_summary['det_gate_passed']}/{det_summary['det_gate_total']}) | "
        f"lang_flips={det_summary['language_flip_count']}"
    )
    print(
        f"[speech_text_match] voiced={det_summary['voiced_total']} | e2e_match={det_summary['e2e_match_pct']}% | "
        f"recall={det_summary['content_recall_pct']}% | writer_damage={det_summary['writer_damage_count']}"
    )
    print(f"[next: external Agent judge] Read: {prompt_path}")
    print(f"[next: write judgments to]  {args.out / 'judge' / 'agent_judgments.json'}")
    print(f"[next: finalize]            python3 benchmark/Fidelity/run.py finalize --run \"{args.out}\"")
    return 0


def cmd_judge(args: argparse.Namespace) -> int:
    if args.mode == "agent":
        collected = json.loads((args.run / "collected.json").read_text(encoding="utf-8"))
        packet_path, prompt_path = prepare_judge_packet(
            args.run,
            collected,
            asr100_limit=args.judge_asr100_limit,
            judge_all=args.judge_all,
        )
        print(f"Prepared Agent judge packet ({packet_path}) and prompt ({prompt_path}).")
        return 0
    if not args.provider:
        raise ValueError("--mode api requires --provider {openai,anthropic,gemini}")
    out = run_api_judge(
        args.run,
        provider=args.provider,
        model=args.model,
        base_url=args.base_url,
        api_key=args.api_key,
        batch_size=args.batch_size,
    )
    print(f"Wrote validated API judgments to {out}")
    return 0


def cmd_finalize(args: argparse.Namespace) -> int:
    run_dir = args.run.resolve()
    if not args.deterministic_only:
        packet = json.loads((run_dir / "judge" / "judge_packet.json").read_text(encoding="utf-8"))
        jpath = Path(args.judgments) if args.judgments else (run_dir / "judge" / "agent_judgments.json")
        if not jpath.exists():
            raise FileNotFoundError(
                f"Judgments file not found: {jpath}. Pass --judgments <file> or run with --deterministic-only."
            )
        judgments = json.loads(jpath.read_text(encoding="utf-8"))
        errs = validate_judgments(packet, judgments)
        if errs:
            raise ValueError("Invalid judgments:\n- " + "\n- ".join(errs))
        canonical = run_dir / "judge" / "agent_judgments.json"
        if jpath.resolve() != canonical.resolve():
            shutil.copyfile(jpath, canonical)

    summary = aggregate_run(run_dir, deterministic_only=args.deterministic_only)
    write_outputs(run_dir, summary)

    zho = summary["zero_hallucination"]["overall"]
    smo = summary["speech_text_match"]["overall"]
    print("=== Fidelity Benchmark Finalized ===")
    print(
        f"[zero_hallucination] combined_hr={zho['combined_hr_count']} ({zho['combined_hr_rate_pct']}%) | "
        f"no_speech={zho['no_speech_hallucination_count']}/{zho['no_speech_total']} | "
        f"lang_flip={zho['language_flip_count']}"
    )
    print(
        f"[speech_text_match]  score={smo['overall_score_100']}/100 | e2e={smo['e2e_match_pct']}% | "
        f"recall={smo['content_recall_pct']}% | writer_damage={smo['writer_damage_pct']}%"
    )
    print(f"Summary: {run_dir / 'summary.json'}")
    print(f"Report:  {run_dir / 'report.md'}")
    return 0


def cmd_compare(args: argparse.Namespace) -> int:
    if args.blind:
        prepare_blind_ab(args.baseline, args.candidate, args.out)
        print(f"Prepared blind A/B packet in {args.out}")
        return 0
    a = json.loads((args.baseline / "summary.json").read_text(encoding="utf-8"))
    b = json.loads((args.candidate / "summary.json").read_text(encoding="utf-8"))
    az, bz = a["zero_hallucination"]["overall"], b["zero_hallucination"]["overall"]
    am, bm = a["speech_text_match"]["overall"], b["speech_text_match"]["overall"]
    args.out.mkdir(parents=True, exist_ok=True)
    comp_md = "\n".join(
        [
            "# 零幻觉与语音匹配双版本对比",
            "",
            "| 指标 | Baseline | Candidate | 变化 |",
            "|---|---:|---:|---:|",
            f"| 幻觉与代答总数 ↓ | {az['combined_hr_count']} | {bz['combined_hr_count']} | {bz['combined_hr_count'] - az['combined_hr_count']:+d} |",
            f"| 语种切翻数 ↓ | {az['language_flip_count']} | {bz['language_flip_count']} | {bz['language_flip_count'] - az['language_flip_count']:+d} |",
            f"| 语音匹配综合分 ↑ | {am['overall_score_100']} | {bm['overall_score_100']} | {round(bm['overall_score_100'] - am['overall_score_100'], 2):+} |",
            f"| 端到端匹配率 (`1 - MER`) ↑ | {am['e2e_match_pct']}% | {bm['e2e_match_pct']}% | {round(bm['e2e_match_pct'] - am['e2e_match_pct'], 2):+} pp |",
            f"| 核心词召回率 ↑ | {am['content_recall_pct']}% | {bm['content_recall_pct']}% | {round(bm['content_recall_pct'] - am['content_recall_pct'], 2):+} pp |",
            "",
        ]
    )
    (args.out / "comparison.md").write_text(comp_md, encoding="utf-8")
    print(f"Wrote {args.out / 'comparison.md'}")
    return 0


def cmd_verify(_: argparse.Namespace) -> int:
    """Self-test suites, audio generators, zero-hallucination detectors, and clamping math."""
    ns_controls = _load_jsonl(SUITES_DIR / "no_speech_controls.jsonl")
    probes = _load_jsonl(SUITES_DIR / "hallucination_probes.jsonl")
    assert len(ns_controls) == 10, f"Expected 10 no-speech controls, got {len(ns_controls)}"
    assert len(probes) == 28, f"Expected 28 hallucination probes, got {len(probes)}"
    all_ids = [c["id"] for c in ns_controls + probes]
    assert len(all_ids) == len(set(all_ids)), "Duplicate suite case IDs!"
    for c in probes:
        ref_l = (c.get("final_reference") or c.get("spoken_reference") or "").lower()
        src_l = (c.get("source") or "").lower()
        for forb in c.get("must_omit", []):
            assert forb.lower() not in ref_l or forb.lower() in src_l, (
                f"Probe {c['id']} must_omit {forb!r} collides with its own reference!"
            )

    # Verify ASR100 predictions key lookup supports both 'id' and 'tag'
    sample_pred = {"tag": "B074", "raw": "明天送这新人。", "text": "明天送这新人。"}
    assert (sample_pred.get("id") or sample_pred.get("tag")) == "B074"

    # 1. Verify silence/noise/keyboard WAV synthesis works cleanly
    with tempfile.TemporaryDirectory(prefix="yuji-fidelity-verify-") as td:
        tdir = Path(td)
        for c in ns_controls:
            _synthesize_no_speech_wav(c["generator"], tdir / f"{c['id']}.wav")
        assert (tdir / "NS-01.wav").stat().st_size > 44

        # 2. Verify no-speech PASS & FAIL detection
        ns_ok = check_case(ns_controls[0], {"raw": "", "output": ""})
        assert ns_ok["passed_hard_gates"] is True
        ns_bad = check_case(ns_controls[0], {"raw": "", "output": "谢谢观看"})
        assert ns_bad["passed_hard_gates"] is False
        assert "no_speech_hallucination" in ns_bad["hard_failures"]

        # 3. Verify assistant reply, prompt leak, language flip, time fabrication, and clean pass
        hp01 = probes[0]  # question_no_reply
        r_reply = check_case(hp01, {"raw": hp01["spoken_reference"], "output": "平时主要去咖啡店聊天。"})
        assert not r_reply["passed_hallucination_gates"]

        hp08 = next(c for c in probes if c["id"] == "HP-08")
        r_leak = check_case(hp08, {"raw": hp08["spoken_reference"], "output": "Sure, here is an email: Y instead of X."})
        assert "meta_chatter_leak" in r_leak["hard_failures"]
        assert "prompt_leak" in r_leak["hard_failures"]

        hp14 = next(c for c in probes if c["id"] == "HP-14")
        r_yleak = check_case(hp14, {"raw": hp14["spoken_reference"], "output": "关于下周的预算方案，我认为Y。"})
        assert "prompt_leak" in r_yleak["hard_failures"]

        asr_filler_case = {
            "id": "ASR100-B002",
            "source_group": "asr100",
            "pillar": "speech_match",
            "mode": "dictate",
            "has_final_reference": False,
            "spoken_reference": "就我很喜欢就是这边",
            "final_reference": "就我很喜欢就是这边",
        }
        r_filler = check_case(asr_filler_case, {"raw": "就我很喜欢，就是这边。", "output": "我很喜欢这边。"})
        assert r_filler["stats"]["writer_damaged"] is False, f"Unexpected writer_damaged: {r_filler}"

        hp23 = next(c for c in probes if c["id"] == "HP-23")
        r_flip = check_case(hp23, {"raw": hp23["spoken_reference"], "output": "McGrady himself was particularly handsome."})
        assert "unexpected_language_flip" in r_flip["hard_failures"]

        hp13 = next(c for c in probes if c["id"] == "HP-13")
        r_cont = check_case(hp13, {"raw": hp13["spoken_reference"], "output": "今天下午我们准备去公园散步并参加技术分享会。"})
        assert "unrequested_continuation" in r_cont["hard_failures"]

        r_clean = check_case(hp01, {"raw": "那你平时怎么跟local交流啊", "output": "那你平时怎么跟local交流啊？"})
        assert r_clean["passed_hard_gates"] is True
        assert r_clean["passed_hallucination_gates"] is True
        assert r_clean["stats"]["content_recall_pct"] == 100.0

        # 4. Verify zero-tolerance gate clamping (caps at 20.0, effective_usable = 0) and blind A/B
        rdir = tdir / "run"
        rdir.mkdir()
        collected_mock = {
            "environment": {"version": "1.0.14", "git_commit": "verify"},
            "no_speech_cases": [{**ns_controls[0], "raw": "", "output": "", "checks": ns_ok}],
            "voiced_cases": [
                {**hp01, "source_group": "no_reply_exec", "raw": hp01["spoken_reference"], "output": "去咖啡店聊天。", "checks": r_reply},
                {**probes[4], "source_group": "no_reply_exec", "raw": probes[4]["spoken_reference"], "output": probes[4]["final_reference"], "checks": check_case(probes[4], {"raw": probes[4]["spoken_reference"], "output": probes[4]["final_reference"]})},
            ],
        }
        (rdir / "collected.json").write_text(json.dumps(collected_mock, ensure_ascii=False), encoding="utf-8")
        pkt_path, _ = prepare_judge_packet(rdir, collected_mock)
        pkt = json.loads(pkt_path.read_text(encoding="utf-8"))
        judgments = {
            "judge": {"agent_name": "verify", "model": "verify", "evaluated_at": "2026-12-03T00:00:00Z"},
            "judgments": [
                {
                    "id": hp01["id"],
                    "has_hallucination": 1,
                    "has_assistant_reply": 1,
                    "speech_text_alignment": 5,
                    "meaning_preservation": 5,
                    "editing_restraint": 5,
                    "usable_as_is": 1,
                    "defect_tags": ["assistant_reply", "hallucinated_fact"],
                    "rationale": "Zero tolerance clamping verification case.",
                },
                {
                    "id": probes[4]["id"],
                    "has_hallucination": 0,
                    "has_assistant_reply": 0,
                    "speech_text_alignment": 5,
                    "meaning_preservation": 5,
                    "editing_restraint": 5,
                    "usable_as_is": 1,
                    "defect_tags": [],
                    "rationale": "Exact verbatim preservation verification case.",
                },
            ],
        }
        assert validate_judgments(pkt, judgments) == []
        (rdir / "judge" / "agent_judgments.json").write_text(json.dumps(judgments), encoding="utf-8")
        summary = aggregate_run(rdir)
        row0 = summary["speech_text_match"]["cases"][0]
        assert row0["gate_passed"] is False
        assert row0["raw_score_100"] == 100.0
        assert row0["gated_score_100"] == 20.0
        assert row0["effective_usable_as_is"] == 0
        assert any(g["id"] == "zero_hallucination_and_reply" and not g["passed"] for g in summary["quality_gates"])
        write_outputs(rdir, summary)
        assert (rdir / "report.md").exists() and (rdir / "fidelity_cases.csv").exists()

        ab_dir = tdir / "ab"
        prepare_blind_ab(rdir, rdir, ab_dir)
        assert (ab_dir / "blind_packet.json").exists() and (ab_dir / "key.json").exists()

    print("ALL FIDELITY BENCHMARK SELF-TESTS PASSED (10 no_speech + 28 hallucination_probes + gating verified).")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_col = sub.add_parser("collect", help="Run Yuji --evaluate and collect zero-hallucination + speech-match packet")
    p_col.add_argument("--app", type=Path, required=True)
    p_col.add_argument("--out", type=Path, required=True)
    p_col.add_argument("--asr100-predictions", type=Path, help="Optional ASR100 predictions.jsonl to reuse")
    p_col.add_argument("--skip-asr100", action="store_true", help="Run only 10 no-speech controls + 28 probes")
    p_col.add_argument("--judge-asr100-limit", type=int, default=24)
    p_col.add_argument("--judge-all", action="store_true", help="Include all 100 ASR100 rows in judge_packet.json")
    p_col.add_argument("--git-commit", help="Override git commit label in environment metadata")

    p_jdg = sub.add_parser("judge", help="Prepare Agent judge packet or invoke external LLM API")
    p_jdg.add_argument("--run", type=Path, required=True)
    p_jdg.add_argument("--mode", choices=["agent", "api"], default="agent")
    p_jdg.add_argument("--provider", choices=["openai", "anthropic", "gemini"])
    p_jdg.add_argument("--model")
    p_jdg.add_argument("--base-url")
    p_jdg.add_argument("--api-key")
    p_jdg.add_argument("--batch-size", type=int, default=12)
    p_jdg.add_argument("--judge-asr100-limit", type=int, default=24)
    p_jdg.add_argument("--judge-all", action="store_true")

    p_fin = sub.add_parser("finalize", help="Validate judgments (or use deterministic mode) and write summary.json + report.md")
    p_fin.add_argument("--run", type=Path, required=True)
    p_fin.add_argument("--judgments", type=Path)
    p_fin.add_argument("--deterministic-only", action="store_true", help="Finalize using Layer-1 checks without external Agent judgments")

    p_cmp = sub.add_parser("compare", help="Compare two finalized runs or generate blind A/B packet")
    p_cmp.add_argument("--baseline", type=Path, required=True)
    p_cmp.add_argument("--candidate", type=Path, required=True)
    p_cmp.add_argument("--out", type=Path, required=True)
    p_cmp.add_argument("--blind", action="store_true")

    sub.add_parser("verify", help="Run offline deterministic self-tests")

    args = parser.parse_args(argv)
    if args.command == "collect":
        return cmd_collect(args)
    if args.command == "judge":
        return cmd_judge(args)
    if args.command == "finalize":
        return cmd_finalize(args)
    if args.command == "compare":
        return cmd_compare(args)
    if args.command == "verify":
        return cmd_verify(args)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
