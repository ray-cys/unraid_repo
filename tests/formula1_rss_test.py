"""Test season-independent RSS patterns and scoped rule reconciliation."""

from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from formula1_rss import LEGACY, OLD_SESSIONS, RECOVERY, reconcile, rules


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


if __name__ == "__main__":
    unittest.main()
