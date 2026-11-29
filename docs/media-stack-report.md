# Media stack operational report

`media_stack_report` is a reporting-only User Script. It reads MetaFusion's
native findings and Docker Service Watchdog's Kometa, Recyclarr and ImageMaid
catalogues, then prepares one combined **Media Stack Weekly Review**. It does
not inspect application reconciliation capabilities, obtain a producer writer
lock, modify YAML, start repairs, run a sync or restart a container. MetaFusion
owns metadata/artwork generation and maintenance.

## Schedule and renderer dependencies

The native cron remains `55 3,7,11,15,19,23 * * *`: six brief checks daily,
with one Sunday 11:55 Singapore-time reporting deadline. Frequent checks refresh
the watchdog handoff and retry pending delivery; they are not six daily emails.
A weekly-only invocation would exceed the eight-hour handoff freshness allowance
and restore routine producer warnings.

Kometa's existing Python runtime is the primary renderer; ImageMaid's existing
Python runtime is the fallback. Each attempt is bounded to 25 seconds, and
invalid output also triggers fallback. On fallback, Kometa configuration
attribution is disabled before reading `/config/config.yml`; ImageMaid's
configuration is never used to attribute Kometa sources. Native source/library
context remains available; missing attribution is explicitly unknown. No new
container, startup setting or Unraid Python installation is required.

`KOMETA_CONTAINER` and `REPORT_FALLBACK_CONTAINER` select the existing workers.
`STACK_REPORT_RENDERER_LOCK_DIR` defaults to `/run/media-stack-report-renderers`.
Only the selected renderer's lease coordinates with its Docker update. Pending
renderer handoffs are skipped so another worker can render; an in-progress
report finishes before that worker is stopped. Plex and MetaFusion updates do
not wait for an obsolete metadata-writer lock or this report's future cron slot.
Native application activity, database-repair and backup guards remain in force.

The report keeps its own `report.lock`, state-export protection, appdata-backup
deferral and watchdog handoff. Both renderer failures preserve the delivery
deadline and pending evidence; the watchdog's ordinary alert fallback remains
independent. Only `media_stack_report` is scheduled; its predecessor's folder,
state/log paths and schedule entry move together during deployment.

The native User Scripts schedule remains authoritative. The weekly deadline is
Sunday 11:55 Asia/Singapore; delayed delivery occurs at the next eligible run.
Normal and `--weekly-report` invocations perform the same reporting workflow.
Initialization sets the next future deadline without an immediate backfill email.
Healthy unchanged weeks and first-time readback confirmations do not generate
all-clear email.

```bash
audit=/boot/config/plugins/user.scripts/scripts/media_stack_report/script
/bin/bash "$audit" --report-preview
/bin/bash "$audit" --weekly-report
/bin/bash "$audit" --version
```

Preview prints the full current review without email, report-state updates or
application changes. `--weekly-report` honours the existing deadline; it does
not force an extra email. Appdata backup and update coordination defer normal
collection/delivery during planned downtime. There is no idle-state or
reconciliation-capability prerequisite. The audit lock serializes its own
reporting, while the shared export lock protects persistent evidence.

## MetaFusion evidence

The reader consumes the existing bind-mounted
`/mnt/cache/appdata/metafusion/reports/findings-latest.json`, schema version 1.
It supports older exports as well as optional new fields. Missing, malformed,
future-dated, over-32-MiB, stale (eight hours) or incomplete exports are reported
as unverified. One producer's failed coverage does not prevent the other
producers' findings from being presented.

Open findings retain their exact server, library, Plex/TMDb identity, operation,
reason, evidence and first/last checks. They remain open until native evidence
resolves them; skipped processing, unchanged output and absence from a later
sample are not recovery proof. Known provider gaps, policy holds, processing
failures and output-ownership conflicts stay distinct. Suggested checks respect
native ownership; this audit never overwrites generated output.

### Plex readback and delayed publication

Optional `run.plex_readback` and retained `run_history` observations identify
individual metadata fields and artwork paths. The report distinguishes:

- `confirmed`: Plex matched this exact output at the recorded check time.
- `different`: Plex exposed a different value or artwork selection.
- `unverifiable`: the check could not establish an outcome; it is not a proven mismatch.
- Unknown/conflicting outcomes: retained as unverified evidence for review.

The full report includes exact identity, output root/path, write/check times,
publication time, native sequence and next eligible native retry where supplied.
Email includes counts and specific open-output details within the shared budget.
A confirmed summary does not resolve a pending season poster. First-time
confirmations are observations, not recovered incidents. Only exact native
`recently_resolved` findings supply incident recovery counts.

A durable outbox may publish a check after an interruption, even when its check
time predates the previous weekly report. Sequenced events use exact identities
and delivery fingerprints instead of being discarded by check age. Historical
checks retain their original time and are explicitly not current Plex verification.
Matching newly published confirmations can report their exact historical recovery.
Sequence numbers alone are not identities: restored databases, different output
roots and different Plex objects cannot collapse into one event.

Delivery tracking advances only when the existing report is accepted or a quiet,
healthy due report completes. Preview and ordinary checks before the deadline do
not consume observations. An undelivered report retains its exact events and
proposed tracking state for retry, even when newer evidence arrives. Readback
tracking retains up to 4096 identities and recovery tracking up to 8192, with a
45-day horizon; bound eviction is disclosed. Source histories remain limited by
native retention. Reports cannot reconstruct observations never exported.

Empty or absent readback data does not prove every output reached Plex or that
no first check is pending. Native Plex mode uses its direct-write verification;
automatic Kometa readback is not applicable there. Malformed readback data causes
a coverage warning without discarding other valid findings. No readback outcome
forces a Kometa run, edits YAML or reapplies artwork.

### Extraction coverage and managed posters

Optional `run.extraction_coverage` reports configured output counts per library:
current native evidence, previously verified, provider missing, deferred,
policy protected, never checked, unknown child inventories and managed-file samples.
Counts describe outputs, not unique titles. Previously verified is not current
verification. In Kometa mode metadata coverage concerns generated output; Plex
application is established separately by native readback.

Managed-file checks rotate through a native sample, not the entire filesystem.
`managed_file/...` findings distinguish the owning native check from provider
artwork gaps. MetaFusion repairs eligible missing managed movie/series/season
poster paths using its durable queue: up to eight queued destinations per
library per run, with a 24-hour wait when an attempted output remains missing.
The current findings export does not expose every queue deadline or distinguish
all missing/empty cases, so the audit does not invent a queued repair or due time.
Empty, unreadable, unexpected, excluded or changed destinations require the
native policy/review indicated by evidence.

A native `verified` managed-file recovery means a nonempty regular file was
observed. It does not prove MetaFusion performed the repair—the file could have
been restored manually—and it does not prove Plex selected that image. Unknown
future coverage states remain visible; malformed library coverage preserves the
valid libraries and produces a coverage warning.

## Kometa, Recyclarr and ImageMaid

Docker Service Watchdog remains the only native-log collector. Kometa catalogue
context retains source/library/collection/overlay scope, severity, occurrences
and exact recovery evidence. Two completed normal runs with positive same-scope
completion and no findings establish scope recovery. Skipped collections,
partial logs and one clean run do not. Current configuration can be read for
unambiguous library attribution; it is never changed.

Recyclarr uses native `/cron.sh` whole-job scheduler identity and recorded
errors/warnings. Per-instance `Completed at` lines do not prove whole-job success.
ImageMaid uses complete native start/terminal/footer evidence, reasons and
operation counts only when recorded. Its weekly completion allowance is 192
hours. Neither application is run or reconfigured by this script.

Producer catalogues remain in the watchdog's existing `state.json`. Recent run
receipts and resolved causes retain 14 days, capped at 128 runs and 256 causes per
producer. Missing/stale/gapped/capped evidence cannot establish a clean history.
Confirmed removed applications retire from reporting; no script edit recreates
them. Actual discovered container/profile identities are used.

Only routine job-error/job-warning email is delegated when that producer has a
current valid reporting handoff. Stale or failed handoff restores ordinary
watchdog reporting. Availability, fatal errors, missed deadlines and restart
permissions remain independent. Neither native content findings nor pending
poster repairs authorize a container restart.

## Notifications and persistent files

The combined email interleaves all four producers within 20 entries and 24 KB.
It includes actionable reasons, native recovery evidence, uncertainty and omission
counts. The full report retains exact per-identity details and recommendations,
including entries omitted from email. Paths, URL queries and credential-shaped
fields are redacted before presentation.

Only `weekly-report.txt` and `weekly-report.previous.txt` are retained. They
rotate on a new weekly report, not ordinary checks or retries. Persistent
`weekly-report-state.json` contains the deadline, handoff freshness and bounded
delivery fingerprints. `weekly-pending-notification.json` exists only while an
exact report awaits accepted delivery. The log, audit lock, execution receipt and
latest status receipt use the existing shared operational format. No
reconciliation ledger or per-run configuration status is produced.

The adapters are maintained in `tools/metafusion_readback_review.py` and
`tools/metafusion_extraction_review.py`, embedded with
`tools/sync_metafusion_readback_review.py`. Scheduled-job reducer/presentation
helpers remain embedded through their existing generators. There is no new
runtime helper installation or Unraid Python/package requirement; the existing
Kometa or ImageMaid Python runtime executes the read-only report.
