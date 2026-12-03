"""Known semantic false passes, plus conservation of the published v1 edit counts."""
import json

from quality import annotations
from score import ROOT, load_cases, score_case

cases = {c['id']:c for c in load_cases()}
for key in annotations():
    c = cases[key]
    row = score_case(c, dict(raw=c['reference'],text=c['final_reference']))
    assert row['facts_ok'] and row['detail']['raw_facts']['ok'], key
for key, altered in [
    ('B086','刑法第二十条：从三点五秒，这句保持两次。'),
    ('B086','请把 timeout 设成两次，retry 保持三点五秒。'),
    ('B086','timeout 不要设成三点五秒，retry 两次。'),
    ('B087','dashboard 显示错误率是百分之零点二，目标是百分之零点五。'),
    ('B067','从五十万元降到十五万元是笔误，实际是从十五万元降到五十万元。'),
    ('B096','请不要保留 read only 权限，不要开启 write access。'),
    ('B095','发到 staging，也把文件发到 sandbox。'),
]:
    assert not score_case(cases[key],dict(raw=altered,text=altered))['facts_ok'], key
source = ROOT/'baseline-v1.0.12'
predictions = [json.loads(s) for s in (source/'predictions.jsonl').read_text().splitlines()]
rows = [score_case(cases[p['tag']],p) for p in predictions]
expected = json.loads((source/'summary.json').read_text())['overall']
for field in ('edits','substitutions','deletions','insertions'):
    assert sum(r[field] for r in rows)==expected[field], field
for row in rows:
    assert sum(v for k,v in row.items() if k.startswith('aligned_') and k.endswith('_edits'))==row['edits']
print('全部事实参考、已知反例及历史编辑计数通过。')
