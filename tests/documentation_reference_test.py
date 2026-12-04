"""Check repository documentation links, per-script coverage and real settings names."""
from pathlib import Path
import collections,json,re,urllib.parse
root=Path(__file__).resolve().parents[1]
def prose(s):
    return re.sub(r'(?ms)^```.*?^```[^\n]*\n?','',s)
def anchors(path):
    seen=collections.Counter();result=set()
    for line in prose(path.read_text()).splitlines():
        m=re.match(r'^#{1,6}\s+(.+?)\s*#*$',line)
        if not m:continue
        text=re.sub('<[^>]+>','',m[1]);text=re.sub(r'\[([^]]+)\]\([^)]+\)',r'\1',text).replace('`','').lower()
        slug=re.sub(r'[^\w\-\s]','',text).replace(' ','-');n=seen[slug];seen[slug]+=1;result.add(slug+('-'+str(n) if n else ''))
    return result
files=[p for p in root.rglob('*.md') if '.git' not in p.parts and 'recyclarr' not in p.parts]
links=0;catalogue_targets=set()
for path in files:
    for match in re.finditer(r'(?<!!)\[[^]\n]+\]\(([^)\n]+)\)',prose(path.read_text())):
        url=match[1].strip().split(' "',1)[0].strip('<>')
        if re.match(r'^[a-zA-Z][a-zA-Z0-9+.-]*:',url):continue
        dest,_,fragment=url.partition('#');target=(path.parent/urllib.parse.unquote(dest)).resolve() if dest else path
        assert target.exists(),(path.relative_to(root),url,'file missing')
        if fragment and target.suffix=='.md':assert urllib.parse.unquote(fragment) in anchors(target),(path.relative_to(root),url,'heading missing')
        if path==root/'docs/README.md':catalogue_targets.add(target)
        links+=1
assert all(p in catalogue_targets or p==root/'docs/README.md' for p in files),'Document not catalogued'
installed=json.loads((root/'user_script/versions.json').read_text())['scripts']
settings=json.loads((root/'tools/documented-settings.json').read_text())
assert set(installed)==set(settings)
reference=(root/'docs/script-reference-map.md').read_text();settings_doc=(root/'docs/user-script-settings.md').read_text();cli=(root/'docs/user-scripts-cli.md').read_text()
numbered={name:int(number) for number,name in re.findall(r'^## (\d+)\. ([a-z_]+)$',cli,re.M)}
assert set(numbered)==set(installed)
for name,keys in settings.items():
    code=(root/'user_script'/f'{name}.sh').read_text()
    assert f'| [{name}]' in reference
    assert f'## {name}\n' in settings_doc
    for key in keys:assert re.search(r'^(?:readonly )?'+re.escape(key)+r'=',code,re.M),(name,key,'unknown setting')
parts=re.split(r'^## \d+\. ([a-z_]+)\s*$',cli,flags=re.M)
for i in range(1,len(parts),2):
    name,body=parts[i:i+2];body=re.split(r'^## ',body,flags=re.M)[0];code=(root/'user_script'/f'{name}.sh').read_text()
    for option in set(re.findall(r'--[a-z][a-z0-9-]*',body)):
        if option=='--help' and re.search(r'No (?:help|`--help`)',body,re.I):continue
        assert option in code,(name,option,'documented flag not found in parser/source')
print(f'{len(files)} documents catalogued; {links} internal links/anchors valid; {len(installed)} script rows and {sum(map(len,settings.values()))} settings checked')
