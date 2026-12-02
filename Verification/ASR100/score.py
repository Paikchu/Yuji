"""Score a full ASR100 run or compatible adapter predictions, including missing outputs."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import re
import statistics
import unicodedata
from collections import Counter

from opencc import OpenCC

ROOT = Path(__file__).resolve().parent
CONVERT = OpenCC('t2s')
HAN = r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]'
TOKEN = re.compile(HAN + r"|[a-z]+(?:'[a-z]+)*(?:\+\+|#)?|[+\-]?\d+(?:\.\d+)*%?|[%+#]|[^\W_]")
ACRONYMS = ('https', 'http', 'mri', 'gpa', 'ofo', 'ct', 'ai')
RULES = 'asr100-mer-v1'


def load_cases():
    return [json.loads(s) for s in (ROOT/'cases.jsonl').read_text().splitlines()]


def basic(text):
    return CONVERT.convert(unicodedata.normalize('NFKC', text).casefold()).replace('’', "'").replace('−', '-')


def tokens(text, case):
    text = basic(text)
    aliases = [(basic(variant), basic(key)) for key, variants in case.get('equivalents', {}).items()
               for variant in variants]
    for variant, key in sorted(aliases, key=lambda pair: -len(pair[0])):
        # Chinese prose often directly borders the spoken equivalent.
        left = r'(?<![a-z])' if variant[0] in 'abcdefghijklmnopqrstuvwxyz' else ''
        right = r'(?![a-z])' if variant[-1] in 'abcdefghijklmnopqrstuvwxyz' else ''
        text = re.sub(left + re.escape(variant) + right, lambda _: key, text)
    for name in ACRONYMS:
        pattern = r'(?<![a-z])' + r'[.\s]+'.join(name) + r'(?![a-z])'
        text = re.sub(pattern, name, text)
    return TOKEN.findall(text)


def errors(a, b):
    # Levenshtein with deterministic ties (substitution, deletion, insertion).
    previous = [(j, 0, 0, j) for j in range(len(b) + 1)]
    for i, left in enumerate(a, 1):
        current = [(i, 0, i, 0)]
        for j, right in enumerate(b, 1):
            diag, up, side = previous[j-1], previous[j], current[-1]
            if left == right:
                item = diag
            elif diag[0] <= up[0] and diag[0] <= side[0]:
                item = (diag[0]+1, diag[1]+1, diag[2], diag[3])
            elif up[0] <= side[0]:
                item = (up[0]+1, up[1], up[2]+1, up[3])
            else:
                item = (side[0]+1, side[1], side[2], side[3]+1)
            current.append(item)
        previous = current
    return previous[-1]


def contains(sequence, part):
    return bool(part) and any(sequence[i:i+len(part)] == part for i in range(len(sequence)-len(part)+1))


def hits(needles, seq, case):
    return [n for n in needles if contains(seq, tokens(n, case))]


def quantile(values, fraction):
    if not values:
        return None
    return sorted(values)[max(0, math.ceil(len(values)*fraction)-1)]


def pct(x, n):
    return 100*x/n if n else None


def score_case(case, prediction):
    ref = tokens(case['reference'], case)
    raw = tokens(prediction.get('raw', ''), case)
    draft = tokens(prediction.get('text', ''), case)
    edits, sub, delete, insert = errors(ref, raw)
    source = case['source']
    row = dict(id=case['id'], language=case['language'], level=case['level'], scenario=case['scenario'],
               source=source['kind'], pair=source.get('base', ''), audio_s=case['frames']/16000,
               status='ok' if raw and draft else ('empty' if prediction else 'missing'),
               reference=case['reference'], raw=prediction.get('raw', ''), text=prediction.get('text', ''),
               reference_units=len(ref), substitutions=sub, deletions=delete, insertions=insert,
               edits=edits, mer_pct=pct(edits,len(ref)), raw_exact=int(ref==raw), lang_detected=prediction.get('lang',''))
    for key in ('order','asr_s','total_s','window_s','cpu_s','rss_peak_bytes','footprint_peak_bytes'):
        row[key] = prediction.get(key)
    if row['total_s'] is not None:
        row['rtf'] = row['total_s']/row['audio_s']
    en = lambda ts: [t for t in ts if t[0] in 'abcdefghijklmnopqrstuvwxyz']
    row['en_units'] = len(en(ref))
    row['en_edits'] = errors(en(ref), en(raw))[0]
    terms = case.get('terms', [])
    row['terms'] = terms
    row['raw_terms_hit'] = hits(terms, raw, case)
    final_ref = case.get('final_reference')
    row['final_reference'] = final_ref
    if final_ref is not None:
        target = tokens(final_ref, case)
        row['final_units'] = len(target)
        row['final_edits'] = errors(target, draft)[0]
        row['final_terms'] = hits(terms, target, case)
        row['final_terms_hit'] = hits(row['final_terms'], draft, case)
    facts = case.get('facts', [])
    forbidden = case.get('forbidden_final', [])
    row.update(facts=facts, forbidden_final=forbidden, facts_hit=hits(facts, draft, case),
               forbidden_present=hits(forbidden, draft, case))
    row['facts_ok'] = (len(row['facts_hit']) == len(facts) and not row['forbidden_present']) if facts or forbidden else None
    return row


def group_stats(rows):
    n = len(rows)
    def total(key): return sum(r.get(key, 0) for r in rows)
    def count(key): return sum(len(r.get(key, [])) for r in rows)
    units = total('reference_units')
    errs = total('edits')
    mixed = [r for r in rows if r['language']=='mixed']
    scored_facts = [r for r in rows if r['facts_ok'] is not None]
    measured = [r for r in rows if r['total_s'] is not None]
    wall = [r['total_s'] for r in measured]
    warm = [r['total_s'] for r in measured if r['order'] is not None and r['order']>1]
    audio = sum(r['audio_s'] for r in rows)
    term_hits, term_count = count('raw_terms_hit'), count('terms')
    return dict(n=n, status=dict(Counter(r['status'] for r in rows)), units=units, edits=errs,
                substitutions=total('substitutions'), deletions=total('deletions'), insertions=total('insertions'),
                mer_pct=pct(errs, units), accuracy_pct=pct(units-errs, units),
                macro_mer_pct=statistics.mean(r['mer_pct'] for r in rows), exact=sum(r['raw_exact'] for r in rows),
                mixed_english_wer_pct=pct(sum(r['en_edits'] for r in mixed),sum(r['en_units'] for r in mixed)),
                mixed_en_units=sum(r['en_units'] for r in mixed), mixed_en_edits=sum(r['en_edits'] for r in mixed),
                final_gold_cases=sum(r['final_reference'] is not None for r in rows),
                final_mer_pct=pct(total('final_edits'), total('final_units')),
                terms_hit=term_hits, terms_n=term_count, term_recall_pct=pct(term_hits,term_count),
                final_terms_hit=count('final_terms_hit'),final_terms_n=count('final_terms'),
                facts_ok=sum(r['facts_ok'] for r in scored_facts), facts_cases=len(scored_facts),
                audio_s=audio, model_s=sum(wall), asr_s=sum(r['asr_s'] for r in measured),
                weighted_rtf=sum(wall)/sum(r['audio_s'] for r in measured) if measured else None,
                p50_s=quantile(wall,.5), p95_s=quantile(wall,.95), warm_n=len(warm),
                warm_p50_s=quantile(warm,.5), warm_p95_s=quantile(warm,.95),
                rtf_p95=quantile([r['rtf'] for r in measured],.95),
                within_10pct=sum(r['status']=='ok' and r['mer_pct']<=10 for r in rows))


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False)+'\n')


def score_run(directory):
    cases = load_cases()
    predictions = {}
    known = {c['id'] for c in cases}
    for line in (directory/'predictions.jsonl').read_text().splitlines():
        rec = json.loads(line)
        key = rec['tag']
        if key not in known or key in predictions:
            raise ValueError(f'未知或重复输出 {key}')
        gold = next(c for c in cases if c['id']==key)
        if abs(rec['audio_s']-gold['frames']/16000)>1/16000 or not 0<=rec['asr_s']<=rec['total_s']:
            raise ValueError(f'{key} 输入时长或计时无效')
        predictions[key] = rec
    rows = [score_case(c, predictions.get(c['id'],{})) for c in cases]
    for r in rows:
        d = r['audio_s']
        r['duration_band'] = '<5s' if d<5 else '5–<15s' if d<15 else '15–<30s' if d<30 else '30–<60s' if d<60 else '≥60s'
    summary = dict(rules=RULES, manifest_sha256=hashlib.sha256((ROOT/'cases.jsonl').read_bytes()).hexdigest(),
                   overall=group_stats(rows))
    for k in ['language','source','scenario','level','duration_band']:
        summary[k] = {v:group_stats([r for r in rows if r[k]==v]) for v in sorted({r[k] for r in rows})}
    by_id = {r['id']:r for r in rows}
    degraded = [r for r in rows if r['pair']]
    clean = [by_id[r['pair']] for r in degraded]
    summary['paired_noise'] = dict(clean=group_stats(clean), noisy=group_stats(degraded),
                                   worse=sum(r['edits']>b['edits'] for r,b in zip(degraded,clean)),
                                   same=sum(r['edits']==b['edits'] for r,b in zip(degraded,clean)),
                                   better=sum(r['edits']<b['edits'] for r,b in zip(degraded,clean)))
    write_json(directory/'summary.json', summary)
    fields = list(dict.fromkeys(k for r in rows for k in r))
    with (directory/'cases.csv').open('w', newline='', encoding='utf-8-sig') as f:
        writer = csv.DictWriter(f,fieldnames=fields)
        writer.writeheader()
        for r in rows:
            writer.writerow({k:' | '.join(v) if isinstance(v,list) else v for k,v in r.items()})
    return summary


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory',type=Path)
    score_run(parser.parse_args().directory)
