# User Script storage layout

All 19 installed Hubble scripts use this storage contract. Durable script-owned files are categorized; their JSON schemas remain purpose-specific.

```text
/mnt/vault/cloud/logs/script/<script>/
  state/         Current/previous state, pending actions, notification tracking, policy
  receipts/      Completion/action evidence and coverage results
  reports/       Human-readable and rendered JSON reports; existing bounded retention
  logs/          Operational logs; per-run or rolling according to script role
  cache/         Cached API/history evidence and other regenerable working data
  archive/       Manual snapshots, dismissal records and retained state backups
```

Media cleanup keeps separate `arr/`, `sab/` and `quarantine/` sections beneath the appropriate category. Its operational log remains one combined file in `logs/`. The host monitor keeps its device/filesystem/history/notification organization beneath `state/`; its completion receipt is in `receipts/` and retained state snapshots are in `archive/state/`.

## Per-run operational logs

The five-run policy applies to `backup_boot_disk`, `backup_cache_appdata`,
`backup_health_audit`, `backup_media_remote`, `backup_restore_drill`,
`backup_vault_remote`, `host_health_monitor`, `host_startup_audit`, `media_cleanup`,
`media_integrity_audit` and `media_plex_dbrepair`.

```text
logs/current.log                              Latest running or completed invocation
logs/archive/run-YYYYMMDD_HHMMSS_PID_RANDOM.log.gz  Prior completed/interrupted invocation
```

`RUN_LOG_KEEP=5` counts the current log and four previous run archives together.
The next eligible run compresses the previous log, starts a fresh current log and
prunes the oldest archives. Failed runs count too; a crash does not discard their
output. Active-owner checks and the script's normal lock prevent overlapping
invocations from rotating a live writer's log. Help, saved-status reads, idle ISS
checks and duplicate startup checks do not create run archives.

Size safeguards retain bounded diagnostic output within one run rather than
splitting that run across numbered rotations. Logging failure cannot create a
second successful backup, repair or verification claim. Reports, receipts,
application data, state journals and backup generations have separate retention.
Remote-mirror rsync diagnostics remain separately bounded (five files per job);
integrity's short priority-worker log keeps its existing rolling bound.

The hidden `.current-run` and `.run-log.lock` are logging metadata, not application
state. They protect ownership and interrupted archive publication. Do not edit
or delete them while a script is running. Old-name log conversion is deployment
work; scripts do not carry a runtime migration or recreate superseded log names.

## Latest-report email attachments

Attachments are enabled for the following report notifications. Only the current
report is selected; previous reports, archived logs and raw application state are
never attached.

| Script | Latest attachment source under its owner directory |
| --- | --- |
| backup_health_audit | `reports/latest-report.txt` |
| media_health_monitor | `reports/latest-notification-report.txt` (current notification and allowlisted active finding details) |
| media_cleanup | `reports/latest-notification-report.txt` (the selected batch and its full action evidence) |
| media_integrity_audit | `reports/latest-report.txt` |
| media_plex_dbrepair | The current invocation's `reports/media_plex_dbrepair-<run>.txt` |
| media_stack_report | `reports/weekly-report.txt` |
| system_update_coordinator | `reports/latest-update-details.txt` |

The existing concise message remains the email body. Attachment-capable messages
use one email path through Unraid's existing PHP/sendmail configuration. Native
browser/push routing remains enabled as configured; its built-in email bit is
excluded for that particular message to prevent a second email. Other messages
and scripts retain native delivery. No Unraid system scripts, RAM-based system
configuration, SMTP configuration, startup hooks or schedules are edited.

Pending delivery lives under `state/notification-delivery/pending/<id>/`. A frozen
TXT copy and its checksum stay with the original message if sending fails. The
five-minute media health run retries up to three eligible queued messages across
these seven owners; there is no new cron. Retrying an email does not intentionally
repeat an already submitted browser/push notice. Current email policy is checked
again before retry. Each email contains one report, limited to 900 KiB; per-owner
queues are bounded to 20 messages and 8 MiB of report snapshots. Credential-like
values and emoji are removed from email content without editing source reports.

`state/notification-delivery/latest.json` distinguishes durable queue acceptance,
SMTP acceptance, policy-paused delivery and an uncertain interrupted submission.
A successful transport submission does not prove inbox delivery. Pending payloads
are deleted after acceptance; the latest small receipt remains. Interrupted SMTP
submission is not blindly replayed: the snapshot is retained and a separate native
attention notice is submitted once. Invalid/missing/oversized reports or changed
native routing use the ordinary summary path with an attachment-unavailable note.
Alerts without a current report continue without an old attachment.

### Reading an attachment email

Attachment emails keep the finding, actions, waiting work and next step in the
body. Internal log/state/report paths, tracking references, delivery timestamps
and duplicate mail headers remain in the detailed report. Essential recovery
commands and their paths are retained, as are useful application links. The body
ends with **Details: see attached report.** Cleanup groups each entity under
**Needs attention**, **Completed** or **Waiting**, without splitting its action
history. Disposal wording distinguishes Arr entries, script quarantine, proven
native recycling and permanent purge. Presentation does not change actions,
notification frequency or quiet-success rules.

If attachment preparation fails, the original native summary remains available
with the local report path; it is not stripped by attachment-only presentation.
TXT attachments use a **900 KiB (921,600 byte)** decoded-file limit, including
headers and footers. Mail's MIME encoding adds transport overhead; this is a TXT
file-size limit, not a guarantee that the complete email is below 1 MiB.

Each outcome entry contains **Problem**, **Action**, **Result** and **Next step**.
Repeated observations of the same reported item share one entry. An exact entity
reference is used when supplied; presentation grouping never establishes identity
proof or changes an application's state. Unknown outcomes remain unverified.
Critical/error entries precede other unresolved work, then completed outcomes.
Coverage limitations remain visible. Passive provider waits are summarized by
count and do not become claimed failures or recoveries.

Large messages are explicitly marked as shortened. If the report reaches its
budget, it includes whole entries only and states how many outcome entries were
omitted in each priority class, plus the local review location. Omitted entries
remain unresolved unless their producer independently verifies otherwise.

The full redacted source is retained beside the TXT as
`<report-name>.txt.details.json` (schema, owner, original observation time, source
SHA-256 and text). This JSON is **local only**, never attached, and may exceed
1 MiB. Its SHA-256 prefix matches the TXT's report reference. Latest reports and
their detail files are overwritten together on a new publication; weekly
latest/previous pairs rotate together, and DBRepair detail files expire with
their associated TXT. No extra per-run diagnostic archives or schedules are added.
Existing state, receipts and logs remain authoritative for operational history.

The formatter runs under the producer's existing report lock. A formatting
failure preserves the original report, and the transport refuses an oversized
attachment, falling back to the native summary. Preview does not publish a detail
file. Reformatting an existing outcome TXT is idempotent and preserves its full
local detail and observation time. Existing immutable queued snapshots are not
rewritten: any older snapshot above the new cap is held locally with
`email_oversized_held` status instead of being emailed. Other retries retain their
existing policy and do not repeat an accepted email.

No scan, cleanup, recovery action, notification schedule, SMTP configuration or
application settings are changed by report presentation.

The [transport source](../tools/report_attachment.php) and
[standalone embedding tool](../tools/sync_report_attachments.py) are maintained in
GitHub. User Scripts contain their own reviewed copy; there is no runtime GitHub
lookup, external mail service or additional installed package.

## Deliberate exceptions

- Shared receipts, execution tracking, deployment hashes, notification delivery queues and ISS handoff files remain under `user_scripts_status/`. These are shared contracts, not duplicate per-script databases.
- Boot-scoped cursors, health heartbeats, process coordination and leases stay in `/run` or `/tmp`. They must not survive a reboot as valid current evidence.
- Backup-generation manifests/checksums, the boot-backup retention checkpoint, extracted restore databases and application databases remain with their owning backup/application. The layout migration does not relocate application data.
- Existing audit/report lock files retain their coordinated lock paths. The cleanup module's directory lock is boot-scoped at `/run/media_cleanup-arr.lock`.
- Atomic staging files may briefly appear beside their owner's state/report during a write. They are not additional completed reports.

Torrent management already used a `state/` folder and console-only logging; its rolling movement receipt remains shared. RAM-log monitoring already used boot-scoped state and its existing bounded archive store. No duplicate persistent state is added for these exceptions. Device counter files that use a `.log` extension remain under `state/`: they are baselines, not diagnostic logs.

## Documentation location

This guide and the [CLI reference](user-scripts-cli.md) are maintained in GitHub only. Hubble does not generate or retain navigation Markdown or a derived file index. These documents are not runtime dependencies.

The scripts still require their actual state, receipts, reports, logs, caches and recovery history. Shared deployment records, execution receipts, producer-path discovery and ISS handoff JSON remain operational interfaces under `user_scripts_status/`; they are not navigation indexes.

## Per-script reference

Paths below are relative to `/mnt/vault/cloud/logs/script/<script>/` unless marked shared, runtime or generation-local. They describe the configured layout, not a dated inventory or proof that a run succeeded. Scripts may add purpose-specific files within these categories.

| Script | Essential state | Evidence and outputs |
| --- | --- | --- |
| backup_boot_disk | Backup-root `.backup_boot_disk_state.json` at the discovered backup root | `logs/`; checksums beside boot archives; shared execution record |
| backup_cache_appdata | `state/source-discovery.json`; generation-local recovery records | `logs/`; manifests beside archives; shared producer discovery and ISS request |
| backup_media_remote | `state/start-notification.json` | `receipts/performance-latest.json`, `receipts/media-restore-latest.json`, `logs/rsync_raw/`; shared current/last-success receipts |
| backup_vault_remote | `state/notification-state.json`, `state/start-notification.json` | `receipts/restore-drill-latest.json`; shared ISS request/delivery and completion receipts |
| backup_restore_drill | Coverage is retained as evidence | `receipts/restore-coverage.json`, `receipts/media-coverage.json`, `logs/`; shared completion receipt |
| backup_health_audit | `state/state.json`, execution inventory and verification tracking | `reports/latest-report.txt`, `reports/overdue-work.json`, `reports/overdue-work.txt`; shared completion receipt |
| dns_redundancy_watchdog | `state/state.json` | `receipts/latency.json`, `logs/`; shared completion receipt |
| docker_service_watchdog | `state/state.json` | `receipts/jobs/`, `logs/`; shared completion receipt |
| host_health_monitor | `state/devices/`, `state/filesystems/`, `state/notifications/`, `state/history/` and private configuration | `receipts/monitor_receipt.json`, `logs/`, `archive/state/` |
| host_health_watchdog | `state/incidents.json`, `state/host-health.json` | Runtime `/run/host-health-receipt.json`, boot-scoped cursor/spool; shared completion receipt |
| host_startup_audit | Boot-scoped runtime deduplication and notification tracking | `receipts/report-latest.json`, `receipts/report-previous.json`, `logs/`; runtime startup report |
| media_cleanup | `state/arr/`, `state/sab/`, `state/quarantine/`, `state/notification-outbox.json` | `receipts/` including module/action/purge evidence; `reports/notification-latest.json`; combined `logs/current.log` |
| media_health_monitor | `state/state.json`, policy/pack/automation journals and action budget | `receipts/import-receipts.json`, `receipts/health-presentation.json`, `reports/weekly-reports/`, `cache/`, `logs/` |
| media_integrity_audit | `state/state.json.gz`, required previous copy, `state/recovery.json` and notification tracking | `reports/latest-report.txt`, `logs/`; shared scan/recovery receipts |
| media_plex_dbrepair | `state/active-operation.json`, `state/notification-state.json` | `reports/`, `logs/`; shared completion receipt |
| media_stack_report | `state/weekly-report-state.json`, pending delivery and path discovery | `reports/weekly-report.txt`, previous report, `logs/`; shared completion receipt |
| media_torrent_management | `state/state.json`, `state/path-discovery.json` | Console output; shared rolling movement receipt; optional `receipts/duplicate-cleanup-last.json` |
| ram_logs_watchdog | Runtime `/run/ram_logs_watchdog/state.json` and `checkpoint.json` | Shared completion/checkpoint receipt; existing bounded RAM-log archive store |
| system_update_coordinator | `state/state.json`, `state/policy.json` | `reports/latest-update-details.txt`, `logs/`; recovery bundles in backup storage |

## Essential file roles

| Category | Examples and retention responsibility |
| --- | --- |
| state | `state.json`, compressed integrity catalogue, replacement/import journals, notification outbox, update policy; preserve current and required previous copies |
| receipts | Import receipts, purge receipts, per-module completed outcomes, restore coverage; producing script owns retention |
| reports | Latest/previous summaries and bounded weekly reports; producing script owns retention |
| logs | Existing diagnostic log formats; rotation now targets this folder |
| cache | SAB/Arr history caches; retain while the producer needs their evidence; category alone is not permission to delete |
| archive | Manual snapshots, batch-dismissal records and host state backups; existing retention continues |

## Coordinated migration and recovery

The reviewed one-time mapping is `tools/storage_layout.json`; `tools/migrate_storage_layout.php` applies it only during a maintenance deployment with all affected script locks and the exclusive state-export lock held. It is not installed as another scheduled User Script. Normal scripts initialize category directories using the embedded `tools/storage_layout.sh` helper; they do not search or import old layouts at runtime.

The deployment validates public/private script patches and snapshots the scripts, descriptions, deployment registry and critical moved state. Same-filesystem renames preserve file contents, owner, mode and inode; conflicting destinations, symlinks, unexpected changes or cross-filesystem moves stop the operation. A private migration journal records original/current locations and supports rollback before jobs resume. Log payloads are moved, not duplicated into a second large log store. No current checkpoint is reset or action replayed.

The operations-state backup export preserves the new relative folders and excludes logs, caches, reports and archives. Required journals still gate export completion. Restore state together with the matching script/application versions. Earlier backup generations retain their original layout; use their matching script versions or review the migration mapping before resuming automation. Historical notification text can retain paths valid at the original observation time; this guide describes current locations.

Configured `/mnt/user/SHARE/...` roots also support Unraid's native exclusive-share
alias. The directory initializer resolves the actual pool, requires the same
`SHARE/...` suffix on a mounted `/mnt/<pool>`, and creates categories at that
verified destination. It refuses unrelated redirects and absent mounts. No
compatibility symlink or second copy of state is created.

## Post-release production checks

`backup_health_audit/receipts/production-validation.json` is one overwritten
receipt containing the current appdata-retention and integrity-scan validation
checks. It keeps the enrollment time and reviewed producer release so older
results cannot satisfy a newly deployed release. It is derived evidence and can
be rebuilt; it is not a recovery journal or another backup generation. Read it
with `backup_health_audit --production-validation`; waiting for a first normal
run does not send a warning.


Additional bounded evidence: participating producers use one
`receipts/space-headroom.json`; the update coordinator keeps one
`state/previous-state.json` recovery checkpoint. These are not queues or schedules.
Read-only `media_cleanup --state-retention` and `backup_health_audit --explain`
explain existing records instead of creating another index or report archive.
