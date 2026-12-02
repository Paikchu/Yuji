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
    if not resources['complete'] or stats['overall']['status']!={'ok':100}:
        raise ValueError(f'{path} 不是完整的 100 条非空结果')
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
    for key in ('profile','manifest_sha256','rules','score_sha256','runner_sha256',
                'probe_sha256','hardware','chip','ram_bytes','logical_cpus','os','os_build','power','order'):
        if any(r[0][key]!=a[0][0][key] for r in all_runs):
            raise ValueError(f'两侧测量条件不同，需对齐 {key}')
    for side in (a,b):
        if any((r[0]['executable_sha256'],r[0]['models'])!=(side[0][0]['executable_sha256'],side[0][0]['models']) for r in side):
            raise ValueError('同一侧包含不同可执行文件或模型')
    print(f'基线 {len(a)} 轮，候选 {len(b)} 轮。数值为中位数，多轮同时显示范围。\n')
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
    for label,access in metrics:
        left=[access(r) for r in a]; right=[access(r) for r in b]
        print(f'| {label} | {span(left)} | {span(right)} | {median(right)-median(left):+.2f} |')
    keys=sorted(a[0][3])
    families={}
    cases=[]
    fact_regressions=[]
    for key in keys:
        row=a[0][3][key]
        delta=mean(int(r[3][key]['edits']) for r in b)-mean(int(r[3][key]['edits']) for r in a)
        source=row['pair'] or key
        n,d=families.get(source,(0,0))
        families[source]=(n+int(row['reference_units']),d+delta)
        cases.append((delta,key))
        if all(r[3][key]['facts_ok']=='True' for r in a) and any(r[3][key]['facts_ok']=='False' for r in b):
            fact_regressions.append(key)
    rng=random.Random(20261202)
    groups=list(families.values())
    differences=[]
    for _ in range(2000):
        sample=rng.choices(groups,k=len(groups))
        differences.append(100*sum(d for _,d in sample)/sum(n for n,_ in sample))
    print(f'\n按 {len(groups)} 个来源句配对重抽样，MER 差值的 95% 探索区间为 '
          f'[{quantile(differences,.025):+.2f}, {quantile(differences,.975):+.2f}] 个百分点。')
    def list_cases(pairs): return '、'.join(f'{key} ({delta:+g})' for delta,key in pairs) or '无'
    print('新增编辑最多的用例为 '+list_cases(sorted((c for c in cases if c[0]>0),reverse=True)[:5])+'。')
    print('减少编辑最多的用例为 '+list_cases(sorted(c for c in cases if c[0]<0)[:5])+'。')
    print('出现新增关键事实失败的用例为 '+('、'.join(fact_regressions) or '无')+'。')
    if min(len(a),len(b))<5:
        print('至少一侧少于五轮，性能差值仅作观测。')


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline',nargs='+',required=True,type=Path)
    parser.add_argument('--candidate',nargs='+',required=True,type=Path)
    args=parser.parse_args()
    compare([load(p) for p in args.baseline],[load(p) for p in args.candidate])
