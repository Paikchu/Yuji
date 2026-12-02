"""Diagnose the v1.0.12 microphone chunking policy using the unchanged published ASR binary."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import wave

from run import digest, unpack_inputs
from score import ROOT, load_cases, errors, tokens, write_json

# Poll cadence and the short/silent gates in ChunkReplay.swift are matched to this Session.swift.
RELEASE = '48217469c70f52162bb853824c5d05c37b944c28'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run',type=Path,required=True)
    parser.add_argument('--app',type=Path,required=True)
    args=parser.parse_args()
    info=plistlib.loads((args.app/'Contents/Info.plist').read_bytes())
    binary=(args.app/'Contents/MacOS'/info['CFBundleExecutable']).resolve()
    env=json.loads((args.run/'environment.json').read_text())
    if info['CFBundleShortVersionString']!='1.0.12' or digest(binary)!=env['executable_sha256']:
        raise ValueError('此复放器只验证 1.0.12 的切段协议，且两条路径必须使用同一可执行文件')
    cases={c['id']:c for c in load_cases()}
    full={p['tag']:p for p in map(json.loads,(args.run/'predictions.jsonl').read_text().splitlines())}
    if set(full)!=set(cases):
        raise ValueError('需要完整的整段识别结果')
    with tempfile.TemporaryDirectory(prefix='yuji-chunks-') as td:
        temp=Path(td)
        entries=unpack_inputs(list(cases.values()),temp)
        manifest=temp/'input.json'
        write_json(manifest,entries)
        source=temp/'Audio.swift'
        source.write_bytes(subprocess.check_output(['git','-C',ROOT,'show',RELEASE+':Sources/Audio.swift']))
        helper=temp/'partition'
        subprocess.run(['xcrun','swiftc','-O','-parse-as-library',source,ROOT/'ChunkReplay.swift','-o',helper],check=True)
        partitions=json.loads(subprocess.check_output([helper,manifest]))
        jobs=[]
        parts_by_id={r['tag']:r['parts'] for r in partitions}
        for entry in entries:
            key=entry['tag']
            parts=parts_by_id[key]
            with wave.open(entry['file'],'rb') as src:
                if sum(p['frames'] for p in parts)!=src.getnframes():
                    raise ValueError(key+' 分段覆盖不完整')
                for i,part in enumerate(parts):
                    if not part['voiced']:
                        continue
                    part_key=f'{key}.{i+1}'
                    target=temp/(part_key+'.wav')
                    src.setpos(part['start'])
                    with wave.open(str(target),'wb') as f:
                        f.setparams(src.getparams())
                        f.writeframes(src.readframes(part['frames']))
                    jobs.append(dict(tag=part_key,file=str(target),mode='dictate',rawOnly=True,terms=[]))
        write_json(manifest,jobs)
        raw=subprocess.check_output([binary,'--evaluate',manifest],timeout=1800)
        predictions=[json.loads(line) for line in raw.splitlines()]
        if [r['tag'] for r in predictions] != [j['tag'] for j in jobs]:
            raise ValueError('分段输出缺失或失序')
        predicted={r['tag']:r for r in predictions}
        results=[]
        for key in env['order']:
            c=cases[key]
            parts=parts_by_id[key]
            recs=[]
            for i,part in enumerate(parts):
                if part['voiced']:
                    rec=predicted[f'{key}.{i+1}']
                    if abs(rec['audio_s']-part['frames']/16000)>1/16000:
                        raise ValueError(key+' 分段秒数不符')
                    part.update(raw=rec['raw'],asr_s=rec['asr_s'])
                    recs.append(rec)
            text=' '.join(r['raw'] for r in recs if r['raw'])
            ref=tokens(c['reference'],c)
            results.append(dict(id=key,units=len(ref),parts=parts,segmented=text,whole=full[key]['raw'],
                                whole_edits=errors(ref,tokens(full[key]['raw'],c))[0],
                                segmented_edits=errors(ref,tokens(text,c))[0],asr_s=sum(r['asr_s'] for r in recs)))
    out=args.run/'chunks'
    out.mkdir(exist_ok=False)
    (out/'cases.jsonl').write_text(''.join(json.dumps(r,ensure_ascii=False)+'\n' for r in results))
    def stats(rows):
        n=sum(r['units'] for r in rows)
        return dict(cases=len(rows),units=n,whole_edits=sum(r['whole_edits'] for r in rows),
                    chunked_edits=sum(r['segmented_edits'] for r in rows),
                    whole_mer_pct=100*sum(r['whole_edits'] for r in rows)/n if n else None,
                    chunked_mer_pct=100*sum(r['segmented_edits'] for r in rows)/n if n else None,
                    better=sum(r['segmented_edits']<r['whole_edits'] for r in rows),
                    worse=sum(r['segmented_edits']>r['whole_edits'] for r in rows),
                    same=sum(r['segmented_edits']==r['whole_edits'] for r in rows),
                    chunked_asr_s=sum(r['asr_s'] for r in rows))
    summary=dict(source_commit=RELEASE,executable_sha256=digest(binary), chunks_evaluated=len(jobs),
                 all=stats(results),split=stats([r for r in results if len(r['parts'])>1]),
                 single=stats([r for r in results if len(r['parts'])==1]))
    write_json(out/'summary.json',summary)
    print(json.dumps(summary['split']))


if __name__=='__main__':
    main()
