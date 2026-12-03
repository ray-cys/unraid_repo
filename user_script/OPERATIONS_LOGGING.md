# Operational logs and notifications

Active Hubble scripts embed the same functions from `tools/operations_contract.sh`.
They remain standalone when restored from Unraid flash. Run
`python3 tools/sync_operations_contract.py` after editing that source; the contract
fixture checks every embedded copy.

Operational lines use:

```text
2026-11-24 21:00:00 | INFO | media_cleanup | run=12345 | phase=arr/Sonarr | Completed verified cleanup; pending entries retained for the next run
```

`INFO` records ordinary work and safe deferrals, `WARNING` records attention,
`ERROR` records a failed operation, and `CRITICAL` retains an urgent service or
storage fault. A deferred action was not performed. Unverified evidence is not
success. Recovery requires the owning workflow's evidence checks. Native CLI
reports, JSON, checksums and third-party diagnostic excerpts keep their formats.
The log line limit is 4 KiB. Scripts retain their existing storage and rotation
budgets. Metadata audit additionally keeps a 2 MiB operational log, two rotations
and 30-day rotated-log retention. User Scripts' `clearLog=true` keeps its UI
console on the latest run; retained operational history stays in bounded logs.

Emails use `Status`, `Summary`, and `Actions and findings`. `ATTENTION` means a
warning/alert; `UPDATE` covers an informational action or recovery. Exact
completion, failure, deferral, recovery and required intervention are described in
the evidence below those common labels. The notifier does not infer successful
repairs, remove original details or advance a producer's delivery checkpoint.
Every delivery has a timeout with termination escalation. Healthy quiet periods,
daily/weekly grouping and existing acknowledgement/reminder policies are retained.

Notification bodies lead with current attention and recorded actions, then useful
progress or verification details. Repeated diagnostic paths, counters and generic
instructions stay in saved reports/logs. Exact entity/job IDs remain the delivery
identity; concise display never substitutes for native read-back or payload proof.

- Integrity reports show actionable files/replacement outcomes before scan
  coverage. Pending confirmation does not authorize replacement.
- Backup audits remain silent when healthy. Remote backups retain start/final
  notices, copy results, verification, restore-check and ISS shutdown outcomes.
  A verified copy with a failed restore sample is reported as separate outcomes;
  ISS becoming unreachable is not proof of physical power-off.
- The Docker watchdog groups conditions by container, shows changed findings and
  persistent critical conditions, and summarizes unchanged warnings. A verified
  restart awaiting stable probes is pending recovery, not a new content failure.
- The weekly stack report puts attention groups before completed outcomes;
  producer counts and evidence limits follow the findings. Reporting never
  performs the producer's corrective action.
- System update reports retain one current outcome per application. Automatic
  retries/verification share one follow-up note instead of repeated per-app
  no-action text. Normal batching and urgent delivery remain producer-owned.

## Media coordination

- Health owns Arr/SAB collection and download/import workflow findings.
- Integrity owns repeatable corruption and replacement verification. Health links
  an exact matching download to `integrity:JOB_ID`; independent API/import faults
  remain visible. Integrity recovery remains disabled until explicitly enabled.
- Metadata owns the weekly MetaFusion/Kometa review and guarded personal-template
  reconciliation. Native Kometa does not share the writer lock: native log
  identity/activity is rechecked before publication and changes are deferred within
  three minutes of a four-hour boundary. This reduces overlap; it cannot make an
  arbitrary third-party/manual start atomic with a filesystem rename.
- Cleanup owns library-deletion follow-up, SAB payload cleanup and bin retention.

`action-budget.json` in the health state directory coordinates new health and
integrity automation: at most two workflows in one parent run and four in rolling
24 hours. A rejection plus its paired replacement search is one workflow; it is
not a promise about the number of downloads Arr may subsequently produce. The
first reservation seeds existing recent journals. A confirmed pre-HTTP local
refusal releases its slot; uncertain dispatched actions retain theirs and are
never replayed merely because delivery/read-back failed. Invalid ledgers block new
work and require attention. Read-only reconciliation can continue.

Metadata records each completed or deferred invocation and weekly-report outcome
separately. Pending weekly email bodies survive later producer snapshots. Metadata
and integrity release their export leases during delivery and reacquire them
before acknowledging. Health also commits and releases its parent lease before
calling the integrity executor, so a retained parent descriptor cannot block export. An export-lease failure stops further state writes.

Integrity receipts expose current-version coverage, unknown pending age and
consecutive completed scans without progress. An incomplete or deferred scan is
not a clean result. Backup health checks for stale metadata receipts, failed weekly
reporting and three completed integrity scans without measurable progress. These
checks do not add a schedule or enable integrity replacement.

### Notification presentation review — 3 December 2026

The deployed inventory contains 19 scripts, including the startup audit. This
review concerns email presentation, not a requirement that every producer use
identical sections or issue a daily email. Monitoring findings, actions actually
taken, recommendations, recovery and verification coverage remain distinct.

| Script | Presentation assessment | Remaining refinement |
| --- | --- | --- |
| backup_boot_disk | Clear single-backup outcome; adapted to backup use | Optional: move full SHA-256, backend and destination references out of the main email |
| backup_cache_appdata | Aligned: concise outcome, failures, retained protection and restart/readiness results | None required for this concept |
| backup_health_audit | Mostly aligned: attention first, ownership and verification scope explicit | Optional: shorten routine successful evidence when an unrelated finding triggered delivery |
| backup_media_remote | Aligned: failed jobs first, transfer/verification/restore/shutdown distinguished | None required for this concept |
| backup_vault_remote | Aligned: verified copy separated from drill, retention and shutdown outcomes | None required for this concept |
| backup_restore_drill | Needs refinement: result paragraph mixes checked items, failures and coverage limitations; some failure paths are only one line plus references | Group passed/failed/unverified checks, state temporary extraction/cleanup actions and give a specific next step |
| dns_redundancy_watchdog | Needs refinement: raw booleans, transport timings and both resolver inventories lead the email | Lead with resolver impact, recovery actions, unresolved findings and next step; retain detailed probes in reports |
| docker_service_watchdog | Aligned: exact-container groups, current attention, recovery verification and bounded unchanged summaries | None required for this concept |
| host_health_monitor | Updated: grouped findings/next steps, actual collection/test-start actions, confirmed recovery and bounded coverage footer | Preserve native evidence and lifecycle suppression |
| host_health_watchdog | Updated: grouped host changes and repeated syslog lines, critical-first evidence, actions/next steps and compact peer context | Preserve delivery journals and event-history uncertainty |
| host_startup_audit | Partially aligned: grouped failures and counts, but ready-container inventory and scope text remain prominent | Lead with failed/pending checks and readiness action; collapse healthy inventory into counts |
| media_cleanup | Reference concept: exact-entity grouping and concise recorded actions/attention | Preserve module-specific file disposition |
| media_health_monitor | Aligned: exact-media grouping, concise current workflow outcomes and next steps | None required for this concept |
| media_integrity_audit | Aligned: media groups, actions/next steps, concise scan progress and proof limits | None required for this concept |
| media_plex_dbrepair | Aligned: per-container finding/action/final state and concise diagnostic evidence | None required for this concept |
| media_stack_report | Aligned for weekly reporting: grouped issue counts, bounded examples and producer-owned outcomes | Preserve the intentionally broader weekly scope |
| media_torrent_management | Console-only by design | Keep email disabled |
| ram_logs_watchdog | Needs refinement: condition transition and largest-directory diagnostics precede a generic action line | Lead with checkpoint/archive/capacity impact, protection action and a concrete next step; collapse healthy directory totals |
| system_update_coordinator | Aligned: one outcome per app/plugin, attention/verification/update/waiting sections and version evidence | None required for this concept |

All live copies were checked against the reviewed deployment registry before
assessment. The four main follow-up candidates are DNS, RAM logs, restore drill
and startup audit. They were reviewed, not reformatted as part of the host-health
notification change. The two backup refinements are optional presentation work.
