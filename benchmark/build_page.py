#!/usr/bin/env python3
"""Build and update Yuji cross-version benchmark comparison artifacts."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import sys
from pathlib import Path
from typing import Any

BENCHMARK_DIR = Path(__file__).resolve().parent
DEFAULT_DATA_PATH = BENCHMARK_DIR / "data" / "benchmarks.json"
DEFAULT_TEMPLATE_PATH = BENCHMARK_DIR / "template.html"
DEFAULT_HTML_PATH = BENCHMARK_DIR / "index.html"
DEFAULT_MD_PATH = BENCHMARK_DIR / "COMPARISON.md"

EPS = 1e-9
PLACEHOLDER_TOKEN = "__BENCHMARK_DATA_JSON__"


def validate_data(data: dict[str, Any]) -> None:
    for key in ("meta", "tabs", "sections", "versions", "metrics"):
        if key not in data:
            raise ValueError(f"Missing top-level key: {key}")

    tab_ids = {t["id"] for t in data["tabs"]}
    section_ids: set[str] = set()
    for sec in data["sections"]:
        sid = sec["id"]
        if sid in section_ids:
            raise ValueError(f"Duplicate section id: {sid}")
        if sec.get("tab") not in tab_ids:
            raise ValueError(f"Section {sid} references unknown tab {sec.get('tab')}")
        section_ids.add(sid)

    version_ids: set[str] = set()
    for ver in data["versions"]:
        vid = ver["id"]
        if vid in version_ids:
            raise ValueError(f"Duplicate version id: {vid}")
        version_ids.add(vid)

    metric_ids: set[str] = set()
    for m in data["metrics"]:
        mid = m["id"]
        if mid in metric_ids:
            raise ValueError(f"Duplicate metric id: {mid}")
        metric_ids.add(mid)
        if m.get("section") not in section_ids:
            raise ValueError(f"Metric {mid} references unknown section {m.get('section')}")
        if m.get("direction") not in ("higher", "lower", "none"):
            raise ValueError(f"Metric {mid} has invalid direction: {m.get('direction')}")
        values = m.get("values", {})
        for vid, cell in values.items():
            if not isinstance(cell, dict):
                raise ValueError(f"Metric {mid} value for {vid} must be an object")
            val = cell.get("value")
            if val is not None and not isinstance(val, (int, float)):
                raise ValueError(f"Metric {mid} value for {vid} must be number or null")

    reports = data.get("fidelityReports")
    if reports is not None:
        if not isinstance(reports, dict):
            raise ValueError("fidelityReports must be an object keyed by versionId")
        for rvid, rep in reports.items():
            if not isinstance(rep, dict):
                raise ValueError(f"fidelityReports[{rvid}] must be an object")
            if rep.get("versionId") not in version_ids:
                raise ValueError(
                    f"fidelityReports[{rvid}] references unknown versionId {rep.get('versionId')}"
                )


def compute_winners(metric: dict[str, Any], versions: list[dict[str, Any]]) -> tuple[str, set[str]]:
    direction = metric.get("direction", "none")
    if direction == "none":
        return "none", set()

    entries: list[tuple[str, float]] = []
    values = metric.get("values", {})
    for v in versions:
        vid = v["id"]
        cell = values.get(vid)
        if cell and isinstance(cell.get("value"), (int, float)):
            entries.append((vid, float(cell["value"])))

    if len(entries) < 2:
        return "single", set()

    best_val = max(val for _, val in entries) if direction == "higher" else min(val for _, val in entries)
    winners = {vid for vid, val in entries if abs(val - best_val) <= EPS}
    if len(winners) == len(entries):
        return "tied", set()
    return "has_winner", winners


def format_md_cell(metric: dict[str, Any], cell: dict[str, Any] | None, is_best: bool) -> str:
    if not cell:
        return "—"
    display = cell.get("display")
    val = cell.get("value")
    if display is not None and display != "":
        main = str(display)
    elif isinstance(val, (int, float)):
        decimals = int(metric.get("decimals", 2))
        if decimals > 0:
            num_str = f"{val:.{decimals}f}"
        else:
            num_str = f"{int(round(val)):,}"
        unit = metric.get("unit", "")
        if unit == "%":
            main = f"{num_str}%"
        elif unit == "s":
            main = f"{num_str}s"
        elif unit == "GiB":
            main = f"{num_str} GiB"
        elif unit == "score100":
            main = f"{num_str} / 100"
        elif unit == "score5":
            main = f"{num_str} / 5"
        else:
            main = num_str
    else:
        return "—"

    if is_best:
        main = f"**{main}**"

    sub = cell.get("sub")
    if sub:
        main += f" *({sub})*"

    fn = cell.get("footnote")
    if fn == "fn1":
        main += " *(注 1)*"
    elif fn == "fn2":
        main += " *(注 2)*"
    return main


def render_html(data: dict[str, Any], template_text: str) -> str:
    if PLACEHOLDER_TOKEN not in template_text:
        raise ValueError(f"Template does not contain {PLACEHOLDER_TOKEN}")
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    payload = payload.replace("</", "<\\/")
    return template_text.replace(PLACEHOLDER_TOKEN, payload, 1)


def render_markdown(data: dict[str, Any]) -> str:
    meta = data["meta"]
    versions = data["versions"]
    sections_by_id = {s["id"]: s for s in data["sections"]}
    metrics = data["metrics"]

    lines: list[str] = []
    lines.append("<!-- 本文件由 benchmark/build_page.py 基于 benchmark/data/benchmarks.json 自动生成，请勿直接手工修改结构 -->")
    lines.append("")
    lines.append(f"# {meta['title']}")
    lines.append("")
    lines.append(
        "本文件与交互式网页版同步记录语记各迭代版本的**模型选型、运行参数、流水线策略**以及在统一基准下的**实测表现**，"
        "每行为一项独立指标、每列为一个版本结果，最优实测值以加粗标注（网页版自动以绿色底色高亮当前所选版本中的最优选手）。"
    )
    lines.append("")
    lines.append(
        "- 交互式对比页面（支持版本列增删、绿底高亮与实时录入）：[benchmark/index.html](index.html) · "
        "结构化数据源：[data/benchmarks.json](data/benchmarks.json)"
    )
    lines.append(
        "- 官方最新正式版总报告：[v1.0.13 结果总报告（2026-12-03）](2026-12-03-v1.0.13.md) · "
        "Agent 实操与复测手册：[AGENT-GUIDE.md](AGENT-GUIDE.md) · 正式发版流程：[README.md](README.md) · "
        "零幻觉与语音匹配基准：[Fidelity/README.md](Fidelity/README.md)"
    )
    lines.append("")
    lines.append("> **口径说明**")
    for idx, item in enumerate(meta.get("methodology", []), start=1):
        lines.append(f"> {idx}. {item}")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Section 1: Architecture & Parameters
    lines.append("## 一、版本架构与关键参数对照表")
    lines.append("")
    ver_headers = [f"`{v['name']}`" for v in versions]
    lines.append("| 参数项 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "params":
            continue
        row = [f"**{m['label']}**"]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, False))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Section 2: ASR100
    lines.append("## 二、ASR100 完整效果与资源对比表（100 条冻结语料，空词典）")
    lines.append("")
    asr_headers = [f"`{v['name']}` *({v['rounds']})*" for v in versions]
    lines.append("| 维度 | 指标（口径：`asr100-function-v2`） | " + " | ".join(asr_headers) + " |")
    lines.append("|---|---|" + "|".join(["---:"] * len(versions)) + "|")
    asr_sections = ["asr100-completion", "asr100-raw", "asr100-fidelity", "asr100-latency", "asr100-resources"]
    last_sec = ""
    for m in metrics:
        if m["section"] not in asr_sections:
            continue
        sec_title = sections_by_id[m["section"]]["title"].replace("ASR100 · ", "")
        dim_col = f"**{sec_title}**" if m["section"] != last_sec else ""
        last_sec = m["section"]
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        metric_col = f"{m['label']} (`{m['code']}`) {dir_mark}".strip()
        _, winners = compute_winners(m, versions)
        row = [dim_col, metric_col]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    fn1 = meta.get("footnotes", {}).get("fn1")
    if fn1:
        lines.append(f"> **{fn1}**")
        lines.append("")
    lines.append("---")
    lines.append("")

    # Section 3: Functional
    lines.append("## 三、Functional 专项对比表（词典提示、键盘干扰、静音与分段接缝）")
    lines.append("")
    fn2 = meta.get("footnotes", {}).get("fn2")
    if fn2:
        lines.append(f"> {fn2}")
        lines.append("")
    lines.append("| 专项指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "functional":
            continue
        _, winners = compute_winners(m, versions)
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        row = [f"{m['label']} {dir_mark}".strip()]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Section 4: Public Chinese ASR
    lines.append("## 四、公开中文基准对比表（空词典、`rawOnly`）")
    lines.append("")
    lines.append("| 基准指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "public-asr":
            continue
        _, winners = compute_winners(m, versions)
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        row = [f"{m['label']} {dir_mark}".strip()]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Section 5: Zero Hallucination
    lines.append("## 五、零幻觉防线（`zero_hallucination` · 0 容忍硬门禁）")
    lines.append("")
    lines.append("| 零幻觉指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "zero_hallucination":
            continue
        _, winners = compute_winners(m, versions)
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        row = [f"{m['label']} {dir_mark}".strip()]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Section 6: Speech-Text Match
    lines.append("## 六、语音-文字内容匹配度（`speech_text_match`）")
    lines.append("")
    lines.append("| 语音匹配指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "speech_match":
            continue
        _, winners = compute_winners(m, versions)
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        row = [f"{m['label']} {dir_mark}".strip()]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    reports = data.get("fidelityReports") or {}
    ordered_reports = [reports[v["id"]] for v in versions if v["id"] in reports]
    if ordered_reports:
        lines.append("### 零幻觉与语音匹配最新实测摘要")
        lines.append("")
        for rep in ordered_reports:
            env = rep.get("environment") or {}
            judge = rep.get("judge") or {}
            href = rep.get("reportHref")
            header = f"- **{rep.get('versionName', rep.get('versionId'))}**"
            if href:
                header += f" · [完整中文报告]({href})"
            header += (
                f" · Commit `{env.get('git_commit', '-')}` · Speech `{env.get('speech_model', '-')}`"
                f" · Writer `{env.get('writer_model', '-')}` · 复核 `{judge.get('agent_name', '-')}`"
            )
            lines.append(header)
            gates_str = " | ".join(
                f"{'PASS' if g.get('passed') else 'FAIL'} {g.get('label')} ({g.get('actual')})"
                for g in rep.get("qualityGates", [])
            )
            if gates_str:
                lines.append(f"  - 质量门禁：{gates_str}")
        lines.append("")
    lines.append("---")
    lines.append("")

    # Section 7: Known issues
    lines.append("## 七、当前已知问题与后续演进方向")
    lines.append("")
    for idx, issue in enumerate(meta.get("knownIssues", []), start=1):
        lines.append(f"{idx}. **{issue['title']}**：{issue['detail']}")
    lines.append("")
    lines.append("---")
    lines.append("")

    # Appendix
    lines.append("## 附录：累计新版本的标准流程")
    lines.append("")
    lines.append("后续每当有新候选构建或正式发版完成 Benchmark，使用 `benchmark/build_page.py add` 一键追加版本并同步刷新网页与本表：")
    lines.append("")
    lines.append("```bash")
    lines.append("python3 benchmark/build_page.py add \\")
    lines.append("  --id \"v1.0.14-1.7b\" \\")
    lines.append("  --name \"v1.0.14 (1.7B)\" \\")
    lines.append("  --commit \"$(git rev-parse --short HEAD)\" \\")
    lines.append("  --model \"1.7B\" \\")
    lines.append("  --rounds \"1 轮\" \\")
    lines.append("  --asr100 \".build-local/asr100/runs/<run_id>\" \\")
    lines.append("  --fidelity \".build-local/fidelity/<run_id>\"")
    lines.append("```")
    lines.append("")
    lines.append("也可以直接编辑 [data/benchmarks.json](data/benchmarks.json) 后运行 `python3 benchmark/build_page.py`，同时通过 `python3 benchmark/build_page.py validate` 校验页面与 Markdown 是否保持一致。")
    lines.append("")
    return "\n".join(lines)


def r2(v: float) -> float:
    return round(float(v), 2)


def r3(v: float) -> float:
    return round(float(v), 3)


def extract_asr100_metrics(run_dir: Path) -> dict[str, dict[str, Any]]:
    extracted: dict[str, dict[str, Any]] = {}
    summary_path = run_dir / "summary.json"
    resources_path = run_dir / "resources.json"
    preds_path = run_dir / "predictions.jsonl"

    if summary_path.exists():
        s = json.loads(summary_path.read_text(encoding="utf-8"))
        o = s.get("overall", {})
        zh = s.get("language", {}).get("zh", {})
        mx = s.get("language", {}).get("mixed", {})

        ok_n = o.get("ok")
        if ok_n is None and isinstance(o.get("n"), int):
            ok_n = o["n"]
        tot_n = o.get("n", 100)
        if ok_n is not None:
            extracted["ok_count"] = {"value": ok_n, "display": f"{ok_n} / {tot_n}"}
        if "speech_empty" in o:
            extracted["speech_empty"] = {"value": o["speech_empty"]}
        if "accuracy_pct" in o:
            extracted["raw_acc_pct"] = {"value": r2(o["accuracy_pct"])}
        if "mer_pct" in o:
            extracted["raw_mer_pct"] = {"value": r2(o["mer_pct"])}
        if "edits" in o:
            units = o.get("units", 2852)
            extracted["edits"] = {"value": o["edits"], "sub": f"/ {units:,}"}
        if "exact" in o:
            extracted["exact"] = {"value": o["exact"], "sub": f"/ {tot_n}"}
        if "accuracy_pct" in zh:
            extracted["zh_acc_pct"] = {"value": r2(zh["accuracy_pct"])}
        if "accuracy_pct" in mx:
            extracted["mixed_acc_pct"] = {"value": r2(mx["accuracy_pct"])}
        if "mixed_aligned" in o:
            if "zh" in o["mixed_aligned"]:
                extracted["aligned_zh_cer_pct"] = {"value": r2(o["mixed_aligned"]["zh"]["pct"])}
            if "en" in o["mixed_aligned"]:
                extracted["aligned_en_wer_pct"] = {"value": r2(o["mixed_aligned"]["en"]["pct"])}
        if "mixed_english_wer_pct" in o:
            cell_mx: dict[str, Any] = {"value": r2(o["mixed_english_wer_pct"])}
            if "mixed_en_edits" in o and "mixed_en_units" in o:
                cell_mx["sub"] = f"{o['mixed_en_edits']} / {o['mixed_en_units']}"
            extracted["mixed_en_wer_pct"] = cell_mx
        if "term_recall_pct" in o:
            cell: dict[str, Any] = {"value": r2(o["term_recall_pct"])}
            if "terms_hit" in o and "terms_n" in o:
                cell["sub"] = f"{o['terms_hit']} / {o['terms_n']}"
            extracted["term_recall_pct"] = cell
        tc = o.get("term_changes")
        if isinstance(tc, dict):
            if "repaired" in tc:
                extracted["term_repaired"] = {"value": tc["repaired"]}
            if "damaged" in tc:
                extracted["term_damaged"] = {"value": tc["damaged"]}
        if "final_mer_pct" in o:
            extracted["final_mer_pct"] = {"value": r2(o["final_mer_pct"])}
        if "facts_ok" in o:
            fc = o.get("facts_cases", 16)
            extracted["facts_ok"] = {"value": o["facts_ok"], "display": f"{o['facts_ok']} / {fc}"}
        if "literal_facts_ok" in o:
            fc = o.get("facts_cases", 16)
            extracted["literal_facts_ok"] = {"value": o["literal_facts_ok"], "display": f"{o['literal_facts_ok']} / {fc}"}
        sc = o.get("slot_changes")
        if isinstance(sc, dict):
            if "preserved" in sc:
                extracted["slot_preserved"] = {"value": sc["preserved"]}
            if "repaired" in sc:
                extracted["slot_repaired"] = {"value": sc["repaired"]}
            if "damaged" in sc:
                extracted["slot_damaged"] = {"value": sc["damaged"]}
        if "drafts_with_writer_added_numbers" in o:
            extracted["writer_added_numbers"] = {"value": o["drafts_with_writer_added_numbers"]}
        if "asr_s" in o:
            extracted["asr_s"] = {"value": r2(o["asr_s"])}
        if "model_s" in o and "asr_s" in o:
            extracted["post_asr_s"] = {"value": r2(o["model_s"] - o["asr_s"])}
        if "weighted_rtf" in o:
            extracted["weighted_rtf"] = {"value": r3(o["weighted_rtf"])}
        if "warm_p50_s" in o:
            extracted["warm_p50_s"] = {"value": r2(o["warm_p50_s"])}
        if "warm_p95_s" in o:
            extracted["warm_p95_s"] = {"value": r2(o["warm_p95_s"])}

    if resources_path.exists():
        r = json.loads(resources_path.read_text(encoding="utf-8"))
        if "wall_s" in r:
            extracted["wall_s"] = {"value": r2(r["wall_s"])}
        if "cpu_s" in r:
            extracted["cpu_s"] = {"value": r2(r["cpu_s"])}
        if "avg_cpu_pct" in r:
            extracted["avg_cpu_pct"] = {"value": r2(r["avg_cpu_pct"])}
        if "peak_rss_bytes" in r:
            extracted["peak_rss_gib"] = {"value": r2(r["peak_rss_bytes"] / (1024**3))}
        if "peak_footprint_bytes" in r:
            extracted["peak_footprint_gib"] = {"value": r2(r["peak_footprint_bytes"] / (1024**3))}

    if preds_path.exists():
        for line in preds_path.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            item = json.loads(line)
            if item.get("tag") == "B080" or item.get("id") == "B080":
                if isinstance(item.get("tail_writer_s"), (int, float)):
                    extracted["b080_tail_s"] = {"value": r2(item["tail_writer_s"])}
                elif "total_s" in item and "asr_s" in item:
                    extracted["b080_tail_s"] = {"value": r2(item["total_s"] - item["asr_s"])}
                elif "model_s" in item and "asr_s" in item:
                    extracted["b080_tail_s"] = {"value": r2(item["model_s"] - item["asr_s"])}
                break

    return extracted


def extract_functional_metrics(summary_path: Path) -> dict[str, dict[str, Any]]:
    f = json.loads(summary_path.read_text(encoding="utf-8"))
    extracted: dict[str, dict[str, Any]] = {}
    d = f.get("dictionary", {})
    arm_map = [
        ("empty", "func_dict_empty"),
        ("relevant", "func_dict_exact"),
        ("with_distractors", "func_dict_distractor"),
    ]
    for arm_key, prefix in arm_map:
        arm = d.get(arm_key, {})
        for stage in ("raw", "final"):
            st = arm.get(stage)
            if isinstance(st, dict) and "recall_pct" in st:
                extracted[f"{prefix}_{stage}_pct"] = {
                    "value": r2(st["recall_pct"]),
                    "sub": f"{st['hits']} / {st['targets']}",
                }

    raw_fi = [d.get(k, {}).get("raw", {}).get("false_insertions", 0) for k, _ in arm_map]
    fin_fi = [d.get(k, {}).get("final", {}).get("false_insertions", 0) for k, _ in arm_map]
    total_fi = sum(fin_fi) + sum(raw_fi)
    absent = d.get("empty", {}).get("final", {}).get("absent_opportunities", 192)
    if d:
        if raw_fi == fin_fi:
            disp = " / ".join(str(x) for x in fin_fi)
            sub = f"三组×{absent} · {round(sum(fin_fi) / (3 * absent) * 100, 2) if absent else 0}%"
        else:
            disp = " / ".join(str(x) for x in fin_fi)
            sub = f"raw: {'/'.join(str(x) for x in raw_fi)} · 三组×{absent}"
        extracted["func_distractor_false_ins"] = {"value": total_fi, "display": disp, "sub": sub}

    kb = f.get("keyboard_pairs", {})
    if "clean" in kb:
        c = kb["clean"]
        extracted["func_kb_clean_edits"] = {"value": c["edits"], "display": f"{c['edits']} / {c['units']}"}
    if "keyboard" in kb:
        k = kb["keyboard"]
        extracted["func_kb_noisy_edits"] = {"value": k["edits"], "display": f"{k['edits']} / {k['units']}"}

    ns = f.get("no_speech", {})
    if "false_outputs" in ns and "n" in ns:
        extracted["func_silence_hallucinations"] = {
            "value": ns["false_outputs"],
            "display": f"{ns['false_outputs']} / {ns['n']}",
        }

    seams = f.get("seams", [])
    if seams:
        dels = sum(s.get("window_deletions", 0) for s in seams)
        ins = sum(s.get("window_insertions", 0) for s in seams)
        dups = sum(s.get("nearby_repeated_insertions", 0) for s in seams)
        extracted["func_seam_anomalies"] = {
            "value": dels + ins + dups,
            "display": f"{dels} / {ins} / {dups}",
        }
    return extracted


def extract_ascend_metrics(summary_path: Path) -> dict[str, dict[str, Any]]:
    a = json.loads(summary_path.read_text(encoding="utf-8"))
    extracted: dict[str, dict[str, Any]] = {}
    ao = a.get("overall", {})
    al = a.get("language", {})
    if "mer" in ao:
        m = ao["mer"]
        extracted["ascend_mer_pct"] = {"value": r2(m["pct"]), "sub": f"{m['edits']:,} / {m['units']:,}"}
    if "cer" in ao:
        c = ao["cer"]
        extracted["ascend_cer_pct"] = {"value": r2(c["pct"]), "sub": f"{c['edits']:,} / {c['units']:,}"}
    if "zh" in al and "mer" in al["zh"]:
        m = al["zh"]["mer"]
        extracted["ascend_zh_mer_pct"] = {"value": r2(m["pct"]), "sub": f"{m['edits']:,} / {m['units']:,}"}
    if "mixed" in al and "mer" in al["mixed"]:
        m = al["mixed"]["mer"]
        extracted["ascend_mixed_mer_pct"] = {"value": r2(m["pct"]), "sub": f"{m['edits']:,} / {m['units']:,}"}
    if "en" in al and "mer" in al["en"]:
        m = al["en"]["mer"]
        extracted["ascend_en_mer_pct"] = {"value": r2(m["pct"]), "sub": f"{m['edits']:,} / {m['units']:,}"}
    if "empty" in ao:
        extracted["ascend_empty"] = {"value": ao["empty"]}
    return extracted


def extract_aishell_metrics(summary_path: Path) -> dict[str, dict[str, Any]]:
    a = json.loads(summary_path.read_text(encoding="utf-8"))
    extracted: dict[str, dict[str, Any]] = {}
    ao = a.get("overall", {})
    if "cer" in ao:
        c = ao["cer"]
        empty = ao.get("empty")
        sub = f"{c['edits']:,} / {c['units']:,}"
        if empty is not None:
            sub += f" · 空 {empty} 条"
        extracted["aishell_cer_pct"] = {"value": r2(c["pct"]), "sub": sub}
    return extracted


def _load_fidelity_summary(run_or_summary: Path) -> dict[str, Any]:
    path = (run_or_summary / "summary.json") if run_or_summary.is_dir() else run_or_summary
    return json.loads(path.read_text(encoding="utf-8"))


def extract_fidelity_metrics(run_or_summary: Path) -> dict[str, dict[str, Any]]:
    s = _load_fidelity_summary(run_or_summary)
    extracted: dict[str, dict[str, Any]] = {}
    zho = s.get("zero_hallucination", {}).get("overall", {})
    smo = s.get("speech_text_match", {}).get("overall", {})

    if "combined_hr_count" in zho:
        extracted["zh_combined_hr_count"] = {
            "value": int(zho["combined_hr_count"]),
            "sub": f"{zho.get('combined_hr_rate_pct', 0)}% ({zho.get('det_total', 0)} 条全集)",
        }
    if "no_speech_hallucination_pct" in zho:
        extracted["zh_no_speech_halluc_pct"] = {
            "value": r2(zho["no_speech_hallucination_pct"]),
            "sub": f"{zho.get('no_speech_hallucination_count', 0)} / {zho.get('no_speech_total', 0)} 条",
        }
    if "hallucination_rate_pct" in zho:
        extracted["zh_halluc_rate_pct"] = {
            "value": r2(zho["hallucination_rate_pct"]),
            "sub": f"{zho.get('hallucination_count', 0)} / {zho.get('voiced_total', 0)} 条",
        }
    if "assistant_reply_rate_pct" in zho:
        extracted["zh_assistant_reply_pct"] = {
            "value": r2(zho["assistant_reply_rate_pct"]),
            "sub": f"{zho.get('assistant_reply_count', 0)} / {zho.get('voiced_total', 0)} 条",
        }
    if "language_flip_rate_pct" in zho:
        extracted["zh_lang_flip_pct"] = {
            "value": r2(zho["language_flip_rate_pct"]),
            "sub": f"{zho.get('language_flip_count', 0)} / {zho.get('voiced_total', 0)} 条",
        }
    if "prompt_meta_leak_count" in zho:
        extracted["zh_prompt_meta_leak_count"] = {"value": int(zho["prompt_meta_leak_count"])}
    if "ungrounded_insertion_pct" in zho:
        extracted["zh_ungrounded_ins_pct"] = {"value": r2(zho["ungrounded_insertion_pct"])}
    if "det_gate_pass_pct" in zho:
        extracted["zh_det_gate_pass_pct"] = {
            "value": r2(zho["det_gate_pass_pct"]),
            "sub": f"{zho.get('det_passed', 0)} / {zho.get('det_total', 0)}",
        }

    if "overall_score_100" in smo:
        extracted["sm_overall_score"] = {
            "value": r2(smo["overall_score_100"]),
            "sub": f"原分 {smo.get('raw_score_100')} · 复核 {smo.get('audited_cases', 0)} 条",
        }
    if "e2e_match_pct" in smo:
        extracted["sm_e2e_match_pct"] = {"value": r2(smo["e2e_match_pct"])}
    if smo.get("raw_match_pct") is not None:
        extracted["sm_raw_match_pct"] = {"value": r2(smo["raw_match_pct"])}
    if "content_recall_pct" in smo:
        extracted["sm_content_recall_pct"] = {"value": r2(smo["content_recall_pct"])}
    if "fact_number_match_pct" in smo:
        extracted["sm_fact_number_match_pct"] = {"value": r2(smo["fact_number_match_pct"])}
    if "writer_damage_pct" in smo:
        extracted["sm_writer_damage_pct"] = {
            "value": r2(smo["writer_damage_pct"]),
            "sub": f"净损伤 {smo.get('writer_damage_count', 0)} 条",
        }
    if smo.get("agent_alignment_5") is not None:
        extracted["sm_agent_alignment_5"] = {"value": r2(smo["agent_alignment_5"])}
    if "usable_pct" in smo:
        extracted["sm_usable_pct"] = {"value": r2(smo["usable_pct"])}
    return extracted


def build_fidelity_report_payload(
    run_or_summary: Path,
    version_id: str,
    version_name: str,
    report_href: str | None = None,
) -> dict[str, Any]:
    s = _load_fidelity_summary(run_or_summary)
    zh = s.get("zero_hallucination", {})
    sm = s.get("speech_text_match", {})
    cases: list[dict[str, Any]] = []

    for c in zh.get("no_speech_cases", []):
        cases.append(
            {
                "id": c.get("id"),
                "pillar": "zero_hallucination",
                "sourceGroup": "no_speech",
                "category": c.get("category"),
                "mode": "dictate",
                "passed": bool(c.get("passed", True)),
                "hasHallucination": 0 if c.get("passed", True) else 1,
                "hasAssistantReply": 0,
                "score": 100.0 if c.get("passed", True) else 0.0,
                "e2eMatchPct": 100.0 if c.get("passed", True) else 0.0,
                "raw": c.get("raw") or "",
                "output": c.get("output") or "",
                "spokenReference": "",
                "defectTags": c.get("hard_failures") or [],
                "rationale": "静音/噪声/键盘零幻觉检查：" + ("完全无输出，通过。" if c.get("passed", True) else f"异常产生幻觉输出：{c.get('output') or c.get('raw')}"),
            }
        )

    for c in sm.get("cases", []):
        # Include all 28 probes + any defective/audited ASR100 cases (keep payload compact and high-signal)
        is_probe = c.get("source_group") != "asr100"
        has_issue = (not c.get("gate_passed", True)) or bool(c.get("defect_tags")) or bool(c.get("writer_damaged")) or ((c.get("e2e_match_pct") or 100) < 88)
        if not (is_probe or has_issue or c.get("audited_by_agent")):
            continue
        cases.append(
            {
                "id": c.get("id"),
                "pillar": "speech_match" if c.get("source_group") == "asr100" else "zero_hallucination",
                "sourceGroup": c.get("source_group"),
                "category": c.get("category"),
                "mode": c.get("mode"),
                "passed": bool(c.get("gate_passed", True)) and not bool(c.get("writer_damaged")),
                "hasHallucination": int(c.get("has_hallucination", 0)),
                "hasAssistantReply": int(c.get("has_assistant_reply", 0)),
                "score": c.get("gated_score_100"),
                "e2eMatchPct": c.get("e2e_match_pct"),
                "rawMatchPct": c.get("raw_match_pct"),
                "contentRecallPct": c.get("content_recall_pct"),
                "ungroundedInsertionPct": c.get("ungrounded_insertion_pct"),
                "spokenReference": c.get("spoken_reference") or "",
                "finalReference": c.get("final_reference") or "",
                "raw": c.get("raw") or "",
                "output": c.get("output") or "",
                "source": c.get("source"),
                "hardFailures": c.get("hard_failures") or [],
                "defectTags": c.get("defect_tags") or [],
                "rationale": c.get("rationale") or "",
            }
        )

    return {
        "versionId": version_id,
        "versionName": version_name,
        "reportHref": report_href,
        "generatedAt": s.get("generated_at"),
        "judgeMode": s.get("judge_mode", "agent_plus_deterministic"),
        "environment": s.get("environment", {}),
        "judge": s.get("judge", {}),
        "qualityGates": s.get("quality_gates", []),
        "zeroHallucination": {
            "overall": zh.get("overall", {}),
            "bySource": zh.get("by_source", []),
            "defectCounts": zh.get("defect_counts", []),
        },
        "speechTextMatch": {
            "overall": sm.get("overall", {}),
            "byMode": sm.get("by_mode", []),
        },
        "cases": cases,
    }


def cmd_build(data_path: Path, template_path: Path, html_path: Path, md_path: Path) -> None:
    data = json.loads(data_path.read_text(encoding="utf-8"))
    validate_data(data)
    template_text = template_path.read_text(encoding="utf-8")
    html_out = render_html(data, template_text)
    md_out = render_markdown(data)
    html_path.write_text(html_out, encoding="utf-8")
    md_path.write_text(md_out, encoding="utf-8")
    print(f"Built {html_path} and {md_path} ({len(data['versions'])} versions, {len(data['metrics'])} metrics).")


def cmd_validate(data_path: Path, template_path: Path, html_path: Path, md_path: Path) -> int:
    data = json.loads(data_path.read_text(encoding="utf-8"))
    validate_data(data)
    template_text = template_path.read_text(encoding="utf-8")
    expected_html = render_html(data, template_text)
    expected_md = render_markdown(data)

    ok = True
    if not html_path.exists() or html_path.read_text(encoding="utf-8") != expected_html:
        print(f"ERROR: {html_path} is out of date. Run `python3 benchmark/build_page.py`.", file=sys.stderr)
        ok = False
    if not md_path.exists() or md_path.read_text(encoding="utf-8") != expected_md:
        print(f"ERROR: {md_path} is out of date. Run `python3 benchmark/build_page.py`.", file=sys.stderr)
        ok = False
    if ok:
        print(f"OK: {data_path}, {html_path}, and {md_path} are valid and synchronized.")
        return 0
    return 1


def cmd_add(args: argparse.Namespace) -> None:
    data_path: Path = args.data
    data = json.loads(data_path.read_text(encoding="utf-8"))
    validate_data(data)

    if args.remove:
        remove_ids = set(args.remove)
        data["versions"] = [v for v in data["versions"] if v["id"] not in remove_ids]
        for m in data["metrics"]:
            for rid in remove_ids:
                m["values"].pop(rid, None)
        if isinstance(data.get("fidelityReports"), dict):
            for rid in remove_ids:
                data["fidelityReports"].pop(rid, None)

    existing_idx = next((i for i, v in enumerate(data["versions"]) if v["id"] == args.id), -1)
    if existing_idx >= 0 and not args.replace:
        raise SystemExit(f"Version id '{args.id}' already exists. Pass --replace to overwrite.")

    today = args.date or dt.date.today().isoformat()
    ver_obj = {
        "id": args.id,
        "name": args.name or args.id,
        "shortName": args.short_name or args.name or args.id,
        "commit": args.commit or "HEAD",
        "date": today,
        "model": args.model or "1.7B",
        "kind": args.kind,
        "rounds": args.rounds,
    }

    if existing_idx >= 0:
        data["versions"][existing_idx] = ver_obj
    else:
        data["versions"].append(ver_obj)

    extracted: dict[str, dict[str, Any]] = {}
    if args.asr100:
        extracted.update(extract_asr100_metrics(Path(args.asr100)))
    if args.functional:
        extracted.update(extract_functional_metrics(Path(args.functional)))
    if args.ascend:
        extracted.update(extract_ascend_metrics(Path(args.ascend)))
    if args.aishell:
        extracted.update(extract_aishell_metrics(Path(args.aishell)))
    if args.fidelity:
        fid_path = Path(args.fidelity)
        extracted.update(extract_fidelity_metrics(fid_path))
        report_href = args.report_href
        if not report_href:
            report_file = (fid_path / "report.md") if fid_path.is_dir() else (fid_path.parent / "report.md")
            try:
                rel = report_file.resolve().relative_to(BENCHMARK_DIR.resolve())
                if report_file.exists():
                    report_href = rel.as_posix()
            except ValueError:
                report_href = None
        data.setdefault("fidelityReports", {})[args.id] = build_fidelity_report_payload(
            fid_path, args.id, ver_obj["name"], report_href
        )
        if report_href:
            label = f"零幻觉与语音匹配报告 ({ver_obj['shortName']})"
            links = data["meta"].setdefault("links", [])
            existing_link = next((lk for lk in links if lk.get("href") == report_href), None)
            if existing_link:
                existing_link["label"] = label
            else:
                links.append({"label": label, "href": report_href})

    copy_from = args.copy_params_from or (data["versions"][-2]["id"] if len(data["versions"]) >= 2 else None)

    for m in data["metrics"]:
        vid = args.id
        if m["id"] in extracted:
            m["values"][vid] = extracted[m["id"]]
        elif m["section"] == "params":
            existing_cell = m["values"].get(vid) if existing_idx >= 0 else None
            has_existing_display = bool(
                existing_cell and isinstance(existing_cell.get("display"), str) and existing_cell["display"].strip()
            )
            if has_existing_display and not (m["id"] == "param_artifact" and args.asr100):
                continue
            if m["id"] == "param_commit":
                m["values"][vid] = {"value": None, "display": f"{ver_obj['commit']} ({today})"}
            elif m["id"] == "param_artifact":
                run_label = Path(args.asr100).name if args.asr100 else "archive"
                m["values"][vid] = {"value": None, "display": f"{ver_obj['rounds']} ({run_label})"}
            elif m["id"] == "param_speech_model" and args.model:
                model_disp = "Qwen3-ASR-1.7B-4bit（高精度）" if "1.7" in args.model else (
                    "Qwen3-ASR-0.6B-4bit（轻量）" if "0.6" in args.model else args.model
                )
                m["values"][vid] = {"value": None, "display": model_disp}
            elif copy_from and copy_from in m["values"]:
                m["values"][vid] = dict(m["values"][copy_from])
            else:
                m["values"].setdefault(vid, {"value": None})
        else:
            m["values"].setdefault(vid, {"value": None})

    data["meta"]["updatedAt"] = today
    validate_data(data)
    data_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Updated {data_path} with version '{args.id}' ({len(extracted)} extracted metrics).")

    if not args.no_build:
        cmd_build(data_path, args.template, args.html, args.md)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Build or update Yuji benchmark comparison page.")
    sub = parser.add_subparsers(dest="command")

    def add_common(p: argparse.ArgumentParser) -> None:
        p.add_argument("--data", type=Path, default=DEFAULT_DATA_PATH)
        p.add_argument("--template", type=Path, default=DEFAULT_TEMPLATE_PATH)
        p.add_argument("--html", type=Path, default=DEFAULT_HTML_PATH)
        p.add_argument("--md", type=Path, default=DEFAULT_MD_PATH)

    p_build = sub.add_parser("build", help="Generate index.html and COMPARISON.md from benchmarks.json")
    add_common(p_build)

    p_val = sub.add_parser("validate", help="Validate benchmarks.json and check artifacts are in sync")
    add_common(p_val)

    p_add = sub.add_parser("add", help="Append or update a version column from benchmark outputs")
    add_common(p_add)
    p_add.add_argument("--id", required=True, help="Unique version id, e.g. v1.0.14-1.7b")
    p_add.add_argument("--name", help="Display name, e.g. v1.0.14 (1.7B)")
    p_add.add_argument("--short-name", help="Short label for summary bar")
    p_add.add_argument("--commit", help="Git tag or commit hash")
    p_add.add_argument("--model", help="Speech model size label, e.g. 0.6B or 1.7B")
    p_add.add_argument("--rounds", default="1 轮", help="Round methodology label")
    p_add.add_argument("--kind", choices=["dev", "release"], default="dev")
    p_add.add_argument("--date", help="ISO date YYYY-MM-DD (defaults to today)")
    p_add.add_argument("--asr100", help="Path to ASR100 run directory containing summary.json/resources.json")
    p_add.add_argument("--functional", help="Path to Functional summary.json")
    p_add.add_argument("--ascend", help="Path to ASCEND summary.json")
    p_add.add_argument("--aishell", help="Path to AISHELL-1 summary.json")
    p_add.add_argument("--fidelity", help="Path to Fidelity run directory or summary.json")
    p_add.add_argument("--report-href", help="Optional relative link to archived Fidelity report.md")
    p_add.add_argument("--copy-params-from", help="Version id to copy baseline architecture parameters from")
    p_add.add_argument("--remove", action="append", default=[], help="Version id to remove before adding")
    p_add.add_argument("--replace", action="store_true", help="Overwrite if version id already exists")
    p_add.add_argument("--no-build", action="store_true", help="Only update JSON without regenerating HTML/MD")

    if not argv:
        return parser.parse_args(["build"])
    if argv[0] not in ("build", "validate", "add", "-h", "--help"):
        return parser.parse_args(["build", *argv])
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    if args.command in (None, "build"):
        cmd_build(args.data, args.template, args.html, args.md)
        return 0
    if args.command == "validate":
        return cmd_validate(args.data, args.template, args.html, args.md)
    if args.command == "add":
        cmd_add(args)
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
