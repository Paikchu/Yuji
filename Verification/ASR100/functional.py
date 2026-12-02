"""Exercise the released App's dictionaries, no-speech behavior and pause boundaries."""
import argparse
from array import array
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import plistlib
import subprocess
import tarfile
import tempfile
import wave

from quality import alignment
from rebuild_audio import wav_bytes
from run import digest, identify_models, unpack_inputs
from score import ROOT, contains, hits, load_cases, pct, tokens, write_json


def pcm(path):
    with wave.open(str(path)) as src:
        return src.readframes(src.getnframes())


def write_lines(path, rows):
    path.write_text(''.join(json.dumps(r, ensure_ascii=False)+'\n' for r in rows))


def requests(cases, directory):
    entries = unpack_inputs(cases, directory)
    by_id = {entry['tag']:entry for entry in entries}
    terms = sorted({t for c in cases for t in c.get('terms', [])})
    jobs, annotations = [], {}
    arms = ('empty', 'relevant', 'with_distractors')
    for i, case in enumerate(c for c in cases if c.get('terms')):
        key = case['id']
        allowed = case['terms']
        ref = tokens(case['reference'], case)
        names = sorted(terms, key=lambda t:hashlib.sha256((key+'/'+t).encode()).digest())
        distractors = [t for t in names if not contains(ref, tokens(t,case))][:4]
        for arm in arms[i%3:] + arms[:i%3]:
            supplied = [] if arm=='empty' else list(allowed)
            if arm=='with_distractors':
                supplied = sorted(supplied + distractors, key=str.casefold)
            tag = key+'-'+arm
            jobs.append(dict(by_id[key], tag=tag, terms=supplied))
            annotations[tag] = dict(id=key, arm=arm, targets=allowed, distractors=distractors, hints=supplied)
    controls = []
    keyboard = pcm(ROOT/'fixtures/keyboard.wav')
    for name, data in [('silent-1s',bytes(32000)),('silent-6s',bytes(6*32000)),('silent-20s',bytes(20*32000)),
                       ('keyboard-first',keyboard[:3*32000]),('keyboard-last',keyboard[-3*32000:]),
                       ('keyboard-full',keyboard)]:
        target = directory/(name+'.wav')
        target.write_bytes(wav_bytes(data))
        controls.append(dict(tag=name, file=str(target), mode='dictate', rawOnly=False, terms=[]))
    seams = {}
    gold = {c['id']:c for c in cases}
    for left, right in [('B036','B037'),('B041','B044'),('B046','B048')]:
        for pause in (0, 800):
            key = f'{left}-{right}-{pause}ms'
            first, second = (pcm(Path(by_id[t]['file'])) for t in (left,right))
            path = directory/(key+'.wav')
            path.write_bytes(wav_bytes(first + bytes(32*pause) + second))
            controls.append(dict(tag=key, file=str(path), mode='dictate', rawOnly=False, terms=[]))
            seams[key] = (gold[left], gold[right], len(first)//2, pause)
    return entries, jobs, annotations, controls, seams


def keyboard_pairs(entries, temp):
    noise = array('h',pcm(ROOT/'fixtures/keyboard.wav'))
    chosen = {'B001','B011','B021','B036','B045','B074','B086'}
    jobs, specs = [], {}
    for entry in entries:
        key = entry['tag']
        if key not in chosen:
            continue
        signal = array('h',pcm(Path(entry['file'])))
        shift = int.from_bytes(hashlib.sha256(key.encode()).digest()[:4],'big') % len(noise)
        background = [noise[(shift+i)%len(noise)] for i in range(len(signal))]
        gain = math.sqrt(sum(x*x for x in signal)/(sum(x*x for x in background)*10**0.5))
        mix = [x+gain*n for x,n in zip(signal,background)]
        scale = min(1,32767/max(map(abs,mix)))
        target = temp/(key+'-keyboard.wav')
        target.write_bytes(wav_bytes(array('h',(round(x*scale) for x in mix)).tobytes()))
        for condition,path in [('clean',Path(entry['file'])),('keyboard',target)]:
            tag = 'office-'+key+'-'+condition
            jobs.append(dict(entry,tag=tag,file=str(path)))
            specs[tag] = dict(id=key,condition=condition,wav_sha256=digest(path),
                              snr_db=5 if condition=='keyboard' else None)
    return jobs, specs


def partitions(tag, entries, temp):
    repo = ROOT.parents[1]
    archive = temp/'source.tar'
    archive.write_bytes(subprocess.check_output(['git','-C',repo,'archive',tag,'Sources/Audio.swift','Vendor/libfvad']))
    with tarfile.open(archive) as tar:
        tar.extractall(temp, filter='data')
    source = temp/'Sources/Audio.swift'
    original_hash = digest(source)
    text = source.read_text()
    for anchor, suffix in [('private var analyzed = 0','private(set) var benchmarkRemoved = 0'),
                           ('samples.removeFirst(cut)','benchmarkRemoved += cut'),
                           ('samples.removeFirst(silence)','benchmarkRemoved += silence')]:
        if text.count(anchor)!=1:
            raise ValueError('该版本切段器需要匹配的观测点：'+anchor)
        text = text.replace(anchor, anchor+'\n      '+suffix)
    source.write_text(text)
    lib = temp/'Vendor/libfvad'
    (temp/'module.modulemap').write_text(f'module CFVAD {{ header "{lib}/include/fvad.h" export * }}\n')
    objects = []
    for f in sorted((lib/'src').rglob('*.c')):
        obj = temp/(f.stem+'.o')
        subprocess.run(['xcrun','clang','-O2','-I',lib/'include','-c',f,'-o',obj], check=True)
        objects.append(obj)
    binary = temp/'segments'
    subprocess.run(['xcrun','swiftc','-O','-parse-as-library','-I',temp,source,ROOT/'Segments.swift',
                    *objects,'-o',binary], check=True)
    manifest = temp/'segments.json'
    write_json(manifest, entries)
    data = [json.loads(line) for line in subprocess.check_output([binary, manifest]).splitlines()]
    if [r['id'] for r in data] != [e['tag'] for e in entries]:
        raise ValueError('分段记录不完整')
    return original_hash, data


def boundary(a, b, hypothesis):
    ref = tokens(a['reference'],a) + tokens(b['reference'],b)
    context = dict(equivalents={**a.get('equivalents',{}), **b.get('equivalents',{})})
    path = alignment(ref,tokens(hypothesis,context))
    seam = len(tokens(a['reference'],a))
    index = drops = repeats = insertions = 0
    for op, token, word in path:
        if seam-3 <= index < seam+3:
            drops += op=='D'
            if op=='I':
                insertions += 1
                repeats += word in ref[max(0,index-3):index]
        index += bool(token)
    return dict(window_deletions=drops, window_insertions=insertions, nearby_repeated_insertions=repeats)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--source', required=True, help='对应发布包的 Git 标签或提交')
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    cases = load_cases()
    by_id = {c['id']:c for c in cases}
    app = args.app.resolve()
    binary = app/'Contents/MacOS/Yuji'
    version = plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    commit = subprocess.check_output(['git','-C',ROOT,'rev-parse',args.source+'^{commit}'],text=True).strip()
    expected = subprocess.check_output(['git','-C',ROOT,'rev-parse','v'+version+'^{commit}'],text=True).strip()
    if commit!=expected:
        raise ValueError('发布包版本与复放源码不符')
    with tempfile.TemporaryDirectory() as td:
        temp = Path(td)
        base, jobs, annotations, controls, seams = requests(cases, temp)
        office, pairs = keyboard_pairs(base,temp)
        source_hash, cuts = partitions(commit, base+controls, temp)
        write_lines(args.out/'segments.jsonl', cuts)
        manifest = temp/'manifest.json'
        write_json(manifest, jobs+controls+office)
        records = [json.loads(s) for s in subprocess.check_output([binary,'--evaluate',manifest]).splitlines()]
        if [r['tag'] for r in records]!=[j['tag'] for j in jobs+controls+office]:
            raise ValueError('实验输出不完整')
    cut_map = {r['id']:r for r in cuts}
    dictionary, negative, boundaries, office_rows = [], [], [], []
    for rec in records:
        key = rec['tag']
        rec.pop('file')
        if key in annotations:
            row = dict(annotations[key], **rec)
            c = by_id[row['id']]
            for stage, field in [('raw','raw'),('final','text')]:
                seq = tokens(rec[field],c)
                expected_terms = row['targets']
                if stage=='final' and c.get('final_reference') is not None:
                    expected_terms = hits(expected_terms,tokens(c['final_reference'],c),c)
                row[stage+'_targets'] = expected_terms
                row[stage+'_hits'] = hits(expected_terms,seq,c)
                row[stage+'_false'] = hits(row['distractors'],seq,c)
            dictionary.append(row)
        elif key in pairs:
            spec = pairs[key]
            c = by_id[spec['id']]
            ref = tokens(c['reference'],c)
            edits = sum(op!='=' for op,_,_ in alignment(ref,tokens(rec['raw'],c)))
            office_rows.append(dict(**rec,**spec,edits=edits,units=len(ref),empty=not rec['raw'].strip()))
        elif key in seams:
            a,b,frame,pause = seams[key]
            boundaries.append(dict(**rec, join_frame=frame, pause_ms=pause, parts=cut_map[key]['parts'],
                                   **boundary(a,b,rec['raw'])))
        else:
            negative.append(dict(**rec, expected='empty', emitted=bool(rec['raw'].strip() or rec['text'].strip())))
    write_lines(args.out/'dictionary.jsonl',dictionary)
    write_lines(args.out/'no-speech.jsonl',negative)
    write_lines(args.out/'boundaries.jsonl',boundaries)
    write_lines(args.out/'keyboard-pairs.jsonl',office_rows)
    stats = {}
    for arm in ('empty','relevant','with_distractors'):
        subset = [r for r in dictionary if r['arm']==arm]
        stats[arm] = dict(n=len(subset))
        for stage in ('raw','final'):
            tp = sum(len(r[stage+'_hits']) for r in subset)
            fp = sum(len(r[stage+'_false']) for r in subset)
            gold = sum(len(r[stage+'_targets']) for r in subset)
            absent = sum(len(r['distractors']) for r in subset)
            stats[arm][stage] = dict(hits=tp,targets=gold,false_insertions=fp,absent_opportunities=absent,
                                     recall_pct=pct(tp,gold),closed_list_precision_pct=pct(tp,tp+fp),
                                     false_insertion_pct=pct(fp,absent))
    office_stats = {}
    for condition in ('clean','keyboard'):
        subset = [r for r in office_rows if r['condition']==condition]
        office_stats[condition] = {k:sum(r[k] for r in subset) for k in ('edits','units','empty')}
        office_stats[condition]['n'] = len(subset)
    write_json(args.out/'summary.json',dict(version=version, source_commit=commit, executable_sha256=digest(binary),
               models=identify_models(app), audio_source_sha256=source_hash, dictionary=stats,
               keyboard_pairs=office_stats, driver_sha256=digest(Path(__file__)), segment_probe_sha256=digest(ROOT/'Segments.swift'),
               no_speech=dict(n=len(negative), false_outputs=sum(r['emitted'] for r in negative)),
               segment_counts=dict(Counter(len(r['parts']) for r in cuts if r['id'] in by_id)),
               seams=boundaries))


if __name__=='__main__':
    main()
