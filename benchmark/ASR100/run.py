"""Run the published Yuji executable on exactly the 100 frozen dictation cases (macOS)."""
import argparse
import csv
import ctypes
import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import selectors
import subprocess
import sys
import tempfile
import time
import wave
import zipfile

from score import ROOT, RULES, load_cases, score_run, write_json

INTERVAL = 0.025
PROFILE = 'file-dictate-empty-lexicon-v2'
RELEASE_PIPELINES = {
    'cd5cd3e50e48ec655363e7d8485c4670e6ec788df2b67057a08450959b05ed9c':
        'whole-file ASR, conditional writer (v1.0.12)',
    'f6cde44aaa5440dfdb3a5849768811c6c7831f5edc51d6cd5067d6da2b1ef1c0':
        '100 ms file replay, WebRTC VAD, speech classification, prompted writer (v1.0.13)',
}
CPU = ctypes.c_double * 2
MEMORY = ctypes.c_uint64 * 3


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def identify_models(app):
    resources = app/'Contents/Resources'
    support = Path.home()/'Library/Application Support/Yuji'
    inv_path = resources/'YujiModels.json'
    inventory = json.loads(inv_path.read_bytes())['files']
    inventory_id = digest(inv_path)
    embedded = resources/'Models'
    default = embedded if (embedded/'Speech/model.safetensors').exists() else support/'ModelSets'/inventory_id
    selection = support/'selected-models.json'
    chosen = json.loads(selection.read_bytes()) if selection.exists() else {}
    models = {}
    for role in ('Speech','Writer'):
        folder = support/'Models'/chosen[role] if role in chosen else default/role
        hashes = {p.name:digest(p) for p in sorted(folder.iterdir()) if p.is_file() and not p.name.startswith('.')}
        expected = {Path(f['path']).name:f['sha256'] for f in inventory if f['path'].startswith(role+'/')}
        url = next((f['url'] for f in inventory if f['path'].startswith(role+'/') and 'url' in f), '')
        matches = bool(expected) and all(hashes.get(k)==v for k,v in expected.items())
        models[role] = dict(selection=chosen.get(role, 'bundle-default'), files=hashes,
                            matches_release=matches, release_source=url.rsplit('/',1)[0] if matches else None)
    return models


def unpack_inputs(cases, temp):
    # Keep gold, term annotations and personal dictionary out of the App's input.
    entries = []
    with zipfile.ZipFile(ROOT/'audio.zip') as z:
        if sorted(z.namelist()) != sorted(c['id']+'.wav' for c in cases) or len(cases)!=100:
            raise ValueError('音频和用例清单不匹配')
        for c in cases:
            name = c['id'] + '.wav'
            wav = z.read(name)
            if hashlib.sha256(wav).hexdigest() != c['sha256']:
                raise ValueError(f'{name} 音频校验失败')
            with wave.open(io.BytesIO(wav),'rb') as f:
                if (f.getnchannels(),f.getsampwidth(),f.getframerate(),f.getnframes()) != (1,2,16000,c['frames']):
                    raise ValueError(f'{name} PCM 参数不符')
            path = temp/name
            path.write_bytes(wav)
            entries.append(dict(tag=c['id'], file=str(path), mode='dictate', terms=[], rawOnly=False))
    return entries


def monitor(binary, manifest, order, folder, probe, timeout):
    raw_cpu, raw_memory = CPU(), MEMORY()
    previous_wall = previous_cpu = 0.0
    peak_rss = peak_footprint = lifetime_peak = 0
    index = 0
    buffer = b''
    timed_out = False
    with ((folder/'predictions.jsonl').open('w') as records, (folder/'samples.csv').open('w',newline='') as sf,
          (folder/'stderr.log').open('w') as stderr, selectors.DefaultSelector() as selector):
        samples = csv.writer(sf)
        samples.writerow(['wall_s','case_id','user_s','system_s','rss_bytes','footprint_bytes','lifetime_peak_bytes'])
        start = time.monotonic()
        proc = subprocess.Popen([binary,'--evaluate',manifest], stdout=subprocess.PIPE, stderr=stderr, bufsize=0)
        selector.register(proc.stdout, selectors.EVENT_READ)
        sample_count = 0

        def snapshot():
            nonlocal peak_rss, peak_footprint, lifetime_peak, sample_count
            wall = time.monotonic()-start
            if probe.sample_process(proc.pid, raw_cpu, raw_memory) == 0:
                peak_rss = max(peak_rss, raw_memory[0])
                peak_footprint = max(peak_footprint, raw_memory[1])
                lifetime_peak = max(lifetime_peak, raw_memory[2])
                current = order[index] if index<len(order) else 'exit'
                samples.writerow([round(wall,6), current, *[round(v,6) for v in raw_cpu], *raw_memory])
                sample_count += 1
            return wall, sum(raw_cpu)

        try:
            next_sample = time.monotonic()
            while selector.get_map():
                events = selector.select(max(0.0,next_sample-time.monotonic()))
                wall, cpu = snapshot()
                next_sample = time.monotonic()+INTERVAL
                if wall-previous_wall>timeout and not timed_out:
                    proc.kill()
                    timed_out = True
                if not events:
                    continue
                data = os.read(proc.stdout.fileno(), 65536)
                if not data:
                    selector.unregister(proc.stdout)
                    break
                buffer += data
                while b'\n' in buffer:
                    line, buffer = buffer.split(b'\n', 1)
                    rec = json.loads(line)
                    if index>=len(order) or rec['tag']!=order[index]:
                        raise ValueError('App 返回了错误的用例顺序或重复行')
                    rec.update(order=index+1, file=Path(rec['file']).name, window_s=wall-previous_wall,
                               cpu_s=cpu-previous_cpu, rss_peak_bytes=peak_rss, footprint_peak_bytes=peak_footprint)
                    records.write(json.dumps(rec, ensure_ascii=False)+'\n')
                    records.flush()
                    index += 1
                    previous_wall, previous_cpu = wall,cpu
                    peak_rss, peak_footprint = raw_memory[:2]
                    if index%25==0:
                        print(f'{index}/{len(order)}',flush=True)
            if buffer:
                raise ValueError('App 输出最后一行不完整')
            snapshot()  # The kernel high-water mark also covers peaks between samples.
            _, status, usage = os.wait4(proc.pid,0)
            proc.returncode = os.waitstatus_to_exitcode(status)
            wall = time.monotonic()-start
        finally:
            proc.stdout.close()
            if proc.returncode is None:
                proc.kill()
                proc.wait()
    cpu_s = usage.ru_utime+usage.ru_stime
    return dict(exit_code=proc.returncode, timeout=timed_out, outputs=index, complete=index==len(order) and proc.returncode==0,
                wall_s=wall, cpu_user_s=usage.ru_utime, cpu_system_s=usage.ru_stime, cpu_s=cpu_s,
                avg_cpu_pct=100*cpu_s/wall, peak_rss_bytes=usage.ru_maxrss, peak_footprint_bytes=lifetime_peak,
                samples=sample_count, sample_interval_ms=INTERVAL*1000)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True,help='新建的结果目录')
    parser.add_argument('--timeout',type=float,default=240,help='单条长时间无输出的超时秒数')
    parser.add_argument('--capture-only',action='store_true',help='仅采集原始数据，随后使用同一评分器离线计分')
    args=parser.parse_args()
    app = args.app.resolve()
    with (app/'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    binary = app/'Contents/MacOS'/info['CFBundleExecutable']
    cases = load_cases()
    cases.sort(key=lambda c:(c['id']!='B074',hashlib.sha256(('asr100-v1/'+c['id']).encode()).digest()))
    order = [c['id'] for c in cases]
    executable_hash = digest(binary)
    env = dict(profile=PROFILE, rules=None if args.capture_only else RULES,
               pipeline=RELEASE_PIPELINES.get(executable_hash, 'app-defined; inspect executable source'),
               warmup='first case B074, fresh process, OS file cache uncontrolled', dictionary='empty',
               bundle=info['CFBundleIdentifier'], version=info['CFBundleShortVersionString'],
               build=info['CFBundleVersion'], executable_sha256=executable_hash, models=identify_models(app),
               os=command('sw_vers','-productVersion'), os_build=command('sw_vers','-buildVersion'),
               hardware=command('sysctl','-n','hw.model'), chip=command('sysctl','-n','machdep.cpu.brand_string'),
               logical_cpus=os.cpu_count(), ram_bytes=int(command('sysctl','-n','hw.memsize')), order=order,
               manifest_sha256=digest(ROOT/'cases.jsonl'), audio_zip_sha256=digest(ROOT/'audio.zip'),
               score_sha256=None if args.capture_only else digest(ROOT/'score.py'),
               runner_sha256=digest(Path(__file__)), probe_sha256=digest(ROOT/'probe.c'))
    with tempfile.TemporaryDirectory(prefix='yuji-asr100-') as td:
        temp = Path(td)
        manifest = temp/'inputs.json'
        write_json(manifest,unpack_inputs(cases,temp))
        lib = temp/'probe.dylib'
        subprocess.run(['xcrun','clang','-O2','-dynamiclib',ROOT/'probe.c','-o',lib],check=True)
        probe = ctypes.CDLL(str(lib))
        probe.sample_process.argtypes=[ctypes.c_int,ctypes.POINTER(ctypes.c_double),ctypes.POINTER(ctypes.c_uint64)]
        args.out.mkdir(parents=True,exist_ok=False)
        env.update(start_utc=datetime.datetime.now(datetime.UTC).isoformat(), loadavg_before=os.getloadavg(),
                   power=command('pmset','-g','batt').splitlines()[0], thermal_before=command('pmset','-g','therm'))
        write_json(args.out/'environment.json',env)
        result = monitor(binary,manifest,order,args.out,probe,args.timeout)
        result['loadavg_after'] = os.getloadavg()
        result['thermal_after'] = command('pmset','-g','therm')
        write_json(args.out/'resources.json',result)
    if args.capture_only:
        return 0 if result['complete'] and not result['timeout'] and result['peak_footprint_bytes'] else 1
    stats=score_run(args.out)
    print(json.dumps(dict(completed=result['outputs'], accuracy_pct=stats['overall']['accuracy_pct'],
                          wall_s=result['wall_s']), ensure_ascii=False))
    return 0 if result['complete'] and result['samples'] and result['peak_footprint_bytes']>0 else 1


if __name__=='__main__':
    sys.exit(main())
