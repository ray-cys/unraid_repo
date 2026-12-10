# Media stack operational report

`media_stack_report` is a reporting-only User Script. It reads MetaFusion's
native findings and Docker Service Watchdog's Kometa, Recyclarr and ImageMaid
catalogues, then prepares one combined **Media Stack Weekly Review**. It does
not inspect application reconciliation capabilities, obtain a producer writer
lock, modify YAML, start repairs, run a sync or restart a container. MetaFusion
owns metadata/artwork generation and maintenance.

## Schedule and renderer dependencies

The enabled User Scripts cron is authoritative. The report reads it at each
invocation and aligns its preferred Sunday 11:55 Singapore-time review to the
first actual native invocation at or after that time. Hubble currently uses
`25 0,4,8,12,16,20 * * *`, making its normal Sunday delivery opportunity **12:25**.
A timing change is discovered without adding cron entries or moving application
schedules. Existing overdue delivery remains pending across a schedule change.
Invalid or unsupported native timing retains the deadline and appears as
unverified coverage. Frequent checks refresh the watchdog handoff and retry
pending delivery; they are not daily report emails.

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

The reader consumes only `findings-latest.json`, compact schema version 2
(`kind: summary`), discovered through MetaFusion's container mounts. An explicit
`METAFUSION_FINDINGS_FILE` may select another compact summary file.

- `actionable_count`, `new_actionable_count` and `actionable_examples` provide the required attention contract. Passive provider waits are diagnostics, not user-action findings.
- `open_count` supplies the current total.
- `open_by_reason` supplies grouped counts, including unknown future reasons.
- `issue_groups` supplies native group counts and example finding references.
- `provider_field_gaps` distinguishes unavailable provider fields.
- `run` supplies the latest run's status, changes, actions, coverage and build.

Latest-run changes are labelled as one run's observations. They are not weekly
activity totals or independently verified recoveries. Detailed finding exports,
per-item lifecycle parsing, retained run-history merging and recovery-delivery
ledgers are not consumed. The report does not reconstruct them from logs or
change MetaFusion's published files.

Missing, unsupported, malformed, future-dated, over-32-MiB, stale (eight hours)
or incomplete exports are reported as unverified. Counts are validated and
unknown reasons remain visible. An unavailable MetaFusion export does not hide
other producers' findings. A healthy zero-open summary does not produce an
all-clear email solely because its latest run reports resolved findings.

### Extraction coverage and managed posters

Optional `run.extraction_coverage` reports configured output counts per library:
current native evidence, previously verified, provider missing, deferred,
policy protected, never checked, unknown child inventories and managed-file samples.
Counts describe outputs, not unique titles. Previously verified is not current
verification. In Kometa mode metadata coverage concerns generated output; Plex
application is established separately by native readback.

Managed-file checks rotate through a native sample, not the entire filesystem.
The report presents the exported coverage counts; it does not infer an exact
queued repair, deadline or completed repair from them. MetaFusion owns missing
output verification and repair policy. Unknown future coverage states remain
visible; malformed library coverage preserves valid libraries and produces a
coverage warning.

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
`weekly-report-state.json` contains the deadline, handoff freshness and current
producer summaries. `weekly-pending-notification.json` exists only while an
exact report awaits accepted delivery. The log, audit lock, execution receipt and
latest status receipt use the existing shared operational format. No
reconciliation ledger or per-run configuration status is produced.

The compact adapter is maintained in `tools/metafusion_summary_review.py` and
coverage presentation in `tools/metafusion_extraction_review.py`, embedded with
`tools/sync_metafusion_reporting.py`. Scheduled-job reducer/presentation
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

### Completed torrent movement

The weekly report reads the torrent manager's single rolling receipt at
`user_scripts_status/media_torrent_management.json`. It reports completed files,
logical payload bytes transferred in seven days, and logical destination change
(new bytes minus previous sizes of replaced destination files). These figures are
not physical allocated space or measured network traffic. No extra library scan
is performed. Torrent management itself remains console-only.

Receipts retain 35 days, capped at 512 run snapshots. Repeated checkpoints update
the same run rather than adding its totals again. Failed/interrupted units are
excluded from proven totals and coverage is marked partial. The first week starts
with the next measured run; historical transfers are not reconstructed. Removing
the installed torrent script removes the weekly expectation for its receipt.

## Compact request, import, subtitle and Plex pipeline

Bounded native read-only GETs supplement published producer receipts for Seerr,
Sonarr/Radarr, Bazarr and the primary `plex-media-server`. Configuration/credentials
are discovered through current mounts; no API key or request-user identity is
printed in the report. Complete native IDs, not title similarity, join stages.

Bazarr required-subtitle waits are grouped with the affected title in this compact
pipeline, not a separate email section. Unreleased titles, unmonitored targets and
retirement/protection rules exclude inappropriate overdue claims. Plex absence
requires compatible server/external identity, complete relevant GUID coverage,
current upstream media, a 24-hour grace and two observations. File identity changes
reset the grace. Show presence does not prove every episode is playable.

Weekly totals cover native import/replacement pairs, observed SAB completions,
subtitle events and request-availability transitions. Request fulfilment starts
from the observed baseline; old available requests are not invented as this
week’s completions. Missing/incomplete collectors remain explicit coverage gaps.
The existing bounded weekly state retains pipeline evidence; two full reports
keep omitted title details. No request approval, search, import, Plex refresh,
metadata reconciliation or deletion is performed by this report.

Retirement approvals and blockers use compact cleanup state plus current native
Arr catalogue/tag labels when available. Continuing-series approvals, intentional
`keep-in-arr` protection, blocked holds, and recorded weekly cancellations/removals
are grouped with counts and bounded examples. This report never grants permission,
changes tags, re-enables monitoring or removes an Arr entry. Missing current native
evidence is not treated as proof that a blocker cleared.

## Dynamic schedule-conflict review

The weekly report reads enabled, installed User Scripts schedules and supported native
Kometa, MetaFusion, ImageMaid, Recyclarr and SAB schedules. Removed/disabled scripts
and removed apps do not retain projected slots. No Docker, application or cron
schedule is changed. Unsupported timing remains unverified.

Completed runtime evidence comes from the Docker watchdog and script execution
receipts. The existing weekly-report state retains at most 64 unique completed runs
per current identity, for 14 days. A runtime projection requires at least three
recent completed observations; repeat collection does not inflate the sample count.
The seven-day projection uses the measured maximum, without invented durations.
A historical maximum is a planning risk, not a prediction that every run takes that long.

The report groups potential self-overruns and MetaFusion-to-Kometa overlaps under
**Scheduling — Potential run overlaps**. Appdata backup or Plex database maintenance
overlapping Plex-dependent jobs is shown separately as **Maintenance-protected waits**;
existing coordination may defer those runs, and the report does not call this an
application failure. Groups include the next affected slot, sample count, maximum
runtime, projected overlap and affected slot count. Missing timing/runtime evidence
is diagnostic detail in the attachment, not another recurring warning. In particular,
a SAB resume time does not prove when post-processing finishes; without measured
post-processing durations this report does not claim it will finish before MetaFusion.

Read-only `--report-preview` includes the assessment but does not save runtime samples
or send email. Ordinary scheduled checks accumulate samples in the existing state;
there is no new collector job, report archive or timer.

## Dynamic media discovery, freshness and admission

The media scripts resolve unique installed application roles using supported image
identities or an existing `unraid.media.role` label. Labels are read only; no Docker
configuration is edited. Zero or multiple matches hold the affected path-dependent
work. Native API health collection remains independent. Primary Plex reporting
retains its enrolled machine identifier, so renaming does not switch reporting to
a different Plex server. DBRepair already discovers all supported Plex instances.

Integrity scopes come from complete Arr root-folder responses and relevant Plex
library locations, translated through verified bind mounts inside the verifier's
current host-media boundary. Paths outside that boundary, private libraries,
downloads, recycle bins and quarantine remain excluded by explicit policy. The
scanner accepts nested roots without broadening to their parent. Removed scopes
retain inactive file evidence; they do not imply corruption, recovery or deletion.
Existing replacement proof, monitoring/tags and exact native identity safeguards
still apply. A host-media-boundary change remains held for review.

When at least three completed runtimes exist, freshness is calculated from the
largest observed native scheduling gap, measured maximum runtime and bounded finish
grace. This applies to regular media producers, Plex maintenance and media mirrors.
An hourly vault handoff poll does not create an hourly backup requirement; vault
and restore completion evidence keeps its independent meaning. Missing, disabled
or unsupported schedules do not invent a healthy outcome or a new deadline.

`receipts/dynamic-policy.json` is a small, derived receipt published by ordinary
report checks, with an expiry based on the report's native cadence. It contains
freshness calculations and upcoming appdata/DBRepair starts, never credentials.
Integrity, cleanup and torrent management can reduce admission before those starts;
host CPU/memory pressure reduces work within existing ceilings. Torrent admission
is checked between payloads, not by killing an active rsync. Health polling stays
active while new corrective work may wait. Stale/missing horizon evidence falls
back to explicit ceilings and existing live locks/leases; it never grants permission
to ignore a guard. Preview does not publish or modify the receipt.

Schedules, corruption proof, two-run confirmations, tag overrides, retirement holds,
retention and mutation/replacement limits remain explicit policies. Backups retain
existing state-export locks and known state paths; derived receipts can be rebuilt.
