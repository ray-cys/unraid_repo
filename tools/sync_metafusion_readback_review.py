"""Keep the optional MetaFusion readback adapter embedded in its sole consumer."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_metadata_audit.sh'
block='# BEGIN METAFUSION READBACK REVIEW\n'+(root/'tools/metafusion_readback_review.py').read_text()+'\n# END METAFUSION READBACK REVIEW\n'
s,n=re.subn(r'# BEGIN METAFUSION READBACK REVIEW\n.*?# END METAFUSION READBACK REVIEW\n',lambda _:block,p.read_text(),flags=re.S)
if n!=1:raise RuntimeError('Expected one embedded readback adapter')
p.write_text(s)
