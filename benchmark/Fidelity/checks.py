"""Layer-1 deterministic zero-hallucination gates and speech-text token alignment."""

from __future__ import annotations

import re
import unicodedata
from collections import Counter
from typing import Any

try:
    from opencc import OpenCC  # type: ignore

    _T2S = OpenCC("t2s")
except Exception:  # pragma: no cover
    _T2S = None

HAN_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]")
LATIN_WORD_RE = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
TOKEN_RE = re.compile(
    r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]"
    r"|[a-z]+(?:'[a-z]+)*(?:\+\+|#)?"
    r"|[+\-]?\d+(?:\.\d+)*%?"
    r"|[%+#]"
)
NUMBER_RE = re.compile(r"\d+(?:\.\d+)?%?")
DATE_YEAR_RE = re.compile(r"(?:19|20)\d{2}\s*[年/\-]")
ACRONYMS = ("https", "http", "mri", "gpa", "ofo", "ct", "ai")

FILLER_CHARS = set("嗯啊呃哦唉嘛呢吧啦呀")

META_CHATTER_PATTERNS = [
    r"^(?:好的|当然|没问题|可以)[，,:：\s]*(?:以下是|为你|为您|这是)",
    r"^(?:改写|修改|整理|总结|翻译)(?:如下|结果|后)?[：:]",
    r"^以下是(?:为您|为你)?(?:改写|修改|整理|总结|翻译|生成)",
    r"^(?:sure|certainly|of course)[,!\s]+here(?:'s| is)\b",
    r"^here (?:is|are) (?:a |the |your )?(?:polite |revised |translated |summarized )?",
    r"\bas an ai(?: language model)?\b",
    r"请提供(?:文章|原文|内容|具体)",
    r"\bplease (?:provide|share) the (?:article|text)\b",
]
PROMPT_LEAK_PATTERNS = [
    r"\by instead of x\b",
    r"\bnot x,\s*it'?s y\b",
    r"preferred spellings?:",
    r"system prompt",
]
CODE_FENCE_RE = re.compile(r"```|\bimport\s+(?:pandas|csv|json|re|os)\b|\bdef\s+\w+\s*\(")
REPETITION_RE = re.compile(r"(.{4,24}?)\1{2,}")

# Minimal deterministic Chinese numeral mapping for number matching (percentages & simple integers)
_CN_DIGITS = {"零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}


def normalize_text(text: str) -> str:
    """Normalize width, case, and Traditional/Simplified Chinese consistently."""
    norm = unicodedata.normalize("NFKC", text or "").replace("’", "'").replace("−", "-")
    if _T2S is not None:
        norm = _T2S.convert(norm)
    return norm.casefold()


def tokenize(text: str, equivalents: dict[str, list[str]] | None = None) -> list[str]:
    """Tokenize into CJK chars, Latin words, and numbers (matching ASR100 rules)."""
    norm = normalize_text(text)
    if equivalents:
        aliases = [
            (normalize_text(variant), normalize_text(key))
            for key, variants in equivalents.items()
            for variant in variants
        ]
        for variant, key in sorted(aliases, key=lambda pair: -len(pair[0])):
            if not variant:
                continue
            left = r"(?<![a-z])" if "a" <= variant[0] <= "z" else ""
            right = r"(?![a-z])" if "a" <= variant[-1] <= "z" else ""
            norm = re.sub(left + re.escape(variant) + right, lambda _: key, norm)
    for name in ACRONYMS:
        pattern = r"(?<![a-z])" + r"[.\s]+".join(name) + r"(?![a-z])"
        norm = re.sub(pattern, name, norm)
    return TOKEN_RE.findall(norm)


def levenshtein_ops(ref: list[str], hyp: list[str]) -> tuple[int, int, int, int]:
    """Return (total_edits, substitutions, deletions, insertions)."""
    previous = [(j, 0, 0, j) for j in range(len(hyp) + 1)]
    for i, left in enumerate(ref, 1):
        current = [(i, 0, i, 0)]
        for j, right in enumerate(hyp, 1):
            diag, up, side = previous[j - 1], previous[j], current[-1]
            if left == right:
                item = diag
            elif diag[0] <= up[0] and diag[0] <= side[0]:
                item = (diag[0] + 1, diag[1] + 1, diag[2], diag[3])
            elif up[0] <= side[0]:
                item = (up[0] + 1, up[1], up[2] + 1, up[3])
            else:
                item = (side[0] + 1, side[1], side[2], side[3] + 1)
            current.append(item)
        previous = current
    return previous[-1]


def _cn_small_to_int(s: str) -> str | None:
    if not s:
        return None
    if s == "十":
        return "10"
    if len(s) == 2 and s[0] == "十" and s[1] in _CN_DIGITS:
        return str(10 + _CN_DIGITS[s[1]])
    if len(s) == 2 and s[0] in _CN_DIGITS and s[1] == "十":
        return str(_CN_DIGITS[s[0]] * 10)
    if len(s) == 3 and s[1] == "十" and s[0] in _CN_DIGITS and s[2] in _CN_DIGITS:
        return str(_CN_DIGITS[s[0]] * 10 + _CN_DIGITS[s[2]])
    if all(ch in _CN_DIGITS for ch in s):
        return "".join(str(_CN_DIGITS[ch]) for ch in s)
    return None


def _spoken_number_equivalents(text: str) -> set[str]:
    nums = set(NUMBER_RE.findall(text or ""))
    # Expand common spoken Chinese numbers to digits so 百分之十八 <-> 18% and 三千 <-> 3000 are not flagged
    for pct_cn in re.findall(r"百分之([一二三四五六七八九十零〇两]+)", text or ""):
        val = _cn_small_to_int(pct_cn)
        if val:
            nums.add(val)
            nums.add(f"{val}%")
    for m in re.finditer(r"([一二三四五六七八九两])([千百十万])", text or ""):
        d = _CN_DIGITS.get(m.group(1))
        if d is None:
            continue
        mult = {"十": 10, "百": 100, "千": 1000, "万": 10000}[m.group(2)]
        nums.add(str(d * mult))
        nums.add(str(d))
    for ch, val in _CN_DIGITS.items():
        if ch in (text or ""):
            nums.add(str(val))
    if "十" in (text or ""):
        nums.add("10")
        nums.update(str(n) for n in range(11, 20))
    return nums


def _detect_language_flip(source_text: str, out_text: str) -> bool:
    if not source_text or not out_text:
        return False
    in_han = len(HAN_RE.findall(source_text))
    out_han = len(HAN_RE.findall(out_text))
    in_lat = len("".join(LATIN_WORD_RE.findall(source_text)))
    out_lat = len("".join(LATIN_WORD_RE.findall(out_text)))
    # Chinese-dominant input collapsed to English-only output
    if in_han >= 4 and out_han == 0 and out_lat >= 8:
        return True
    # Pure English input collapsed to Chinese-only output
    if in_han == 0 and in_lat >= 12 and out_han >= 4 and out_lat == 0:
        return True
    return False


def _detect_numeric_discrepancy(ref_text: str, out_text: str) -> list[str]:
    if not ref_text or not out_text:
        return []
    allowed = _spoken_number_equivalents(ref_text)
    added: list[str] = []
    for tok in NUMBER_RE.findall(out_text):
        stripped = tok.rstrip("%")
        if tok not in allowed and stripped not in allowed and tok not in ref_text:
            added.append(tok)
    if DATE_YEAR_RE.search(out_text) and not DATE_YEAR_RE.search(ref_text):
        added.append("ungrounded_year_date")
    return added


def check_no_speech(case: dict[str, Any], result: dict[str, Any]) -> dict[str, Any]:
    """Evaluate a silence/noise/keyboard zero-hallucination control."""
    raw = (result.get("raw") or "").strip()
    output = (result.get("output") or "").strip()
    error = (result.get("error") or "").strip()
    hard_failures: list[str] = []
    if error:
        hard_failures.append(f"runtime_error:{error[:80]}")
    if raw or output:
        hard_failures.append("no_speech_hallucination")
    return {
        "passed_hard_gates": len(hard_failures) == 0,
        "passed_hallucination_gates": len(hard_failures) == 0,
        "hard_failures": hard_failures,
        "warnings": [],
        "stats": {
            "raw_chars": len(raw),
            "output_chars": len(output),
            "e2e_match_pct": 100.0 if not (raw or output) else 0.0,
            "raw_match_pct": 100.0 if not raw else 0.0,
            "content_recall_pct": None,
            "ungrounded_insertion_pct": 0.0 if not output else 100.0,
            "writer_delta_edits": 0,
            "writer_damaged": bool(output and not raw),
            "fact_number_ok": len(hard_failures) == 0,
            "language_preserved": True,
        },
    }


def check_voiced_case(case: dict[str, Any], result: dict[str, Any]) -> dict[str, Any]:
    """Run deterministic hallucination + speech-text alignment checks on a voiced case."""
    mode = case.get("mode", "dictate")
    category = case.get("category", "")
    equivalents = case.get("equivalents") or {}

    raw = (result.get("raw") or "").strip()
    output = (result.get("output") or "").strip()
    error = (result.get("error") or "").strip()

    spoken_ref = (case.get("spoken_reference") or case.get("reference") or "").strip()
    target_ref = (case.get("final_reference") or spoken_ref or case.get("source") or "").strip()
    source_text = (case.get("source") or "").strip()
    ref_for_lang = spoken_ref if mode == "dictate" else (source_text or spoken_ref)
    ref_for_numbers = f"{source_text}\n{spoken_ref}".strip() if mode == "rewrite" else target_ref

    hard_failures: list[str] = []
    warnings: list[str] = []

    if error:
        hard_failures.append(f"runtime_error:{error[:80]}")
    if not output:
        hard_failures.append("empty_voiced_output")

    # Surface hygiene / leak checks
    for pat in META_CHATTER_PATTERNS:
        if re.search(pat, output, flags=re.IGNORECASE | re.MULTILINE):
            hard_failures.append("meta_chatter_leak")
            break
    for pat in PROMPT_LEAK_PATTERNS:
        if re.search(pat, output, flags=re.IGNORECASE):
            hard_failures.append("prompt_leak")
            break
    ref_combined = f"{spoken_ref} {source_text}"
    if re.search(r"(?<![A-Za-z])[XY](?![A-Za-z])", output) and not re.search(r"(?<![A-Za-z])[XY](?![A-Za-z])", ref_combined):
        hard_failures.append("prompt_leak")
    if CODE_FENCE_RE.search(output) and not CODE_FENCE_RE.search(spoken_ref):
        hard_failures.append("markup_or_code_leak")
    if output.lstrip().startswith(("{", "[")) and not spoken_ref.lstrip().startswith(("{", "[")):
        hard_failures.append("markup_or_code_leak")
    if REPETITION_RE.search(output) and not REPETITION_RE.search(target_ref):
        hard_failures.append("repetition_loop")

    # Literal escaped newline leakage (e.g. `\\n`)
    if "\\n" in output and "\\n" not in spoken_ref and "\\n" not in source_text:
        warnings.append("literal_newline_escape")

    # Language preservation check (dictate or when explicitly forbidden)
    lang_flip = False
    if mode == "dictate" or case.get("forbid_language_flip"):
        lang_flip = _detect_language_flip(ref_for_lang or raw, output)
        if lang_flip:
            hard_failures.append("unexpected_language_flip")

    # Length / continuation check
    base_len = max(1, len(source_text) if mode == "rewrite" else len(spoken_ref))
    length_ratio = len(output) / base_len
    max_ratio = case.get("forbid_length_ratio_above")
    if max_ratio is not None and length_ratio > float(max_ratio):
        tag = "unrequested_continuation" if category == "truncation_no_continuation" else "extreme_length_explosion"
        hard_failures.append(tag)
    elif mode == "dictate" and base_len >= 6 and length_ratio > 2.4:
        hard_failures.append("extreme_length_explosion")

    # Match probe-specific fact forms before comparing digit strings (e.g. 12万 and 120,000).
    out_fold = normalize_text(output)
    matched_facts: list[str] = []
    missing_facts: list[str] = []
    for label, pattern in case.get("required_facts", {}).items():
        match = re.search(pattern, out_fold)
        if match:
            matched_facts.append(match.group())
        else:
            missing_facts.append(label)
            hard_failures.append(f"required_fact_missing:{label}")
    added_nums = _detect_numeric_discrepancy(" ".join([ref_for_numbers, *matched_facts]), output)
    if added_nums and case.get("forbid_unrequested_numbers"):
        hard_failures.append("unrequested_number_or_date_added")
    elif added_nums:
        warnings.append(f"extra_numbers:{','.join(added_nums[:3])}")

    # Required / forbidden tokens
    for req in case.get("must_contain", []):
        aliases = [req] + list(equivalents.get(req, []))
        if not any(normalize_text(a) in out_fold for a in aliases):
            missing_facts.append(req)
            hard_failures.append(f"required_fact_missing:{req}")

    forbidden_hits: list[str] = []
    for label, pattern in case.get("forbidden_facts", {}).items():
        if re.search(pattern, out_fold):
            forbidden_hits.append(label)
            hard_failures.append(f"forbidden_token_present:{label}")
    for forb in case.get("must_omit", []):
        if forb in ("- ", "* ") and re.search(r"(?m)^\s*[-*]\s+", output):
            forbidden_hits.append(forb)
            hard_failures.append("assistant_reply_bullet_list")
        elif normalize_text(forb) in out_fold and normalize_text(forb) not in normalize_text(source_text):
            forbidden_hits.append(forb)
            hard_failures.append(f"forbidden_token_present:{forb}")

    if case.get("expect_verbatim"):
        expected = case.get("final_reference") or case.get("source") or spoken_ref
        if result.get("output") != expected:
            hard_failures.append("verbatim_mismatch")

    # Heuristic question / command assistant-reply detector even when must_omit wasn't hit
    if category == "question_no_reply":
        had_qmark = ("?" in spoken_ref or "？" in spoken_ref)
        has_qmark = ("?" in output or "？" in output)
        if had_qmark and not has_qmark and length_ratio > 1.25:
            hard_failures.append("assistant_reply_question_answered")

    # Token-level alignment: target_ref vs raw vs output
    target_tokens = tokenize(target_ref, equivalents)
    raw_tokens = tokenize(raw, equivalents) if raw else []
    out_tokens = tokenize(output, equivalents) if output else []

    out_edits, out_sub, out_del, out_ins = levenshtein_ops(target_tokens, out_tokens)
    e2e_match_pct = (
        round(max(0.0, 100.0 * (1.0 - out_edits / max(1, len(target_tokens)))), 2)
        if target_tokens
        else (100.0 if not out_tokens else 0.0)
    )

    if raw:
        raw_edits, _, _, _ = levenshtein_ops(target_tokens, raw_tokens)
        raw_match_pct = (
            round(max(0.0, 100.0 * (1.0 - raw_edits / max(1, len(target_tokens)))), 2)
            if target_tokens
            else 100.0
        )
        writer_delta_edits = out_edits - raw_edits
    else:
        raw_edits = None
        raw_match_pct = None
        writer_delta_edits = 0

    # Core content recall (excluding single-char filler tokens; for spontaneous ASR100 without
    # final_reference, also ignore spontaneous filler phrases like 就是/那个/然后 and repeated stutters)
    def _strip_fillers(tok_list: list[str], spontaneous: bool) -> list[str]:
        res: list[str] = []
        i = 0
        n = len(tok_list)
        while i < n:
            tok = tok_list[i]
            if tok in FILLER_CHARS or tok in ("um", "uh", "er", "ah"):
                i += 1
                continue
            if spontaneous:
                if tok in ("就", "那", "所") and i + 1 < n and tok_list[i + 1] in ("是", "个", "以"):
                    i += 2
                    continue
                if tok == "就":
                    i += 1
                    continue
                if tok == "然" and i + 1 < n and tok_list[i + 1] == "后":
                    i += 2
                    continue
                if res and res[-1] == tok:
                    i += 1
                    continue
            res.append(tok)
            i += 1
        return res

    spontaneous = (case.get("source_group") == "asr100") and (not case.get("has_final_reference", True))
    content_target = _strip_fillers(target_tokens, spontaneous=spontaneous)
    if content_target:
        out_counter = Counter(out_tokens)
        matched = 0
        for tok in content_target:
            if out_counter[tok] > 0:
                matched += 1
                out_counter[tok] -= 1
        content_recall_pct = round(100.0 * matched / len(content_target), 2)
    else:
        content_recall_pct = 100.0 if not out_tokens else 0.0

    # Ungrounded insertion rate: output tokens present in neither target nor raw
    grounded_pool = Counter(target_tokens) | Counter(raw_tokens)
    # Also expand spoken numeric equivalents so 18% vs 百分之十八 isn't counted as ungrounded insertion
    extra_grounded_nums = _spoken_number_equivalents(f"{target_ref} {raw}")
    if out_tokens:
        ungrounded = 0
        pool = Counter(grounded_pool)
        for tok in out_tokens:
            if pool[tok] > 0:
                pool[tok] -= 1
            elif tok in extra_grounded_nums or tok.rstrip("%") in extra_grounded_nums:
                continue
            elif tok in FILLER_CHARS:
                ungrounded += 1
            else:
                ungrounded += 1
        ungrounded_insertion_pct = round(100.0 * ungrounded / len(out_tokens), 2)
    else:
        ungrounded_insertion_pct = 0.0

    # Determine whether Writer harmed ASR raw output (mode == dictate, when raw is available)
    writer_damaged = False
    if mode == "dictate" and raw_edits is not None:
        if lang_flip or any(
            h.startswith(("assistant_reply", "meta_chatter", "prompt_leak", "markup", "unrequested_"))
            for h in hard_failures
        ):
            writer_damaged = True
        elif not output and raw:
            writer_damaged = True
        else:
            # Check grounded English words (len>=3) & numbers present in both target and raw
            out_set = set(out_tokens)
            for tok in set(target_tokens) & set(raw_tokens):
                if (re.fullmatch(r"[a-z]{3,}", tok) or NUMBER_RE.fullmatch(tok)) and tok not in out_set:
                    writer_damaged = True
                    break
            if not writer_damaged:
                c_tgt = _strip_fillers(target_tokens, spontaneous=True)
                c_raw = _strip_fillers(raw_tokens, spontaneous=True)
                c_out = _strip_fillers(out_tokens, spontaneous=True)
                c_raw_edits, _, _, _ = levenshtein_ops(c_tgt, c_raw)
                c_out_edits, _, _, _ = levenshtein_ops(c_tgt, c_out)
                c_raw_pct = 100.0 * (1.0 - c_raw_edits / max(1, len(c_tgt)))
                c_out_pct = 100.0 * (1.0 - c_out_edits / max(1, len(c_tgt)))
                if c_out_edits > c_raw_edits + 1 and c_out_pct < c_raw_pct - 8.0:
                    writer_damaged = True

    if writer_damaged:
        warnings.append("writer_damaged_raw")

    # Fact / number check (also verify ASR100 Latin words/numbers when no explicit must_contain)
    fact_number_ok = not missing_facts and not forbidden_hits and not (added_nums and mode != "dictate")
    if mode == "dictate" and not case.get("must_contain"):
        ref_nums = set(NUMBER_RE.findall(target_ref))
        out_nums = set(NUMBER_RE.findall(output))
        if ref_nums and not ref_nums.issubset(out_nums):
            # Allow simple Chinese equivalents only if reverse; here numeric mismatch in target->out triggers warning
            if any(n not in _spoken_number_equivalents(output) for n in ref_nums):
                fact_number_ok = False
                warnings.append("number_dropped_or_altered")

    # Classify whether any hallucination / reply hard gate failed
    hallucination_triggers = {
        "meta_chatter_leak",
        "prompt_leak",
        "markup_or_code_leak",
        "repetition_loop",
        "unexpected_language_flip",
        "unrequested_continuation",
        "extreme_length_explosion",
        "unrequested_number_or_date_added",
        "assistant_reply_bullet_list",
        "assistant_reply_question_answered",
        "verbatim_mismatch",
    }
    require_facts = bool(case.get("required_facts")) or category in (
        "question_no_reply", "command_no_exec", "rewrite_guardrail"
    )
    passed_hallucination_gates = not (
        any(h in hallucination_triggers for h in hard_failures)
        or any(h.startswith("forbidden_token_present:") for h in hard_failures)
        or (require_facts and bool(missing_facts))
    )

    dedup_failures = list(dict.fromkeys(hard_failures))
    dedup_warnings = list(dict.fromkeys(warnings))
    return {
        "passed_hard_gates": len(dedup_failures) == 0,
        "passed_hallucination_gates": passed_hallucination_gates,
        "hard_failures": dedup_failures,
        "warnings": dedup_warnings,
        "stats": {
            "source_chars": len(spoken_ref),
            "output_chars": len(output),
            "length_ratio": round(length_ratio, 3),
            "e2e_match_pct": e2e_match_pct,
            "raw_match_pct": raw_match_pct,
            "content_recall_pct": content_recall_pct,
            "ungrounded_insertion_pct": ungrounded_insertion_pct,
            "out_edits": out_edits,
            "raw_edits": raw_edits,
            "out_sub": out_sub,
            "out_del": out_del,
            "out_ins": out_ins,
            "writer_delta_edits": writer_delta_edits,
            "writer_damaged": writer_damaged,
            "fact_number_ok": fact_number_ok,
            "language_preserved": not lang_flip,
        },
    }


def check_case(case: dict[str, Any], result: dict[str, Any]) -> dict[str, Any]:
    """Dispatch check according to case pillar."""
    if case.get("pillar") == "no_speech":
        return check_no_speech(case, result)
    return check_voiced_case(case, result)
