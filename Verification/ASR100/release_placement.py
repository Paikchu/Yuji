"""Cross-check unmodified release entry points for field readback and microphone startup."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time

from interaction import host_app
from run import digest, unpack_inputs
from score import load_cases, quantile, write_json


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=False)
    exe = args.app.resolve()/'Contents/MacOS/Yuji'
    mic = args.out/'microphone.json'
    subprocess.run([exe,'--measure-microphone',mic,'10'],check=True,timeout=60)
    with tempfile.TemporaryDirectory() as td:
        temp = Path(td)
        sources = {r['tag']:r for r in unpack_inputs(load_cases(),temp)}
        ids = ['B074','B001','B036','B063','B086','B079']
        manifest = temp/'manifest.json'
        write_json(manifest,[sources[k] for k in ids])
        host = subprocess.Popen([host_app(temp)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            time.sleep(1)
            subprocess.run([exe,'--check-placement',manifest,args.out/'placement.json'],check=True,timeout=240)
        finally:
            host.terminate()
            host.wait()
    rows = json.loads((args.out/'placement.json').read_text())
    times = json.loads(mic.read_text())['firstAudioMs']
    write_json(args.out/'summary.json',dict(executable_sha256=digest(exe),n=len(rows),planned=len(ids),
        confirmed=sum(r['written'] for r in rows), complete=[r['tag'] for r in rows]==ids,
        mic_n=len(times), mic_p50_ms=quantile(times,.5), mic_p95_ms=quantile(times,.95)))


if __name__=='__main__':
    main()
