"""Reconcile Formula 1 RSS admission against the library audit and calendar."""

import json
import math
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import urlencode
from urllib.request import build_opener, HTTPRedirectHandler, ProxyHandler

from formula1_calendar import load_calendar, missing_sessions
from formula1_scans import choose_fallback, save_scans, scan_state


SCRIPT = "/config/scripts/formula1_sabnzbd.sh"
FEED = "Formula 1"
ROOT = Path("/data")
STATE = Path("/config/scripts/state/formula1-sabnzbd/rss-recovery.tsv")
SEP = r"[._ -]+"
RECOVERY = "re: ^(?!F1_MANAGED_RECOVERY)"
SESSIONS = "re: ^(?!F1_MANAGED_SESSIONS)"
LEGACY = r"re: ^Formula1[._ -]+2026[._ -]+Round0*23[._ -]+Abu[._ -]+Dhabi"
OLD_SESSIONS = "re: FP1|FP2|FP3|Sprint|Qualifying|Race|Pre|Post|Warm-Up|Conference|Practice"
SLOT = re.compile(r"formula1/F1 ((?:19|20)[0-9]{2})/Season ([0-9]{2})/"
                  r"(?:S\2E|\2x)([0-9]{2}) - (.+?) (?:Grand Prix|GP) - [^/]+\.(?:mkv|mp4|m4v|ts)", re.I)
PROTECTED = {"video": "encv", "audio": "enca"}


def identity(path):
    entry = path.stat()
    return [str(value) for value in (entry.st_dev, entry.st_ino, entry.st_size,
                                     entry.st_mtime_ns, entry.st_ctime_ns)]


def protected_primary(path):
    """Check the exact primary track twice when the audit reports a protected FourCC."""
    def read():
        probe = subprocess.run(
            ["/config/formula1-tools/ffprobe", "-v", "error", "-protocol_whitelist", "file",
             "-show_entries", "stream=index,codec_type,codec_tag_string:stream_disposition=attached_pic",
             "-of", "json", str(path)], capture_output=True, text=True, timeout=12, check=True)
        first = {}
        for stream in json.loads(probe.stdout).get("streams", []):
            kind = stream.get("codec_type")
            if kind in PROTECTED and not stream.get("disposition", {}).get("attached_pic"):
                first.setdefault(kind, stream)
        return tuple((kind, stream["index"]) for kind, stream in first.items()
                     if stream.get("codec_tag_string") == PROTECTED[kind])
    first = read()
    return bool(first and first == read())


def recoverable(audit, aliases):
    for relative, entry in sorted(audit.items()):
        match = SLOT.fullmatch(relative)
        if not match or any(ord(char) < 32 for char in relative):
            continue
        year, round_text, episode, event = match.groups()
        round_number = int(round_text)
        if not 1 <= round_number <= 30 or episode not in aliases:
            continue
        issue = entry.get("issue") or {}
        if not issue or issue.get("identity") != entry.get("identity"):
            continue
        evidence = issue.get("evidence", "")
        confirmed = issue.get("confirmed") is True and issue.get("kind") == "decode_error"
        maybe_protected = re.search(r"\b(?:encv|enca)\b", evidence)
        if not confirmed and not maybe_protected:
            continue
        slot = (year, round_number, episode)
        path = ROOT / relative
        try:
            if path.resolve() != path or not path.is_file() or identity(path) != entry["identity"]:
                continue
            if confirmed:
                offset = (issue.get("failedRange") or {}).get("start", issue.get("offset"))
                if type(offset) not in (int, float) or not math.isfinite(offset) or not 0 <= offset <= 999999:
                    continue
                offset = int(offset)
            else:
                if not protected_primary(path):
                    continue
                offset = 0
            file_id = subprocess.check_output(
                ["stat", "-Lc", "%d:%i:%s:%y:%z", "--", path], text=True).strip()
            if identity(path) == entry["identity"]:
                yield slot, (event, str(path), file_id, offset)
        except FileNotFoundError:
            continue  # A concurrent publish cleared this identity.


def session_pattern(names):
    return "(?:" + "|".join(SEP.join(map(re.escape, re.split(r"[.-]", name)))
                            for name in names) + ")"


def event_pattern(name):
    return SEP.join(map(re.escape, re.split(r"[. _-]+", name)))


TITLE = r"Formula1" + SEP
RELEASE = r"(?=[._ -]|$)"
SOURCE_TAIL = (SEP + r"(?:(?:Session|Proper|Repack|Rerip|v[0-9]+)" + SEP
               + r")*(?:F1TV|F1LIVE|ANTP|WEB|1080p)" + RELEASE)
CORRECTION = (r"(?=.*(?:[._ -](?:proper|repack|rerip|v[0-9]+)(?=[._ -]|$)|"
              r"-(?:ANTP|RBB)$))(?!.*(?:720p|2160p|SKY|Notebook|Wrap-Up))")
ALTERNATE = (r"(?=.*[._ -]1080p(?=[._ -]|$))"
             r"(?=.*(?:[._ -](?:English|ENG)(?=[._ -]|$)|-(?:ANTP|RBB)$))"
             r"(?!.*[._ -](?:MWR|Highlights|Condensed|Notebook|Wrap-Up|Onboard|F1Kids)(?=[._ -]|$))")


def slot_terms(aliases, slots):
    return "(?:" + "|".join(
        year + SEP + "Round0*" + str(round_number) + SEP
        + "(?:" + "|".join(map(event_pattern, slots[year, round_number, episode])) + ")"
        + "(?:" + SEP + "(?:Grand" + SEP + "Prix|GP))?" + SEP
        + session_pattern(aliases[episode]) + SOURCE_TAIL
        for year, round_number, episode in sorted(slots)) + ")"


def rules(aliases, slots, missing=None):
    names = sorted({alias for group in aliases.values() for alias in group})
    session = SESSIONS + TITLE + r"(?:19|20)[0-9][0-9]" + SEP + r"Round[0-9]+" + SEP
    session += r".+?" + SEP + session_pattern(names) + RELEASE
    branches = []
    if slots:
        branches.append(CORRECTION + TITLE + slot_terms(aliases, {key: (row[0],) for key, row in slots.items()}))
    if missing:
        branches.append(ALTERNATE + TITLE + slot_terms(aliases, {key: row.names for key, row in missing.items()}))
    return session, RECOVERY + "(?:" + "|".join(branches) + ")" if branches else None


def managed_positions(current):
    session_rows = [i for i, row in enumerate(current)
                    if row[3] == "M" and (row[4] == OLD_SESSIONS or row[4].startswith(SESSIONS))]
    if len(session_rows) != 1:
        raise RuntimeError("Expected one identifiable Formula 1 session rule")
    recovery_rows = [i for i, row in enumerate(current) if row[3] == "A"
                     and row[4].startswith((RECOVERY, LEGACY))]
    if recovery_rows not in ([], [0]):
        raise RuntimeError("Recovery rule must precede ordinary Formula 1 filters")
    index = session_rows[0]
    return index, bool(recovery_rows)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class SabRSS:
    def __init__(self):
        import configobj

        misc = configobj.ConfigObj("/config/sabnzbd.ini", interpolation=False)["misc"]
        base = str(misc.get("url_base", "")).rstrip("/")
        if base and not re.fullmatch(r"/[\w/-]+", base):
            raise ValueError("Unsupported SABnzbd URL base")
        self.url = f"http://127.0.0.1:{int(misc['port'])}{base}/api?"
        self.key = misc["api_key"]
        self.client = build_opener(ProxyHandler({}), NoRedirect())
        self.interval = int(misc.get("rss_rate", 60)) * 60
        log_path = Path(misc.get("log_dir", "logs"))
        self.log_dir = Path("/config") / log_path
        if not 1 <= self.interval <= 86400:
            raise RuntimeError("Invalid SABnzbd RSS scan interval")

    def request(self, mode, **fields):
        query = urlencode(dict(mode=mode, apikey=self.key, output="json", **fields))
        try:
            with self.client.open(self.url + query, timeout=15) as response:
                return json.load(response)
        except (OSError, ValueError, TypeError):
            raise RuntimeError("SABnzbd API request failed") from None

    def call(self, mode, **fields):
        try:
            data = self.request(mode, section="rss", keyword=FEED, **fields)
            (feed,) = data["config"]["rss"]
            if feed["name"] != FEED:
                raise ValueError("SABnzbd returned a different feed")
            return [value for _, value in sorted(
                (int(key[6:]), value) for key, value in feed.items() if re.fullmatch(r"filter[0-9]+", key))]
        except (OSError, ValueError, KeyError, TypeError):
            raise RuntimeError("SABnzbd RSS API did not return the expected response") from None

    def queued(self):
        try:
            queue = self.request("queue", limit=2000)["queue"]
            if int(queue["noofslots_total"]) > len(queue["slots"]):
                raise ValueError("Truncated queue")
            return [row["filename"] for row in queue["slots"]
                    if row.get("cat", "").lower() in ("f1", "formula1")]
        except (KeyError, TypeError, ValueError):
            raise RuntimeError("SABnzbd queue response could not be verified") from None

    def update(self, index, row):
        cat, pp, script, filter_type, pattern, priority, enabled = row
        return self.call("set_config", filter_action="update", index=index, cat=cat, pp=pp,
                         script=script, filter_type=filter_type, filter_text=pattern,
                         priority=priority, enabled=enabled)


def reconcile(sab, session, recovery, apply):
    current = sab.call("get_config")
    index, has_recovery = managed_positions(current)
    if current[index][4] != session and apply:
        row = current[index].copy()
        row[4] = session
        expected = current.copy()
        expected[index] = row
        if sab.update(index, row) != expected:
            raise RuntimeError("Session filter update could not be verified")
        current = expected
    if not apply:
        return
    if recovery:
        row = ["f1", "", "formula1_sabnzbd.sh", "A", recovery, "2", "1"]
        expected = [row, *current[1:]] if has_recovery else [row, *current]
        if has_recovery:
            if current != expected and sab.update(0, row) != expected:
                raise RuntimeError("Recovery filter update could not be verified")
        else:
            # SABnzbd appends an out-of-range index and moves it in the same request.
            result = sab.call("set_config", filter_action="add", index=len(current), cat=row[0],
                              pp="", script=row[2], filter_type=row[3], filter_text=row[4],
                              priority=row[5], enabled=row[6], new_index="0")
            if result != expected:
                raise RuntimeError("Recovery filter insertion could not be verified")
    elif has_recovery:
        if sab.call("set_config", filter_action="delete", index=0) != current[1:]:
            raise RuntimeError("Recovery filter removal could not be verified")


def main():
    apply = sys.argv[1:] == ["--apply"]
    if not apply and sys.argv[1:]:
        raise ValueError("Expected --apply or no arguments for a dry run")
    aliases = {}
    for line in subprocess.check_output([SCRIPT, "--session-aliases"], text=True).splitlines():
        episode, alias = line.split("\t")
        aliases.setdefault(episode, []).append(alias)
    audit = json.load(sys.stdin)
    if not isinstance(audit, dict):
        raise ValueError("Invalid audit checkpoint")
    candidates = list(recoverable(audit, aliases))
    # Avoid opening admission where two current library paths claim one slot.
    counts = {slot: sum(item[0] == slot for item in candidates) for slot, _ in candidates}
    rows = {slot: row for slot, row in candidates if counts[slot] == 1}
    if len(rows) > 20:
        raise RuntimeError("More than 20 active recovery slots require review")
    sab = SabRSS()
    if apply:
        if STATE.parent.resolve() != STATE.parent:
            raise RuntimeError("Unexpected Formula 1 state directory")
        STATE.parent.mkdir(parents=True, exist_ok=True)
    now = int(time.time())
    started, calendar, failures = load_calendar(STATE.parent, now, apply)
    missing, alerts = missing_sessions(ROOT / "formula1", calendar, aliases, started, now, SLOT)
    if missing:
        queued = sab.queued()
        for key, item in list(missing.items()):
            pattern = re.compile("^" + TITLE + slot_terms(aliases, {key: item.names}), re.I)
            if any(pattern.search(name) for name in queued):
                del missing[key]
                alerts = [alert for alert in alerts if alert[0] != item.key]
    scans = scan_state(STATE.parent, sab.log_dir, FEED, now)
    missing, alerts, feed_stale, scans = choose_fallback(missing, alerts, scans, sab.interval, now)
    if len(missing) > 20:
        raise RuntimeError("More than 20 missing Formula 1 slots require review")
    session, recovery = rules(aliases, rows, missing)
    if apply:
        from tempfile import NamedTemporaryFile

        with NamedTemporaryFile(mode="w", dir=STATE.parent, delete=False) as out:
            temporary = Path(out.name)
            try:
                for _, path, file_id, offset in rows.values():
                    out.write(f"{path}\t{file_id}\t{offset}\n")
                out.flush()
                temporary.replace(STATE)
            finally:
                temporary.unlink(missing_ok=True)
    reconcile(sab, session, recovery, apply)
    if apply:
        save_scans(STATE.parent, scans)
    print(json.dumps({"recovery": len(rows), "schedule": len(calendar), "fallback": len(missing),
                      "alerts": alerts, "calendar_failures": failures, "feed_stale": feed_stale,
                      "recent_scans": sum(now - stamp <= 24 * 3600 for stamp in scans["scans"])}))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, RuntimeError, subprocess.SubprocessError) as exc:
        # Child process failures can contain paths and API errors can contain URLs.
        detail = str(exc) if type(exc) is RuntimeError else type(exc).__name__
        print(f"Formula 1 RSS check failed ({detail}).", file=sys.stderr)
        sys.exit(1)
