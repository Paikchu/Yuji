"""Pace frozen PCM through the tagged production session and confirm its draft in a dedicated editor."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time

from run import digest, unpack_inputs
from score import ROOT, load_cases, quantile, write_json

TRIALS = ('B074','B001','B011','B036','B063','B081','B015','B039','B065','B076','B086',
          'B021','B048','B093','B079','B069','B084','B028','B044','B077','B095')

MAIN = '''import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
  do {
    let args = CommandLine.arguments
    guard AXIsProcessTrusted(), let pid = Int32(args[2]), let host = NSRunningApplication(processIdentifier:pid),
          host.bundleIdentifier == "local.yuji.acceptance" else { throw VoiceError("辅助功能或专用验收窗口不可用") }
    try await VoiceApp().benchmark(URL(fileURLWithPath:args[1]), host:host, database:URL(fileURLWithPath:args[3]))
    exit(0)
  } catch { fputs(error.localizedDescription + "\\n", stderr); exit(1) }
}
app.run()
'''


def instrument(path, replacements):
    value = path.read_text()
    for old, new in replacements:
        if value.count(old)!=1:
            raise ValueError(f'{path.name} 的发布源码观测点不匹配：{old}')
        value = value.replace(old,new)
    path.write_text(value)


def build(commit, app, work, packages):
    repo = ROOT.parents[1]
    source = work/'tagged-source'
    source.mkdir(exist_ok=True)
    archive = subprocess.check_output(['git','-C',repo,'archive',commit,'Sources','Support','Vendor','Yuji.xcodeproj'])
    subprocess.run(['tar','-xf','-','-C',source],input=archive,check=True)
    swift = source/'Sources'
    (swift/'main.swift').write_text(MAIN)
    instrument(swift/'Audio.swift', [('func begin(_ stream: AudioStream, _ completion: @escaping (Error?) -> Void) {',
        'func begin(_ stream: AudioStream, _ completion: @escaping (Error?) -> Void) {\n'
        '    if CommandLine.arguments.count == 4 { completion(nil); return }')])
    # Keep all accessibility access inside this exact host PID, even if foreground focus changes.
    instrument(swift/'Target.swift', [(') -> EditTarget? {\n    guard AXIsProcessTrusted()',
        ') -> EditTarget? {\n    guard application?.processIdentifier == Int32(CommandLine.arguments[2]) else { return nil }\n'
        '    guard AXIsProcessTrusted()')])
    session = swift/'Session.swift'
    # Newer sessions carry translation status alongside the draft text.
    draft = 'draft.text' if 'try await self.deliver(draft.text, record: record, learn: mode' in session.read_text() else 'text'
    handoff = f'try await self.deliver({draft}, record: record, learn: mode'
    instrument(session, [
        ('let sourceText = raw.text','let sourceText = raw.text\n      SessionProbe.rawTime = now(); SessionProbe.raw = sourceText'),
        (handoff, f'SessionProbe.draftTime = now(); SessionProbe.draft = {draft}\n        {handoff}'),
        ('delivery = try await DraftDelivery.deliver(text)','delivery = try await DraftDelivery.deliver(text, clipboard: SessionProbe.fallback)'),
        ('overlay.finish(delivery','SessionProbe.record(delivery)\n    overlay.finish(delivery'),
        ('guard working == id else { return }','guard working == id else { return }\n        SessionProbe.failure = error.localizedDescription'),
    ])
    with (swift/'Session.swift').open('a') as f:
        f.write('\n'+(ROOT/'SessionProbe.swift').read_text())
    derived = work/'derived'
    cmd = ['xcodebuild','-quiet','-project',source/'Yuji.xcodeproj','-scheme','Yuji','-configuration','Release',
           '-destination','platform=macOS,arch=arm64','-derivedDataPath',derived,'-jobs','4']
    if packages:
        cmd += ['-clonedSourcePackagesDirPath',packages.resolve(),'-onlyUsePackageVersionsFromResolvedFile']
    subprocess.run(cmd+['build'],check=True)
    built = derived/'Build/Products/Release/Yuji.app/Contents/MacOS/Yuji'
    target = work/'SessionProbe.app'
    subprocess.run(['ditto',app,target],check=True)
    shutil.copy2(built,target/'Contents/MacOS/Yuji')
    info = target/'Contents/Info.plist'
    data = plistlib.loads(info.read_bytes())
    data['CFBundleIdentifier'] = 'local.yuji.benchmark.session'
    info.write_bytes(plistlib.dumps(data))
    subprocess.run(['codesign','--force','--sign','-',target],check=True)
    return target/'Contents/MacOS/Yuji'


def host_app(work):
    contents = work/'AcceptanceHost.app/Contents'
    (contents/'MacOS').mkdir(parents=True,exist_ok=True)
    (contents/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier='local.yuji.acceptance',
        CFBundleExecutable='AcceptanceHost', CFBundlePackageType='APPL')))
    exe = contents/'MacOS/AcceptanceHost'
    subprocess.run(['swiftc', ROOT.parents[1]/'Verification/AcceptanceHost.swift', '-o',exe],check=True)
    subprocess.run(['codesign','--force','--sign','-',contents.parent],check=True)
    return exe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--source',required=True)
    parser.add_argument('--work',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--packages',type=Path)
    parser.add_argument('--build-only',action='store_true')
    args = parser.parse_args()
    app, work = args.app.resolve(), args.work.resolve()
    work.mkdir(parents=True,exist_ok=True)
    version = plistlib.loads((app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    def revision(ref):
        return subprocess.check_output(['git','-C',ROOT,'rev-parse',ref+'^{commit}'],text=True).strip()
    commit = revision(args.source)
    if commit != revision('v'+version):
        raise ValueError('发布包版本与源码不符')
    identity = dict(commit=commit, released_executable=digest(app/'Contents/MacOS/Yuji'),
                    driver=digest(Path(__file__)), swift_probe=digest(ROOT/'SessionProbe.swift'))
    stamp = work/'built.json'
    probe = work/'SessionProbe.app/Contents/MacOS/Yuji'
    if not stamp.exists() or json.loads(stamp.read_text())!=identity or not probe.exists():
        build(commit, app, work, args.packages)
        write_json(stamp,identity)
    if args.build_only:
        return
    host_binary = host_app(work)
    args.out.mkdir(parents=True,exist_ok=False)
    with tempfile.TemporaryDirectory() as td:
        temp = Path(td)
        inputs = {r['tag']:r for r in unpack_inputs(load_cases(),temp)}
        manifest = temp/'trials.json'
        write_json(manifest,[inputs[k] for k in TRIALS])
        host = subprocess.Popen([host_binary], stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            time.sleep(1)
            with (args.out/'trials.jsonl').open('w') as log:
                result = subprocess.run([probe,manifest,str(host.pid),temp/'bench.sqlite'],stdout=log,
                                        stderr=subprocess.PIPE,text=True,timeout=900)
        finally:
            host.terminate()
            host.wait()
    rows = [json.loads(s) for s in (args.out/'trials.jsonl').read_text().splitlines()]
    warm = [r['stop_to_field_s'] for r in rows[1:] if r['field_confirmed']]
    write_json(args.out/'summary.json',dict(**identity, probe_executable=digest(probe), planned=len(TRIALS),
        completed=len(rows), confirmed=sum(r['field_confirmed'] for r in rows), warm_confirmed=len(warm),
        cold_s=rows[0].get('stop_to_field_s') if rows else None, warm_p50_s=quantile(warm,.5),
        warm_p95_s=quantile(warm,.95), exit_code=result.returncode,
        complete=[r['id'] for r in rows]==list(TRIALS) and result.returncode==0))
    if result.returncode:
        raise RuntimeError(result.stderr[-2000:])


if __name__=='__main__':
    main()
