"""Export the scored cases with Chinese column headings and optional chunk diagnostics."""
import argparse
import csv
import json
from pathlib import Path

from score import load_cases


def export(directory):
    chunk_file=directory/'chunks/cases.jsonl'
    chunks={r['id']:r for r in map(json.loads,chunk_file.read_text().splitlines())} if chunk_file.exists() else {}
    gold={c['id']:c for c in load_cases()}
    def value(row,key,scale=1,places=3):
        return round(float(row[key])/scale,places) if row.get(key) else ''
    with ((directory/'cases.csv').open(encoding='utf-8-sig',newline='') as source,
          (directory/'用例与结果.csv').open('w',encoding='utf-8-sig',newline='') as dest):
        out=csv.writer(dest,lineterminator='\n')
        out.writerow(['编号','语言','难度','场景','音源','声音或说话人编号','配对原音','音频秒','逐字参考','原始识别',
                      '准确率%','替换','删除','插入','目标成稿（有标注时）','实际成稿','标注术语','原始识别命中术语',
                      '成稿关键事实','改口后应删除','关键事实检查','ASR秒','文件到成稿秒（读入后）','进程窗口CPU秒',
                      '窗口采样物理峰值GiB','整轮执行顺序','复放片段数','复放原始识别','复放编辑数','状态',
                      '未通过的关系或事实','旧版字面检查','术语修对','术语改坏','事实项修对','事实项改坏','识别后处理秒'])
        for r in csv.DictReader(source):
            key=r['id']
            spec=gold[key]['source']
            chunk=chunks.get(key,{})
            speaker=spec.get('voice') or spec.get('speaker','')
            out.writerow([key,'纯中文' if r['language']=='zh' else '中英混说',r['level'],r['scenario'],
                          {'tts':'合成','noise':'真人原音加噪'}.get(r['source'],r['source']),speaker,r['pair'],
                          value(r,'audio_s'),r['reference'],r['raw'],round(100-float(r['mer_pct']),2),
                          r['substitutions'],r['deletions'],r['insertions'],r['final_reference'],r['text'],r['terms'],
                          r['raw_terms_hit'],r['facts'],r['forbidden_final'],
                          {'True':'通过','False':'未通过'}.get(r['facts_ok'],''),value(r,'asr_s'),value(r,'total_s'),
                          value(r,'cpu_s'),value(r,'footprint_peak_bytes',2**30),r['order'],
                          len(chunk['parts']) if chunk else '',chunk.get('segmented',''),chunk.get('segmented_edits',''),
                          {'ok':'完成','empty':'空输出','missing':'缺失'}[r['status']],r.get('failed_slots',''),
                          r.get('literal_facts_ok',''),r.get('term_repaired',''),r.get('term_damaged',''),
                          r.get('slot_repaired',''),r.get('slot_damaged',''),value(r,'post_asr_s')])


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory',type=Path)
    export(parser.parse_args().directory)
