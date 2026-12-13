"""Join Formula 1's official round numbers to OpenF1 session end times."""

import calendar
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
import html
import json
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
import unicodedata
from urllib.request import Request, urlopen


HOUR = 3600
WATCH_SECONDS = 7 * 24 * HOUR
REFRESH_SECONDS = 6 * HOUR
MAX_STALE_SECONDS = 24 * HOUR
UPLOAD_GRACE = 3 * HOUR
ALERT_AFTER = 24 * HOUR
MONTH = {abbr: i for i, abbr in enumerate(calendar.month_abbr) if abbr}
SESSION_NAMES = {
    "Practice 1": "FP1", "Practice 2": "FP2", "Practice 3": "FP3",
    "Sprint Qualifying": "Sprint.Qualifying", "Sprint Shootout": "Sprint.Qualifying",
    "Sprint": "Sprint", "Qualifying": "Qualifying", "Race": "Race",
}


@dataclass(frozen=True)
class Scheduled:
    year: str
    round: int
    alias: str
    event: str
    names: tuple
    end: int

    @property
    def key(self):
        return f"{self.year}-{self.round:02d}-{self.alias}"


def public_data(url):
    request = Request(url, headers={"User-Agent": "Mozilla/5.0 (compatible; Hubble-F1-calendar/1.0)"})
    with urlopen(request, timeout=12) as response:
        if not response.url.startswith(("https://www.formula1.com/", "https://api.openf1.org/")):
            raise ValueError("Unexpected calendar redirect")
        raw = response.read(2_000_001)
    if len(raw) > 2_000_000:
        raise ValueError("Calendar response exceeds size limit")
    return raw.decode("utf-8-sig")


def plain(text):
    return " ".join(html.unescape(re.sub(r"<[^>]+>", " ", text)).split())


def official_rounds(page, year):
    rounds = {}
    for card in re.finditer(rf'href="/en/racing/{year}/[a-z0-9-]+"[^>]*>(.*?)</a>', page, re.S):
        content = card[1]
        body = plain(content)
        number = re.match(r"ROUND\s+(\d+)\b", body, re.I)
        if not number:
            continue
        name = re.search(r"<p\b[^>]*>(.*?)</p>", content, re.S)
        last_day = re.search(r"\b\d{1,2}(?:\s+[A-Z][a-z]{2})?\s*[-–]\s*(\d{1,2})\s+([A-Z][a-z]{2})\b", body)
        if not name or not last_day:
            raise ValueError("Official round is missing its name or date")
        round_number = int(number[1])
        local_date = date(year, MONTH[last_day[2]], int(last_day[1]))
        row = (plain(name[1]), local_date)
        if round_number in rounds and rounds[round_number] != row:
            raise ValueError("Conflicting official round labels")
        rounds[round_number] = row
    if not rounds or max(rounds) > 30 or set(rounds) != set(range(1, max(rounds) + 1)):
        raise ValueError("Incomplete official round numbers")
    return rounds


def timestamp(value):
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    result = datetime.fromisoformat(value)
    if result.utcoffset() is None:
        raise ValueError("Calendar timestamp has no timezone")
    return result


def local_date(value, offset):
    match = re.fullmatch(r"([+-]?)(\d{2}):(\d{2}):\d{2}", offset)
    if not match:
        raise ValueError("Invalid calendar UTC offset")
    delta = timedelta(hours=int(match[2]), minutes=int(match[3]))
    return (timestamp(value).astimezone(timezone.utc) + (-delta if match[1] == "-" else delta)).date()


def clean_name(value):
    return " ".join(unicodedata.normalize("NFKD", value).encode("ascii", "ignore").decode().split())


def session_schedule(year, rounds, meetings, sessions):
    by_meeting = {meeting["meeting_key"]: meeting for meeting in meetings
                  if meeting["year"] == year and meeting["is_cancelled"] is False
                  and "testing" not in meeting["meeting_name"].lower()}
    races = {}
    for session in sessions:
        if (session["year"] == year and session["is_cancelled"] is False
                and session["meeting_key"] in by_meeting and session["session_name"] == "Race"):
            race_day = local_date(session["date_start"], session["gmt_offset"])
            races.setdefault(race_day, []).append(session["meeting_key"])
    assigned = {}
    for number, (label, day) in rounds.items():
        keys = races.get(day, [])
        if len(keys) != 1 or keys[0] in assigned:
            continue  # Give conflicts and postponements time to settle upstream.
        meeting = by_meeting[keys[0]]
        name = re.sub(r"\s+Grand Prix$", "", meeting["meeting_name"], flags=re.I)
        names = tuple(dict.fromkeys(filter(None, map(clean_name, (
            label, name, meeting.get("location", ""), meeting.get("circuit_short_name", ""))))))
        if names:
            assigned[keys[0]] = (number, label, names)
    if not assigned:
        raise ValueError("No session dates match the official calendar")
    rows = {}
    for session in sessions:
        alias = SESSION_NAMES.get(session["session_name"])
        meeting = assigned.get(session["meeting_key"])
        if not alias or not meeting or session["year"] != year or session["is_cancelled"] is not False:
            continue
        start = timestamp(session["date_start"])
        end = timestamp(session["date_end"])
        if not timedelta(0) < end - start < timedelta(hours=12):
            continue
        number, label, names = meeting
        item = Scheduled(str(year), number, alias, label, names, int(end.timestamp()))
        rows.setdefault(item.key, []).append(item)
    return [items[0] for items in rows.values() if len(items) == 1]


def fetch(year):
    rounds = official_rounds(public_data(f"https://www.formula1.com/en/racing/{year}"), year)
    datasets = [json.loads(public_data(f"https://api.openf1.org/v1/{kind}?year={year}"))
                for kind in ("meetings", "sessions")]
    return session_schedule(year, rounds, *datasets)


def write_json(path, value):
    with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as out:
        temporary = Path(out.name)
        try:
            json.dump(value, out, ensure_ascii=True)
            out.flush()
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)


def load_calendar(directory, now, apply):
    current = datetime.fromtimestamp(now, timezone.utc)
    years = {current.year, (current - timedelta(seconds=WATCH_SECONDS)).year}
    activation = directory / "calendar-start.json"
    if activation.is_file():
        started = json.loads(activation.read_text())
        if type(started) is not int or not 0 < started <= now:
            raise ValueError("Invalid Formula 1 calendar activation time")
    else:
        started = now
        if apply:
            write_json(activation, started)
    rows = []
    failures = []
    for year in sorted(years | ({current.year + 1} if current.month == 12 else set())):
        cache = directory / f"calendar-{year}.json"
        saved = json.loads(cache.read_text()) if cache.is_file() else {"checked": 0, "rows": []}
        permitted = now - saved["checked"]
        if not 0 <= permitted < REFRESH_SECONDS:
            try:
                fresh = fetch(year)
            except (OSError, ValueError, TypeError, KeyError):
                if year in years and not 0 <= permitted < MAX_STALE_SECONDS:
                    failures.append(str(year))
                continue  # Never open calendar admission on stale scheduling data.
            else:
                saved = {"checked": now, "rows": [vars(item) for item in fresh]}
                if apply:
                    write_json(cache, saved)
        rows.extend(Scheduled(**item) for item in saved["rows"])
    return started, rows, failures


def missing_sessions(root, items, aliases, started, now, slot_pattern):
    if not root.is_dir() or root.resolve() != root:
        raise RuntimeError("Formula 1 library mount is unavailable")
    lookup = {name: slot for slot, names in aliases.items() for name in names}
    active, alerts = {}, []
    for item in items:
        age = now - item.end
        if item.end < started or not UPLOAD_GRACE <= age < WATCH_SECONDS:
            continue
        episode = lookup.get(item.alias)
        if episode is None:
            continue
        season = root / f"F1 {item.year}" / f"Season {item.round:02d}"
        if season.resolve() != season:
            raise RuntimeError("Unexpected link in the Formula 1 library")
        try:
            current = list(season.iterdir())
        except FileNotFoundError:
            current = []
        slot = (item.year, item.round, episode)
        if any((match := slot_pattern.fullmatch(str(path.relative_to(root.parent)))) is not None
               and match.group(3) == episode and not path.is_symlink()
               and path.is_file() and path.stat().st_size > 0 for path in current):
            continue
        active[slot] = item
        if age >= ALERT_AFTER:
            alerts.append((item.key, f"{item.year} round {item.round} {item.event} {item.alias.replace('.', ' ')}"))
    return active, alerts
