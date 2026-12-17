# Hubble User Scripts: CLI reference

This is the single CLI reference for all 19 deployed User Scripts. Commands below
match the script parsers, not options offered by the underlying Docker apps.
Current release numbers and code hashes are in [versions.json](../user_script/versions.json).
Update this reference whenever a public command changes.
For each script's purpose, workflow and coordination with other jobs, see
[the operational guide](user-scripts-guide.md). Configuration is explained in
[the settings reference](user-script-settings.md), with all related guides linked
from [the script reference map](script-reference-map.md).

## Invoke an installed script

Use the Unraid terminal as root. Always run through Bash: the flash filesystem
may not permit direct execution. For example:

```bash
/bin/bash /boot/config/plugins/user.scripts/scripts/media_stack_report/script --version
```

For the shorter examples in this document, first define this terminal helper:

```bash
us() {
    local name="$1"
    shift
    /bin/bash "/boot/config/plugins/user.scripts/scripts/$name/script" "$@"
}
```

`us NAME` runs that script's normal operational workflow; it can perform configured
backups, maintenance, updates, cleanup or notifications. `us NAME --version` is the
only universally supported inspection command guaranteed to return before state,
logging, locks, Docker or network access. Do not assume `--help`, `--dry-run` or
`--execute` is accepted by every script. Some older workflow wrappers ignore
unrecognized arguments, so use only the commands documented for that script.
Inspection commands can take locks or initialize monitor state; this does not
mean they modify applications or media. Dry-run semantics are listed individually.
Commands here do not alter User Scripts cron schedules. Replace uppercase
arguments with real values and quote notes, paths and titles containing spaces.

Backup storage defaults are `/mnt/vault/backup/cache_backup` for appdata generations and `/mnt/vault/backup/boot_disk_backup` for boot-device archives. Producers, restore drill, health audit and update protection checks use these locations. Existing script IDs and log/state directories remain stable. ISS generations retain their established logical `appdata` and `flash` sections for restore compatibility.

Cleanup outcome and file-disposition wording is documented in
[cleanup outcome notifications](media-cleanup-outcomes.md). CLI commands are unchanged.

Path discovery follows native settings, Docker binds and verified producer
records for the scripts listed in [native path discovery](path-discovery.md).
Existing help/version/state-only commands do not initiate discovery or mutations.
Local backup-root environment overrides remain explicit exceptions; ordinary
backup consumers use `producer-paths.json`. No new CLI or schedule is required.

## Formula 1 SABnzbd integration

[formula1_sabnzbd.sh](../user_script/formula1_sabnzbd.sh) runs inside SABnzbd
as the category's post-processing script. Its release is listed under
`integrations` in the version inventory. On Hubble, run
`docker exec sabnzbd /config/scripts/formula1_sabnzbd.sh --version` to check it.

- `docker exec -u 99:100 sabnzbd /config/scripts/formula1_sabnzbd.sh --status`
  reads validation tool versions and the latest durable job outcomes.
- `docker exec -u 99:100 sabnzbd /config/scripts/formula1_sabnzbd.sh --verify-tools`
  checks both tool commands and the approved bundle checksum manifest.
- `--self-test` exercises a 2027 sprint import with disposable media, library and
  SABnzbd state. `--session-aliases` prints the Plex slot and each supported title
  alias as tab-separated rows for the RSS reconciler.
- Hubble's Formula 1 Maintenance User Script runs every 15 minutes with
  `--apply`. It reruns the tool verification and synthetic import after a
  container restart or code change, and sends one Unraid warning per continuous
  failure. Run `formula1_maintenance.sh --check` on Hubble to check without
  changing RSS, publishing real media or sending notifications.

The script requires the SABnzbd 5.2+ `SAB_*` environment. A call without job
context skips safely. `F1_SAB_JOB_PARENT` defaults to
`<completed root>/formula1` and must contain individual job folders.

Validation requires FFprobe and FFmpeg. Hubble uses the approved standalone
bundle in SABnzbd's persistent `/config/formula1-tools`. With no bundle
directory, the script looks for existing tools on PATH. `F1_FFMPEG` and
`F1_FFPROBE` can override the paths with absolute executable paths. The script
never installs tools. The bundle's host mount survives container replacement.

FFprobe inspects the primary streams and flags protected video or audio before
FFmpeg sample-decodes them. Tool outages, inconclusive checks, and bad downloads
leave the job available for review. A validated release can replace a confirmed
bad copy even at the same byte size or a lower rank. Healthy copies still follow
the upgrade policy after both primary stream durations are compared. Each
duration can differ by up to 5% of the existing stream runtime, with a
5-second minimum and 90-second maximum tolerance. A missing primary timeline
or a larger mismatch holds the incoming job for review. Measured height,
frame rate, 8-bit H.264 compatibility, and feed preference determine upgrades
within that boundary. A size increase alone cannot win an upgrade.
Equal-size nonidentical files without an approved upgrade remain available
for review.

An automatic replacement for bad media requires positive evidence such as
a protected stream, malformed container, or identified decoder error. The
failure must repeat at the same stream and sample position when applicable,
against the unchanged file. Unknown tool errors leave the copies in place.

The year, round and programme slot determine matching and locking across both
filename conventions. The existing display name is retained on replacement.
An interrupted cross-extension replacement is recovered on the next job for
that slot using the journal and the old and new file identities. The staged copy
is compared byte for byte against the source before it is published by rename.
`F1_COPY_VERIFY_TIMEOUT_SECONDS` defaults to 180 seconds for a byte comparison.
A mismatch or timeout preserves the source and any library copy. Existing
multi-file slots that lack a recovery journal require review.

`F1_VALIDATION_BUDGET_SECONDS` defaults to 120 seconds per job for probes and
decodes, with individual commands capped at 30 seconds. Pass records are keyed
by exact file identity and a tool fingerprint. Sample coverage is recorded in
successful receipts. Confirmed bad payloads are fingerprinted when readable
within the hash time limit, and known repeats can be held before decoding.
Held media gets a 14-day review date and remains in the completed folder until
reviewed. Tool outages have no automatic expiry. The script does not purge
held jobs or the library.

Distinct replacements arrive through the hourly RSS feed or a manually submitted
job in the same category. Maintenance generates an early Accept rule for current
audit-confirmed failures and independently reproduced protected primary tracks.
The generated rule is scoped to year, round, event and session. The importer
rechecks the exact unchanged library file and reproduces the issue before making
a replacement. A changed library identity closes that recovery slot on the next
maintenance run. Non-MWR releases require an English-tagged primary audio track.
Normal RSS session matching uses the importer's aliases. The feed still has to
return an eligible release.

Maintenance also compares Formula 1's official round calendar with OpenF1
session end times. It watches timed practice, sprint qualifying, sprint,
qualifying and race sessions finishing after activation. After a minimum of
three hours and three successful scheduled Formula 1 feed scans it opens an
exact-slot fallback when neither the library nor the SABnzbd queue has that
session. It considers 1080p English
titles and the existing ANTP/RBB alternatives, and the importer requires
English-tagged primary audio before publishing any non-MWR download. A
missing-session warning is sent once per slot after 24 hours and at least
one successful scan with the fallback in place. If a session is missing and
scan evidence goes stale, the same Unraid notification channel reports a feed
problem instead. SABnzbd Info logging supplies the native RSS completion
markers. Counts exclude failed and cache-only evaluations. The fallback
closes on import or after seven days. Calendar data is refreshed every six
hours; failed refreshes pause calendar-based admission without stopping
confirmed-damage recovery. Pre-season testing and untimed programmes such as
press conferences are outside the calendar workflow.

Sample decoding cannot establish client-specific Plex Direct Play or detect all
damage between samples. The separate [media integrity audit](media-integrity-audit.md)
uses Bazarr's existing tools for deeper checks of the Formula 1 library.
Replacements of invalid media and imports with incomplete sample coverage
enqueue an identity-bound follow-up for the next scheduled audit.

Hubble uses the native SABnzbd
[end-of-job email template](../sabnzbd_templates/email-us-en.tmpl) in its
persistent `/config/template` folder. Formula 1 categories use Status,
Summary, Finding, Action taken, Recommended next step and Reference, matching
the User Scripts layout. Other categories keep the original message layout.
Delivery still follows SABnzbd's configured category filter and mail settings.

## 1. backup_boot_disk

- `us backup_boot_disk`: create and validate the configured boot-device backup,
  retain generations and send configured outcome notifications.
- `us backup_boot_disk --version`: release only.

No help, preview or restore CLI is implemented. Configuration is in the script;
passing `--help` is not a safe way to inspect this backup wrapper.

## 2. backup_cache_appdata

- `us backup_cache_appdata`: run configured appdata backup, container coordination,
  archive verification, retention and optional share copies.
- `us backup_cache_appdata --version`: release only.
- `us backup_cache_appdata --help`: supported options and side effects.
- `us backup_cache_appdata --recovery-status`: read the persistent container recovery journal as JSON; no backup or container action.
- `us backup_cache_appdata --recover-containers`: recover exact owned stops after an interrupted backup. Refuses a live owner; starts only eligible saved identities under the three-attempt cap, with Plex readiness before dependent jobs. Does not create archives, wake ISS or publish a backup completion request.

Appdata runs automatically coordinate blanket Docker watchdog deferral through a
verified runtime lease, followed by two minutes of recovery grace. No schedule
change or manual maintenance command is needed. Per-directory results append
`[no container]` only when a complete inventory of installed container bind mounts
(including stopped containers) proves no owner; `[owner unknown]` means inventory
could not be verified. Neither label changes backup eligibility.

Plex backup paths are discovered from server settings and all installed Docker
mounts, including stopped containers. `source-discovery.json` in the existing log
directory records verified mappings; each generation manifest retains them.
Optional `PLEX_BACKUP_SOURCE_OVERRIDES` entries use `"appdata-directory|/host/path"`
for unusual mappings. There is no separate source-discovery CLI.

The existing Docker watchdog invokes recovery automatically after owner death or a
host reboot, when the journal mount is available. The current and previous
records are `state/container-recovery.json` and `.json.previous` beneath the
backup log root. An unresolved or invalid journal blocks new backup stops.
`pending` or nonzero recovery exit means recovery is incomplete; inspect the
saved identities and Plex readiness rather than deleting the journal.

No restore CLI is implemented. Storage-mode overrides are
configuration inputs, not CLI options. A supported one-run example is:

```bash
BACKUP_STORAGE_MODE=staging /bin/bash /boot/config/plugins/user.scripts/scripts/backup_cache_appdata/script
```

This starts a real backup and still requires valid configured staging mounts and
sufficient capacity. It is not an inspection command.

## 3. backup_health_audit

- `us backup_health_audit`: audit backup evidence, freshness and runtime capability;
  no backup, remote wake, media scan or repair. Eligible queued notifications may send.
- `us backup_health_audit --help` / `--version`: usage / release.
- `us backup_health_audit --overdue`: read the saved common work/freshness view.
- `us backup_health_audit --explain media_cleanup`: explain a saved producer result, proof scope, blocker, missed eligible opportunities and next native run; no probes or changes. Omit the name to list all producers.
- `us backup_health_audit --explain-download DOWNLOAD_ID`: inspect an exact saved policy/cleanup handoff. Reports request, acknowledgement, verified disposition and pending replacement; no API or media access.
- `us backup_health_audit --production-validation`: read saved appdata-retention and current-release full-budget integrity validation; no job started.
- Storage documentation: [state-file-layout.md](state-file-layout.md), maintained in GitHub only.

Audit emails contain an attention-first summary, concise backup evidence, verification
limits and the next step. All zero-finding runs, including return to OK, are silent.
New/changed warnings notify immediately; unchanged warnings remind at most once
per 24 hours. `latest-report.txt` in the existing audit state directory is overwritten
on each run and retains native technical references. The status receipt records
`notification` and `backupEvidence`; log rotation uses the shared bounded logger.

## 4. backup_media_remote

- `us backup_media_remote`: run the configured media copy to ISS, verification,
  retention and guarded shutdown workflow.
- `us backup_media_remote --evidence-status`: validate saved success/failed-attempt
  receipts and show whether the first native receipt is still pending; no transfer, SSH or wake.
- `us backup_media_remote --version`: release only. No `--help` mode.
- Internal `--retry-media-drill`: called only by `backup_vault_remote` with its current ISS lease. It retries a pending sample within time/load/cooldown limits; it cannot wake ISS, replay a mirror or shut ISS down. Without the owned lease it returns deferred (75).

After a successful live copy, the mirror calls `backup_restore_drill` while ISS
is already awake and the same remote-use lease is held. It samples **movies and
series only**, never Secure, downloads or recycling folders. Defaults are at most
two whole files, 8 GiB combined and ten minutes total. Restores go into unique
`/mnt/vault/backup/restore_staging/media-sample.*` staging, outside all library paths.
SHA-256 is compared against the stable Hubble source; the test payload is removed
on completion/interruption. A source change, timeout or empty eligible selection
is unverified, not a corruption diagnosis. Passing covers only the named sample,
not the full mirror or playback. Bounded title-directory selection is randomized;
least-recent checks within that window are balanced between movies and series.

The existing final backup email includes file-level restore outcomes and measured
transfer rates. Failed/unverified checks require attention without rewriting a
successful copy receipt as a failed transfer. There is no separate drill success
email, remote wake or additional cron. The regular appdata/boot drill is unchanged.

Media-only environment overrides:

- `MEDIA_RESTORE_DRILL_ENABLED=true`; `MEDIA_RESTORE_DRILL_FILES=2` (1–4).
- `MEDIA_RESTORE_DRILL_MAX_BYTES=8589934592` (maximum 32 GiB); staging must also
  retain at least 1 GiB free beyond the selected file.
- `MEDIA_RESTORE_DRILL_SECONDS=600` (30–1800 seconds, including discovery/copy/hashes).
- `MEDIA_PERFORMANCE_ENABLED=true`; `MEDIA_PERFORMANCE_INTERVAL=60` (30–300 seconds).

Read-only performance observations record both hosts' CPU busy/I/O-wait, per-disk
read/write rates and utilization, per-interface network rates and negotiated link
information where available. Interface counters are **not summed** across bridges
and their members. Missing counters, counter resets and sample limits remain
visible; whole-host activity includes competing workloads and does not prove a
bottleneck. Priorities, concurrency, bandwidth and rsync verification are unchanged.
Raw samples stay in temporary RAM storage; the collector is capped at 1440 timed
observations per host plus an ending snapshot. Per-attempt duration and rsync bytes
are kept in the compact report. The two newest reports of each type are retained:
`performance-latest.json[.previous]` and `media-restore-latest.json[.previous]` under `receipts/`
in the mirror’s existing log root. Bounded sample coverage (2048 recent keys)
lives in `backup_restore_drill/receipts/media-coverage.json`; this is not full-library coverage.

Both remote backup scripts use bounded adaptive admission by default. They start
one job, sample Hubble and ISS every 30 seconds, and admit up to two independent
jobs after five quiet minutes. CPU and I/O priorities recover independently;
pressure stops new parallel admission while admitted jobs finish. These controls
use native `/proc` counters and do not require PSI or matching Unraid versions.

Configuration/environment overrides (no new CLI mode or schedule):

- `BACKUP_ADAPTIVE_ENABLED=true`: use the controller; `false` retains serial work.
- `BACKUP_ADAPTIVE_MAX_WORKERS=2`: hard admission ceiling; supported values 1 or 2.
- `BACKUP_ADAPTIVE_SAMPLE_SECONDS=30`: samples every 10–300 seconds.
- `BACKUP_ADAPTIVE_QUIET_SECONDS=300`: quiet recovery window, 60–3600 seconds.
- `BACKUP_ISS_RECONSTRUCT_WRITE=true`: temporary ISS-only boost when parity and
  healthy array evidence are present. No parity means no setting change. Hubble's
  mode is unchanged. Prior runtime mode is restored; flash settings are untouched.

For example, `BACKUP_ADAPTIVE_MAX_WORKERS=1 us backup_media_remote` keeps adaptive
priorities while preventing a second transfer. Original checksum, retry, capacity,
retention, request, lease and shutdown guards still apply. The completion summary
records peak workers, missing/control evidence and ISS write-mode outcome.
See [adaptive backup safeguards](user-script-operational-evidence.md#adaptive-remote-backups).

## 5. backup_restore_drill

- `us backup_restore_drill`: select backup coverage and perform bounded temporary
  restore/payload checks; remove extracted drill payload afterward and retain evidence.
- `us backup_restore_drill --generation-root /mnt/user/backup/vault_versions/hubble-STAMP`:
  test that specific generation on the host holding it; this performs a real drill.
- `us backup_restore_drill --help` / `--version`: usage / release.

`--media-mirror-plan PLAN_JSON RESULT_JSON` and `--media-mirror-worker` are internal
interfaces used by the mirror backup. The plan contains validated paths, limits,
SSH transport options and the current ISS lease token. Do not reuse old plans or
run these commands independently: they do not wake ISS or obtain a new backup
lease. Media sample evidence is separate from appdata/boot drill freshness.

A drill verifies recoverability; it does not restore live application data.
SQLite checks run read-only on extracted copies. Each receives 120 seconds plus
480 seconds per GiB (rounded up to whole seconds), capped at 1,200 seconds; all SQLite checks share an
1,800-second budget. The `SQLITE_MIN_SECONDS`, `SQLITE_SECONDS_PER_GIB`,
`SQLITE_MAX_SECONDS` and `SQLITE_TOTAL_SECONDS` environment settings tune these
bounded limits. Timeout, interruption and missing application extensions mean
**unverified**, not corruption. Actual integrity errors fail the drill.
The receipt records database paths, sizes, elapsed time, exit codes and outcomes;
`verificationComplete` records the actual database coverage. Transient incomplete
checks remain eligible on the next backup. A completed attempt limited solely by
an unavailable application extension stays WARNING/unverified but satisfies that
week’s attempt cadence; it does not reread a huge Plex archive every day for the
same unsupported tokenizer. `cadenceSatisfied` is separate from verified coverage.
The vault parent retains the latest two remote drill receipts and includes the
specific failure or incomplete-check reason in its notification. Plex recovery-member
selection shares the full archive path-validation pass, avoiding a redundant
read/decompression of the large archive.

## 6. backup_vault_remote

Since 1.36.3, new ISS generations omit development checkouts. Older generations
may still contain a `github/` section. All six production sources remain enabled.

Already-delivered request identities exit before source discovery or age checks,
so retention of an acknowledged request never wakes ISS or demands a new backup.
`backup_vault_remote.last-check.json` records the local check separately from
the completed transfer receipt; neither an idle check nor discovery repair
refreshes successful-copy or SHA-verification timestamps.

- `us backup_vault_remote`: check the completion request; copy/verify a new generation
  on ISS when eligible. No pending request means no remote wake or transfer.
- `us backup_vault_remote --force`: repeat the current request despite its delivery
  acknowledgement. Source/freshness/integrity checks remain; this can wake ISS and
  transfer all configured backup jobs.
- `us backup_vault_remote --help` (`-h`) / `--version`: usage / release.

Production configuration uses `DRY_RUN=false`: eligible requests perform real
transfers and verification. Existing completion/request guards still apply; no
forced replay is needed after enabling production.

## 7. dns_redundancy_watchdog

- `us dns_redundancy_watchdog`: test primary/fallback DNS and apply only the
  configured bounded recovery policy, with lifecycle notifications.
- `us dns_redundancy_watchdog --version`: release only.

No help, diagnose or dry-run CLI is implemented; do not pass invented options.

## 8. docker_service_watchdog

| Command after `us docker_service_watchdog` | Purpose |
| --- | --- |
| No arguments | Availability/readiness and scheduled-job monitoring; configured bounded recovery and lifecycle reporting. |
| `--help` (`-h`) / `--version` | Usage / release. |
| `--diagnose CONTAINER [URL]` | Read-only readiness diagnosis, optionally using a supplied URL; no monitoring state, email or container action. |
| `--diagnose-vpn` | Read-only binding, exit-node, DNS and egress evidence. |
| `--readiness CONTAINER` | Machine-readable post-install/startup readiness; no restart or application mutation. |
| `--update-readiness CONTAINER` | Machine-readable pre-update safe-idle assessment; no update performed. |
| `--update-schedule CONTAINER` | Native scheduling inputs for the updater; does not change application schedules. |
| `--maintenance CONTAINER MINUTES "REASON"` | Create a bounded manual maintenance lease; suppress availability/restarts and freeze findings until expiry. Maximum 24 hours. |
| `--record-job PROFILE EXIT_CODE [START_EPOCH]` | Record an actual producer outcome. Use the real exit code and start time; never use this to fabricate success. |

[Job maintenance classification and observation counters](docker-watchdog-job-maintenance.md)
explain how backup-related Plex failures differ from genuine job faults.

Example inspection: `us docker_service_watchdog --diagnose qbittorrent`.
To end a manual lease early, remove only the reviewed container's
`/run/docker-service-maintenance/CONTAINER.manual.json`; this is a separate file
operation, not a watchdog CLI mode.

## 9. host_health_monitor

Both host scripts share a [coordinated health view and notification context](host-health-coordination.md).

Daily coverage and warm-run evidence: [details](host-health-warm-runs.md).

| Command after `us host_health_monitor` | Purpose |
| --- | --- |
| No arguments | Daily disk/system health and configured bounded SMART/scrub maintenance. |
| `--help` (`-h`) / `--version` | Usage / release. |
| `--health-status` | Read shared health, partial disk coverage, readable times and separate maintenance assessment; no scan, state change or email. |
| `--check-config` | Validate configuration only. |
| `--diagnostics` | Read-only environment diagnostics. |
| `--state-status` | Inspect schema compatibility. |
| `--state-backups` | List available recovery/rollback state backups. |
| `--rollback-state BACKUP_ID` | Restore one explicit state backup after creating a safety backup; no monitoring. |
| `--self-test` | Run repository fixtures from a complete checkout; not a live disk test. |
| `--test-notification` | Send one fixed test notification; no monitoring. |
| `--notification-dry-run` | Run normal monitoring/maintenance while skipping external notification delivery and notification-journal changes. |

Configuration, diagnostics and state-inspection modes do not run SMART commands,
start disk tests/scrubs or wake disks. **Notification dry-run is not a maintenance
or state dry-run**; normal monitoring work still runs.

## 10. host_health_watchdog

- `us host_health_watchdog --health-status`: read the same coordinated host/disk status; no probes, state changes or notification.

- `us host_health_watchdog`: collect fast host probes, print observations and summary,
  process syslog/log-capacity checks and deliver eligible lifecycle events.
- `us host_health_watchdog --help` (`-h`) / `--version`: usage / release.
- `us host_health_watchdog --external-status`: bounded native/RAM identity and
  freshness JSON for the Pi observer; no scan, state update or notification.
- `us host_health_watchdog --open-xfs`: list retained XFS incident markers.
- `us host_health_watchdog --ack-xfs SOURCE`: remove one reviewed source marker
  from that ledger. Use the exact source shown by `--open-xfs`; this is not repair.

Console results cover required mounts, capacity/inodes, memory, trusted CPU
sensors, eligible SSD Btrfs pools, physical LAN and the enrolled external observer.
Unverified/unsupported evidence stays explicit. Probe printing does not send
healthy-run mail or bypass warning/recovery confirmation rules.

## 11. media_cleanup

Normal `us media_cleanup` runs Arr and SAB cleanup; native Arr owns sidecar retention
sequentially with one daily grouped notification. Preview records observations,
logs and checkpoints; it is not a zero-write mode.

| Command after `us media_cleanup` | Purpose |
| --- | --- |
| `--help` (`-h`) / `--version` | Wrapper usage / release. |
| `--state-retention [all\|sonarr\|radarr]` | Explain saved record ages and sidecar-manifest protection, show counts and up to 200 records per app. Read-only; actual pruning requires a fresh complete catalogue. Default retention is 14 days. |
| `--status` | Saved latest full run, latest invocation and per-module results; no API calls, media scan, cleanup or notification. |
| `all [--dry-run\|--execute]` | All modules with explicit execution mode. |
| `--dry-run` / `--execute` | Equivalent global mode for all modules. |
| `--flush-notifications` | Retry eligible queued grouped delivery; no cleanup. |
| `arr [all\|sonarr\|radarr] [--dry-run\|--execute]` | Run the selected Arr deletion/tag/retirement workflow. |
| `arr --list-pending` | Inspect uncertain/pending Arr action checkpoints. |
| `arr --resolve-pending ID "NOTE"` | Record a verified operator decision; does not replay/reverse an action. |
| `sab [--dry-run\|--execute] [--purge\|--no-purge]` | Run SAB cleanup and optionally delayed quarantine purge. |
| `sab --empty-folders-only [--dry-run\|--execute]` | Check fresh SAB/Arr references and exact quarantine/completed-job evidence; use rmdir only for empty release folders. No payload/backup purge or full-run certification. |
| `sab --inspect` | Inspect quarantined payloads, source paths and age. |
| `sab --pending-operations` | List unfinished purge/restore operations. |
| `sab --resolve-operation ID "NOTE"` | Record reviewed outcome; no payload change. |
| `sab --execute --restore WRAPPER` | Restore one manifest-backed payload to its original path; no overwrite. |
| `sab --execute --recover-orphan NAME` | Submit one exact native SAB orphan retry, retaining its data; never delete an incomplete folder. |
| `arr --help`, `sab --help` | Module details. Each module also accepts `--version` for its component release. |

Example preview: `us media_cleanup arr sonarr --dry-run`.
Module releases are distinct from the wrapper's public release.

## 12. media_health_monitor

Normal scheduled scans defer all checks, notifications and automated actions
during a verified appdata backup and its two-minute recovery grace. Existing
issues remain intact; explicit review CLI commands remain available.

Normal `us media_health_monitor` polls Arr/SAB, reconciles evidence and runs
configured guarded automation in its permitted action windows. Missed SAB imports
use the same command journal and limits, including complete exact-target/preview
proof and two stable observations. `--automation-status` includes their saved
checks, blockers, target counts and verified file IDs; no new CLI or scheduler
is required. See [Arr automation](../user_script/ARR_AUTOMATION.md).

| Command after `us media_health_monitor` | Purpose |
| --- | --- |
| `--help` (`--lifecycle-help`) / `--version` | Lifecycle usage / release. |
| `--review-status` | Read saved state only: related review groups, individual ACK/download IDs, latest blockers and earliest archival dates. No APIs, email or state changes. |
| `--list-active` | Active issues and exact 12-character ACK IDs. |
| `--automation-status` | Saved action/hold/search and pack workflow summaries. |
| `--policy-actions` | Saved guarded policy-action and cleanup checkpoints. |
| `--ack ACK_ID ["NOTE"]` | Suppress reminders for the current unchanged signature; does not resolve the issue or improve health. |
| `--unack ACK_ID` | Remove an acknowledgement. |
| `--settle-reviewed [--before-epoch EPOCH]` | Save one latest preview of user-confirmed historical notices; current queues, unresolved action journals and service faults are excluded. |
| `--settle-reviewed --execute --manifest PATH --confirm-count N --reason "TEXT"` | Administratively close the exact latest preview (valid for one hour), after rechecking native identity/source inventory. No import, cancellation or disposal is inferred. |
| `--dismiss-download ACK_ID ["REASON"]` | Close one intentionally abandoned supported download-flow issue in monitor state only. |
| `--batch-dismiss-downloads [FILTERS] [EXECUTION]` | Preview by default; execution requires a reviewed exact selection and count. |

Batch filters: `--source Sonarr|Radarr`, `--classification CLASSIFICATION`,
`--title-contains "LITERAL"`, `--older-than-hours N`, `--before DATE_OR_DATETIME`,
`--ack-file PATH`. Supported dismissal classifications are
`DOWNLOAD_FLOW_NOT_REACHED_SAB`, `DOWNLOAD_FLOW_SAB_VANISHED` and
`DOWNLOAD_FLOW_IMPORT_MISSING`. ACK files contain one complete 12-character ID
per line. Execution uses `--execute --confirm-count N --reason "NOTE"`; it needs
an exact classification or ACK file and an additional narrowing filter (the exact
ACK-file selection is itself a narrowing filter). A changed count is rejected.

```bash
# Preview the exact reviewed selection first; copy its printed count.
us media_health_monitor --batch-dismiss-downloads --ack-file /boot/config/arr-dismiss-ack-ids.txt
# Then, and only after review, use that exact count in place of N.
us media_health_monitor --batch-dismiss-downloads --ack-file /boot/config/arr-dismiss-ack-ids.txt --execute --confirm-count N --reason "Reviewed intentional removals"
```

Preview saves a TSV and ACK-only file and prints their paths. Monitor-state
execution keeps a backup/audit manifest. Acknowledgement/dismissal never removes
Arr entries, SAB jobs or media files. Uncertain real outcomes should remain open
for evidence-based reconciliation.

## 13. media_integrity_audit

- `us media_integrity_audit --benchmark-workers`: bounded read-only one/two-reader performance comparison. Saves an expiring, environment-bound admission profile; does not credit library coverage or perform Arr mutations. Incomplete/no-gain results retain one reader.
- `us media_integrity_audit --evidence-status`: concise saved normal-scan, decode-progress and pending-coverage evidence; no media or Docker access.
- `us media_integrity_audit`: bounded inventory and primary-stream sample checks; suspicious files and
  imported replacements get deep verification. Sample coverage is separate from
  full decoding; recovery requires independent confirmed software evidence.
- `--help` (`-h`) / `--version`: usage / release.
- `--status`: saved scan receipt only; no Docker/media I/O.
- `--inventory-only`: stat library paths and save inventory; no decoding or normal email.
- `--recovery-status`: saved recovery journal only.
- `--recovery-tick`: bounded API follow-up; dispatches independent priority work without decoding inside the monitor or advancing broad-scan freshness.
- `--dispatch-priority`: internal cheap dispatcher for pending confirmation/verification.
- `--priority-work`: internal single-instance, 30-minute resumable targeted work.
- `--recover-only`: bounded Arr recovery workflow, normally called in the Arr action window.

Prefix each option with `us media_integrity_audit`. No CLI bypasses
the `AUTO_RECOVERY_ENABLED` configuration switch. Recovery is enabled after validation. Originals remain in place until native Arr
replacement/recycling; recovery modes can contact Arr and submit guarded work
when enabled.


## 14. media_stack_report

This is reporting-only. MetaFusion owns metadata/artwork maintenance; there are
no capability checks or configuration-writing phases. Normal and `--weekly-report`
runs defer collection/delivery during appdata backup or coordinated updates.

- `us media_stack_report`: check the existing weekly deadline and prepare/deliver
  the combined MetaFusion, Kometa, Recyclarr, ImageMaid, media-health, integrity, cleanup, Plex maintenance, backup/restore and media-container update review.
- `--help` / `--version`: usage / release.
- `--report-preview`: print the current full review without email, delivery
  tracking, deadline changes or application actions.
- `--weekly-report`: same reporting workflow as a normal run; it does not force
  an extra email before the deadline.

Prefix options with `us media_stack_report`. The existing Kometa Python runtime
renders the report read-only, with ImageMaid as fallback. Fallback omits Kometa
configuration attribution. `KOMETA_CONTAINER`, `REPORT_FALLBACK_CONTAINER` and
`STACK_REPORT_RENDERER_LOCK_DIR` configure existing workers and their update leases.
`media_stack_report` is the sole weekly media notification owner. The health monitor
keeps its read-only review CLI and immediate new/changed incident and action mail.
Integrity and Plex DBRepair retain immediate failures, meaningful changes and
verified actions; unchanged findings have no separate seven-day repeat timer.
MetaFusion attention uses native actionable counts/title examples; passive provider
waits remain diagnostic-only. Missing/unsupported evidence is still reported.

The cron remains `55 3,7,11,15,19,23 * * *`; email remains weekly, with retry.
MetaFusion input is compact schema 2 only: open totals, grouped reasons,
provider field gaps, current-run changes and extraction coverage. Current-run
changes are not weekly recovery totals. Pending delivery retains the exact
report until accepted. Only two full reports are kept. See
[report semantics](media-stack-report.md).

Similar issues are grouped with counts, examples and recorded next actions. Cleanup seven-day totals cover distinct production receipts observed by the report. Source overrides: `MEDIA_HEALTH_STATE_FILE`, `MEDIA_INTEGRITY_RECEIPT_FILE`, `MEDIA_CLEANUP_RECEIPT_FILE`. Operational summaries read published producer JSON; the compact request/import/subtitle/Plex pipeline additionally uses bounded read-only native GETs. Urgent producer alerts and detailed reviews keep their existing policies.

Additional receipt overrides: `PLEX_MAINTENANCE_RECEIPT_FILE`, `MEDIA_BACKUP_RECEIPT_FILE`, `MEDIA_BACKUP_SUCCESS_FILE`, `VAULT_BACKUP_RECEIPT_FILE`, `VAULT_BACKUP_ACK_FILE`, `VAULT_BACKUP_REQUEST_FILE`, `RESTORE_DRILL_RECEIPT_FILE`, `MEDIA_UPDATE_STATE_FILE`. See the reporting guide for freshness thresholds. Reporting never follows receipt paths, wakes ISS or executes a restore/update.

## 15. media_plex_dbrepair

- `us media_plex_dbrepair`: run configured DBRepair maintenance for the Plex
  instances, preserve original container state and publish grouped outcomes.
- `us media_plex_dbrepair --version`: wrapper release only.

No help/diagnose/dry-run CLI is implemented. DBRepair's own internal version
option is not this wrapper's interface; do not pass arbitrary DBRepair arguments.

## 16. media_torrent_management

- `us media_torrent_management`: configured pre-transfer cleanup/renaming,
  completed-payload rsync and VueTorrent update checks; console-only reporting.
- `us media_torrent_management --help` (`-h`) / `--version`: usage / release.

No CLI dry-run, forced ownership bypass or alternate category selector is implemented.

## 17. ram_logs_watchdog

- `us ram_logs_watchdog`: checkpoint changed RAM logs, validate hook coverage and
  monitor RAM-log health under existing limits.
- `--help` / `--version`: usage / release.
- `--prepare`: prepare/mount the configured RAM-log filesystem and install the
  shutdown event adapter and persistent quiet-SSH syslog filter; changes host runtime setup.
- `--install-hook`: install the owned RAM-resident shutdown event adapter only.
- `--install-syslog-filter`: create the persistent default if absent, validate and
  apply its runtime include. Restart rsyslog only when the include changes; restore
  the previous include on validation/restart failure. No SSH/authentication changes.
- `--archive [manual|checkpoint|shutdown]`: create/update the bounded vault archive
  for that reason; never restore old logs into RAM.

Prefix each option with `us ram_logs_watchdog`. Retention stays at two boot
snapshots. A sudden power loss can lose changes after the last completed checkpoint.

## 18. system_update_coordinator

Normal notifications group current outcomes once per application at 23:15 Singapore.
Urgent failures/recoveries bypass batching; source events remain queued until the
whole displayed group is accepted. Detailed references and source events are
retained in one overwritten `latest-update-details.txt`.

Normal `us system_update_coordinator` checks policy, reconciles outcomes and can
install approved updates inside configured windows. Commands change coordinator
policy only unless installation/reconciliation is explicitly described.

| Command after `us system_update_coordinator` | Purpose |
| --- | --- |
| `--help` (`-h`) / `--version` | Usage / release; no registry check or installation. |
| `--status` | Saved policy, items, jobs and pending-notification count. |
| `--candidates` | Saved available/held candidates and next-attempt evidence. |
| `--report-preview` | Grouped current app outcomes and next steps; no installation/email. |
| `--check-only [--refresh]` | Refresh due/all bounded candidate evidence; no new installation. Existing jobs are still reconciled. |
| `--reconcile-only` | Verify existing outcomes and deliver eligible notifications; no new installer, registry refresh or recovery pruning. |
| `--pause` / `--resume` | Disable/enable new installations; checks/reconciliation continue. |
| `--allow docker NAME` / `--allow plugin NAME.plg` | Approve the exact installed image/channel or plugin source. |
| `--deny docker\|plugin NAME` | Disable one approval while retaining reporting. |
| `--allow-installed` | Approve currently installed eligible identities; Unraid OS remains manual. |
| `--window HH:MM HH:MM` | Set the primary same-day Singapore maintenance window. |
| `--add-window HH:MM HH:MM` | Add a non-overlapping window, maximum four. |
| `--remove-window HH:MM HH:MM` | Remove a window; retain at least one. |
| `--report-time HH:MM` | Set the Singapore grouped daily report time. |
| `--hold docker\|plugin NAME HOURS` | Set one installed identity's observation hold, 1–168 hours. |
| `--limits DOCKER PLUGINS HOLD_HOURS` | Daily caps: Docker 1–12, plugins 0–4, hold 1–168 hours; one installer per invocation remains. |
| `--archive-limit GIB` | Previous-image archive bound, 1–8 GiB. |
| `--retry-unapplied JOB_ID` | Queue one controlled retry after proving the prior container/image/settings unchanged, the installer finished and the application is ready. A timed-out installer additionally requires two identical, idle/readiness observations at least 60 seconds apart during `--reconcile-only` or normal checks; timeout is never update success. No installation from this command; normal windows/quotas apply. Retried jobs cannot request another retry. |
| `--resolve JOB_ID "NOTE"` | Close a reviewed uncertain/failed job without claiming success or replaying an installer/recovery. |

Removed identities retire after two complete inventories; do not delete journals
to force rediscovery. Unknown outcomes remain protected until verified or explicitly
reviewed. None of these commands changes Docker startup/template/application
configuration, switches image channels or installs/reboots Unraid OS.

## Arr API compatibility and tags

No additional command or schedule is required. `media_health_monitor`,
`media_cleanup`, `media_integrity_audit` and the watchdog's Arr update-readiness
checks discover supported API contracts during normal execution. Known API shape
changes use tested adapters; unknown contracts defer affected operations through
existing grouped reporting. Endpoint/key changes remain private configuration.
Existing mutation journals are reconciled without replaying requests against a
new API version. Watchdog `--update-readiness sonarr|radarr` evidence includes the
selected API capability; it performs read-only application checks.

Future ordinary tags are discovered automatically and do not need script edits.
Only explicit control labels prevent guarded disposal/recovery. Cleanup changes
its configured lifecycle tags using fresh native assignments; unrelated tags and
tag definitions are preserved. Sonarr's own automatic tag-removal rules remain
independent; Hubble currently enables native removal of `hd` and `uhd`.

Remote backup startup notices require no new command or schedule. Both producers
notify once at their first real transfer attempt after readiness/preflight;
`BACKUP_START_NOTIFY_ENABLED` controls this, and
`BACKUP_START_NOTIFY_REMINDER_SECONDS` controls same-request startup reminders.
Vault idle checks and dry runs do not send startup mail. Final results/failures
are independent. Latest delivery evidence is `start-notification.json` under the
producer's existing log directory. A running invocation keeps its loaded code;
new startup notification behavior applies to subsequent invocations.

Host syslog filtering dynamically honours ordinary FCP messages carrying its
native `** Ignored` marker. Critical events bypass this suppression and existing
host probes remain independent; no additional CLI acknowledgement is required.

Media email presentation and the two retained cleanup delivery receipts are documented in [Media notifications](media-notifications.md). Existing commands, schedules and side effects remain unchanged; Media Torrent Management remains console-only.


## 19. host_startup_audit

Native User Scripts schedule: **At First Array Start Only** (`boot`); category:
**Unraid**. No additional cron entry or Docker startup modification is required.

- `us host_startup_audit`: perform the once-per-boot readiness audit. Settle for
  30 seconds, poll every 15 seconds, confirm two stable observations, and decide
  within five minutes. Send one grouped email; failed delivery stays pending.
- `us host_startup_audit --check`: one immediate read-only diagnostic as JSON;
  no email, persistent report/execution writes or boot-completion marker. Exit
  0 = READY, 1 = ATTENTION, 2 = INCOMPLETE.
- `us host_startup_audit --status`: print the last retained report.
- `us host_startup_audit --retry-notification`: retry a pending current-boot
  notification without repeating any probes. The existing host watchdog invokes
  this every five minutes; accepted messages are not resent.
- `us host_startup_audit --help` / `--version`: usage / release.

Checks cover native array/assigned devices and mounts, discovered Docker config
paths, audit working storage, host memory/capacity/native temperatures/LAN,
expected installed containers and application probes, primary/fallback DNS,
RAM-log bindings, clock synchronization and actual User Scripts cron timing.
Expected containers follow native autostart and watchdog policies; removed and
explicitly disabled/on-demand containers do not become new startup requirements.
Container health remains checked; historical scheduled-job outcomes are excluded.
Verified appdata maintenance and pending update verification remain deferred.

The read-only adapters are `docker_service_watchdog --startup-policy` and
`--startup-readiness CONTAINER`, `host_health_watchdog --startup-observations`,
and `dns_redundancy_watchdog --startup-probe`. They never invoke normal recovery,
incident mutation, syslog scanning, remote SSH checks or routine notifications.
They use current live settings rather than maintaining a second API/host list.

The decision deadline includes settling and collection. Individual workers are
bounded (12 seconds by default), with at most four concurrent workers. READY
requires no failed/pending/deferred/unverified core conditions. Unsupported
capabilities remain explicit INCOMPLETE; waiting is not required for a terminal
unsupported result after two stable observations. An unavailable refresh cannot
clear a fault observed earlier in the same audit. Sleeping-device temperatures
are informational and do not wake disks. Daily/weekly tasks are not forced.

Reports: `host_startup_audit/report-latest.json` and `report-previous.json` under
the shared script log root; log rotation retains two bounded older logs. RAM
keeps current-boot delivery evidence if vault is unavailable or backup state
export is active; the host watchdog later promotes it safely. No SMART test,
media scan, backup/restore, ISS wake, restart, repair, update or app configuration
change occurs. App readiness does not certify VPN egress or every feature.
The job cannot run when an array never starts; independent monitoring is needed
for that failure case. `--worker` is an internal fixed dispatcher, not a user CLI.

## Common overdue-work view

`us backup_health_audit --overdue` prints the latest derived JSON view without
performing probes, mutations or notification delivery. The hourly audit replaces
`overdue-work.json` and `overdue-work.txt` in its existing directory. See
[backup and maintenance tracking](hubble-automation-backlog.md) for evidence
semantics, retry budgets, cleanup limits and mirror deletion guards.

Full execute-mode `media_cleanup` now performs up to three fresh Arr confirmation
passes, five minutes apart, only while eligible confirmation work remains. All
passes share the 45-minute budget and existing safeguards; SAB/retention run once
and grouped notification delivery follows. Scoped commands and previews do not
repeat. See [pre-Mover cleanup](hubble-automation-backlog.md#cleanup-before-mover).

RAM Logs Watchdog archive commands coordinate capture, same-boot rotation and
checkpoint publication with Backup Health Audit. `--archive manual` and shutdown
captures publish checkpoint evidence without claiming a new RAM-usage health scan.
The normal ten-minute run publishes capture and health evidence together. Audit
reads wait briefly for the writer and then validate one receipt snapshot. A busy
writer with recent prior evidence is an explicit deferral; overdue, wrong-boot,
missing-archive, manifest-hash and payload-size failures remain attention findings.
Archive retention and native schedules are unchanged.

Quiet SSH rules persist at `/boot/config/custom/rsyslog.d/20-quiet-ssh-sessions.conf`.
The existing `ram_logs_watchdog --prepare` boot call recreates the runtime copy at
`/etc/rsyslog.d/20-quiet-ssh-sessions.conf`; no extra cron or User Script is added.
The persistent source is never overwritten once present. Edit it and use
`us ram_logs_watchdog --install-syslog-filter` to validate/apply changes immediately.
Known local Unix-syslog informational/debug root-session messages from the external observer
(192.168.50.100) and Codex workstation (192.168.50.150) are suppressed. PID-only
PAM/elogind/root-key lookup lifecycle messages have no source IP and are matched
by exact known forms. Authentication failures, unusual disconnects, notices,
warnings/errors and unfamiliar messages pass through. Existing syslog history
is retained; this filter does not classify a remote command exit as success.

GPU coverage: `us host_health_watchdog --health-status` reads the current shared
GPU observations alongside other host findings. Normal runs discover native GPU
devices/drivers and trusted sensors; they never stress/reset the GPU. Integrity
confirmation backend/history is retained in its state, with controlled GPU or CPU
confirmation and a disagreement veto. Existing schedules and CLI remain unchanged.

### Compact weekly pipeline

`media_stack_report` reads native Seerr requests, Arr catalogues/history, required
Bazarr subtitle wanted/history and the primary `plex-media-server` GUID catalogue.
It discovers current bind-mounted settings and native ports; keys remain inside
PHP memory and are not returned to logs, reports or shell arguments. Removed
containers drop out of complete inventories. Ambiguous identities remain unverified.
There are no API mutations, filesystem media scans, forced imports/searches,
Plex refreshes or container/configuration changes. Bazarr is a stage of the same
title's pipeline, not a separate email section.

The existing four-hour report check collects evidence; only the normal Sunday
11:55 Singapore deadline sends the grouped weekly email. Normal SAB four-hour
post-processing waits are preserved. Released missing request targets use a
seven-day grace; required subtitle waiting is observed for seven days and remains
pending rather than a failure. Exact Plex identity absence requires a complete
catalogue, separate observations and 24 hours. Title-only joins are prohibited.
TV show visibility does not certify every requested episode is playable.

Counts deduplicate native event IDs in the existing
`state/weekly-report-state.json` (`pipeline` section). Import counts are native
history events; replacement totals require a matching native Upgrade removal and
import for the same parent/target. Request fulfilments require an observed native
not-available to available transition. Historical available requests are not
backdated as newly completed. Missing or capped history is not a complete weekly
total. The private state snapshot is included in vault operational-state backups.
Targeted TV checks and HTTP reads are bounded; incomplete coverage is shown.
Read-only `--report-preview` does not save observation counters or send email.

## Production validation status

`us backup_health_audit --production-validation` prints the saved two-generation
appdata-retention and current-release full-budget integrity check. It reads one
receipt, performs no probes, sends no email and starts no jobs. Pending evidence
is explicitly different from failure or a passed scan. See the
[validation rules and production schedule](hubble-automation-backlog.md#production-validation-after-deployment).

### Media health incremental survey progress

`media_health_monitor --automation-status` includes compact per-application
missing-media catalogue completion time/count and current survey next-page,
collected-count and error fields. Preparation resumes on existing monitor scans;
this command is read-only and does not start a survey, import or search.

### Settling user-verified historical media notices

Run `us media_health_monitor --settle-reviewed` and review the count, exact records and
skipped items in the printed preview manifest. Execute using that exact path/count:

```bash
us media_health_monitor --settle-reviewed --execute --manifest /mnt/vault/cloud/logs/script/media_health_monitor/reports/reviewed-settlement-preview.json --confirm-count N --reason "Historical notices reviewed and settled"
```

Replace `N` with the preview count. The command rechecks every selected record and
refuses execution when a queue, journal, signature or source inventory changed.
This is administrative closure, not proof of import or cleanup. Existing media,
application monitoring and SAB history are unchanged. New download IDs remain
monitored; source changes reopen their specific notices.

### Media-health deployment validation

```bash
/bin/bash /boot/config/plugins/user.scripts/scripts/media_health_monitor/script --validate-connections
```

Read-only: rejects missing/placeholder private settings, discovers supported Arr
API routes and checks authenticated native Arr status/SAB queue responses.
Uses temporary private caches only. Does not update monitor state, notify, import,
search, modify settings or change containers. Nonzero exit means deployment must
not proceed; normal maintenance can legitimately make validation unavailable.

Media integrity baseline admission: the native Mon/Wed/Fri 08:30 schedule waits up to 32 minutes for the current priority worker, within its existing two-hour deadline. New priority work yields; no extra scheduler is installed.

Maintainer release commands and their side effects are documented in [release validation](script-release-validation.md). They validate public code and isolated fixtures; they do not run backups, updates or media scans.
