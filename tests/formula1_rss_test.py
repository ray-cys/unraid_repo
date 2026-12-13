"""Test season-independent RSS patterns and scoped rule reconciliation."""

from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from formula1_calendar import Scheduled, missing_sessions, official_rounds, session_schedule
from formula1_rss import LEGACY, OLD_SESSIONS, RECOVERY, SLOT, reconcile, rules
from formula1_scans import choose_fallback, enough_scans, scan_state, successful_scans


class FakeSab:
    def __init__(self):
        self.rows = [
            ["f1", "", "formula1_sabnzbd.sh", "A", LEGACY, "2", "1"],
            ["None", "", "None", "M", "MWR", "None", "1"],
            ["None", "", "None", "M", OLD_SESSIONS, "None", "1"],
            ["f1", "", "formula1_sabnzbd.sh", "A", "*", "2", "1"],
        ]

    def call(self, mode, **fields):
        if mode == "set_config":
            index = fields["index"]
            if fields["filter_action"] == "delete":
                del self.rows[index]
            else:
                assert index == len(self.rows) and fields["new_index"] == "0"
                self.rows.insert(0, [fields[key] for key in (
                    "cat", "pp", "script", "filter_type", "filter_text", "priority", "enabled")])
        return self.rows.copy()

    def update(self, index, row):
        self.rows[index] = row
        return self.rows.copy()


class Formula1RSS(unittest.TestCase):
    aliases = {
        "03": ["Sprint.Qualifying", "Sprint.Shootout"],
        "13": ["Race"],
        "15": ["Post-Race.Press.Conference"],
    }
    slots = {("2027", 23, "15"): ("Abu Dhabi", "path", "identity", 0)}

    def test_recovery_is_scoped(self):
        session, recovery = rules(self.aliases, self.slots)
        expression = re.compile(recovery.removeprefix("re: "), re.I)
        title = "Formula1.2027.Round23.Abu.Dhabi.Grand.Prix.Post-Race.Press.Conference.F1TV.1080p.PROPER-MWR"
        self.assertTrue(expression.search(title))
        self.assertTrue(expression.search(title.replace("PROPER-MWR", "English-ANTP")))
        for old, new in (("2027", "2028"), ("Round23", "Round22"), ("Abu.Dhabi", "Qatar"),
                         ("Press.Conference", "Show"), ("1080p", "2160p"),
                         ("PROPER-MWR", "English-MWR")):
            with self.subTest(new=new):
                self.assertIsNone(expression.search(title.replace(old, new)))
        pattern = re.compile(session.removeprefix("re: "), re.I)
        self.assertTrue(pattern.search("Formula1.2028.Round01.Australia.Sprint.Shootout.F1TV.1080p-MWR"))

    def test_migrate_close_reopen(self):
        sab = FakeSab()
        before = sab.rows.copy()
        session, recovery = rules(self.aliases, self.slots)
        reconcile(sab, session, recovery, False)
        self.assertEqual(sab.rows, before)
        reconcile(sab, session, recovery, True)
        self.assertTrue(sab.rows[0][4].startswith(RECOVERY))
        self.assertEqual(sab.rows[1], before[1])
        self.assertEqual(sab.rows[3], before[3])
        reconcile(sab, session, None, True)
        self.assertEqual(len(sab.rows), 3)
        reconcile(sab, session, recovery, True)
        self.assertEqual(sab.rows[0][4], recovery)

    def test_missing_window_and_english_fallback(self):
        session = Scheduled("2027", 1, "Race", "Bahrain", ("Bahrain", "Sakhir"), 2_000_000)
        with TemporaryDirectory() as tmp:
            library = Path(tmp).resolve() / "formula1"
            library.mkdir()
            def check(hours, started=1):
                return missing_sessions(library, [session], self.aliases, started,
                                        session.end + hours * 3600, SLOT)
            self.assertEqual(check(2.99), ({}, []))
            self.assertEqual(check(25, session.end + 1), ({}, []))
            missing, alerts = check(3)
            self.assertEqual(len(missing), 1)
            self.assertFalse(alerts)
            _, fallback = rules(self.aliases, {}, missing)
            regex = re.compile(fallback.removeprefix("re: "), re.I)
            title = "Formula1.2027.Round01.Bahrain.Race.F1TV.1080p.English-Alternate"
            self.assertTrue(regex.search(title))
            self.assertTrue(regex.search(title.replace("Bahrain", "Sakhir")))
            self.assertTrue(regex.search(title.replace(".English-Alternate", "-ANTP")))
            for a, b in (("English", "Spanish"), ("1080p", "2160p"), ("Race", "Race.Highlights"),
                         ("01.Bahrain", "02.Bahrain"), ("Alternate", "MWR")):
                self.assertIsNone(regex.search(title.replace(a, b)))
            self.assertTrue(check(24)[1])
            self.assertEqual(check(168), ({}, []))
            path = library / "F1 2027" / "Season 01"
            path.mkdir(parents=True)
            (path / "01x13 - Bahrain GP - Race Session.mp4").write_bytes(b"fixture")
            self.assertEqual(check(25), ({}, []))

    def test_official_rounds_join_on_local_date_and_exclude_cancelled(self):
        page = '<a href="/en/racing/2027/las-vegas"><b>ROUND 1</b><p>Las Vegas</p>18 - 20 Nov</a>'
        rounds = official_rounds(page, 2027)
        meetings = [{"year": 2027, "meeting_key": 4, "is_cancelled": False,
                     "meeting_name": "Las Vegas Grand Prix"}]
        race = {"year": 2027, "meeting_key": 4, "is_cancelled": False, "session_name": "Race",
                "date_start": "2027-11-21T04:00:00Z", "date_end": "2027-11-21T06:00:00Z",
                "gmt_offset": "-08:00:00"}
        rows = session_schedule(2027, rounds, meetings, [
            race, dict(race, session_name="Practice 1", is_cancelled=True)])
        self.assertEqual([(row.round, row.event, row.alias) for row in rows], [(1, "Las Vegas", "Race")])

    def test_success_requires_native_completed_batch_without_feed_error(self):
        start = 'Starting scheduled RSS read-out for "Formula 1"'
        end = "Finished scheduled RSS read-outs"
        other = 'Starting scheduled RSS read-out for "Other"'
        def log(hour, text, module="rss", level="INFO"):
            return f"2027-03-12 {hour}:00:00,001::{level}::[{module}:100] {text}\n"
        log_text = [
            log("01", start), log("01", end),
            log("02", start), log("02", "Failed to retrieve RSS from a feed", "misc", "WARNING"),
            log("02", end), log("03", start), log("03", "RSS Feed example was empty"), log("03", end),
            log("04", start), log("04", other), log("04", "RSS read-out crashed"), log("04", end),
            log("05", start), log("06", "SABnzbd-5.2", "SABnzbd"), log("06", end),
            log("07", "Applying cached filters"), log("07", end), log("08", start),
        ]
        expected = successful_scans([log("01", start), log("01", end), log("04", start), log("04", end)], "Formula 1")
        self.assertEqual(len(expected), 2)
        self.assertEqual(successful_scans(log_text, "Formula 1"), expected)
        with TemporaryDirectory() as tmp:
            logs = Path(tmp)
            (logs / "sabnzbd.log.1").write_text("".join(log_text[:1]))
            (logs / "sabnzbd.log").write_text("".join(log_text[1:]))
            self.assertEqual(scan_state(logs, logs, "Formula 1", expected[-1] + 3600)["scans"], expected)

    def test_fallback_requires_three_scans_and_alert_requires_one_more(self):
        hour = 3600
        end = 2_000_000
        item = Scheduled("2027", 1, "Race", "Bahrain", ("Bahrain",), end)
        missing = {("2027", 1, "13"): item}
        overdue = [(item.key, "Race")]
        stamps = [end - hour, end + hour, end + hour + 60, end + 2 * hour]
        self.assertFalse(enough_scans(stamps, end, hour))
        admitted, notices, stale, evidence = choose_fallback(
            missing, overdue, {"scans": stamps, "opened": {}}, hour, end + 25 * hour)
        self.assertFalse(admitted or notices)
        self.assertTrue(stale)
        evidence["scans"].append(end + 25 * hour)
        admitted, notices, stale, evidence = choose_fallback(
            missing, overdue, evidence, hour, end + 25 * hour)
        self.assertEqual(admitted, missing)
        self.assertFalse(notices or stale)
        evidence["scans"].append(end + 26 * hour)
        self.assertEqual(choose_fallback(missing, overdue, evidence, hour, end + 26 * hour)[1], overdue)


if __name__ == "__main__":
    unittest.main()
