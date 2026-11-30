import sys,json,re,unicodedata,collections,statistics
from pathlib import Path
from opencc import OpenCC
cc=OpenCC('t2s');p=Path('work/accuracy')
def tokens(s):
 s=cc.convert(unicodedata.normalize('NFKC',s)).casefold().replace('’',"'")
 return re.findall(r'[\u3400-\u9fff]|[a-z]+(?:\x27[a-z]+)*|[0-9]+',s)
def edit(a,b):
 row=list(range(len(b)+1))
 for i,v in enumerate(a,1):
  nxt=[i]
  for j,w in enumerate(b,1):nxt.append(min(nxt[-1]+1,row[j]+1,row[j-1]+(v!=w)))
  row=nxt
 return row[-1]
def score(refs,rows):
 stats=collections.defaultdict(lambda:collections.Counter())
 errors=[]
 for r in refs:
  x=rows.get(r['tag'])
  if not x:continue
  a=tokens(r['truth']);b=tokens(x['raw']);ea=[v for v in a if v.isascii() and v[0].isalpha()];eb=[v for v in b if v.isascii() and v[0].isalpha()]
  delta=edit(a,b);c=stats[r['group']];c.update(n=1,ref=len(a),errors=delta,en=len(ea),en_errors=edit(ea,eb))
  if x['lang']=='en' and r['group']=='mix':c.update(mix_detected_en=1)
  errors.append((delta-len(a),x['tag'],r['truth'],x['raw'][:90],x['audio_s']))
 return {k:dict(v) for k,v in stats.items()},sorted(errors,reverse=True)[:6]
if __name__=='__main__':
 for prefix,res in [('truth','results'),('extra-truth','further-results')]:
  rr=p/(res+'.jsonl')
  if rr.exists():
   st,worst=score(json.loads((p/(prefix+'.json')).read_text()),{d['tag']:d for d in map(json.loads,rr.open())})
   print(st);print(worst[:3])
