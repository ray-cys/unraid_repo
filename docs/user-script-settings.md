# User Script settings reference

This explains the important supported controls for all 19 installed scripts.
The linked source contains the full configuration and its validation rules;
internal counters, protocol fields and lock paths are not ordinary tuning knobs.

## How settings are applied

- The native User Scripts UI and `schedule.json` control when a script runs.
  An internal weekly deadline or action window is not another cron entry.
- `${NAME:-value}` honors an environment override when implemented. A literal
  `NAME=value` or an array assignment in the script normally replaces an inherited
  environment value. Do not assume every setting supports a one-run override.
- Public source defaults and private reviewed live values can differ. Use the
  current installed configuration and saved-policy inspection commands to confirm
  actual operation. This guide does not contain passwords, tokens or API keys.
- Script/private setting edits change its deployed checksum. Review and deploy the
  intended change through the versioned workflow; do not blindly enroll a new hash
  merely to silence a deployment warning. Preserve the live UI description.
- Prefer native discovery for paths and installed apps. Unsupported or ambiguous
  mappings should remain explicit deferrals, rather than new hardcoded guesses.

For commands and exact side effects use the [CLI reference](user-scripts-cli.md);
for each script’s workflow and companion guides use the [script reference map](script-reference-map.md).


## Per-run log retention

The eleven scripts listed in the [storage layout](state-file-layout.md#per-run-operational-logs)
use `RUN_LOG_KEEP=5`: the current run plus four compressed prior runs. Their main
log is `logs/current.log`, with old runs in `logs/archive/`. Existing per-script
byte limits remain size safeguards within one run; they do not create `.1`/`.2`
main-log rotations. `RUN_LOG_MAX_BYTES` defaults to 2 MiB for callers without a
more specific bound. Other scripts retain their existing rolling/console logging.

## Detailed-report attachments

Seven report-producing scripts use the [latest-report attachment policy](state-file-layout.md#latest-report-email-attachments).
Their existing notification switches, grouping, quiet-success rules and schedules
still decide whether a message is generated. Unraid email settings decide whether
email is enabled. There are no new SMTP credentials or sender/recipient settings.
The attachment transport reuses current native settings and has a 900 KiB outcome-report
limit, 20-pending-message limit and 8 MiB snapshot budget per script. Plain native
summary delivery remains available when an attachment cannot be safely prepared.

## backup_boot_disk

[Source configuration](../user_script/backup_boot_disk.sh) · [Workflow](user-scripts-guide.md#backup-boot-disk)

| Setting | Meaning and implications |
| --- | --- |
| `BACKUP_DIR` | Destination for completed boot archives; consumers use the verified producer record. |
| `BACKUP_BACKEND` | `auto` selects a supported native backend with a direct ZIP fallback. Do not pin an unsupported native interface. |
| `MAX_BACKUPS` | Completed boot archive count to retain; default two. Appdata retention is separate. |
| `COMPRESSION_LEVEL` | ZIP compression versus CPU time; does not change verification requirements. |
| `BACKUP_TIMEOUT_SECONDS` | Maximum archive-generation time; timeout is failure, not an empty successful archive. |
| `LOG_MAX_BYTES` | Bound the operational log; backend output has independent byte/line limits. |

## backup_cache_appdata

[Source configuration](../user_script/backup_cache_appdata.sh) · [Workflow](user-scripts-guide.md#backup-cache-appdata)

| Setting | Meaning and implications |
| --- | --- |
| `SRC_DIR` | Appdata source root. Installed Docker mounts and Plex settings establish archive ownership and additional sources. |
| `BACKUP_STORAGE_MODE` | `auto`, `destination` or `staging`. Staging protects a verified replacement when the vault cannot hold a third generation temporarily. |
| `STAGING_DIR` | Defaults to `/mnt/cache/system/backup_staging/appdata`, inside the existing cache-only system share and outside appdata. Holds verified replacements during constrained Vault handovers; it is not independent protection against cache-device failure. |
| `STAGING_MOUNT_ROOT` | Default `/mnt/cache`; require this actual pool mount before staging writes. Direct pool access avoids user-share placement or mover routing to Vault. |
| `MAX_BACKUPS` | Default two, minimum two. After a successful transfer retain two vault generations; during a constrained staged transfer preserve the newest prior vault generation plus the verified staged replacement. |
| `APPDATA_EXCLUDES` | Per-app exclusion array. Excluding data changes restore coverage; inspect the exact patterns before adding anything. |
| `PLEX_BACKUP_SOURCE_OVERRIDES` | Explicit exceptional Plex database-backup mappings; normal discovery should remain automatic. |
| `PREFLIGHT_SIZE_MODE` | History-based estimation avoids repeatedly traversing large appdata trees; unknown applications need measurement. |
| `MIN_FREE_RESERVE_BYTES` | Free-space reserve; default 10 GiB. Estimates cannot guarantee another writer will not consume capacity. |
| `GZIP_LEVEL` | Default one: favors archive speed. The current implementation uses gzip; do not add nonexistent pigz-worker controls. |
| `APPDATA_MAINTENANCE_SECONDS` | Default 4620 seconds (77 minutes) from run start. The watchdog reports an overrun; it does not abort the backup or expire a live maintenance lease. Tue/Thu/Sat 05:38 remains the native schedule, targeting recovery by 06:55 before the 07:05 SAB cycle. |
| `APPDATA_DEPENDENCY_WAIT_SECONDS` | Default 900 seconds. Wait for native idle evidence before pausing Plex-dependent schedulers. An active/unverified job defers the backup instead of being killed. |
| `APPDATA_RECOVERY_FILE` | Default `state/container-recovery.json` under the backup log root. Durable exact-container stop/start journal; retain the current and previous record. Keep it on the mounted persistent log storage. |

## backup_health_audit

[Source configuration](../user_script/backup_health_audit.sh) · [Workflow](user-scripts-guide.md#backup-health-audit)

| Setting | Meaning and implications |
| --- | --- |
| `APPDATA_ROOT` | Normally empty: discover the verified producer root. An explicit override is exceptional and still validated. |
| `FLASH_ROOT` | Normally empty: discover the verified boot-backup producer root; no guessed directory fallback. |
| `APPDATA_MAX_AGE_SECONDS` | Fallback backup freshness allowance; enabled periodic schedules and finish grace refine the due check. |
| `ISS_PENDING_MAX_AGE_SECONDS` | Age allowance for an undelivered completed appdata request; not an instruction to wake ISS. |
| `REMINDER_SECONDS` | Identical warning reminder interval; default 24 hours. Healthy and recovery-to-healthy audits remain quiet. |
| `STATE_DIR` | Own state, bounded reports and production-validation receipt. Do not delete enrollment or execution evidence to silence a finding. |

## backup_media_remote

[Source configuration](../user_script/backup_media_remote.sh) · [Workflow](user-scripts-guide.md#backup-media-remote)

| Setting | Meaning and implications |
| --- | --- |
| `BACKUP_JOBS` | Explicit source/destination jobs. This is a mirror: intentional source deletions can propagate. |
| `MIRROR_PROTECTED_PATHS` | Exact destination and anchored subtree excluded from copying and explicitly protected from receiver deletion, including `--delete-excluded`. Secure’s older `photos/` copy is retained; current photos are handled by Vault backup. |
| `MIRROR_DELETION_POLICIES` | Per-destination deletion-count, percentage and optional byte limits. A zero byte cap does not disable the count/percentage guards. |
| `PREFLIGHT_MODE` | Controls space/planning preflight. A dry-run deletion plan is still required before a real mirrored transfer. |
| `BACKUP_ADAPTIVE_MAX_WORKERS` | One or two admitted transfer jobs; default two after sustained quiet. More workers are not supported by this controller. |
| `BACKUP_ISS_RECONSTRUCT_WRITE` | Temporary ISS-only runtime write-mode change when parity/array evidence supports it; previous mode is restored. |
| `MAX_RETRIES` | Bounded retry count; uncertainty and failed preflight are not permission for blind replay. |
| `SHUTDOWN_REMOTE_ON_SUCCESS` | Request shutdown after verified success and lease/critical-operation checks. Offline observation is not electrical power-off proof. |

A successful remote copy is separate from the bounded restore sample. If only the sample is unverified, the audit reports that gap rather than implying transfer failure. Restore-sample receipt paths are resolved to canonical pool paths before worker validation; detailed performance data remains in the producer receipts/logs.

## backup_restore_drill

[Source configuration](../user_script/backup_restore_drill.sh) · [Workflow](user-scripts-guide.md#backup-restore-drill)

| Setting | Meaning and implications |
| --- | --- |
| `DRILL_ROOT` | Local isolated staging defaults to `/mnt/vault/backup/restore_staging`, inside the existing backup share. Temporary media payload is removed after the check. The ISS vault caller overrides this to its own restore-drill directory; no separate Hubble share is needed. |
| `MAX_APPDATA_ARCHIVES` | Bound the selected archive count; default three. Zero permits all eligible archives within extraction limits. |
| `MAX_EXTRACT_BYTES` | Per-archive extraction ceiling; default 64 GiB. An oversized archive is excluded/unverified, never certified by another small restore sample. |
| `CHECK_SQLITE_DATABASES` | Enable SQLite checks on isolated extracted copies, including the native Plex runtime when needed. |
| `SQLITE_TOTAL_SECONDS` | Total database-check budget. Timeout or unavailable extensions must remain explicit coverage gaps. |
| `REQUIRE_FLASH_CHECKSUM` | Require checksum evidence before boot archive extraction. |
| `MAX_SUCCESSFUL_DRILLS` | Retained completed drill evidence; default two. Temporary payloads are removed after their checked scope. |

## backup_vault_remote

[Source configuration](../user_script/backup_vault_remote.sh) · [Workflow](user-scripts-guide.md#backup-vault-remote)

| Setting | Meaning and implications |
| --- | --- |
| `COMPLETION_DRIVEN` | Default true: hourly checks copy only a fresh, not-yet-delivered appdata request. Other source changes alone do not trigger an ISS generation. |
| `BACKUP_JOBS` | Generation labels and configured sources. Appdata/boot roots are resolved from producer evidence. `arr_backup` copies native Sonarr, Radarr, Bazarr and SAB backup files from `/mnt/vault/backup/arr_backup`, SAB selection includes only root-level `sabnzbd_backup_*.zip` configuration backups; retained NZBs and other SAB files are excluded from inventory, hashing, estimates and transfer. Both external Plex database-backup sources are already archived inside the appdata generation. |
| `REMOTE_KEEP` | Completed ISS generations to retain; default three, independently of Hubble appdata retention. |
| `MAX_PRODUCER_AGE_SECONDS` | Reject stale appdata handoff requests; default 72 hours. |
| `RUN_REMOTE_RESTORE_DRILL` | Perform a due bounded restore sample after a verified transfer; a drill failure does not invalidate the completed copy. |
| `RESTORE_DRILL_INTERVAL_SECONDS` | Due interval for successful remote restore samples; default seven days. |
| `OPERATIONS_STATE_MAX_BYTES` | Bound the control-plane export. Required journals cannot be evicted to fit optional bulk audit state. |
| `DRY_RUN` | Controls actual transfer/disposition. Check the reviewed live value; a source example is not proof of Hubble’s current setting. |

Native backup files remain on vault: no Docker mappings or application settings are changed.
Local native retention and ISS generation retention are separate: an older source file can
remain inside an already completed ISS generation until that generation expires. Adding
a job does not replay an acknowledged request; it joins the next eligible appdata handoff.

Both Plex scheduled-task windows are 01:00–04:00, before the 05:38 appdata start.
This window applies to all Plex scheduled tasks, not only database backups; tasks
can overrun their start window. Do not remove `/backup` mappings while Plex still
points to them. Local SAB NZB retention is unchanged. Previously completed ISS
generations retain their original contents until normal generation retention expires.

## dns_redundancy_watchdog

[Source configuration](../user_script/dns_redundancy_watchdog.sh) · [Workflow](user-scripts-guide.md#dns-redundancy-watchdog)

| Setting | Meaning and implications |
| --- | --- |
| `PRIMARY_DNS_IP` | Primary resolver address, independent of its Docker container name. |
| `PRIMARY_CONTAINER` | Pi-hole container used for primary availability/guarded recovery. |
| `FALLBACK_DNS_IP` | RPi fallback resolver address; fallback failure is distinguished from primary failure. |
| `LOCAL_TEST_DOMAIN` | Tests local resolver identity; use expected answers where configured. |
| `BLOCK_TEST_DOMAIN` | Optional blocking-policy check; leave unset unless the expected policy is known. |
| `ENABLE_PRIMARY_RECOVERY` | Allow guarded primary recovery; maintenance, confirmation and cooldown still apply. |
| `ENABLE_FALLBACK_RECOVERY` | Allow configured fallback recovery over SSH; keep credentials private. |
| `RECOVERY_COOLDOWN_SECONDS` | Minimum separation of recovery attempts; default one hour. |

## docker_service_watchdog

[Source configuration](../user_script/docker_service_watchdog.sh) · [Workflow](user-scripts-guide.md#docker-service-watchdog)

| Setting | Meaning and implications |
| --- | --- |
| `SERVICE_SPECS` | Per-service profile, readiness and recovery permission. Inventory confirms installation; a listed policy does not recreate a removed container. |
| `EXTERNAL_SERVICES` | Services delegated to another owner, such as Pi-hole to the DNS watchdog. |
| `DISABLED_SERVICES` | Explicit monitoring exclusions. Removed and intentionally stopped are different states. |
| `AUTO_RESTART` | Global recovery permission; the current source is enabled. Exact service permission, native evidence, maintenance and budget checks remain mandatory. |
| `CONSECUTIVE_FAILURES_BEFORE_RESTART` | Bad-scan threshold before an otherwise permitted recovery; default three. |
| `RESTART_COOLDOWN_SECONDS` | Default six hours between attempts on a service. |
| `MAX_RESTART_ATTEMPTS` | Default two attempts per rolling restart-budget window. Processing/content warnings alone never authorize restart. |

## host_health_monitor

[Source configuration](../user_script/host_health_monitor.sh) · [Workflow](user-scripts-guide.md#host-health-monitor)

| Setting | Meaning and implications |
| --- | --- |
| `SMART_ALLOW_SPINUP` | Whether ordinary SMART collection/tests may wake standby SATA HDDs; default zero defers them. |
| `SMART_OVERDUE_WAKE_ENABLED` | Separate controlled allowance for a substantially overdue sleeping disk; not blanket permission to spin up every disk. |
| `SMART_MAINTENANCE_START_HOUR` | Maintenance window starts at 06:00; the daily User Script runs at 06:30. End hour independently bounds admission. |
| `SMART_TEST_RETRY_DAYS` | Minimum seven-day interval between attempts on a disk; native results and pending tests are tracked. |
| `HDD_TEMP_WARNING` | Measured HDD warning threshold, default 55 C; use the corresponding critical threshold too. |
| `NVME_TEMP_CRITICAL` | Measured NVMe critical threshold, default 80 C; native device limits/evidence remain relevant. |
| `STATE_DIR` | Stable device identities, history and test journals. Replacing hardware must not inherit a different device’s wear baseline. |

## host_health_watchdog

[Source configuration](../user_script/host_health_watchdog.sh) · [Workflow](user-scripts-guide.md#host-health-watchdog)

| Setting | Meaning and implications |
| --- | --- |
| `SYSLOG_FILE` | Native log being observed; this watchdog also gathers frequent host probes. |
| `IGNORE_REGEX` | Explicit ordinary-event ignores. Critical storage/kernel/coverage conditions retain their critical handling. |
| `LOG_IGNORED_LINES` | Whether ignored lines are included in diagnostics; default false reduces noise. |
| `SYSLOG_BATCH_MAX_LINES` | Default 500 lines per resumable batch; backlog is not evidence of a clean host. |
| `SYSLOG_BATCH_MAX_BYTES` | Default 1 MiB batch cap; chronological processing and critical-tail checks have separate responsibilities. |
| `SYSLOG_FILTER_BUDGET_SECONDS` | Time bound for one filtering slice; default 30 seconds. |
| `HH_TIMEZONE` | Host-health interpretation timezone; default Asia/Singapore. FCP terminal-ignore recognition is narrow, not automatic learning of new ignores. |

## host_startup_audit

[Source configuration](../user_script/host_startup_audit.sh) · [Workflow](user-scripts-guide.md#host-startup-audit)

| Setting | Meaning and implications |
| --- | --- |
| `INITIAL_SETTLE_SECONDS` | Default 30-second settling period before post-array probes. |
| `POLL_SECONDS` | Default 15-second repeat interval inside the same invocation. |
| `DECISION_SECONDS` | Default/max 300-second decision deadline; two stable observations can finish earlier. |
| `PROBE_SECONDS` | Per-worker probe bound; default 12 seconds. |
| `MAX_PROBE_WORKERS` | Bounded parallel read-only probes; not a Docker restart or backup worker count. |
| `AUTOSTART_FILE` | Native expected-Docker-start inventory; do not require a deliberately stopped app to become ready. |

The native `boot` schedule means first array start after reboot. A missing completion is not overdue merely because several days pass before the next startup event.

## media_cleanup

[Source configuration](../user_script/media_cleanup.sh) · [Workflow](user-scripts-guide.md#media-cleanup)

| Setting | Meaning and implications |
| --- | --- |
| `MC_MAX_RUNTIME_SECONDS` | One shared 45-minute workflow budget, including confirmation waits and all modules. |
| `MC_SONARR_MAX_RETIREMENTS` | Default 30 whole-series record removals per invocation; not a limit of 30 episodes. |
| `MC_RADARR_MAX_RETIREMENTS` | Default 25 whole-movie record removals, subject to write/runtime budgets. |
| `ARR_RETIREMENT_DAYS` | Seven-day hold for eligible whole-item retirement; unrelated tags and surviving seasons remain protected. |
| `MIN_COMPLETED_AGE_HOURS` | SAB ordinary completed-leftover eligibility: 24 hours plus exact proof, queue and source-stability guards. |
| `MIN_PATH_STABLE_HOURS` | SAB source must remain unchanged for 24 hours before a move. |
| `QUARANTINE_RETENTION_DAYS` | SAB payload recovery window: seven days after its verified quarantine move. |

Dormant Arr tracking defaults to **14 days** (`MC_STATE_PRUNE_ABSENT_DAYS` when
explicitly overridden, otherwise 14). This is independent of the seven-day Arr
retirement hold and native recycle-bin retention. `--state-retention` explains
saved ages/protection reasons; a fresh complete catalogue is still required to
prune. Media files and SAB payloads are not deleted by state pruning.

## media_health_monitor

Enabled SAB scheduler entries provide the current post-processing cadence and corrective-action admission windows. The monitor reads them every 15 minutes; unavailable or ambiguous evidence holds new corrective actions while health polling continues. Grace and action-window width remain explicit policy.

[Source configuration](../user_script/media_health_monitor.sh) · [Workflow](user-scripts-guide.md#media-health-monitor)

| Setting | Meaning and implications |
| --- | --- |
| `ARR_AUTOMATION_ENABLED` | Enable bounded transient/missed-import retry and missing-search workflows; read-only monitoring and recovery evidence are separate. |
| `POLICY_AUTOMATION_ENABLED` | Enable exact proven rejection/redundancy handling; never means every lower-score download is disposable. |
| `AUTOMATION_BATCH_WINDOW_MINUTES` | Ten minutes: :05 inclusive to :15 exclusive. Delegated integrity grabs close at :12 to reserve three minutes for in-flight work. Retry spacing, eligibility grace and action limits are unchanged. |
| `POLICY_MAX_ACTIONS_PER_RUN` | Default two new policy workflows in one invocation, also subject to shared media budgets. |
| `POLICY_MAX_ACTIONS_PER_DAY` | Default four new workflows per rolling day; limits are ceilings, not targets. |
| `POLICY_CLEANUP_EXPECTED_HOURS` | Expected cleanup handoff age; current source 48 hours, not the obsolete 14-day source wait. |
| `REMINDERS_ENABLED` | Current source false: unchanged backlog belongs in the weekly stack report; new/changed incidents and actions remain immediate. |
| `AUTOMATION_MISSED_IMPORT_ENABLED` | Default true. Enable guarded native Auto scans for completed SAB jobs missing from Arr queues; all exact targets must remain missing and monitored, with a clean native preview. |
| `AUTOMATION_MISSED_IMPORT_MAX_CHECKS` | Default 2 candidate checks per invocation. Rotation avoids starving a backlog; first stable observations are prioritized for confirmation. Shared action limits still apply. |
| `AUTOMATION_IMPORT_RETRY_MAX_ATTEMPTS` | Three attempts per exact download across transient, pack and missed-import workflows. Missed recovery retains six-hour initial grace, four-hour retry spacing and dynamic SAB admission windows; it never bypasses policy or forces import. |
| `HISTORICAL_REVIEW_ARCHIVE_DAYS` | Twenty-day inactivity threshold for narrowly qualified identity-free UNKNOWN history; not a blanket dismissal of known unmet targets. |

## media_integrity_audit

[Source configuration](../user_script/media_integrity_audit.sh) · [Workflow](user-scripts-guide.md#media-integrity-audit)

| Setting | Meaning and implications |
| --- | --- |
| `LIBRARY_EXCLUSIONS` | Explicit path components and Plex library titles excluded from dynamically discovered Arr/Plex scan scopes. Private and quarantine locations stay excluded. |
| `MAX_RUNTIME_SECONDS` | Two-hour invocation budget, including waits and inventory, not two hours guaranteed decoder time. |
| `GPU_SAMPLING_ENABLED` | Use compatible existing Intel GPU decoding where verified; GPU faults/disagreement do not independently authorize replacement. |
| `SAMPLE_MEDIA_SECONDS` | Thirty-second sample range, with distinct beginning/interior/end positions; sampling is not a full-file certification. |
| `SAMPLE_FILE_WALL_SECONDS` | Ninety-second normal per-file sampling slice prevents one file monopolizing a run. |
| `FILE_SLICE_SECONDS` | One-hundred-twenty-second deep-work slice; coverage offsets resume later. |
| `AUTO_RECOVERY_ENABLED` | Current source true. Original media stays in place until native Arr replacement; confirmation, policy, identity and recovery holds still apply. |
| `RECOVERY_MAX_NEW_PER_RUN` | Own ceiling of four new recovery grabs; shared action budgets and existing pending verification can lower effective admission. |
| `RECHECK_DAYS` | Default 180 days before an unchanged completed sampling cycle is due again. |

Verification uses the selected video/audio streams. Unmapped subtitle diagnostics
do not establish GPU failure; a successful, complete decode with only the known
HEVC PPS diagnostic is retained as an advisory. Short/empty decode observations
and null-output timestamp limitations remain quiet pending verification, without
authorizing replacement. For mismatched
container tails, bounded per-stream packet checks must reach EOF and agree with
declared stream timings before the decode plan changes. Packet checks never grant
full-decode coverage. Unknown timing, early packet termination or decoder failure
retains the file and pending evidence.

GPU eligibility comes from the installed Intel driver's decode profiles. Audio-only
Plex transcoding, explicit software video and idle throttled sessions do not reserve
the GPU. Active hardware-video playback or unavailable playback evidence yields the
GPU while CPU sampling continues. GPU deadlines scale with range length and observed
speed; oversized ranges shrink without creating corruption evidence. Real device
faults use a five-minute cooldown and a known-good decode control before retry.
Successful GPU video and CPU audio checks are counted separately.

Automatic replacement requires two separate runs with matching normal CPU and GPU
failures on the same primary-video interval and unchanged file version. A clean
decoder, playable alternate video, audio-only failure, incomplete confirmation or
newer unresolved audit limitation vetoes replacement. Successful normal decodes
record interval-specific vetoes; they persist until a complete healthy cycle or
a changed physical file version supersedes them. All admission/report paths use
the same evidence rule. Old confirmation evidence
cannot qualify under this contract. New grabs also require fresh current-boot host
health coverage without relevant storage, memory, CPU or GPU faults. Unsupported
GPU formats can still be checked on CPU; CPU-only suspicion remains pending for
review and never authorizes replacement. Native Arr ownership, profiles, import
policy, recycling, action budgets and guarded verification remain in effect.

## media_plex_dbrepair

[Source configuration](../user_script/media_plex_dbrepair.sh) · [Workflow](user-scripts-guide.md#media-plex-dbrepair)

| Setting | Meaning and implications |
| --- | --- |
| `PLEX_EXCLUDED_CONTAINERS` | Optional exact names excluded from automatic installed Plex-instance discovery. |
| `DBREPAIR_ARGS` | Native DBRepair maintenance mode; this array is not a public pass-through CLI. |
| `DBREPAIR_TIMEOUT_SECONDS` | Four-hour upper bound for native DBRepair; interruption evidence and original container state are retained. |
| `DBREPAIR_INSTALL_DIR` | Existing per-container native maintenance-tool location; this wrapper does not rebuild the Docker image. |
| `CONTAINER_START_TIMEOUT_SECONDS` | Wait bound for Docker startup after maintenance. |
| `PLEX_START_TIMEOUT_SECONDS` | Separate Plex process/readiness wait after Docker reports running. |

## media_stack_report

[Source configuration](../user_script/media_stack_report.sh) · [Workflow](user-scripts-guide.md#media-stack-report)

| Setting | Meaning and implications |
| --- | --- |
| `WEEKLY_REPORT_TIMEZONE` | Default Asia/Singapore; determines the reporting deadline, not native cron. |
| `WEEKLY_REPORT_WEEKDAY` | ISO weekday, Sunday seven. |
| `WEEKLY_REPORT_HOUR` | Weekly email hour, default 11. |
| `WEEKLY_REPORT_MINUTE` | Weekly email minute, default 55. The existing six daily invocations refresh evidence and retry delivery. |
| `WEEKLY_REPORT_MAX_ITEMS` | Priority action groups shown in email, capped at eight even when an older setting is larger. All remaining groups stay in the two retained TXT reports. Native automation waits and verified actions use separate compact summaries. |
| `METAFUSION_FINDINGS_FILE` | Optional explicit compact-summary override; normally discover it through current Docker mounts. |
| `METAFUSION_FINDINGS_NATIVE_PATH` | Native compact-summary location inside the discovered MetaFusion container. Renderer names are discovered from installed Kometa/ImageMaid roles, not maintained here. |

## media_torrent_management

[Source configuration](../user_script/media_torrent_management.sh) · [Workflow](user-scripts-guide.md#media-torrent-management)

| Setting | Meaning and implications |
| --- | --- |
| `DEST_DIR` | Destination share root; source paths are discovered from qBittorrent native settings and mounts. |
| `PRIVATE_CATEGORIES` | Configured category/destination routing; unknown categories remain protected by the failure policy. |
| `RENAME_LITERALS` | Personal literal prefixes/strings to strip before transfer, alongside recognized-code normalization. |
| `UNWANTED_EXTS` | Explicit unwanted-extension list; processing is pre-transfer on download storage. |
| `FAIL_ON_UNKNOWN_CATEGORY` | Default true refuses unconfigured routing rather than guessing a destination. |
| `VUETORRENT_REPO` | VueTorrent upstream checked by the workflow; do not substitute an unreviewed repository. |
| `QBIT_RESOLVE` | Optional exact HTTPS hostname/address override; TLS hostname validation remains separate from DNS resolution. |

## ram_logs_watchdog

[Source configuration](../user_script/ram_logs_watchdog.sh) · [Workflow](user-scripts-guide.md#ram-logs-watchdog)

| Setting | Meaning and implications |
| --- | --- |
| `RAMLOG_PATH` | Managed RAM-log root, default /mnt/ramlogs; current Docker binds establish which apps use it. |
| `WARNING_PERCENT` | RAM-log utilization warning threshold, default 70 percent. |
| `CRITICAL_PERCENT` | Critical utilization threshold, default 90 percent; recovery threshold is lower to avoid flapping. |
| `ARCHIVE_INTERVAL_SECONDS` | Changed-log checkpoint interval, default 600 seconds, checked within the existing schedule. |
| `ARCHIVE_MAX_BYTES` | Bound archive admission; default 256 MiB. Retained coverage is explicit when logs do not fit. |
| `ARCHIVE_ROOT` | Vault archive destination. Managed retention keeps two archives; sudden power loss can lose changes after the last checkpoint. |

## system_update_coordinator

[Source configuration](../user_script/system_update_coordinator.sh) · [Workflow](user-scripts-guide.md#system-update-coordinator)

| Setting | Meaning and implications |
| --- | --- |
| `POLICY_FILE` | Persisted per-identity approvals, windows, holds and budgets; use the documented CLI rather than deleting/recreating it. |
| `MAX_CHECKS_PER_RUN` | Default four due candidate checks per invocation; it is not an installation count. |
| `CHECK_INTERVAL_SECONDS` | Default six-hour evidence cache, with failure backoff and explicit refresh support. |
| `COORDINATION_WAIT_SECONDS` | Bounded wait for short-lived consumers to finish; default 90 seconds. No forced lock removal. |
| `ROLLBACK_ROOT` | Retained previous-image/template/plugin recovery evidence, not an automatic database rollback. |
| `MAX_RUNTIME_SECONDS` | Fourteen-minute invocation bound; one native installer is admitted per invocation. |

The current policy uses two Singapore windows (13:15–15:30 and 21:15–23:00), daily caps of six Docker and two plugin installations, and identity-specific candidate holds. These are persisted policy values, not safe assumptions about every future installation. `--status`, `--window`, `--add-window`, `--hold` and `--limits` are documented in the CLI reference. Unraid OS installation/reboot remains manual.

### Weekly media report interpretation

The email separates **Needs your attention**, **Automation in progress** and **Completed this week**. The attention count is the number of action groups, not raw issue records. Same-title records join across pipeline and health only with an exact native series/movie ID. Historical warnings are retained without claiming recovery from absence. A closed reporting record does not prove import. Current backup retries are labeled running only with current-boot process identity proof; the prior successful copy retains its own date and freshness checks.

`--report-preview` prints the exact email body followed by the grouped attachment preview. It does not send email or advance the weekly deadline. TXT attachments remain below 900 KiB; details beyond bounded producer examples remain in native state.

## Native media scheduling and recovery policy

- SAB enabled `resume_post` entries are read through its read-only scheduler API
  and cached for at most 15 minutes. Weekday patterns and disabled entries are
  validated. The largest weekly resume gap plus 60 minutes determines queued
  post-processing allowance. New corrective actions use the first 10 minutes
  after a verified resume slot. Continuous post-processing is recognised.
- Integrity replacement admission consumes that fresh monitor schedule receipt;
  evidence collection/verification can continue outside new-action windows.
  Regular-scan throughput uses the enabled integrity User Scripts cadence.
- Scheduling evidence can change timing eligibility, but cannot loosen identity,
  corruption confirmation, active-queue, storage or action-budget requirements.
- Grace duration, action-window width and preferred weekly review remain explicit
  policy. Native schedules are observed, never automatically rewritten.
- Integrity and DBRepair discover installed Plex instances from a complete Docker
  inventory using supported Plex image identity and a `/config` bind. Custom
  images can opt in with the `unraid.media.plex=true` label; `PLEX_EXCLUDED_CONTAINERS`
  excludes an instance. No container settings are changed by discovery.
- Torrent transfers reserve 256 MiB by default (`TRANSFER_RESERVE_BYTES`) and
  check the destination share's primary pool or allowed array disks. Unknown
  storage policy or insufficient space defers work. This does not guarantee
  Unraid's final allocation choice. No additional originals are retained.
- Only moving-phase torrent checkpoints with a bounded saved source manifest
  can resume automatically. Routing and fresh qBittorrent state must still match.
  Missing prior transfers are not reconstructed as verified movement totals.

### Media health delivery cadence

`ROUTINE_NOTIFICATION_INTERVAL_HOURS=24` limits accepted routine change/outcome
emails across the entire monitor, independently of per-issue reminder limits.
`URGENT_NOTIFICATION_REPEAT_HOURS=6` limits same-service urgent recurrences;
new confirmed service/control-plane failures remain eligible promptly. Failed
submissions retry no sooner than one hour. Existing scans/recovery still run
on the configured User Scripts schedule. Email body limits now move overflow
into the latest text attachment instead of creating continuation emails.

### Media-health bounded progress

`SAB_FILESYSTEM_BATCH_ITEMS=20` and `SAB_FILESYSTEM_BATCH_SECONDS=15` remain the
baseline sequential slice. With complete healthy queue/history coverage and at
least 90 seconds of spare runtime, a slice may grow up to
`SAB_FILESYSTEM_MAX_BATCH_ITEMS=60` and
`SAB_FILESYSTEM_MAX_BATCH_SECONDS=30`. Existing source/mount guards and the total
runtime reserve still apply. Saved progress distinguishes checked/remaining
entries and completed passes; a skip is not proof of source absence or cleanup. No additional scheduler or parallel filesystem scans.

Recurring conflicts between exact native Sonarr series IDs are grouped across
multiple recent attempts. The monitor never installs a release restriction or
moves/reassigns downloads on title similarity. Local historical SAB wrong-key
warnings require a matching failed-auth time window and two later authenticated
scans before monitor closure; native warning history is preserved. New warnings
and other clients remain eligible for reporting.

Weekly automation metrics remain owned by `media_stack_report`: verified
resolution samples/median, separate administrative closures, and at most three
current blocker categories. Incomplete/unknown outcomes are not recoveries.

Media cleanup discovers each application’s native recycle-bin path and positive retention through its API, then resolves the host path from Docker mounts. Sonarr and Radarr roots must be distinct and non-overlapping. Sidecars go to their owning app’s bin; native Arr tasks own expiry. Hubble currently uses Sonarr 2 days and Radarr 4 days. These values are application settings, not script defaults. Private per-app handoff staging remains outside both bins. A changed native path never authorizes rewriting an ambiguous pending journal.

## Completed backup archive permissions

`backup_cache_appdata` and `backup_boot_disk` publish completed archive files,
checksum sidecars and the appdata manifest as `root:users` (UID 0, GID 100), mode
`0640`, inside `0750` directories. Root retains write control; the Unraid users
group can read the archives. UID/GID and modes stored inside archives are unchanged.
The vault transfer preserves these attributes through its existing archive-mode
copy. Raw media mirrors retain source ownership. Private recovery inventories,
operational state, deployment rollbacks and credentials retain their restrictive
root-only permissions. Native Sonarr/Radarr backup folders must remain writable
by their own container user; this archive policy does not recursively change them.
