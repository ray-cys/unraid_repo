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
`/mnt/cache/appdata/metafusion/reports/findings-latest.json`, schema version 2 (`kind: summary`). Totals come from `open_count`, with the
breakdown from `open_by_reason`; `run`, `run.changes`, `issue_groups` and
`provider_field_gaps` remain available. Summary arrays are intentionally absent.
The installed schema-1 producer remains supported during its Docker rollout.
A native detailed JSON export can also be supplied through the existing
`METAFUSION_FINDINGS_FILE` override: its `data.open`, `data.recently_resolved`
and `data.run_history` collections preserve exact item/recovery reporting.
The script does not invoke exports or manufacture resolved events from absent
summary arrays. Existing delivery ledgers survive summary-only runs. Missing, malformed,
future-dated, over-32-MiB, stale (eight hours) or incomplete exports are reported
as unverified. One producer's failed coverage does not prevent the other
producers' findings from being presented.

When detailed evidence is supplied, open findings retain their exact server, library, Plex/TMDb identity, operation,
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

The combined email interleaves its producer sections within 20 entries and 24 KB.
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

## Media health, integrity and cleanup overview

The weekly review also reads these bounded, atomic producer documents:

- `media_health_monitor/state.json`: supported state version 17, current issue lifecycle and per-collector coverage. Health evidence older than 20 minutes is historical. Issues group by application, classification, severity and workflow state; groups show counts, up to three examples and recorded reasons. Acknowledged issues remain included. Administrative/unknown-outcome closures remain distinct from recorded lifecycle resolutions. A resolved issue is not independently asserted to prove an import.
- `user_scripts_status/media_integrity_audit.json`: schema 1/evidence schema 2, verification coverage, actual scan/decode timestamps, latest run counters, library progress, replacement eligibility and native finding examples. Evidence older than eight days is historical. Pending verification is not corruption; a retained recovered-action count is not a weekly recovery total.
- `media_cleanup/latest-full-run.json`: schema 1, full-scope production receipt. Preview/manual module runs and active runs are not completion evidence. Each module shows its outcome, reason, completed actions, protection counts and pending work. Evidence older than two days is historical. Arr episode/season/series unmonitoring, retirement, sidecar quarantine, empty-directory removal, SAB payload cleanup and bin purges retain their own meanings.

`MEDIA_HEALTH_STATE_FILE`, `MEDIA_INTEGRITY_RECEIPT_FILE` and `MEDIA_CLEANUP_RECEIPT_FILE` can override these defaults. Each document is limited to 32 MiB with a ten-second parse bound. Missing, malformed, unsupported, future-dated or stale evidence cannot imply a clean system. No APIs or media-directory scans are added. No producer state is changed. Producer execution, source fields and coverage remain authoritative.

Cleanup receipts observed at the existing six daily checks are deduplicated by run ID. Up to 64 receipts within 14 days are retained inside the existing weekly state. Seven-day totals explicitly cover **observed production runs**, including committed actions in a deferred/failed run. Runs overwritten between checks cannot be reconstructed. The renderer never subtracts cumulative counters or manufactures full-week totals. Existing pre-deployment history is not backfilled.

Email uses a summary followed by grouped findings/actions, a shared 20-entry/24-KiB budget and explicit overflow counts. Repeated Kometa/job findings with the same reason, source and workflow status are grouped; native exact details remain in the full report. Two full reports remain the retention limit. Similar health issues show a count with bounded examples; their exact records stay in health state. The report preserves the existing Sunday deadline and delivery retry journal. Urgent alerts and producer-specific detailed weekly reviews keep their existing delivery policies; this release does not disable them.

The script remains a separate read-only reporting consumer. Additional receipt adapters below cover Plex maintenance, backup/restore protection and media-container updates. Producer actions and urgent notifications stay with their owners; no second log scan or corrective watchdog is added.

## Plex maintenance, protection and media-container updates

The weekly report now also consumes local, bounded producer documents for:

- **Plex DBRepair:** latest receipt status, aggregate healthy/repaired/failed counts and recorded warnings. It does not follow the receipt's report/log paths or check the databases again. The latest native receipt currently provides aggregate results for configured Plex instances, rather than a structured per-instance breakdown.
- **Media backup:** latest execution outcome alongside the separate schema-2 last-success receipt. Copy proof requires every named rsync job to have exit zero and a valid producer run/policy identity. A newer failed run cannot refresh an older success. The report explains rsync verification scope; it does not imply a full mirror rehash. Transfer-linked restore results are shown when exported; older receipts remain explicitly unverified for that sample.
- **Vault backup:** latest execution outcome and the independent ISS SHA acknowledgement. The acknowledged request ID and source must match the current completed local generation plus manifest digest to establish delivery currency. No wake, SSH, hashing or remote inspection occurs. A pending new generation is reported rather than claiming an old delivered copy protects it.
- **Restore drill:** latest recorded outcome and bounded native summary. A sample pass is distinct from full restore/boot validation. Vault-linked sample status/time remains separate: `not_due` or skipped is not a new successful sample. Producer scheduling is not changed (the local standalone restore job can remain disabled while producer-driven drills operate).
- **Media Docker updates:** coordinator schema-1 journal, verified completed installations since the last accepted weekly report, unresolved verification and available candidates grouped by hold categories. Installer exit zero alone never counts as installed. Only coordinator `COMPLETED` jobs with valid verification timestamps qualify. Up-to-date apps and removed current candidates are omitted. Renamed containers match media families through current container/image identity; historical completed jobs can still be reported after removal. Plugins and unrelated host applications are outside this section.

Freshness defaults and override environment variables:

| Evidence | Allowance | Override |
| --- | --- | --- |
| Plex maintenance | 8 days | `PLEX_MAINTENANCE_MAX_AGE_SECONDS` |
| Media backup success/execution | 8 days | `MEDIA_BACKUP_MAX_AGE_SECONDS` |
| Vault delivery/execution | 3 days | `VAULT_BACKUP_MAX_AGE_SECONDS` |
| Local restore sample | 35 days | `RESTORE_DRILL_MAX_AGE_SECONDS` |
| Prolonged update candidate | 48 hours | `MEDIA_UPDATE_PROLONGED_SECONDS` |

The updater journal must have a completed observation within an hour. Hold assessments older than an hour and candidate checks older than 24 hours are explicitly historical/unverified. Candidate age describes time since that candidate was observed, not a continuous lock or proof that every maintenance window was missed. Supported freshness overrides are one hour through 366 days; invalid values use the documented defaults. These are reporting limits, not new cron schedules or update policy.

Source overrides are documented in the consolidated CLI reference. All readers retain the existing 32-MiB/ten-second limit. Missing, malformed, unsupported and future-dated evidence produces a coverage warning while other owners continue. The email reserves an entry for each owner before rotating additional detail, so a large metadata catalogue cannot crowd out backup or update findings. Counts/overflow remain bounded by the common email limit; detailed evidence remains in the two retained full reports and producer states. No corrective operation or producer notification policy is changed.
