"""Render the native SABnzbd template without calling SMTP.

Run with SABnzbd's existing Python and provide template and baseline paths.
"""
from email import policy
from email.parser import BytesParser
from pathlib import Path
import sys

from Cheetah.Template import Template
from sabnzbd.emailer import _prepare_message

DIRECTIVES = {
    "directiveStartToken": "<!--#",
    "directiveEndToken": "#-->",
    "prioritizeSearchListOverSelf": True,
}


def render(template, **values):
    fields = {
        "to": "preview@example.invalid",
        "from": "sabnzbd@example.invalid",
        "date": "Sat, 12 Dec 2026 20:19:00 +0800",
        "end_time": "2026-12-12 20:19:00",
        "name": "Formula1.2026.Round23.Abu.Dhabi.Post-Race.Press.Conference.F1TV.1080p",
        "size": "5.36 GB",
        "path": "/data/net/complete/formula1/example",
        "cat": "f1",
        "status": False,
        "msgid": "",
        "stages": {"Repair": ["Verified"], "Unpack": ["Unpacked"]},
        "script": "formula1_sabnzbd.sh",
        "script_output": "",
        "script_ret": 1,
        **values,
    }
    with Path(template).open(encoding="utf-8") as handle:
        raw = Template(file=handle, searchList=[fields], compilerSettings=DIRECTIVES).respond()
    message = BytesParser(policy=policy.default).parsebytes(_prepare_message(raw))
    assert not message.defects, (message.defects, raw)
    assert message["To"] == fields["to"]
    assert message["From"] == fields["from"]
    return message["Subject"], message.get_content()


template, baseline = sys.argv[1:]
for status in (True, False):
    args = {"cat": "tv", "status": status, "script": "other.sh", "script_output": "Original output"}
    actual_subject, actual = render(template, **args)
    expected_subject, expected = render(baseline, **args)
    assert actual_subject == expected_subject
    assert actual.strip() == expected.strip(), (actual, expected)

script_log = (
    "[Formula 1] diagnostic line\n"
    "[Formula 1] Outcome: Held: invalid media | Job: fixture | "
    "Incoming media did not pass playback validation. ffprobe: protected video track (encv); source preserved"
)
subject, body = render(template, script_output=script_log)
assert subject == "[Hubble] Formula 1 SABnzbd - Held: invalid media"
assert "Action taken: The incoming job was held for review." in body
assert "Submit a distinct playable release" in body
assert "diagnostic line" not in body

success_subject, success_body = render(
    template,
    cat="formula1",
    status=True,
    script_ret=0,
    script_output="[Formula 1] Outcome: Imported | Job: fixture | Destination: /data/formula1/example.mkv",
)
assert success_subject.endswith("Imported")
assert "Published the byte-verified, sample-checked copy" in success_body
_, warning_body = render(
    template,
    status=True,
    script_ret=0,
    script_output="[Formula 1] Outcome: Imported | Job: fixture | Cleanup: WARNING: source cleanup incomplete",
)
assert "reported an import or cleanup warning" in warning_body
_, failure_body = render(template, script="", script_output="")
assert "without a Formula 1 importer outcome" in failure_body
assert "Published" not in failure_body
print(f"Subject: {subject}\n\n{body}", end="")
