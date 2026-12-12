from pathlib import Path
root = Path(__file__).resolve().parents[1]
script = root / 'user_script/media_health_monitor.sh'
text = script.read_text()
start = '# BEGIN MEDIA HEALTH REVIEWED SETTLEMENT\n'
end = '# END MEDIA HEALTH REVIEWED SETTLEMENT\n'
first = text.index(start)
last = text.index(end, first) + len(end)
block = start + (root / 'tools/media_health_reviewed_settlement.sh').read_text().rstrip() + '\n' + end
script.write_text(text[:first] + block + text[last:])
