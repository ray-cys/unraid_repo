"""Keep optional MetaFusion reporting adapters embedded in the sole consumer."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]
p=root/'user_script/media_metadata_audit.sh'
s=p.read_text()
for marker,module in [('METAFUSION READBACK REVIEW','metafusion_readback_review'),('METAFUSION EXTRACTION REVIEW','metafusion_extraction_review')]:
    block=f'# BEGIN {marker}\n'+(root/'tools'/f'{module}.py').read_text()+f'\n# END {marker}\n'
    s,n=re.subn(f'# BEGIN {marker}\n.*?# END {marker}\n',lambda _:block,s,flags=re.S)
    if n!=1:raise RuntimeError(f'Expected one embedded {marker} adapter')
p.write_text(s)
