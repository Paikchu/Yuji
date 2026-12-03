"""Archive release evidence and generate a functional scorecard from the actual measurements."""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path
import shutil
from statistics import median
import zipfile

from run import digest
from score import quantile, write_json


def read(path):
    return json.loads(path.read_text())


def lines(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ('series','functional','interaction','device','blind','release','out'):
        p.add_argument('--'+name,type=Path,required=True)
    p.add_argument('--interrupted',type=Path)
    args = p.parse_args()
    out = args.out
    out.mkdir(parents=True,exist_ok=False)
    dirs = sorted(args.series.glob('[AB][0-9][0-9]'))
    base, cand = [[d for d in dirs if d.name.startswith(label)] for label in 'AB']
    first = cand[0]
    env, release = read(first/'environment.json'), read(args.release)
    binary = env['executable_sha256']
    features = read(args.functional/'summary.json')
    interaction = read(args.interaction/'summary.json')
    device, blind = read(args.device/'summary.json'), read(args.blind/'summary.json')
    review_key = list(read(args.blind/'key.json').values())
    review_speakers = len({(r['source'],r['speaker']) for r in review_key})
    review_sources = '、'.join(sorted({r['source'] for r in review_key}))
    listening = ' · [按盲审编号打包的录音](blind/listening.zip)' if (args.blind/'listening.zip').is_file() else ''
    if {release['executable_sha256'], features['executable_sha256'], interaction['released_executable'],
        device['executable_sha256'], read(args.blind/'environment.json')['candidate']} != {binary}:
        raise ValueError('附加结果来自不同 App')
    for file in first.iterdir():
        if file.is_file():
            shutil.copy2(file,out/file.name)
    shutil.copy2(args.series/'comparison.md',out)
    shutil.copy2(args.release,out/'release.json')
    for name, source in [('functional',args.functional),('interaction',args.interaction),
                         ('release-device',args.device),('blind',args.blind),('interaction-interrupted',args.interrupted)]:
        if source:
            shutil.copytree(source,out/name)
    records = []
    with zipfile.ZipFile(out/'rounds.zip','x',zipfile.ZIP_DEFLATED) as z:
        for path in dirs:
            for name in ('environment.json','resources.json','predictions.jsonl','samples.csv','stderr.log'):
                z.write(path/name,path.name+'/'+name)
            overall = read(path/'summary.json')['overall']
            res = read(path/'resources.json')
            records.append(dict(round=path.name, outputs=res['outputs'], status=overall['status'],
                edits=overall['edits'], facts=overall['facts_ok'], asr_s=overall['asr_s'],
                post_asr_s=overall['model_s']-overall['asr_s'], wall_s=res['wall_s'],
                warm_p95=overall['warm_p95_s'], rtf=overall['weighted_rtf'], cpu_s=res['cpu_s'],
                footprint_gib=res['peak_footprint_bytes']/2**30))
    write_json(out/'rounds.json',records)
    def middle(label, key):
        return median(r[key] for r in records if r['round'].startswith(label))
    trials = lines(args.interaction/'trials.jsonl')
    warm = [r for r in trials[1:] if r['field_confirmed']]
    stages = {}
    for name, left, right in [('结束动作到完成尾段识别','stop_uptime_s','raw_uptime_s'),
                              ('识别完成到成稿','raw_uptime_s','draft_uptime_s'),
                              ('成稿到目标编辑器确认','draft_uptime_s','readback_uptime_s'),
                              ('结束动作到目标编辑器确认','stop_uptime_s','readback_uptime_s')]:
        values = [r[right]-r[left] for r in warm]
        stages[name] = [quantile(values,.5),quantile(values,.95)]
    def seconds(value):
        return f'{value:.3f} 秒' if value is not None else '无有效观测'
    microphone_p95 = f"{device['mic_p95_ms']:.1f} ms" if device['mic_p95_ms'] is not None else '无有效观测'
    delivery_names = dict(inserted='已确认插入',paste_requested='已发出粘贴请求',copied='仅复制',
                          copy_failed='复制失败',clipboard_changed='剪贴板已改变')
    deliveries = '、'.join(f"{delivery_names.get(name,'未交付')} {n} 条" for name,n in
                           Counter(r['delivery'] for r in trials).items())
    overall = read(first/'summary.json')['overall']
    old = read(base[0]/'summary.json')['overall']
    with (first/'cases.csv').open(encoding='utf-8-sig',newline='') as f:
        by_id = {r['id']:r for r in csv.DictReader(f)}
    facts = overall['slot_changes']
    term = overall['term_changes']
    office = features['keyboard_pairs']
    header = f"# 语记 {release['name']} · ASR100 功能报告"
    baseline_version = read(base[0]/'environment.json')['version']
    paragraphs = [header,
        f"本轮比较基线 v{baseline_version} 与候选 {release['name']}，同机交替各运行 {len(cand)} 次。测试机为 {env['chip']}、"
        f"{env['ram_bytes']/2**30:.0f} GiB，macOS {env['os']}。两侧分别使用指纹锁定的正式包和本机模型。"
        "下文的核心质量明细取预先指定的候选第一轮 B01，性能取各侧各轮中位数。[发行包与源码](release.json) · [环境](environment.json) · [逐轮记录](rounds.json)",
        f"**文件成稿热态 P95 从 {middle('A','warm_p95'):.2f} 秒变为 {middle('B','warm_p95'):.2f} 秒。** "
        f"100 条识别后的处理时间之和从 {middle('A','post_asr_s'):.2f} 秒变为 {middle('B','post_asr_s'):.2f} 秒。"
        f"实时会话结束后，目标输入框确认写入的热态 P95 为 {seconds(interaction['warm_p95_s'])}。"
        f"功能输入中的原始编辑数由 {old['edits']} 变为 {overall['edits']}，事实整句通过数由 {old['facts_ok']} 变为 {overall['facts_ok']}。",
        "## 成稿能否直接使用",
        f"每轮核心用例为 100 条。B01 完成 {overall['status'].get('ok',0)}/100，原始识别有 {overall['edits']}/{overall['units']} 次编辑，"
        f"纯中文和混说按共同归一化规则统计。40 条有成稿参考的用例，成稿 MER 为 {overall['final_mer_pct']:.2f}%（基线 {old['final_mer_pct']:.2f}%）。"
        "自由改写会影响逐字计分，事实与术语按同一目标逐项比较。[中文逐条结果](用例与结果.csv) · [字词对齐与事实项](diagnostics.jsonl)",
        f"成稿事实规则通过 **{overall['facts_ok']}/{overall['facts_cases']}**（基线 {old['facts_ok']}/{old['facts_cases']}）。"
        f"从原始转写到成稿，34 个事实项保持正确 {facts['preserved']}、修对 {facts['repaired']}、改坏 {facts['damaged']}、持续失分 {facts['missed']}。"
        f"76 个应保留术语保持 {term['preserved']}、修对 {term['repaired']}、改坏 {term['damaged']}、持续遗漏 {term['missed']}。"
        f"有 {overall['drafts_with_writer_added_numbers']} 条成稿新增待复核的数值写法。数值格式变换也会被标出。[版本差值和新增失败](comparison.md)",
        "| 核心用例 | 实际成稿 | 未通过的事实项 |\n|---|---|---|\n"
        + '\n'.join(f"| {key} | {by_id[key]['text']} | {by_id[key]['failed_slots'].replace(' | ','、') or '全部通过'} |"
                    for key in ('B086','B087','B096')),
        f"另从 {review_sources} 选取 {blind['planned']} 段录音，共 {review_speakers} 位说话人，已生成两个版本的匿名成稿。"
        f"人工已审核 {blind['reviewed']}/{blind['planned']} 对。"
        + (f"候选的直接可用率为 {blind['candidate_usable_pct']:.2f}%。" if blind['reviewed'] else "直接可用率和人工增写事实率待独立审核。")
        + "[盲审表](blind/ballot.csv)"+listening+" · [评审状态](blind/summary.json)",
        "## 词典、无声和切段",
        "| 同句词典条件 | 识别命中 | 成稿命中 | 指定干扰词误插入（识别 / 成稿） |\n|---|---:|---:|---:|\n"
        + '\n'.join(f"| {label} | {arm['raw']['hits']}/{arm['raw']['targets']} | {arm['final']['hits']}/{arm['final']['targets']} | "
            f"{arm['raw']['false_insertions']}/{arm['raw']['absent_opportunities']} ／ {arm['final']['false_insertions']}/{arm['final']['absent_opportunities']} |"
            for label,arm in zip(('空词典','正确词典','正确词典加四个干扰词'),features['dictionary'].values())),
        "同一批 48 条录音，三个条件轮换执行。用例直接提供词条，测得的是这些拼写提示的作用。个人词库的历史学习及自动排序需要另有长期数据。"
        "上述成稿分母包含应保留的真人原话术语和有成稿参考的目标术语。整理修对或改坏的 76 个术语仅取有独立成稿参考的 40 条。[逐条词典输入及命中](functional/dictionary.jsonl)",
        f"无声误出字 **{features['no_speech']['false_outputs']}/{features['no_speech']['n']}**。三条键盘负例来自同一实录。"
        f"核心录音中，{'、'.join(f'{count} 条产生 {n} 段' for n,count in features['segment_counts'].items())}。"
        f"三对连接录音共六次复放，在连接处窗口观察到 {sum(r['window_deletions'] for r in features['seams'])} 次删除、"
        f"{sum(r['window_insertions'] for r in features['seams'])} 次插入、其中 {sum(r['nearby_repeated_insertions'] for r in features['seams'])} 次近邻重复候选。"
        "[无声输出](functional/no-speech.jsonl) · [逐段帧区间](functional/segments.jsonl) · [连接处对照](functional/boundaries.jsonl)",
        f"另外 {office['clean']['n']} 条语音成对混入 +5 dB 的真实键盘录音。干净版有 {office['clean']['edits']}/{office['clean']['units']} 次编辑，"
        f"混音后有 {office['keyboard']['edits']}/{office['keyboard']['units']} 次编辑。键盘声与语音在同一电平规则下混合，"
        "此项只覆盖这一种背景声。[语音与键盘声音频对](functional/keyboard-pairs.jsonl)",
        "## 结束录音后实际等了多久",
        f"将固定 PCM 按实时速度喂给发布提交的会话，调用结束动作后回读独立原生编辑器全文。计划 {interaction['planned']} 条，"
        f"完成 {interaction['completed']} 条，其中{deliveries}。新进程首条 {seconds(interaction['cold_s'])}。"
        f"下表使用首条后的 {len(warm)} 条已确认写入，单位为秒。[逐次事件与写入结果](interaction/trials.jsonl)",
        "| 同一条听写内的计时区间 | P50 | P95 |\n|---|---:|---:|\n" +
        '\n'.join(f'| {name} | {seconds(times[0])} | {seconds(times[1])} |' for name,times in stages.items()),
        f"以未修改的发行二进制交叉验证文件到目标框，确认写入 {device['confirmed']}/{device['planned']}。"
        f"物理麦克风启动到首帧共 {device['mic_n']} 次，P95 为 {microphone_p95}。"
        "实时会话探针在硬件输入之后注入固定 PCM，阶段分位数分别取秩，不能相加得到总延迟。[发行版写入](release-device/placement.json) · [麦克风测量](release-device/microphone.json)",
        "## 文件吞吐与资源",
        "| 同机五轮中位数 | 基线 | 候选 |\n|---|---:|---:|\n" +
        '\n'.join(f'| {name} | {middle("A",key):.3f} | {middle("B",key):.3f} |' for name,key in [
            ('整轮墙钟秒','wall_s'),('识别秒之和','asr_s'),('识别后至成稿秒之和','post_asr_s'),('首条后文件成稿 P95 秒','warm_p95'),
            ('处理时间 / 音频时间','rtf'),('进程 CPU 秒','cpu_s'),('峰值物理占用 GiB','footprint_gib')]),
        "候选与基线的切段和文字整理路径均有变化，文件处理时间包含整条链路。CPU 秒只计算宿主进程 CPU 工作。"
        "比较表列出每项的五轮范围、按 90 个来源句配对计算的 MER 差值区间和初始评审目标。"
        "[比较及准入表](comparison.md) · [十轮原始观测](rounds.zip) · [公开中文测试集](../../../ChineseASR/README.md)"]
    if args.interrupted:
        attempt = read(args.interrupted/'summary.json')
        paragraphs.insert(-3,f"首次实时尝试在编辑器失去焦点后结束，已完成 {attempt['completed']} 条，"
            f"确认 {attempt['confirmed']} 条。复测在每条计时开始前检查并恢复专用窗口焦点。两次尝试分别归档。"
            "[第一次尝试](interaction-interrupted/summary.json)")
    (out/'report.md').write_text('\n\n'.join(paragraphs)+'\n')
    for csv_file in out.rglob('*.csv'):
        csv_file.write_bytes(csv_file.read_bytes().replace(b'\r\n',b'\n'))
    write_json(out/'evidence.json', {str(p.relative_to(out)):digest(p) for p in sorted(out.rglob('*')) if p.is_file()})


if __name__=='__main__':
    main()
