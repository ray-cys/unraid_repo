"""Embed reviewed cross-script adapters without adding a runtime scheduler."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]
p=r/'tools/operations_contract.sh';s=p.read_text();a=s.index('# Correlate only exact,');b=s.index('# Accept the original command',a);p.write_text(s[:a]+(r/'tools/infrastructure_incidents.sh').read_text()+'\n'+s[b:])
for file in ('tools/path_discovery.sh','tools/media_dynamic_policy.php'):
 p=r/file;s=p.read_text();a=s.index('// BEGIN DISCOVERY INVENTORY CACHE\n');b=s.index('// END DISCOVERY INVENTORY CACHE',a);p.write_text(s[:a]+'// BEGIN DISCOVERY INVENTORY CACHE\n'+(r/'tools/discovery_inventory_cache.php').read_text()+s[b:])
for name,label,module in [('backup_health_audit','OPERATIONAL WORK ADAPTERS','operational_work.sh'),('backup_media_remote','OPPORTUNISTIC MEDIA DRILL','opportunistic_media_drill.sh')]:
 p=r/'user_script'/f'{name}.sh';s=p.read_text();a=s.index('# BEGIN '+label+'\n');b=s.index('# END '+label+'\n',a);p.write_text(s[:a]+'# BEGIN '+label+'\n'+(r/'tools'/module).read_text()+s[b:])
p=r/'user_script/backup_health_audit.sh';s=p.read_text();a=s.index('# Derived view only:');b=s.index('\nmain() {',a);p.write_text(s[:a]+(r/'tools/overdue_work_view.sh').read_text().rstrip()+s[b:])
