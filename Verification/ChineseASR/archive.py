# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["pyarrow==20.0.0", "jieba==0.42.1", "editdistance==0.8.1", "opencc-python-reimplemented==0.1.7"]
# ///
"""Verify official denominators and paired reference IDs, then archive all predictions."""
import argparse
import gzip
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import pyarrow.parquet as pq
from opencc import OpenCC

from run import SETS, SCORERS, anchor_ids, digest, metadata, summary, tokenizers


def distance(left, right):
    row = list(range(len(right)+1))
    for i, a in enumerate(left,1):
        new = [i]
        for j,b in enumerate(right,1):
            new.append(min(row[j]+1,new[-1]+1,row[j-1]+(a!=b)))
        row = new
    return row[-1]


def official_wenet(rows, scorer):
    with tempfile.TemporaryDirectory() as td:
        temp = Path(td)
        for field in ('reference','raw'):
            (temp/field).write_text(''.join(r['id']+' '+' '.join(r[field].splitlines())+'\n' for r in rows))
        result = subprocess.check_output([sys.executable,scorer,'--char=1','--v=0',temp/'reference',temp/'raw'],text=True)
    counts = re.search(r'Overall ->.*?N=(\d+) C=(\d+) S=(\d+) D=(\d+) I=(\d+)',result)
    n,_,s,d,i = map(int,counts.groups())
    if (n,s+d+i)!=(sum(r['cer_units'] for r in rows),sum(r['cer_edits'] for r in rows)):
        raise ValueError('WeNet 独立命令计数不一致')
    return result.strip()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    for name in ('runs','cache','out','release'):
        cli.add_argument('--'+name,type=Path,required=True)
    cli.add_argument('--whisper-version',required=True)
    args = cli.parse_args()
    release = json.loads(args.release.read_text())
    readings, short, audits, saved, simplified = {},{}, {}, {}, {}
    convert = OpenCC('t2s').convert
    for dataset, (_, sha, n) in SETS.items():
        path = args.cache/(dataset+'-test.parquet')
        if digest(path)!=sha:
            raise ValueError(dataset+' 数据指纹不同')
        parquet = pq.ParquetFile(path)
        cols = ['file_name','text'] if dataset=='aishell' else ['id','transcription','language','session_id','original_speaker_id']
        gold = {r['id']:r for r in (metadata(x,dataset) for x in parquet.read(columns=cols).to_pylist())}
        anchor = anchor_ids(parquet,dataset)
        scorer = args.cache/SCORERS[dataset][0]
        if digest(scorer)!=SCORERS[dataset][2]:
            raise ValueError(dataset+' 评分代码不同')
        tokenize = tokenizers(dataset,scorer)
        for engine in ('yuji','whisper'):
            name = engine+'-'+dataset
            base = args.runs/name
            env = json.loads((base/'environment.json').read_text())
            if env['parquet_sha256']!=sha or env['scorer_sha256']!=SCORERS[dataset][2]:
                raise ValueError(name+' 运行指纹不同')
            if engine=='yuji' and env['executable_sha256']!=release['executable_sha256']:
                raise ValueError(name+' 发行版本不同')
            rows = [json.loads(s) for p in sorted((base/'batches').glob('*.jsonl')) for s in p.read_text().splitlines()]
            wanted = set(gold) if engine=='yuji' else anchor
            if len(gold)!=n or len(rows)!=len(wanted) or {r['id'] for r in rows}!=wanted:
                raise ValueError(name+' 实际录音编号不同')
            for row in rows:
                std = gold[row['id']]
                if any(row[k]!=v for k,v in std.items()) or row['anchor']!=(row['id'] in anchor):
                    raise ValueError(name+' 上游标签不符 '+row['id'])
                for metric,fn in tokenize.items():
                    ref,hyp = fn(row['reference']),fn(row['raw'])
                    if (len(ref),distance(ref,hyp))!=(row[metric+'_units'],row[metric+'_edits']):
                        raise ValueError(name+' 逐条计数不符 '+row['id'])
            stats = json.loads((base/'summary.json').read_text())
            if stats['overall']!=summary(rows,tokenize) or stats['anchor']!=summary([r for r in rows if r['anchor']],tokenize):
                raise ValueError(name+' 汇总不一致')
            if dataset=='aishell':
                audits[name] = official_wenet(rows,scorer)
            metric = 'cer' if dataset=='aishell' else 'mer'
            fn = tokenize[metric]
            normalized = [(fn(convert(r['reference'])),fn(convert(r['raw']))) for r in rows if r['anchor']]
            errors = sum(distance(ref,hyp) for ref,hyp in normalized)
            units = sum(len(ref) for ref,_ in normalized)
            simplified[name] = dict(edits=errors,units=units,pct=100*errors/units)
            readings[name] = stats
            short[name] = dict(short=sum(r['audio_s']<1 for r in rows),
                               short_empty=sum(r['audio_s']<1 and not r['raw'].strip() for r in rows))
            saved[name] = rows
    out = args.out
    out.mkdir(parents=True,exist_ok=False)
    shutil.copy2(args.release,out/'release.json')
    for name,rows in saved.items():
        dest = out/name
        dest.mkdir()
        for file in ('environment.json','summary.json'):
            shutil.copy2(args.runs/name/file,dest/file)
        encoded = ''.join(json.dumps(r,ensure_ascii=False)+'\n' for r in rows).encode()
        (dest/'predictions.jsonl.gz').write_bytes(gzip.compress(encoded,mtime=0))
    (out/'verification.json').write_text(json.dumps(dict(official_wenet=audits,short_audio=short,t2s_anchor=simplified,
        reference_engine=args.whisper_version, all_ids_and_edit_counts_verified=True),ensure_ascii=False,indent=2)+'\n')
    def rate(stat, metric):
        v=stat[metric]
        return f"{v['pct']:.2f}%（{v['edits']:,}/{v['units']:,}）"
    def link(name):
        return f'[{name} 逐条结果]({name}/predictions.jsonl.gz)'
    a=readings['yuji-aishell']['overall']
    b=readings['yuji-ascend']['overall']
    paras = [f"# {release['name']} · 公共中文语音识别报告",
        f"使用签名校验通过的语记正式版，在 Apple Silicon 上顺序处理两套官方 test 的全部 **{a['n']+b['n']:,} 条**音频。"
        "每次只提供 WAV，使用空词典和原始输出模式。发布版的人声检测与停顿切段照常运行，文字整理关闭。"
        "[发行包与源码](release.json) · [数据、许可与复测方法](../../README.md)",
        "| 官方 test | 条数 / 说话人 | 音频时长 | 主要错误率（编辑数 / 参考单元数） | 空输出 |\n|---|---:|---:|---:|---:|\n"
        +f"| AISHELL-1 普通话朗读 | {a['n']:,} / {a['speakers']} | {a['audio_s']/3600:.2f} 小时 | CER {rate(a,'cer')} | {a['empty']} |\n"
        +f"| ASCEND 自发对话 | {b['n']:,} / {b['speakers']} | {b['audio_s']/3600:.2f} 小时 | MER {rate(b,'mer')} | {b['empty']} |",
        "CER 按字符计错，ASCEND 的 MER 把中文按字、英文按词计错。空输出按整句删除计入总分。"
        f"ASCEND 全集字符错误率为 {rate(b,'cer')}。两套语料分别报告，保留各自的官方参考与分词规则。"
        +link('yuji-aishell')+' · '+link('yuji-ascend'),
        "## ASCEND 语言分项",
        "| 官方标签 | 录音条数 | MER | 空输出 |\n|---|---:|---:|---:|\n"+
        '\n'.join(f"| {label} | {v['n']} | {rate(v,'mer')} | {v['empty']} |" for label,v in readings['yuji-ascend']['language'].items()),
        f"ASCEND 有 {short['yuji-ascend']['short']} 条短于 1 秒，其中 {short['yuji-ascend']['short_empty']} 条返回空文本。"
        "这项观测能定位短答漏识，具体由切段、人声检测或识别模型造成，需要进一步对照。"
        "ASR100 曾抽取该 test 中 35 条独立原音。这一份整集分数包含这些录音。[分语言与说话人统计](yuji-ascend/summary.json)",
        "## 相同录音上的外部参照",
        f"使用 {args.whisper_version} 和固定多语言 Whisper base 权重。参照集按说话人和语言确定性抽样。下表两列的每个音频编号及参考完全一致。",
        "| 同一批录音 | 条数 | 语记 | Whisper base |\n|---|---:|---:|---:|\n"+
        '\n'.join(f"| {d} {m.upper()} | {readings['yuji-'+d]['anchor']['n']} | {rate(readings['yuji-'+d]['anchor'],m)} | {rate(readings['whisper-'+d]['overall'],m)} |"
                  for d,m in [('aishell','cer'),('ascend','mer')]),
        f"上述公共计分保留简繁差异。对同一批参照录音，额外将双方参考与预测统一为简体后，AISHELL-1 的语记和 Whisper base CER 分别为 "
        f"{simplified['yuji-aishell']['pct']:.2f}% 和 {simplified['whisper-aishell']['pct']:.2f}%，ASCEND 的 MER 分别为 "
        f"{simplified['yuji-ascend']['pct']:.2f}% 和 {simplified['whisper-ascend']['pct']:.2f}%。这组诊断说明字形差异会影响对照幅度。"
        "参照集只覆盖表中的样本，语言检测和解码策略也会影响结果。"
        +link('whisper-aishell')+' · '+link('whisper-ascend'),
        "独立核对了官方音频 ID、参考、说话人、逐条编辑数和分母，并对 AISHELL-1 重新调用 WeNet 原始命令行计分。"
        f"[验算记录](verification.json) · [ASR100 产品功能报告](../../../ASR100/runs/{out.name}/report.md)"]
    (out/'report.md').write_text('\n\n'.join(paras)+'\n')


if __name__=='__main__':
    main()
