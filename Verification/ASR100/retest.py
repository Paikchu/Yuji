# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["opencc-python-reimplemented==0.1.7"]
# ///
"""用冻结的 100 条录音复测语记，并导出中文结果。"""
import argparse
from datetime import datetime
import json
from pathlib import Path
import plistlib
import subprocess
import sys

from export_cases import export
from rebuild_audio import rebuild
from score import ROOT


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=Path('/Applications/语记.app'), help='待测 App 包')
    parser.add_argument('--out', type=Path, help='新的结果目录，默认按时间创建')
    parser.add_argument('--baseline', type=Path, help='同机基线目录，用于生成 comparison.md')
    parser.add_argument('--chunks', action='store_true', help='附加 v1.0.12 专用切段复放')
    parser.add_argument('--full',action='store_true',help='运行词典、无声、分段和独立编辑器中的实时会话')
    parser.add_argument('--packages',type=Path,help='可复用的 Xcode 源包目录')
    args = parser.parse_args()
    app = args.app.resolve()
    if not (app/'Contents/Info.plist').is_file():
        parser.error(f'找不到 App，请用 --app 指定安装包路径：{app}')
    if args.chunks:
        version = plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
        if version != '1.0.12':
            parser.error('--chunks 对应 v1.0.12 的切段规则，当前版本可直接运行常规听写复测')
    stamp = datetime.now().strftime('%Y%m%d-%H%M%S-%f')
    out = (args.out or ROOT.parents[1]/'.build-local/asr100/runs'/stamp).resolve()
    if out.exists():
        parser.error(f'结果目录已存在，请改用新的 --out 路径：{out}')
    print(f'结果目录  {out}', flush=True)

    audio = ROOT/'audio.zip'
    if not audio.exists():
        try:
            rebuild(audio)
        except FileExistsError:
            if not audio.is_file():
                raise
    driver = [sys.executable, str(ROOT/'run.py'), '--app', str(app), '--out', str(out)]
    status = subprocess.run(driver).returncode
    if not (out/'summary.json').is_file():
        return status or 1
    stats = json.loads((out/'summary.json').read_text())['overall']
    if status:
        export(out)
        print('本轮结果不完整，详见用例与结果.csv 和 stderr.log。', file=sys.stderr)
        return status or 1
    if args.chunks:
        subprocess.run([sys.executable, ROOT/'replay_chunks.py', '--app', app, '--run', out], check=True)
    if args.full:
        tag = 'v'+plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
        subprocess.run([sys.executable,ROOT/'functional.py','--app',app,'--source',tag,
                        '--out',out/'functional'], check=True)
        cmd = [sys.executable,ROOT/'interaction.py','--app',app,'--source',tag,
               '--work',ROOT.parents[1]/'.build-local/asr100/session-probe'/tag,'--out',out/'interaction']
        if args.packages:
            cmd += ['--packages',args.packages]
        subprocess.run(cmd,check=True)
        subprocess.run([sys.executable,ROOT/'release_placement.py','--app',app,'--out',out/'release-device'],check=True)
    export(out)
    if args.baseline:
        table = subprocess.check_output([sys.executable, ROOT/'compare.py', '--baseline', args.baseline,
                                         '--candidate', out], text=True)
        (out/'comparison.md').write_text(table)
    success = stats['status'].get('ok',0)
    print(f'{success}/100 条有非空结果，中文明细见 {out / "用例与结果.csv"}')
    return 0 if success==100 else 1


if __name__ == '__main__':
    sys.exit(main())
