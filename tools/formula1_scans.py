"""Collect successful native scheduled scans without storing RSS log messages."""

from datetime import datetime
import json
from pathlib import Path
import re

from formula1_calendar import HOUR, WATCH_SECONDS, write_json


START = re.compile(r'^Starting scheduled RSS read-out for "([^"]+)"$')
FINISH = "Finished scheduled RSS read-outs"
LOG_LINE = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)(?:,\d+)?"
                      r"::([A-Z]+)::\[([^:\]]+):\d+\] (.*)$")
LOG_NAME = re.compile(r"sabnzbd\.log(?:\.([1-9][0-9]*))?")
RSS_ERRORS = re.compile(r"RSS read-out crashed|RSS Feed .* was empty|Incompatible feed", re.I)
SCAN_STATE = "rss-scans.json"


def successful_scans(lines, feed):
    """Use the closing batch marker so a partial scan interrupted by restart cannot pass."""
    active = None
    pending = []
    successful = []
    for line in lines:
        parsed = LOG_LINE.match(line)
        if not parsed:
            continue
        stamp, level, module, message = parsed.groups()
        if module == "rss" and ((start := START.fullmatch(message)) or message == FINISH):
            if active and not active[1]:
                pending.append(active[0])
            if message == FINISH:
                successful.extend(pending)
                pending = []
                active = None
            else:
                active = (int(datetime.fromisoformat(stamp).timestamp()), False) if start[1] == feed else None
        elif active and ((module == "rss" and RSS_ERRORS.search(message))
                         or (module in ("rss", "misc", "feedparser") and level in ("WARNING", "ERROR", "CRITICAL"))
                         or (module == "misc" and re.search(
                             r"Failed to retrieve RSS|authentication for feed|could not get .* on |untrusted HTTPS certificate",
                             message, re.I))):
            active = (active[0], True)
        elif module in ("SABnzbd", "sabnzbd") and ("SABnzbd-" in message or "Starting SABnzbd" in message):
            active = None
            pending = []
    return successful


def log_lines(directory):
    copies = []
    for path in directory.iterdir():
        match = LOG_NAME.fullmatch(path.name)
        if match and path.is_file() and not path.is_symlink():
            copies.append((int(match[1] or 0), path))
    for _, path in sorted(copies, reverse=True):
        try:
            with path.open(encoding="utf-8", errors="replace") as stream:
                yield from stream
        except FileNotFoundError:
            # Rotation can move a log between enumeration and opening it.
            continue


def scan_state(directory, log_directory, feed, now):
    marker = directory / SCAN_STATE
    saved = json.loads(marker.read_text()) if marker.is_file() else {"scans": [], "opened": {}}
    stamps = set(saved["scans"])
    if log_directory.is_dir():
        stamps.update(successful_scans(log_lines(log_directory), feed))
    return {"scans": sorted(stamp for stamp in stamps if now - WATCH_SECONDS <= stamp <= now),
            "opened": saved["opened"]}


def enough_scans(scans, after, interval):
    opportunities = []
    for stamp in scans:
        # A manually retriggered batch within one scheduling interval shouldn't
        # give early access to alternates.
        if stamp >= after and (not opportunities or stamp - opportunities[-1] >= interval * 3 // 4):
            opportunities.append(stamp)
    return len(opportunities) >= 3


def choose_fallback(missing, overdue, evidence, interval, now):
    opened, admitted, notices = {}, {}, []
    scans = evidence["scans"]
    feed_stale = bool(missing) and (not scans or now - scans[-1] > 2 * interval + HOUR // 4)
    for slot, item in missing.items():
        if item.key not in evidence["opened"] and (feed_stale or not enough_scans(scans, item.end, interval)):
            continue
        admitted[slot] = item
        opened[item.key] = evidence["opened"].get(item.key, now)
        if not feed_stale and any(stamp > opened[item.key] for stamp in scans):
            notices.extend(alert for alert in overdue if alert[0] == item.key)
    return admitted, notices, feed_stale, {"scans": scans, "opened": opened}


def save_scans(directory, value):
    marker = directory / SCAN_STATE
    if not marker.is_file() or json.loads(marker.read_text()) != value:
        write_json(marker, value)
