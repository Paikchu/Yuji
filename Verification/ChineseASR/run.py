# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["pyarrow==20.0.0", "jieba==0.42.1", "editdistance==0.8.1", "opencc-python-reimplemented==0.1.7"]
# ///
"""Evaluate the official test split locally. Empty transcripts remain in every denominator."""
import argparse
from collections import defaultdict
import fcntl
import hashlib
import io
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
import wave

import editdistance
import pyarrow.parquet as pq


SETS = {
    'aishell': ('https://huggingface.co/datasets/hf-audio/open-asr-leaderboard-multilingual-datasets/resolve/fe1a37252229ee76ae742d62657bd13be1671ad3/data/aishell1/zh_test.parquet',
                '8ea99d4855129d8f813e8a309552aebcb0c57f36380053d20493957c3824ddd6', 7176),
    'ascend': ('https://huggingface.co/datasets/CAiRE/ASCEND/resolve/737e9800ae31be9932ba8464c80366559bd28424/main/test-00000-of-00001.parquet',
               'a4c81d2b5ed6124f052089a695972808c16e0ce0c365ec9773c5d1a8fcf043a7', 1315),
}
SCORERS = {
    'aishell': ('wenet_wer.py', 'https://raw.githubusercontent.com/wenet-e2e/wenet/be6ad97fdb512589df113042f7ff3a29d392fb38/tools/compute-wer.py', 'df2368be7d0f41ef57a5f767e07bf83dd769ec1cf048ba945c5c60cedc445e8b'),
    'ascend': ('ascend_utils.py', 'https://raw.githubusercontent.com/HLTCHKUST/ASCEND/8c50c2e2c65f8555eb1d7655310dd585dc1f6710/utils.py', 'fb70e35cf1f350adfd5e64c76cd319b4c5543b6cf39edfed15749560e3b82f7d'),
}
WHISPER_SHA = '60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe'


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def asset(cache, name, url, sha):
    path = cache/name
    if not path.exists():
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as f:
            tmp = Path(f.name)
        try:
            subprocess.run(['curl', '-fsSL', '--retry', '3', url, '-o', tmp], check=True)
            if digest(tmp) != sha:
                raise ValueError(f'校验失败 {name}')
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)
    if digest(path) != sha:
        raise ValueError(f'校验失败 {path}')
    return path


def tokenizers(dataset, path):
    source = runpy.run_path(str(path))
    if dataset == 'aishell':
        return {'cer': lambda s: source['normalize'](source['characterize'](s), set(), False)}
    punctuation = re.compile('[' + re.escape(''.join(source['CHARS_TO_IGNORE'])) + ']')
    def clean(s):
        return punctuation.sub('', s).lower()
    return {kind: lambda s, fun=source['tokenize_for_' + kind]: fun(clean(s))
            for kind in ('mer', 'cer')}


def metadata(item, dataset):
    if dataset == 'aishell':
        path = Path(item['file_name'])
        return dict(id=path.stem, speaker=path.parent.name, language='zh', reference=item['text'])
    return dict(id=item['id'], speaker=str(item['original_speaker_id']), session=item['session_id'],
                language=item['language'], reference=item['transcription'])


def anchor_ids(parquet, dataset):
    columns = ['file_name', 'text'] if dataset == 'aishell' else [
        'id', 'original_speaker_id', 'session_id', 'language', 'transcription']
    strata = defaultdict(list)
    for row in parquet.read(columns=columns).to_pylist():
        m = metadata(row, dataset)
        strata[m['speaker'], m['language']].append(m['id'])
    def rank(key):
        return hashlib.sha256(('chinese-asr-anchor-v1/' + key).encode()).digest()
    return {key for ids in strata.values() for key in sorted(ids, key=rank)[:8]}


def infer(binary, jobs, temp, model):
    if model:
        command = [binary, '-m', model, '-l', 'auto', '-nt', '-np', '-otxt']
        for job in jobs:
            command.extend(['-f', job['file']])
        subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return [dict(tag=j['tag'], raw=Path(j['file']+'.txt').read_text().strip()) for j in jobs]
    manifest = temp/'requests.json'
    manifest.write_text(json.dumps(jobs))
    lines = subprocess.check_output([binary, '--evaluate', manifest]).splitlines()
    return [json.loads(line) for line in lines]


def summary(rows, metrics):
    data = dict(n=len(rows), empty=sum(not r['raw'].strip() for r in rows),
                audio_s=sum(r['audio_s'] for r in rows), speakers=len({r['speaker'] for r in rows}))
    for name in metrics:
        edits = sum(r[name+'_edits'] for r in rows)
        units = sum(r[name+'_units'] for r in rows)
        data[name] = dict(edits=edits, units=units, pct=100*edits/units if units else None)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--set', choices=SETS, required=True)
    parser.add_argument('--cache', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    engine = parser.add_mutually_exclusive_group(required=True)
    engine.add_argument('--app', type=Path)
    engine.add_argument('--whisper-model', type=Path)
    parser.add_argument('--anchor-only', action='store_true')
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    args.out.mkdir(parents=True, exist_ok=True)
    corpus_url, corpus_sha, expected_size = SETS[args.set]
    path = asset(args.cache, args.set+'-test.parquet', corpus_url, corpus_sha)
    scorer_name, scorer_url, scorer_sha = SCORERS[args.set]
    scorers = tokenizers(args.set, asset(args.cache, scorer_name, scorer_url, scorer_sha))
    parquet = pq.ParquetFile(path)
    if parquet.metadata.num_rows != expected_size:
        raise ValueError('测试集大小不符')
    anchors = anchor_ids(parquet, args.set)
    binary = (args.app/'Contents/MacOS/Yuji').resolve() if args.app else Path(shutil.which('whisper-cli'))
    env = dict(dataset=args.set, split='test', parquet_sha256=corpus_sha, scorer_sha256=scorer_sha,
               source=corpus_url, scorer_source=scorer_url, anchor_only=args.anchor_only,
               runner_sha256=digest(Path(__file__)), executable_sha256=digest(binary),
               engine='Yuji --evaluate rawOnly, empty dictionary' if args.app else 'whisper.cpp base multilingual, language auto')
    if args.whisper_model:
        if digest(args.whisper_model) != WHISPER_SHA:
            raise ValueError('需要锁定的多语言 Whisper base 权重')
        env['model_sha256'] = WHISPER_SHA
    else:
        import plistlib
        import sys
        sys.path.insert(0, str(Path(__file__).resolve().parents[1]/'ASR100'))
        from run import identify_models
        env['models'] = identify_models(args.app.resolve())
        env['version'] = plistlib.loads((args.app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    env_file = args.out/'environment.json'
    if env_file.exists() and json.loads(env_file.read_text()) != env:
        raise ValueError('续跑条件已改变，请使用不同结果目录')
    env_file.write_text(json.dumps(env, ensure_ascii=False, indent=2)+'\n')
    batches = args.out/'batches'
    batches.mkdir(exist_ok=True)
    for index, batch in enumerate(parquet.iter_batches(batch_size=96)):
        part = batches/f'{index:04d}.jsonl'
        if part.exists():
            continue
        rows = []
        with tempfile.TemporaryDirectory(dir=args.cache) as work:
            temp = Path(work)
            jobs = []
            for item in batch.to_pylist():
                row = metadata(item, args.set)
                row['anchor'] = row['id'] in anchors
                if args.anchor_only and not row['anchor']:
                    continue
                data = item['audio']['bytes']
                with wave.open(io.BytesIO(data)) as wav:
                    if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate()) != (1, 2, 16000):
                        raise ValueError(row['id']+' 音频格式变化')
                    row['audio_s'] = wav.getnframes()/16000
                audio = temp/(row['id']+'.wav')
                audio.write_bytes(data)
                jobs.append(dict(tag=row['id'], file=str(audio), mode='dictate', rawOnly=True, terms=[]))
                rows.append(row)
            with (args.cache/'device.lock').open('a') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                results = infer(binary, jobs, temp, args.whisper_model) if jobs else []
            if [v['tag'] for v in results] != [v['id'] for v in rows]:
                raise ValueError('缺行、重行或失序')
            for row, output in zip(rows, results):
                row['raw'] = output['raw']
                for name, tokenize in scorers.items():
                    reference = tokenize(row['reference'])
                    row[name+'_units'] = len(reference)
                    row[name+'_edits'] = editdistance.eval(reference, tokenize(row['raw']))
        pending = part.with_suffix('.pending')
        pending.write_text(''.join(json.dumps(r, ensure_ascii=False)+'\n' for r in rows))
        pending.replace(part)
        print(f'{args.set} batch {index+1}/{(expected_size+95)//96}', flush=True)
    rows = [json.loads(s) for p in sorted(batches.glob('*.jsonl')) for s in p.read_text().splitlines()]
    if len(rows) != (len(anchors) if args.anchor_only else expected_size) or len({r['id'] for r in rows}) != len(rows):
        raise ValueError('测试集分母不完整')
    stats = dict(overall=summary(rows, scorers), anchor=summary([r for r in rows if r['anchor']], scorers),
                 language={lang:summary([r for r in rows if r['language']==lang], scorers)
                           for lang in sorted({r['language'] for r in rows})},
                 speaker={speaker:summary([r for r in rows if r['speaker']==speaker], scorers)
                          for speaker in sorted({r['speaker'] for r in rows})})
    (args.out/'summary.json').write_text(json.dumps(stats, ensure_ascii=False, indent=2)+'\n')
    print(json.dumps(stats['overall']))


if __name__ == '__main__':
    main()
