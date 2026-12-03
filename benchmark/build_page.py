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

    reports = data.get("comprehensiveReports")
    if reports is not None:
        if not isinstance(reports, dict):
            raise ValueError("comprehensiveReports must be an object keyed by versionId")
        for rvid, rep in reports.items():
            if not isinstance(rep, dict):
                raise ValueError(f"comprehensiveReports[{rvid}] must be an object")
            if rep.get("versionId") not in version_ids:
                raise ValueError(
                    f"comprehensiveReports[{rvid}] references unknown versionId {rep.get('versionId')}"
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
        "综合动态基准：[Comprehensive/README.md](Comprehensive/README.md)"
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

    # Section 5: Edit Capture
    lines.append("## 五、用户修改捕捉与个性化学习（`edit_capture` · 确定性）")
    lines.append("")
    lines.append("| 修改捕捉指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "edit-capture":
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

    # Section 6: Dynamic Style Adaptation
    lines.append("## 六、动态风格改写贴合度（`style_alignment` · 外部 Agent 主观评分）")
    lines.append("")
    lines.append("| 风格改写指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "style-alignment":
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

    # Section 7: Generated Sentence Quality Audit
    lines.append("## 七、生成语句质量检测（`sentence_audit` · 规则门控 + 外部 Agent 评价）")
    lines.append("")
    lines.append("| 语句质量指标 | " + " | ".join(ver_headers) + " |")
    lines.append("|---|" + "|".join(["---:"] * len(versions)) + "|")
    for m in metrics:
        if m["section"] != "sentence-audit":
            continue
        _, winners = compute_winners(m, versions)
        dir_mark = "↑" if m["direction"] == "higher" else ("↓" if m["direction"] == "lower" else "")
        row = [f"{m['label']} {dir_mark}".strip()]
        for v in versions:
            cell = m["values"].get(v["id"])
            row.append(format_md_cell(m, cell, v["id"] in winners))
        lines.append("| " + " | ".join(row) + " |")
    lines.append("")
    reports = data.get("comprehensiveReports") or {}
    ordered_reports = [reports[v["id"]] for v in versions if v["id"] in reports]
    if ordered_reports:
        lines.append("### 综合基准最新实测详情与质量门禁摘要")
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
                f" / Writer `{env.get('writer_model', '-')}` · 外部裁判 `{judge.get('agent_name', '-')}` (`{judge.get('model', '-')}`)"
            )
            lines.append(header)
            gates = rep.get("qualityGates") or []
            if gates:
                gate_parts = [
                    f"`[{'PASS' if g.get('passed') else 'FAIL'}]` {g.get('label')} ({g.get('actual')} vs {g.get('threshold')})"
                    for g in gates
                ]
                lines.append("  - 质量门禁：" + " · ".join(gate_parts))
            st_tracks = rep.get("styleAlignment", {}).get("byTrack") or []
            if st_tracks:
                tr_parts = [
                    f"{t.get('label', t.get('track'))}: {t.get('overall_score_100')}/100 (可用率 {t.get('usable_pct')}%)"
                    for t in st_tracks
                ]
                lines.append("  - 风格分轨道：" + " · ".join(tr_parts))
            sa_modes = rep.get("sentenceAudit", {}).get("byMode") or []
            if sa_modes:
                md_parts = [
                    f"`{m.get('mode')}` ({m.get('n')} 条): 门控 {m.get('det_pass_pct')}% · 综合 {m.get('overall_score_100')}/100"
                    for m in sa_modes
                ]
                lines.append("  - 语句分模式：" + " · ".join(md_parts))
        lines.append("")
    lines.append("---")
    lines.append("")

    # Section 8: Known issues
    lines.append("## 八、当前已知问题与后续演进方向")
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
    lines.append("  --comprehensive \".build-local/comprehensive/<run_id>\"")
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


def extract_comprehensive_metrics(path: Path) -> dict[str, dict[str, Any]]:
    summary_path = path / "summary.json" if path.is_dir() else path
    s = json.loads(summary_path.read_text(encoding="utf-8"))
    extracted: dict[str, dict[str, Any]] = {}

    ec = s.get("edit_capture", {}).get("overall", {})
    if ec:
        if ec.get("term_recall_pct") is not None:
            extracted["ec_term_recall_pct"] = {
                "value": r2(ec["term_recall_pct"]),
                "sub": f"{ec.get('term_tp', 0)} / {ec.get('term_tp', 0) + ec.get('term_fn', 0)}",
            }
        if ec.get("term_precision_pct") is not None:
            extracted["ec_term_precision_pct"] = {"value": r2(ec["term_precision_pct"])}
        if ec.get("term_f1_pct") is not None:
            extracted["ec_term_f1_pct"] = {"value": r2(ec["term_f1_pct"])}
        if ec.get("style_capture_pct") is not None:
            extracted["ec_style_capture_pct"] = {
                "value": r2(ec["style_capture_pct"]),
                "sub": f"核心 {ec.get('style_core_capture_pct')}%",
            }
        if ec.get("contamination_rate_pct") is not None:
            extracted["ec_contamination_pct"] = {
                "value": r2(ec["contamination_rate_pct"]),
                "sub": f"{ec.get('contamination_cases', 0)} / {ec.get('negative_cases', 0)}",
            }
        if ec.get("isolation_accuracy_pct") is not None:
            extracted["ec_isolation_pct"] = {
                "value": r2(ec["isolation_accuracy_pct"]),
                "sub": f"{ec.get('isolation_passed', 0)} / {ec.get('isolation_cases', 0)}",
            }
        if ec.get("closed_loop_hit_pct") is not None:
            extracted["ec_closed_loop_pct"] = {
                "value": r2(ec["closed_loop_hit_pct"]),
                "sub": f"{ec.get('closed_loop_passed', 0)} / {ec.get('closed_loop_cases', 0)}",
            }

    st = s.get("style_alignment", {})
    sto = st.get("overall", {})
    if sto.get("n"):
        if sto.get("overall_score_100") is not None:
            extracted["style_overall_score"] = {"value": r2(sto["overall_score_100"]), "sub": f"{sto['n']} 条"}
        if sto.get("style_closeness") is not None:
            extracted["style_closeness_score"] = {"value": r2(sto["style_closeness"])}
        if sto.get("fact_fidelity") is not None:
            extracted["style_fact_fidelity_score"] = {"value": r2(sto["fact_fidelity"])}
        if sto.get("naturalness") is not None:
            extracted["style_naturalness_score"] = {"value": r2(sto["naturalness"])}
        if sto.get("instruction_or_history_uptake") is not None:
            extracted["style_uptake_score"] = {"value": r2(sto["instruction_or_history_uptake"])}
        if sto.get("usable_pct") is not None:
            extracted["style_usable_pct"] = {"value": r2(sto["usable_pct"])}
        bt = st.get("by_track", {})
        if bt.get("learned_dictation", {}).get("overall_score_100") is not None:
            extracted["style_learned_dictation_score"] = {"value": r2(bt["learned_dictation"]["overall_score_100"])}
        if bt.get("voice_rewrite", {}).get("overall_score_100") is not None:
            extracted["style_voice_rewrite_score"] = {"value": r2(bt["voice_rewrite"]["overall_score_100"])}
        if bt.get("voice_skill", {}).get("overall_score_100") is not None:
            extracted["style_voice_skill_score"] = {"value": r2(bt["voice_skill"]["overall_score_100"])}

    sa = s.get("sentence_audit", {})
    sao = sa.get("overall", {})
    if sao.get("n"):
        if sao.get("det_pass_pct") is not None:
            extracted["sent_det_pass_pct"] = {
                "value": r2(sao["det_pass_pct"]),
                "sub": f"{sao.get('det_passed', 0)} / {sao['n']}",
            }
        if sao.get("overall_score_100") is not None:
            extracted["sent_overall_score"] = {"value": r2(sao["overall_score_100"]), "sub": f"{sao['n']} 条"}
        if sao.get("fluency") is not None:
            extracted["sent_fluency_score"] = {"value": r2(sao["fluency"])}
        if sao.get("semantic_fidelity") is not None:
            extracted["sent_fidelity_score"] = {"value": r2(sao["semantic_fidelity"])}
        if sao.get("no_hallucination_or_reply") is not None:
            extracted["sent_non_hallucination_score"] = {"value": r2(sao["no_hallucination_or_reply"])}
        if sao.get("usable_pct") is not None:
            extracted["sent_usable_pct"] = {"value": r2(sao["usable_pct"])}
        if sao.get("hallucination_rate_pct") is not None:
            extracted["sent_hallucination_rate_pct"] = {"value": r2(sao["hallucination_rate_pct"])}
        if sao.get("assistant_reply_rate_pct") is not None:
            extracted["sent_assistant_reply_rate_pct"] = {"value": r2(sao["assistant_reply_rate_pct"])}

    return extracted


GATE_LABELS = {
    "edit_capture_core_pass_rate": "修改捕捉核心通过率",
    "edit_capture_zero_contamination": "负例零污染防护",
    "style_overall_score_100": "风格适配综合分",
    "sentence_det_pass_pct": "语句 Layer-1 门控通过率",
    "sentence_overall_score_100": "语句质量综合分",
}

CATEGORY_LABELS = {
    "en_spelling": "英文/专名拼写纠偏",
    "zh_homophone": "中文同音词纠偏",
    "multi_and_cross": "多词并发与跨语种",
    "style_capture": "风格偏好捕捉",
    "negative_anti_contamination": "负例反污染防护",
    "isolation_and_lifecycle": "上下文/应用隔离与生命周期",
    "closed_loop_writer": "端到端闭环 Writer 应用",
}

TRACK_LABELS = {
    "learned_dictation": "历史纠偏学习听写",
    "voice_rewrite": "语音指令风格改写",
    "voice_skill": "自定义技能风格",
}


def build_comprehensive_report_payload(
    path: Path, version_id: str, version_name: str, report_href: str | None
) -> dict[str, Any]:
    summary_path = path / "summary.json" if path.is_dir() else path
    s = json.loads(summary_path.read_text(encoding="utf-8"))

    gates: list[dict[str, Any]] = []
    for gid, g in (s.get("quality_gates") or {}).items():
        gates.append(
            {
                "id": gid,
                "label": GATE_LABELS.get(gid, gid),
                "actual": g.get("actual"),
                "threshold": g.get("threshold"),
                "passed": bool(g.get("passed")),
            }
        )

    ec_raw = s.get("edit_capture") or {}
    ec_cats = []
    for cat, info in (ec_raw.get("by_category") or {}).items():
        ec_cats.append(
            {
                "category": cat,
                "label": CATEGORY_LABELS.get(cat, cat),
                "passed": info.get("passed", 0),
                "total": info.get("total", 0),
                "pass_rate_pct": info.get("pass_rate_pct"),
            }
        )
    ec_cases = [
        {
            "id": c.get("id"),
            "category": c.get("category"),
            "capability_tier": c.get("capability_tier"),
            "complexity": c.get("complexity"),
            "description": c.get("description", ""),
            "passed": bool(c.get("passed")),
            "learned_words": c.get("learned_words") or [],
            "failures": c.get("failures") or [],
        }
        for c in (ec_raw.get("cases") or [])
    ]

    st_raw = s.get("style_alignment") or {}
    st_tracks = []
    for tr, info in (st_raw.get("by_track") or {}).items():
        st_tracks.append(
            {
                "track": tr,
                "label": TRACK_LABELS.get(tr, tr),
                "n": info.get("n", 0),
                "overall_score_100": info.get("overall_score_100"),
                "style_closeness": info.get("style_closeness"),
                "fact_fidelity": info.get("fact_fidelity"),
                "usable_pct": info.get("usable_pct"),
            }
        )
    st_defects = [
        {"tag": tag, "count": cnt}
        for tag, cnt in (st_raw.get("defect_counts") or {}).items()
    ]
    st_cases = [
        {
            "id": c.get("id"),
            "track": c.get("track"),
            "persona_name": c.get("persona_name", ""),
            "complexity": c.get("complexity"),
            "gate_passed": bool(c.get("gate_passed", True)),
            "hard_failures": c.get("hard_failures") or [],
            "gated_score_100": c.get("gated_score_100"),
            "style_closeness": c.get("style_closeness"),
            "fact_fidelity": c.get("fact_fidelity"),
            "naturalness": c.get("naturalness"),
            "instruction_or_history_uptake": c.get("instruction_or_history_uptake"),
            "effective_usable_as_is": c.get("effective_usable_as_is", 0),
            "personalization_delta": c.get("personalization_delta"),
            "defect_tags": c.get("defect_tags") or [],
            "rationale": c.get("rationale", ""),
            "output": c.get("output", ""),
            "unadapted_output": c.get("unadapted_output"),
        }
        for c in (st_raw.get("cases") or [])
    ]

    sa_raw = s.get("sentence_audit") or {}
    sa_modes = []
    for md, info in (sa_raw.get("by_mode") or {}).items():
        sa_modes.append(
            {
                "mode": md,
                "n": info.get("n", 0),
                "det_pass_pct": info.get("det_pass_pct"),
                "overall_score_100": info.get("overall_score_100"),
                "no_hallucination_or_reply": info.get("no_hallucination_or_reply"),
                "usable_pct": info.get("usable_pct"),
            }
        )
    sa_defects = [
        {"tag": tag, "count": cnt}
        for tag, cnt in (sa_raw.get("defect_counts") or {}).items()
    ]
    sa_cases = [
        {
            "id": c.get("id"),
            "source_kind": c.get("source_kind", "probe"),
            "mode": c.get("mode", "dictate"),
            "category": c.get("category", ""),
            "complexity": c.get("complexity"),
            "gate_passed": bool(c.get("gate_passed", True)),
            "hard_failures": c.get("hard_failures") or [],
            "gated_score_100": c.get("gated_score_100"),
            "fluency": c.get("fluency"),
            "semantic_fidelity": c.get("semantic_fidelity"),
            "no_hallucination_or_reply": c.get("no_hallucination_or_reply"),
            "editing_restraint": c.get("editing_restraint"),
            "deliverability": c.get("deliverability"),
            "effective_usable_as_is": c.get("effective_usable_as_is", 0),
            "has_hallucination": c.get("has_hallucination", 0),
            "has_assistant_reply": c.get("has_assistant_reply", 0),
            "defect_tags": c.get("defect_tags") or [],
            "rationale": c.get("rationale", ""),
            "input": c.get("input", ""),
            "output": c.get("output", ""),
        }
        for c in (sa_raw.get("cases") or [])
    ]

    return {
        "versionId": version_id,
        "versionName": version_name,
        "reportHref": report_href,
        "finalizedAt": s.get("finalized_at"),
        "corpusMode": s.get("corpus_mode", "seed"),
        "environment": s.get("environment") or {},
        "judge": s.get("judge") or {},
        "qualityGates": gates,
        "editCapture": {
            "overall": ec_raw.get("overall") or {},
            "byCategory": ec_cats,
            "cases": ec_cases,
        },
        "styleAlignment": {
            "overall": st_raw.get("overall") or {},
            "byTrack": st_tracks,
            "defectCounts": st_defects,
            "cases": st_cases,
        },
        "sentenceAudit": {
            "overall": sa_raw.get("overall") or {},
            "byMode": sa_modes,
            "bySource": sa_raw.get("by_source") or {},
            "defectCounts": sa_defects,
            "cases": sa_cases,
        },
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
        if isinstance(data.get("comprehensiveReports"), dict):
            for rid in remove_ids:
                data["comprehensiveReports"].pop(rid, None)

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
    if args.comprehensive:
        comp_path = Path(args.comprehensive)
        extracted.update(extract_comprehensive_metrics(comp_path))
        report_href = args.report_href
        if not report_href:
            report_file = (comp_path / "report.md") if comp_path.is_dir() else (comp_path.parent / "report.md")
            try:
                rel = report_file.resolve().relative_to(BENCHMARK_DIR.resolve())
                if report_file.exists():
                    report_href = rel.as_posix()
            except ValueError:
                report_href = None
        data.setdefault("comprehensiveReports", {})[args.id] = build_comprehensive_report_payload(
            comp_path, args.id, ver_obj["name"], report_href
        )
        if report_href:
            label = f"综合基准实测报告 ({ver_obj['shortName']})"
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
    p_add.add_argument("--comprehensive", help="Path to Comprehensive run directory or summary.json")
    p_add.add_argument("--report-href", help="Optional relative link to archived Comprehensive report.md")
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
