"""Token alignment and frozen, auditable checks for the meaning of a dictated draft."""
from collections import Counter
from functools import lru_cache
import json
from pathlib import Path
import re


def alignment(reference, hypothesis):
    """Backtrace the v1 scorer's exact diagonal, deletion, insertion tie order."""
    width = len(hypothesis) + 1
    trace = [bytearray([2] * width)]
    previous = list(range(width))
    for i, token in enumerate(reference, 1):
        choices = bytearray(width)
        choices[0] = 1
        current = [i]
        for j, word in enumerate(hypothesis, 1):
            diagonal = previous[j-1] + (token != word)
            deletion = previous[j] + 1
            insertion = current[-1] + 1
            best = min(diagonal, deletion, insertion)
            current.append(best)
            choices[j] = 0 if best == diagonal else 1 if best == deletion else 2
        trace.append(choices)
        previous = current
    i, j = len(reference), len(hypothesis)
    result = []
    while i or j:
        direction = trace[i][j]
        if direction == 0:
            i -= 1
            j -= 1
            result.append(('=' if reference[i] == hypothesis[j] else 'S', reference[i], hypothesis[j]))
        elif direction == 1:
            i -= 1
            result.append(('D', reference[i], ''))
        else:
            j -= 1
            result.append(('I', '', hypothesis[j]))
    return result[::-1]


def language(token):
    if re.match(r'[a-z]', token):
        return 'en'
    if re.fullmatch(r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]', token):
        return 'zh'
    return 'other'


def language_counts(path):
    counts = Counter()
    for op, ref, hyp in path:
        lang = language(ref or hyp)
        if ref:
            counts[lang + '_units'] += 1
        if op != '=':
            counts[lang + '_edits'] += 1
    return counts


@lru_cache(maxsize=1)
def annotations():
    return json.loads(Path(__file__).with_name('intent.json').read_text())


def occurs(words, phrase):
    return any(words[i:i+len(phrase)] == phrase for i in range(len(words)-len(phrase)+1))


def matches(clause, pattern, barriers, tokenize, gap):
    # Keep anchors in order and close together. A second parameter starts a new binding.
    ends = []
    for index, anchor in enumerate(pattern):
        next_ends = []
        for option in anchor.split('|'):
            phrase = tokenize(option)
            for start in range(len(clause)-len(phrase)+1):
                if clause[start:start+len(phrase)] != phrase:
                    continue
                if index == 0 or any(0 <= start-end <= gap and
                                     not any(occurs(clause[end:start], b) for b in barriers) for end in ends):
                    next_ends.append(start + len(phrase))
        ends = next_ends
        if not ends:
            break
    return bool(ends)


def grade_facts(text, case, tokens, *, final):
    spec = annotations().get(case['id'])
    if spec is None:
        return None
    tokenize = lambda value: tokens(value, case)
    whole = tokenize(text)
    slots = {}
    for slot in spec['slots']:
        scope = text
        if slot.get('after_last'):
            markers = '|'.join(re.escape(x) for x in slot['after_last'])
            scope = re.split(markers,scope)[-1]
        barriers = [tokenize(v) for v in slot.get('barriers', [])]
        regions = [tokenize(scope)] if slot.get('across') else [tokenize(s) for s in re.split(r'[，,。！？!?；;\n]+',scope)]
        def found(patterns):
            return any(matches(c, p, barriers, tokenize, slot.get('gap', 8)) for c in regions for p in patterns)
        slots[slot['label']] = found(slot['accept']) and not found(slot.get('reject', []))
    withdrawn = [p for p in spec.get('withdrawn', []) if occurs(whole, tokenize(p))] if final else []
    return dict(slots=slots, withdrawn_present=withdrawn, ok=all(slots.values()) and not withdrawn)


def transitions(before, after, labels):
    counts = Counter()
    for name in labels:
        left, right = name in before, name in after
        key = ('preserved' if right else 'damaged') if left else ('repaired' if right else 'missed')
        counts[key] += 1
    return {key: counts[key] for key in ('preserved', 'repaired', 'damaged', 'missed')}
