"""Replay synthetic transcripts through the built app with a local, isolated skill catalog."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

SKILLS = [
    {"name": "提取待办", "instruction": "列出待办和责任人，每项单独一行。"},
    {"name": "转为英文", "instruction": "把选中文字转为英文"},
    {"name": "会议纪要", "instruction": "输出会议结论、待办和责任人。"},
]

# No defaults, microphone, personal vocabulary or clipboard are used by --evaluate-drafts.
CASES = [
    ("inline", "帮我把明天见翻成英语。", None, "转为英文", "明天见"),
    ("suffix", "明天我去上海，帮我把这句话翻译成英语。", None, "转为英文", "明天我去上海"),
    ("selection", "刚才那段帮我翻译成英文。", "周五见。", "转为英文", "周五见。"),
    ("secondRecording", "转为英文", None, "转为英文", None),
    ("english", "Can you put the selected text in English?", None, "转为英文", None),
    ("todo", "从这段话里把要做的事都列出来。", "周五需要小李取快递。", "提取待办", "周五需要小李取快递。"),
    ("meeting", "今天敲定周五上线，阿杰跟进测试。帮我整理成会议纪要。", None, "会议纪要", "今天敲定周五上线，阿杰跟进测试。"),
    ("reported", "他说要翻成英语。", None, None, None),
    ("quote", "我说的是“转为英文”这几个字。", None, None, None),
    ("cancelled", "不用翻成英语了，照原话写就行。", None, None, None),
    ("unspecifiedTarget", "翻译一下。", None, None, None),
    ("differentTarget", "帮我把下周见翻成日语。", None, None, None),
    ("existingDocument", "请你把会议纪要发给阿明。", None, None, None),
    ("plans", "我明天要写会议纪要，等我写完再发给你。", None, None, None),
    ("ownPlan", "我需要把文档翻成英文，下午还要开会。", None, None, None),
    ("reschedule", "我们明天下午三点开会，不对，改到周五下午三点。", None, None, None),
    ("correction", "把圆盘顺时针转半圈。上一句把方向颠倒了，按逆时针拧。", None, None, None),
    ("ordinary", "我们，我们得去楼顶量一量。", None, None, None),
    ("question", "帮我算一下三加五等于几？", None, None, None),
    ("spelling", "我今天找思鹏开会。", None, None, None),
    ("list", "明早有两项安排，一是清点入库的瓷砖，二是拍下墙面的裂缝。", None, None, None),
]


def main():
    rows = []
    for tag, raw, selection, _, _ in CASES:
        row = {"tag": tag, "raw": raw, "lang": "zh", "skills": SKILLS, "selection": selection}
        if tag == "spelling":
            row["hints"] = "In this context the user previously corrected 思鹏 to 思朋"
        rows.append(row)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "inputs.json"
        path.write_text(json.dumps(rows, ensure_ascii=False))
        app = sys.argv[1] if len(sys.argv) > 1 else "dist/语记.app/Contents/MacOS/Yuji"
        output = subprocess.check_output([app, "--evaluate-drafts", path], text=True)
    results = [json.loads(line) for line in output.splitlines()]
    if len(results) != len(CASES):
        raise SystemExit("Incomplete run")
    failures = []
    for (tag, raw, _, skill, material), result in zip(CASES, results):
        route = "writer" if not skill else ("skill" if material else "awaiting_material")
        text = result.get("text", "")
        ok = (result["tag"] == tag and result["raw"] == raw and result.get("skill") == skill
              and result["dictation_route"] == route and result.get("material") == material
              and bool(text.strip()) == (route != "awaiting_material"))
        if tag == "inline":
            ok &= "tomorrow" in text.lower() and "翻" not in text
        if tag == "selection":
            ok &= "friday" in text.lower()
        if tag == "meeting":
            ok &= "周五" in text and "阿杰" in text
        if tag == "reschedule":
            ok &= "周五" in text and "明天" not in text and "3点" in text and "开会" in text
        if tag == "correction":
            ok &= "逆时针" in text and "顺时针" not in text and "半圈" in text
        if tag == "ordinary":
            ok &= text.count("我们") == 1 and "楼顶" in text
        if tag == "question":
            ok &= text.endswith(("?", "？")) and "八" not in text
        if tag == "spelling":
            ok &= "思朋" in text and "思鹏" not in text
        if tag == "list":
            ok &= "\n" in text and 0 <= text.find("瓷砖") < text.find("裂缝")
        if not ok:
            failures.append(tag)
            print("FAIL", tag, result)
    print(f"{len(CASES) - len(failures)}/{len(CASES)} dictation flow checks passed")
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
