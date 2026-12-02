"""Prepare anonymous paired drafts or count signed-off judgments. No automatic human ratings."""
import argparse
import csv
import hashlib
import json
from pathlib import Path
import random
import re
import subprocess
import tempfile
import zipfile

from run import digest
from score import load_cases, write_json


def public_panel(parquet_path, temp):
    import pyarrow.parquet as pq
    if digest(parquet_path)!='8ea99d4855129d8f813e8a309552aebcb0c57f36380053d20493957c3824ddd6':
        raise ValueError('AISHELL-1 test 与固定版本不符')
    data = pq.ParquetFile(parquet_path)
    chosen = {}
    for r in data.read(columns=['file_name']).to_pylist():
        name = r['file_name']
        speaker = Path(name).parent.name
        rank = hashlib.sha256(('yuji-blind-draft-v1/'+name).encode()).digest()
        if speaker not in chosen or rank < chosen[speaker][0]:
            chosen[speaker] = rank, name
    wanted = {v[1] for v in chosen.values()}
    rows = []
    for batch in data.iter_batches(batch_size=64):
        for item in batch.to_pylist():
            name = item['file_name']
            if name in wanted:
                src = Path(name)
                wav = temp/(src.stem+'.wav')
                wav.write_bytes(item['audio']['bytes'])
                rows.append(dict(id=src.stem, speaker=src.parent.name, source='AISHELL-1/test',
                                 reference=item['text'].replace(' ',''), file=str(wav), sha256=digest(wav)))
    return rows


def collect(app, rows, temp):
    manifest = temp/'inputs.json'
    write_json(manifest,[dict(file=r['file'],tag=r['id'],mode='dictate',terms=[]) for r in rows])
    result = [json.loads(s) for s in subprocess.check_output([app/'Contents/MacOS/Yuji','--evaluate',manifest]).splitlines()]
    if [p['tag'] for p in result]!=[r['id'] for r in rows]:
        raise ValueError('盲审录音与预测不匹配')
    return {r['tag']:r['text'] for r in result}


def prepare(args):
    args.out.mkdir(parents=True,exist_ok=False)
    with tempfile.TemporaryDirectory() as td:
        temp = Path(td)
        if args.aishell:
            rows = public_panel(args.aishell,temp)
        else:
            rows = [json.loads(l) for l in args.manifest.read_text().splitlines()]
            for row in rows:
                wav = (args.manifest.parent/row['file']).resolve()
                if digest(wav)!=row['sha256'] or not row['speaker'] or not row['session'] or not row['source']:
                    raise ValueError('真人留出集需要录音校验值、说话人及会话编号')
                row['file'] = str(wav)
        ids = {r['id'] for r in rows}
        if len(ids)!=len(rows) or not rows or {c['sha256'] for c in load_cases()} & {r['sha256'] for r in rows}:
            raise ValueError('独立样本为空、编号重复或音频与 ASR100 重合')
        known = []
        for c in load_cases():
            source = c['source']
            if source['kind']=='ASCEND':
                session = re.search(r'ses(\d+)_',source['file'])
                known.append(dict(source='ASCEND',speaker=source['speaker'],session=session.group(1)))
        if args.development:
            known.extend(json.loads(s) for s in args.development.read_text().splitlines())
        def groups(items, field):
            return {(r['source'].split('/')[0].casefold(),str(r[field])) for r in items if r.get(field) is not None}
        for field in ('speaker','session'):
            if groups(known,field) & groups(rows,field):
                raise ValueError('留出集与已知开发集分组重合：'+field)
        outputs = [collect(app.resolve(),rows,temp) for app in (args.baseline,args.candidate)]
    sequence = random.Random(20261203)
    sequence.shuffle(rows)
    ballot, key = [], {}
    for i,row in enumerate(rows,1):
        code = f'R{i:03}'
        first = sequence.randrange(2)
        source_id = row['id']
        ballot.append(dict(case=code,reference=row['reference'],left=outputs[first][source_id],
                           right=outputs[1-first][source_id],left_usable='',right_usable='',
                           left_added_fact='',right_added_fact='',reason='',reviewer=''))
        key[code] = dict(source_id=source_id, speaker=row['speaker'], source=row.get('source'),
                         session=row.get('session'), audio_sha256=row['sha256'], candidate='right' if first==0 else 'left')
    with (args.out/'ballot.csv').open('w',encoding='utf-8-sig',newline='') as f:
        writer = csv.DictWriter(f,fieldnames=list(ballot[0]),lineterminator='\n')
        writer.writeheader()
        writer.writerows(ballot)
    write_json(args.out/'key.json',key)
    write_json(args.out/'environment.json',dict(baseline=digest(args.baseline/'Contents/MacOS/Yuji'),
                                                candidate=digest(args.candidate/'Contents/MacOS/Yuji')))
    summarize(args.out)


def summarize(out):
    key = json.loads((out/'key.json').read_text())
    listener_index = [{k:v for k,v in dict(case=code,**meta).items() if k!='candidate'} for code,meta in key.items()]
    write_json(out/'audio-index.json',listener_index)
    with (out/'ballot.csv').open(encoding='utf-8-sig',newline='') as f:
        rows = list(csv.DictReader(f))
    if len(rows)!=len(key) or {r['case'] for r in rows}!=set(key):
        raise ValueError('盲审表与答案键不匹配')
    reviewed = []
    for r in rows:
        if not any(r[k] for k in ('reviewer','left_usable','right_usable')):
            continue
        if not r['reviewer'].strip() or any(r[k] not in ('0','1') for k in
                    ('left_usable','right_usable','left_added_fact','right_added_fact')):
            raise ValueError(r['case']+' 需要审核者及两侧的可用性、增写事实 0/1 判断')
        side = key[r['case']]['candidate']
        other = 'left' if side=='right' else 'right'
        reviewed.append((int(r[side+'_usable']), int(r[other+'_usable']),
                         int(r[side+'_added_fact']), int(r[other+'_added_fact'])))
    n = len(reviewed)
    write_json(out/'summary.json',dict(planned=len(rows), reviewed=n, status='complete' if n==len(rows) else 'pending',
        candidate_usable=sum(v[0] for v in reviewed), baseline_usable=sum(v[1] for v in reviewed),
        candidate_added_facts=sum(v[2] for v in reviewed), baseline_added_facts=sum(v[3] for v in reviewed),
        candidate_usable_pct=100*sum(v[0] for v in reviewed)/n if n else None,
        baseline_usable_pct=100*sum(v[1] for v in reviewed)/n if n else None))


def export_audio(args):
    index = {r['source_id']:r for r in json.loads((args.out/'audio-index.json').read_text())}
    with tempfile.TemporaryDirectory() as td, zipfile.ZipFile(args.destination,'x',zipfile.ZIP_DEFLATED) as archive:
        if args.aishell:
            sources = public_panel(args.aishell,Path(td))
            archive.write(Path(__file__).resolve().parents[1]/'ChineseASR/licenses/Apache-2.0.txt','LICENSE.txt')
            archive.writestr('NOTICE.txt','AISHELL-1 test recordings by Beijing Shell Shell Technology Co., Ltd.\n'
                             'https://www.openslr.org/33/ — Apache License 2.0. Files renamed for blinded review.\n')
        else:
            sources = [dict(r,file=(args.manifest.parent/r['file']).resolve()) for r in
                       (json.loads(s) for s in args.manifest.read_text().splitlines())]
        written = set()
        for source in sources:
            row = index.get(source['id'])
            if row:
                path = Path(source['file'])
                if digest(path)!=row['audio_sha256']:
                    raise ValueError('盲审音频与已评分样本不同')
                archive.write(path,row['case']+'.wav')
                written.add(source['id'])
        if written!=set(index):
            raise ValueError('缺少盲审录音')
        archive.write(args.out/'audio-index.json','audio-index.json')


if __name__=='__main__':
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest='action',required=True)
    prep = sub.add_parser('prepare')
    data = prep.add_mutually_exclusive_group(required=True)
    data.add_argument('--aishell',type=Path)
    data.add_argument('--manifest',type=Path)
    prep.add_argument('--baseline',type=Path,required=True)
    prep.add_argument('--candidate',type=Path,required=True)
    prep.add_argument('--development',type=Path,help='额外开发集 JSONL，提供 source/speaker/session 用于查重')
    prep.add_argument('--out',type=Path,required=True)
    count = sub.add_parser('summarize')
    count.add_argument('--out',type=Path,required=True)
    audio = sub.add_parser('export-audio')
    data = audio.add_mutually_exclusive_group(required=True)
    data.add_argument('--aishell',type=Path)
    data.add_argument('--manifest',type=Path)
    audio.add_argument('--out',type=Path,required=True)
    audio.add_argument('--destination',type=Path,required=True)
    args = p.parse_args()
    if args.action=='prepare':
        prepare(args)
    elif args.action=='summarize':
        summarize(args.out)
    else:
        export_audio(args)
