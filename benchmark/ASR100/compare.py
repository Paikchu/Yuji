"""Compare compatible baseline/candidate runs; repeated paths are independent process launches."""
import argparse
import csv
import json
from pathlib import Path
import random
from statistics import mean, median

from score import quantile


def load(path):
    def read(name): return json.loads((path/name).read_text())
    env, resources, stats = read('environment.json'),read('resources.json'),read('summary.json')
    if not resources['complete'] or resources['timeout'] or resources['outputs'] != 100:
        raise ValueError(f'{path} 不是完整的 100 条测量，质量仍可通过 score.py 查看')
    with (path/'cases.csv').open(encoding='utf-8-sig',newline='') as f:
        rows={r['id']:r for r in csv.DictReader(f)}
    if len(rows)!=100:
        raise ValueError(f'{path} 缺少逐条结果')
    return env,resources,stats,rows


def span(values):
    mid=median(values)
    return f'{mid:.2f} [{min(values):.2f}, {max(values):.2f}]' if len(values)>1 else f'{mid:.2f}'


def compare(a, b):
    all_runs=a+b
    # The manifest pins every WAV hash; ZIP compression can differ between systems.
    for key in ('profile','manifest_sha256','runner_sha256',
                'probe_sha256','hardware','chip','ram_bytes','logical_cpus','os','os_build','power','order'):
        if any(r[0][key]!=a[0][0][key] for r in all_runs):
            raise ValueError(f'两侧测量条件不同，需对齐 {key}')
    def scoring(run):
        return (run[2]['rules'],run[2]['manifest_sha256'],run[2].get('scorer_files',run[0]['score_sha256']))
    if any(scoring(r)!=scoring(a[0]) for r in all_runs):
        raise ValueError('评分规则或标注版本不同，应在副本上用同一评分器重算')
    for side in (a,b):
        if any((r[0]['executable_sha256'],r[0]['models'])!=(side[0][0]['executable_sha256'],side[0][0]['models']) for r in side):
            raise ValueError('同一侧包含不同可执行文件或模型')
    print(f'基线 {len(a)} 轮，候选 {len(b)} 轮。数值为中位数，多轮同时显示范围。\n')
    print(f"测量入口为 {a[0][0]['profile']}。基线路径为 {a[0][0].get('pipeline','历史文件听写')}，"
          f"候选路径为 {b[0][0].get('pipeline','历史文件听写')}。\n")
    print('| 指标 | 基线 | 候选 | 候选减基线 |\n|---|---:|---:|---:|')
    metrics=[
        ('原始准确率 %',lambda r:r[2]['overall']['accuracy_pct']),
        ('纯中文准确率 %',lambda r:r[2]['language']['zh']['accuracy_pct']),
        ('中英混说准确率 %',lambda r:r[2]['language']['mixed']['accuracy_pct']),
        ('混说英文词 WER %',lambda r:r[2]['overall']['mixed_english_wer_pct']),
        ('标注术语召回 %',lambda r:r[2]['overall']['term_recall_pct']),
        ('通过的关键事实用例数',lambda r:r[2]['overall']['facts_ok']),
        ('首条后的成稿 P95 秒',lambda r:r[2]['overall']['warm_p95_s']),
        ('整轮墙钟秒',lambda r:r[1]['wall_s']),('进程 CPU 秒',lambda r:r[1]['cpu_s']),
        ('平均 CPU %',lambda r:r[1]['avg_cpu_pct']),
        ('物理内存峰值 GiB',lambda r:r[1]['peak_footprint_bytes']/2**30)]
    if 'slot_changes' in a[0][2]['overall']:
        metrics.extend([
            ('混说整句对齐中文 CER %',lambda r:r[2]['overall']['mixed_aligned']['zh']['pct']),
            ('混说整句对齐英文 WER %',lambda r:r[2]['overall']['mixed_aligned']['en']['pct']),
            ('有声却空白的条数',lambda r:r[2]['overall']['speech_empty']),
            ('术语由错改对',lambda r:r[2]['overall']['term_changes']['repaired']),
            ('术语由对改错',lambda r:r[2]['overall']['term_changes']['damaged']),
            ('事实项由错改对',lambda r:r[2]['overall']['slot_changes']['repaired']),
            ('事实项由对改错',lambda r:r[2]['overall']['slot_changes']['damaged']),
        ])
    for label,access in metrics:
        left=[access(r) for r in a]; right=[access(r) for r in b]
        print(f'| {label} | {span(left)} | {span(right)} | {median(right)-median(left):+.2f} |')
    keys=sorted(a[0][3])
    families={}
    cases=[]
    fact_regressions=[]
    new_slot_failures=[]
    for key in keys:
        row=a[0][3][key]
        delta=mean(int(r[3][key]['edits']) for r in b)-mean(int(r[3][key]['edits']) for r in a)
        source=row['pair'] or key
        n,d=families.get(source,(0,0))
        families[source]=(n+int(row['reference_units']),d+delta)
        cases.append((delta,key))
        if all(r[3][key]['facts_ok']=='True' for r in a) and any(r[3][key]['facts_ok']=='False' for r in b):
            fact_regressions.append(key)
        def failed(run):
            row = run[3][key]
            return {s for field in ('failed_slots','forbidden_present') for s in row.get(field,'').split(' | ') if s}
        added = set.union(*(failed(r) for r in b)) - set.union(*(failed(r) for r in a))
        if added:
            new_slot_failures.append(f"{key}（{'、'.join(sorted(added))}）")
    rng=random.Random(20261202)
    groups=list(families.values())
    differences=[]
    for _ in range(2000):
        sample=rng.choices(groups,k=len(groups))
        differences.append(100*sum(d for _,d in sample)/sum(n for n,_ in sample))
    lower, upper = quantile(differences,.025), quantile(differences,.975)
    print(f'\n按 {len(groups)} 个来源句配对重抽样，MER 差值的 95% 探索区间为 '
          f'[{lower:+.2f}, {upper:+.2f}] 个百分点。')
    if lower <= 0 <= upper:
        print('区间包含零，这些样本不足以确认整体识别错误率变化的方向。')
    def list_cases(pairs): return '、'.join(f'{key} ({delta:+g})' for delta,key in pairs) or '无'
    print('新增编辑最多的用例为 '+list_cases(sorted((c for c in cases if c[0]>0),reverse=True)[:5])+'。')
    print('减少编辑最多的用例为 '+list_cases(sorted(c for c in cases if c[0]<0)[:5])+'。')
    print('出现新增关键事实失败的用例为 '+('、'.join(fact_regressions) or '无')+'。')
    if 'slot_changes' in a[0][2]['overall']:
        print('基线从未出错、候选至少错过一次的事实项为 '+('、'.join(new_slot_failures) or '无')+'。')
        budgets = {
            '100 条识别及成稿均非空': all(r[2]['overall']['status']=={'ok':100} for r in b),
            '未新增需要复核的事实错误': not fact_regressions and not new_slot_failures,
            '所有标注事实通过': all(r[2]['overall']['facts_ok']==r[2]['overall']['facts_cases'] for r in b),
            '两类语言的 MER 均 ≤ 10%': all(median(r[2]['language'][lang]['mer_pct'] for r in b)<=10 for lang in ('zh','mixed')),
            '术语召回 ≥ 90%': median(r[2]['overall']['term_recall_pct'] for r in b)>=90,
            '文件热态 P95 ≤ 2 秒': median(r[2]['overall']['warm_p95_s'] for r in b)<=2,
            '文件 RTF < 1': median(r[2]['overall']['weighted_rtf'] for r in b)<1,
            '进程峰值 ≤ 4 GiB': median(r[1]['peak_footprint_bytes'] for r in b)<=4*2**30,
            '平均 CPU ≤ 一个逻辑核': median(r[1]['avg_cpu_pct'] for r in b)<=100,
        }
        print('\n| 候选初始评审目标 | 实测判断 |\n|---|---|')
        for name,passed in budgets.items():
            print(f"| {name} | {'通过' if passed else '待复核'} |")
    if min(len(a),len(b))<5:
        print('至少一侧少于五轮，性能差值仅作观测。')
    elif all(r[2]['overall']['status']=={'ok':100} for r in all_runs):
        left, right = ([r[1]['wall_s'] for r in runs] for runs in (a,b))
        verdict = ('候选每轮均较慢' if min(right)>max(left) else '候选每轮均较快' if max(right)<min(left)
                   else '两侧观测范围重叠，未能区分')
        print(f'\n整轮墙钟的重复观测为「{verdict}」。')
    else:
        print('存在空转写或成稿，性能差值包含未完成的有效工作，需复核。')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline',nargs='+',required=True,type=Path)
    parser.add_argument('--candidate',nargs='+',required=True,type=Path)
    args=parser.parse_args()
    compare([load(p) for p in args.baseline],[load(p) for p in args.candidate])
