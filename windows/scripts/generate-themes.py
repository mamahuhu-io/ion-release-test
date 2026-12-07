#!/usr/bin/env python3
"""Normalize the pinned macOS Ghostty theme assets. Strict complete RGB subset only."""
import argparse, hashlib, json, pathlib, re
ROOT=pathlib.Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('source',type=pathlib.Path);p.add_argument('--check',action='store_true');args=p.parse_args()
package='N-V-__8AABVbAwBwDRyZONfx553tvMW8_A2OKUoLzPUSRiLF'
assert package in (ROOT/'build.zig.zon').read_text(), 'Update provenance for the new pinned package'
keys={'foreground':'Foreground','background':'Background','cursor-color':'CursorBackground','cursor-text':'CursorForeground','selection-background':'SelectionBackground','selection-foreground':'SelectionForeground'}
rows=[];names=set()
for f in sorted(args.source.iterdir(),key=lambda x:x.name.casefold()):
 if not f.is_file() or f.name.startswith('.') or f.suffix=='.md':continue
 assert f.stat().st_size<65536 and f.name.casefold() not in names,f.name
 names.add(f.name.casefold());record={'Id':'ghostty:'+f.name,'Name':f.name,'SourceSha256':hashlib.sha256(f.read_bytes()).hexdigest()};palette={}
 for line in f.read_text().splitlines():
  line=line.strip()
  if not line or line.startswith('#'):continue
  k,v=map(str.strip,line.split('=',1))
  if k=='palette':
   i,v=map(str.strip,v.split('=',1));i=int(i);assert 0<=i<16 and i not in palette;target=palette;key=i
  else:assert k in keys and keys[k] not in record,(f.name,k);target=record;key=keys[k]
  assert re.fullmatch(r'#[0-9a-fA-F]{6}',v),(f.name,k,v)
  target[key]=int(v[1:],16)
 assert len(palette)==16 and all(v in record for v in keys.values()),f.name
 record['Palette']=[palette[i] for i in range(16)];rows.append(record)
assert 0<len(rows)<=2000
output=json.dumps({'Version':1,'PackageHash':package,'Source':'https://deps.files.ghostty.org/ghostty-themes-release-20260216-151611-fc73ce3.tgz','Themes':rows},ensure_ascii=False,separators=(',',':'))+'\n'
path=ROOT/'windows/Ion.Platform/Resources/themes.json'
if args.check:assert path.read_text()==output,'Catalog differs from pinned source'
else:path.write_text(output)
print(f'PASS {len(rows)} complete themes; all 22 RGB values map directly to the shared macOS assets')
