from pathlib import Path
root=Path(__file__).resolve().parents[1];p=root/'user_script/media_integrity_audit.sh';s=p.read_text()
a='# BEGIN INTEGRITY RUNTIME POLICY\n';b='# END INTEGRITY RUNTIME POLICY\n'
block=a+(root/'tools/media_integrity_runtime.py').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('class Audit:\n',block+'\nclass Audit:\n',1)
a='# BEGIN INTEGRITY IMPORT PRIORITY\n';b='# END INTEGRITY IMPORT PRIORITY\n'
block=a+(root/'tools/media_integrity_imports.sh').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('# BEGIN INTEGRITY PRIORITY DISPATCH',block+'\n# BEGIN INTEGRITY PRIORITY DISPATCH',1)
a='# BEGIN INTEGRITY BASELINE ADMISSION\n';b='# END INTEGRITY BASELINE ADMISSION\n'
block=a+(root/'tools/media_integrity_admission.sh').read_text()+b
if a in s:s=s[:s.index(a)]+block+s[s.index(b)+len(b):]
else:s=s.replace('# BEGIN INTEGRITY PRIORITY DISPATCH',block+'\n# BEGIN INTEGRITY PRIORITY DISPATCH',1)
p.write_text(s)
