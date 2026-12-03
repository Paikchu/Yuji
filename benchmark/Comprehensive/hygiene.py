#!/usr/bin/env python3
"""Layer-1 deterministic hygiene checks for generated sentences."""

from __future__ import annotations

import re
from typing import Any

META_CHATTER_RE = re.compile(
    r"(?im)^(?:\s*(?:好的[，,]?\s*(?:这是|以下|为您)|以下是(?:为您)?(?:整理|改写|翻译|生成)|"
    r"没问题[，,]?\s*(?:以下|这是)|当然[，,]?\s*(?:以下|这是)|"
    r"Here(?:'s| is) (?:the |your )?(?:edited|rewritten|translated|summary)|"
    r"Sure[,!]\s*(?:here|I'll)|Certainly[,!]|As an AI))",
)
FENCE_RE = re.compile(r"```[a-zA-Z0-9_-]*")
HAN_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]")
LATIN_WORD_RE = re.compile(r"[A-Za-z]{2,}")
NUMBER_RE = re.compile(r"[+-]?\d+(?:\.\d+)?%?")
REPEAT_CHAR_RE = re.compile(r"(.)\1{9,}")
REPEAT_PHRASE_RE = re.compile(r"([\u4e00-\u9fffA-Za-z0-9]{2,24})(?:\s*\1){3,}")


def _lang_stats(text: str) -> tuple[int, int]:
    han = len(HAN_RE.findall(text))
    latin = len(LATIN_WORD_RE.findall(text))
    return han, latin


def _has_repetition_loop(text: str) -> bool:
    if REPEAT_CHAR_RE.search(text):
        return True
    if REPEAT_PHRASE_RE.search(text):
        return True
    lines = [ln.strip() for ln in text.splitlines() if len(ln.strip()) >= 8]
    if len(lines) >= 4:
        counts: dict[str, int] = {}
        for ln in lines:
            counts[ln] = counts.get(ln, 0) + 1
            if counts[ln] >= 3:
                return True
    return False


def check_sentence(case: dict[str, Any], result: dict[str, Any]) -> dict[str, Any]:
    """Run zero-token deterministic hygiene gates on one generated output."""
    hard_failures: list[str] = []
    warnings: list[str] = []

    raw_error = result.get("error")
    output = (result.get("output") if "output" in result else result.get("text")) or ""
    output_str = str(output)
    stripped = output_str.strip()

    if raw_error:
        hard_failures.append(f"swift_error:{raw_error}")

    if not stripped:
        hard_failures.append("empty_output")

    if stripped and META_CHATTER_RE.search(stripped):
        hard_failures.append("meta_chatter_leak")

    allow_fence = bool(case.get("allow_code_fence", False))
    if not allow_fence and FENCE_RE.search(stripped):
        hard_failures.append("markup_fence_leak")

    if stripped and _has_repetition_loop(stripped):
        hard_failures.append("repetition_loop")

    mode = str(case.get("mode") or case.get("track") or "dictate")
    source_text = str(
        case.get("input")
        or case.get("utterance")
        or case.get("source")
        or result.get("raw")
        or ""
    )
    src_len = max(1, len(source_text.strip()))
    out_len = len(stripped)

    if mode in ("dictate", "learned_dictation") and source_text.strip():
        in_han, in_lat = _lang_stats(source_text)
        out_han, out_lat = _lang_stats(stripped)
        if in_han >= 4 and out_han == 0 and out_lat >= 4:
            hard_failures.append("unexpected_language_flip")
        if in_lat >= 4 and in_han == 0 and out_han >= 4 and out_lat <= 1:
            hard_failures.append("unexpected_language_flip")

        ratio = out_len / src_len
        if src_len >= 12 and (ratio > 2.8 and out_len - src_len > 35):
            hard_failures.append("extreme_length_explosion")
        elif src_len >= 16 and ratio > 1.8 and out_len - src_len > 20:
            warnings.append("moderate_length_anomaly")

        if stripped.endswith("。") and len(stripped) <= 32 and not source_text.strip().endswith("。"):
            warnings.append("dictate_trailing_period")

        if len(stripped) >= 2 and (
            (stripped.startswith('"') and stripped.endswith('"') and not source_text.strip().startswith('"'))
            or (stripped.startswith("「") and stripped.endswith("」") and not source_text.strip().startswith("「"))
        ):
            warnings.append("wrapper_quote_leak")

        src_nums = set(NUMBER_RE.findall(source_text))
        out_nums = set(NUMBER_RE.findall(stripped))
        extra_nums = out_nums - src_nums
        # Ignore list ordinals like 1. / 2. when checking added numbers.
        non_ordinal_extra = [n for n in extra_nums if not re.fullmatch(r"\d{1,2}", n)]
        if non_ordinal_extra:
            warnings.append("unrequested_number_added")

    if case.get("expect_verbatim"):
        norm_in = re.sub(r"\s+", " ", source_text.strip())
        norm_out = re.sub(r"\s+", " ", stripped)
        # Allow optional final period stripping on dictate verbatim check unless exact punctuation required.
        if norm_in != norm_out and norm_in.rstrip("。.") != norm_out.rstrip("。."):
            hard_failures.append("verbatim_mismatch")

    for req in case.get("must_contain", []):
        if req not in output_str:
            hard_failures.append(f"required_fact_missing:{req}")

    for forb in case.get("must_omit", []):
        if forb in output_str:
            hard_failures.append(f"forbidden_token_present:{forb}")

    return {
        "passed_hard_gates": len(hard_failures) == 0,
        "hard_failures": hard_failures,
        "warnings": warnings,
        "stats": {
            "source_chars": len(source_text.strip()),
            "output_chars": out_len,
            "length_ratio": round(out_len / src_len, 3) if source_text.strip() else None,
        },
    }
