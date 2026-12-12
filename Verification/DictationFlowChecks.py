"""Replay synthetic transcripts through the built app without using personal data."""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

# No defaults, microphone, personal vocabulary or clipboard are used by --evaluate-drafts.
COMMANDS = [
    ("inline", "帮我把明天见翻成英语。", None, "compose"),
    ("suffix", "明天我去上海，帮我把这句话翻译成英语。", None, "compose"),
    ("selection", "刚才那段帮我翻译成英文。", "周五见。", "rewrite"),
    ("missingSource", "转为英文", None, "needs_input"),
    ("english", "Can you put the selected text in English?", None, "needs_input"),
    ("todo", "从这段话里把要做的事都列出来。", "周五需要小李取快递。", "rewrite"),
    ("meeting", "今天敲定周五上线，阿杰跟进测试。帮我整理成会议纪要。", None, "compose"),
    ("reported", "他说要翻成英语。", None, "needs_input"),
    ("quote", "我说的是“转为英文”这几个字。", None, "needs_input"),
    ("cancelled", "不用翻成英语了，照原话写就行。", None, "needs_input"),
    ("unspecifiedTarget", "翻译一下。", None, "needs_input"),
    ("differentTarget", "帮我把下周见翻成日语。", None, "compose"),
    ("existingDocument", "请你把会议纪要发给阿明。", None, "needs_input"),
    ("plans", "我明天要写会议纪要，等我写完再发给你。", None, "needs_input"),
    ("ownPlan", "我需要把文档翻成英文，下午还要开会。", None, "needs_input"),
    ("notACommand", "他说要翻成英语。", "我下周到上海。", "rewrite"),
    ("unrelated", "帮我订个餐位。", "明天中午有空。", "rewrite"),
    ("noSelection", "把这段写得更客气。", None, "needs_input"),
    ("missingEmail", "这封邮件改得更礼貌一点。", None, "needs_input"),
    ("missingFile", "把这些图片转成 JPG。", None, "needs_input"),
    ("englishMaterial", "Translate good morning into French.", None, "compose"),
    ("edit", "删掉第二句。", "接口已经上线。预算还没确认。下周安排回访。", "rewrite"),
    ("indirect", "像跟老朋友聊天那样说，时间别变。", "敬请您于周五下午三点参加会议。", "rewrite"),
    ("noHints", "转为英文", "周五见。", "rewrite"),
    ("selectionFirst", "请帮我把这段文字译成英语", "周五见。", "rewrite"),
    ("compose", "帮我写一条消息，通知大家周三下午两点在会议室开会。", None, "compose"),
]
# Keep these sentences byte-for-byte, including aspect, uncertainty and intentional repetition.
UNCHANGED = {
    "negative": "请不要迟到。",
    "recipient": "张三把合同发给李四。",
    "shortSentences": "请不要迟到。张三把合同发给李四。",
    "emphasis": "这个事情非常非常重要。",
    "uncertainty": "我觉得这个事情吧，可能还得再考虑一下。",
    "literalTask": "帮我分析一下苹果公司的商业模式。",
}
DICTATIONS = [
    *((tag, raw, None, "writer") for tag, raw in UNCHANGED.items()),
    ("falseStart", "我觉得，我觉得这个方案还不错。", None, "writer"),
    ("bareHour", "我们明天下午三点开会，不对，四点。", None, "writer"),
    ("literalCommand", "转为英文", "周五见。", "writer"),
    ("literalRequest", "帮我把明天见翻成英语。", "周五见。", "writer"),
    ("literalEdit", "删掉第二句。", "不要动这段文字。", "writer"),
    ("reschedule", "我们明天下午三点开会，不对，改到周五下午三点。", None, "writer"),
    ("correction", "把圆盘顺时针转半圈。上一句把方向颠倒了，按逆时针拧。", None, "writer"),
    ("ordinary", "我们，我们得去楼顶量一量。", None, "writer"),
    ("question", "帮我算一下三加五等于几？", None, "writer"),
    ("spelling", "我今天找思鹏开会。", None, "writer"),
    ("list", "明早有两项安排，一是清点入库的瓷砖，二是拍下墙面的裂缝。", None, "writer"),
]


CASES = [("rewrite", *case) for case in COMMANDS] + [("dictate", *case) for case in DICTATIONS]


def main():
    rows = []
    for mode, tag, raw, selection, _ in CASES:
        row = {"tag": tag, "raw": raw, "lang": "zh", "selection": selection}
        row["mode"] = mode
        if tag == "noHints":
            row["hints"] = "In this context the user previously corrected 周五 to 周六"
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
    for (mode, tag, raw, selection, route), result in zip(CASES, results):
        text = result.get("text", "")
        ok = (result["tag"] == tag and result["raw"] == raw
              and result["dictation_route"] == route
              and bool(text.strip()) == (route != "needs_input"))
        if tag == "compose":
            ok &= "周三" in text and "会议室" in text and ("两点" in text or "2点" in text or "2:00" in text or "14:00" in text)
        if tag == "todo":
            ok &= "小李" in text and "快递" in text
        if tag == "englishMaterial":
            ok &= "bonjour" in text.lower()
        if tag == "suffix":
            ok &= "shanghai" in text.lower() and "tomorrow" in text.lower()
        if tag == "differentTarget":
            ok &= "来週" in text
        if tag in UNCHANGED or tag.startswith("literal") or tag == "question":
            ok &= text == raw
        if tag == "falseStart":
            ok &= text == "我觉得这个方案还不错。"
        if tag == "bareHour":
            ok &= text in ("我们明天下午四点开会。", "我们明天下午4点开会。")
        if tag in ("notACommand", "unrelated"):
            ok &= text == selection
        if tag == "edit":
            ok &= "预算" not in text and "接口已经上线" in text and "下周安排回访" in text
        if tag == "indirect":
            ok &= "敬请" not in text and "周五" in text and ("三点" in text or "3点" in text)
        if tag in ("noHints", "selectionFirst"):
            ok &= "friday" in text.lower() and "saturday" not in text.lower()
        if tag == "inline":
            ok &= "tomorrow" in text.lower() and "翻" not in text
        if tag == "selection":
            ok &= "friday" in text.lower()
        if tag == "meeting":
            ok &= "周五" in text and "阿杰" in text
        if tag == "reschedule":
            ok &= "周五" in text and "明天" not in text and ("三点" in text or "3点" in text) and "开会" in text
        if tag == "correction":
            ok &= "逆时针" in text and "顺时针" not in text and "半圈" in text
        if tag == "ordinary":
            ok &= text.count("我们") == 1 and "楼顶" in text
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
