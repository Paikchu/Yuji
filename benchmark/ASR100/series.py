"""Collect alternating Release processes; analyze their immutable output with one scorer."""
import argparse
from pathlib import Path
import subprocess
import sys

from score import ROOT, score_run
from export_cases import export


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--candidate', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--rounds', type=int, default=5)
    parser.add_argument('--analyze-only',action='store_true',help='使用同一套规则重算已有 A01、B01 等目录')
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('至少需要一轮')
    if not args.analyze_only:
        if not args.baseline or not args.candidate:
            parser.error('采集需要两个 App')
        args.out.mkdir(parents=True, exist_ok=False)
        for index in range(1, args.rounds + 1):
            for label, app in [('A', args.baseline), ('B', args.candidate)]:
                name = f'{label}{index:02d}'
                print(f'{name}  {app}', flush=True)
                subprocess.run([sys.executable, ROOT/'run.py', '--capture-only', '--app', app,
                                '--out', args.out/name], check=True)
    runs = [[args.out/f'{label}{index:02d}' for index in range(1,args.rounds+1)] for label in ('A','B')]
    for side in runs:
        for directory in side:
            score_run(directory)
            export(directory)
    comparison = subprocess.check_output([sys.executable,ROOT/'compare.py','--baseline',*runs[0],
                                          '--candidate',*runs[1]],text=True)
    (args.out/'comparison.md').write_text(comparison)
    print(comparison)


if __name__ == '__main__':
    main()
