# Hubble User Scripts: purpose and coordination

This guide describes the current installed release set. Short Unraid UI descriptions
remain user-owned; the matching operational summaries also appear near the top of
each script. Configuration in the script and current native User Scripts schedules
control behaviour; this guide does not create timers or change policies.

For commands and their side effects, see [the CLI reference](user-scripts-cli.md).
For configuration meaning, see the [settings reference](user-script-settings.md).
The [per-script reference map](script-reference-map.md) links every script to its companion guides.
For release numbers and public code hashes, see [the version inventory](../user_script/versions.json).
Live secret configuration can legitimately make installed hashes differ.

Backup producers create protection; audits inspect evidence; restore drills sample
restorability. Media monitoring, cleanup, integrity and weekly stack reporting have distinct
ownership and share maintenance/recovery guards. The daily and frequent host monitors
share finding lifecycles. Docker recovery and native updates honour producer leases.

## Script index

- [backup_boot_disk](#backup-boot-disk)
- [backup_cache_appdata](#backup-cache-appdata)
- [backup_health_audit](#backup-health-audit)
- [backup_media_remote](#backup-media-remote)
- [backup_vault_remote](#backup-vault-remote)
- [backup_restore_drill](#backup-restore-drill)
- [dns_redundancy_watchdog](#dns-redundancy-watchdog)
- [docker_service_watchdog](#docker-service-watchdog)
- [host_health_monitor](#host-health-monitor)
- [host_health_watchdog](#host-health-watchdog)
- [media_cleanup](#media-cleanup)
- [media_health_monitor](#media-health-monitor)
- [media_integrity_audit](#media-integrity-audit)
- [media_stack_report](#media-stack-report)
- [media_plex_dbrepair](#media-plex-dbrepair)
- [media_torrent_management](#media-torrent-management)
- [ram_logs_watchdog](#ram-logs-watchdog)
- [system_update_coordinator](#system-update-coordinator)
- [host_startup_audit](#host-startup-audit)

## backup-boot-disk

Source: [backup_boot_disk.sh](../user_script/backup_boot_disk.sh).

**Purpose.** Create a restorable backup of the Unraid boot device and its configuration.

**Workflow.** Select a supported native backup method or direct ZIP fallback, validate the archive and checksum, then publish it before applying retention. Publish the verified boot-backup location for dependent audits, restore drills and ISS copies. Discover a supported backend; use bounded measured timing; create, validate and publish the archive; apply retention.

**Coordination.** backup_health_audit checks completion evidence; backup_vault_remote copies completed backups to ISS; backup_restore_drill checks selected restore contents.

**Limits.** This protects boot configuration, not Docker appdata or media. A validated archive is not proof that replacement hardware will boot.

**Reporting.** Report backup outcomes and failures with bounded diagnostics; retain failed notification delivery for retry. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention.


## backup-cache-appdata

Source: [backup_cache_appdata.sh](../user_script/backup_cache_appdata.sh).

**Purpose.** Create verified Docker appdata archives, including configured directories without a container owner, and optionally mirror additional shares.

**Workflow.** Discover appdata owners and Plex database-backup sources from installed Docker mounts and server settings, estimate space, stop required owners, then archive, verify and recover each owner. Retain at least two verified generations. A space-constrained staged transfer preserves the newest previous vault generation alongside its verified staged replacement; interrupted handovers retain both recovery copies and the journal. After successful promotion, retain two vault generations by default; a higher configured count is supported. Before a Plex capture, wait for idle native MetaFusion, Kometa and ImageMaid work, journal their exact container identities and pause them. Independent applications return after their archives; Plex-dependent schedulers wait for local Plex captures and backend readiness. Native Docker and share policy can relocate the approved appdata/system share names to a verified pool; explicit source and staging overrides remain authoritative. Backend readiness follows verified application roles rather than container names.

**Coordination.** A process-verified maintenance lease defers dependent monitoring and updates through container recovery, followed by two minutes of grace. The existing frequent Docker watchdog invokes only bounded recovery for an interrupted owner. A measured recovery target starts with a 77 minute floor, uses successful execution history and recorded lifecycle progress, and stays within a four hour advisory ceiling without aborting a safe backup. Successful completed recovery and finalization permit an ISS request through backup_vault_remote; backup_health_audit and backup_restore_drill inspect evidence.

**Limits.** Only the configured appdata root, discovered Plex backup sources and explicit extras are backed up; exclusions are intentional. Missing or ambiguous expected sources stop preflight. A verified staged copy protects an interrupted space-constrained handover. Container recovery takes priority over continuing archives. Recovery restarts only exact journaled, initially running containers with saved stop intent, never a recreated identity or a container initially stopped by the user. Each container has at most three recorded start attempts per recovery journal. The current and previous compact journals are retained; mount/storage failure prevents a new stop.

**Reporting.** Report archive results, non-container directories, space, container recovery and finalization; unsuccessful runs do not publish ISS completion requests. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention.


## backup-health-audit

Source: [backup_health_audit.sh](../user_script/backup_health_audit.sh).

**Purpose.** Check whether configured backup protection and recovery evidence are current and internally consistent.

**Workflow.** Read execution receipts, manifests, backup/verification freshness, deployed-code evidence and the installed native schedule; distinguish execution from successful protection. Resolve appdata/boot sources from verified producer records instead of repeating destination paths. Publish the common overdue-work view and inspect recorded monitoring freshness; storage documentation remains in GitHub. Event-only jobs await native triggers rather than recurring completion deadlines. Track two-generation appdata retention and current-release full-budget integrity progress after production runs; pending initial validation is quiet. Read producer evidence and native schedules; allow bounded measured completion time; report actionable gaps and overdue work.

**Coordination.** Consumes the backup producers, restore drill, RAM-log checkpoints and deployment registry. Retries eligible failed producer notifications without repeating the backup itself.

**Limits.** Metadata checks do not rehash every archive, wake ISS, restore applications or prove bootability. Unknown or missing evidence remains explicit.

**Reporting.** Report new or changed warnings and 24-hour reminders. All zero-finding runs, including recovery, remain silent; current evidence stays in the saved report. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention. Attach only the current readable TXT report to eligible emails; preserve native browser/push routing and existing notification suppression. Frozen pending report delivery is retried by the existing media health schedule. For a failed post-copy check, correlate the exact execution with both the current producer and verified-copy receipts before saying the copy succeeded; retain the restore-sample warning. Bound generic failure excerpts and keep performance diagnostics out of the main attention list. An unchanged, exact-copy-verified but unverified media restore sample remains in the report; daily reminders wait until the next enabled native media-backup slot. New findings, failed samples, invalid schedules and overdue retries keep normal warning delivery.


## backup-media-remote

Source: [backup_media_remote.sh](../user_script/backup_media_remote.sh).

**Purpose.** Maintain a remote mirror of configured media shares on ISS for recovery after loss of Hubble.

**Workflow.** Check local/remote mounts, paths, space and rsync capabilities; wake ISS if needed, transfer under a shared remote-use lease, publish completion evidence and request shutdown when safe. Adapt CPU/I/O priority on both hosts and admit at most two independent jobs after sustained quiet; guard any temporary ISS Reconstruct Write setting and restore its previous runtime mode. Measure transfer CPU/network/disk counters and request a bounded isolated media restore sample before shutdown; transfer settings stay unchanged. Validate sources and deletion plans; wake ISS; adapt independent transfers; record job timing and activity; verify and confirm shutdown.

**Coordination.** Shares ISS coordination with backup_vault_remote; backup_health_audit reads its completion/verification receipt. Calls backup_restore_drill against the already-awake mirror under the same ISS lease.

**Limits.** This is a mirror: source removals can propagate. Compatibility uses available features rather than requiring identical rsync versions. Shutdown acknowledgement and observed shutdown are separate results. Reconstruct Write is skipped when ISS has no parity; unknown resource evidence restricts concurrency. Priority is not a hard bandwidth or CPU limit.

**Reporting.** Send a deduplicated transfer-start notice and a concise final result covering copy, verification, restore sample and shutdown. Keep detailed performance measurements in logs/receipts; failed delivery remains eligible for retry. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention. Keep the operator summary compact; adaptive/performance details remain in dedicated receipt fields and logs. Resolve the restore-sample receipt to its canonical pool path before calling the guarded worker. A verified transfer and a failed/unverified restore sample are separate outcomes. Transfer-start notices separate readiness, the current transfer, backup scope and the next outcome update; technical host/login and log references stay out of the start email.


## backup-vault-remote

Source: [backup_vault_remote.sh](../user_script/backup_vault_remote.sh).

**Purpose.** Copy completed local backups and configured vault data into independently restorable generations on ISS.

**Workflow.** Consume a valid appdata completion request, wake and validate ISS, transfer and verify a staged generation, promote it atomically, acknowledge completion, then apply retention and eligible remote restore checks. Adapt CPU/I/O priority on both hosts and admit at most two independent jobs after sustained quiet; guard any temporary ISS Reconstruct Write setting and restore its previous runtime mode. Resolve appdata/boot source roots from verified producer records before request validation. Include native Arr backups and only SAB configuration ZIPs (not NZBs) from the configured arr_backup job; external Plex scheduled database backups are already part of the appdata generation. Validate completed producer paths; wake ISS; adapt transfers; profile manifest, copy and SHA phases; publish and confirm shutdown.

**Coordination.** backup_cache_appdata produces requests; boot backups and native Arr/SAB backups and photos join the generation. Shares the ISS lease with backup_media_remote; backup_restore_drill and backup_health_audit consume evidence.

**Limits.** An idle scheduled check does not start a transfer or wake ISS. Invalid, stale or changed requests are withheld. Dry run is disabled for production; hashing and transfer profiling remain separate. Reconstruct Write is skipped when ISS has no parity; unknown resource evidence restricts concurrency. Priority is not a hard bandwidth or CPU limit.

**Reporting.** Report generation, verification, retention, restore-check and shutdown results, including unresolved failures; idle checks stay quiet. Send one startup notice per real request/transfer with a 24-hour same-request retry cooldown; idle checks and dry runs stay quiet. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention. Transfer-start notices separate readiness, the current transfer, backup scope and the next outcome update; technical host/login and log references stay out of the start email.


## backup-restore-drill

Source: [backup_restore_drill.sh](../user_script/backup_restore_drill.sh).

**Purpose.** Exercise selected backup extraction and content checks in isolated temporary staging without replacing live applications.

**Workflow.** Select eligible completed archives using coverage history, verify and extract within resource limits, inspect expected database/configuration contents, record coverage and remove temporary payloads. When called by backup_media_remote, restore a bounded movies/series sample from ISS to isolated Hubble staging, compare SHA-256 with stable source files and remove test copies. Resolve local archive roots from verified producer records; explicit remote-generation roots remain independently usable on ISS. Choose least covered eligible archives; admit independent samples within measured time and load budgets; verify hashes, extraction and databases.

**Coordination.** Uses appdata/boot recovery evidence locally or a completed ISS generation when called by backup_vault_remote; backup_health_audit tracks drill freshness. The media mode reuses the calling mirror backup lease and notification; it never wakes ISS or replaces archive-drill freshness evidence.

**Limits.** A sample passing does not certify every archive, a running restored application or a bootable server. Live appdata and container state are not replaced.

**Reporting.** Report selected restore-check outcomes and failures with durable completion evidence. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention.


## dns-redundancy-watchdog

Source: [dns_redundancy_watchdog.sh](../user_script/dns_redundancy_watchdog.sh).

**Purpose.** Monitor Unraid Pi-hole as the primary DNS resolver and the Raspberry Pi as the independent fallback.

**Workflow.** Probe configured DNS answers over UDP/TCP, separate resolver failures from transport/host-access issues, then apply only the configured bounded recovery policy. Discover one verified Pi-hole owner; check fixed primary and fallback endpoints; report address disagreement; poll bounded recovery readiness.

**Coordination.** Docker DNS monitoring is delegated here by docker_service_watchdog. Resolver and host/network evidence distinguish an application outage from a broader Hubble problem. Supplies a read-only primary/fallback resolver adapter to host_startup_audit.

**Limits.** A running container is not proof of working DNS. Unknown host-to-custom-IP access or probe configuration must not become a blind restart decision.

**Reporting.** Group resolver failures, recovery actions and restoration using consecutive observations and cooldowns.


## docker-service-watchdog

Source: [docker_service_watchdog.sh](../user_script/docker_service_watchdog.sh).

**Purpose.** Monitor installed Docker availability, health and application readiness, with bounded recovery for eligible service failures.

**Workflow.** Discover installed containers, apply their policy, combine Docker health with backend probes or scheduled-job evidence, and verify any permitted restart. Read the appdata producer recovery journal, leave a live owner alone and invoke its bounded recovery CLI after interruption; exact pending backup-owned stops remain outside generic restart policy. Discover current container identities; check health and native job cadence; allow bounded measured startup time; recover only eligible failures.

**Coordination.** Honours appdata backup and updater maintenance. DNS belongs to dns_redundancy_watchdog; content/job findings are shared with media_stack_report. Dynamic inventory retires removed applications. Arr update-readiness checks discover supported API contracts and report the selected capability to the update coordinator. Supplies read-only startup policy and readiness for host_startup_audit, without job-history or update-idle gates.

**Limits.** Content errors and unverified job outcomes are not availability restart reasons. Global appdata maintenance suppresses dependent probes and notifications until its recovery grace ends. Backup overrun or invalid recovery evidence can send a scoped exception without leaking unrelated findings. Orphan recovery is grouped once and does not claim that an interrupted backup succeeded.

**Reporting.** Report actionable availability/job conditions, actions and recovery; avoid routine healthy emails and duplicate delegated content reports.


## host-health-monitor

Source: [host_health_monitor.sh](../user_script/host_health_monitor.sh).

**Purpose.** Run daily storage health and maintenance checks using SMART/NVMe data, endurance, capacity and supported filesystem evidence.

**Workflow.** Identify current hardware dynamically, collect supported measurements, evaluate confirmed faults and configured thresholds, and schedule eligible disk tests/scrubs under maintenance guards. Discover native storage and hardware; check confirmed faults and maintenance; share schedule aware peer freshness with the frequent watchdog.

**Coordination.** Shares host findings and notification ownership with host_health_watchdog. The daily job covers slower storage checks; the frequent watchdog covers fast-changing host conditions.

**Limits.** Unsupported endurance attributes remain unverified. Trends provide context, not predicted failure dates. Maintenance respects array/backup activity; no speculative disk replacement decision is made.

**Reporting.** Coordinate actionable warnings, critical faults and recovery with the frequent watchdog; deferred or unavailable probes are shown separately. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention.


## host-health-watchdog

Source: [host_health_watchdog.sh](../user_script/host_health_watchdog.sh).

**Purpose.** Monitor fast-changing host conditions and syslog without repeating daily SMART maintenance or waking disks solely for temperature checks.

**Workflow.** Process bounded resumable syslog input and probe mounts, memory, capacity/inodes, native temperatures, LAN, Intel GPU/device evidence and monitoring freshness; persist confirmed findings and shared host status. Honour FCP-marked ordinary ignores dynamically while critical events and independent probes remain active. Collect critical host probes; drain syslog within a load aware budget; share current findings and bounded peer freshness with the daily monitor.

**Coordination.** Shares lifecycle evidence with host_health_monitor, checks external Raspberry Pi observer freshness and consumes central execution/checkpoint evidence. Supplies read-only startup observations and retries pending host_startup_audit notification delivery.

**Limits.** Distinguish unavailable collectors from confirmed faults. Critical conditions notify promptly; ordinary warnings and recovery require the configured observations. No automatic remount, filesystem repair or forced reboot.

**Reporting.** Group actionable host findings and restoration with shared deduplication; expose all probe results in console/status output.


## media-cleanup

Source: [media_cleanup.sh](../user_script/media_cleanup.sh).

**Purpose.** Coordinate daily Arr deletion/unmonitoring/tagging and retirement, approved sidecar recycling, and verified SAB download cleanup.

**Workflow.** Run Arr and SAB modules under shared runtime, API and mutation budgets. Require current exact-target evidence before acting; move approved sidecars through private durable staging into the verified native Arr recycle bin with a fresh last-write timestamp. Remove original directories only with rmdir when empty. Sonarr/Radarr own sidecar permanent expiry; the script contains no sidecar purge or restore module. Discover unique installed application roles; cap resumable cleanup time before protected maintenance and reduce work under host pressure without changing mutation or retirement limits.

**Coordination.** Consume media_health_monitor policy/pack handoffs; honour integrity replacement holds, backups, update leases and Mover. Discover native paths from installed apps. Discover separate native Arr recycle-bin paths and positive retention, reject overlapping bins, and verify each application’s destination before sidecar handoff. media_stack_report summarizes actions; integrity recovery discovers native bin settings dynamically.

**Limits.** Preserve media, unrelated tags, changed/unknown files, blockers and incomplete journals. Never recursively delete library media or overwrite a handoff collision. SAB payload quarantine remains independent: ordinary completed leftovers require 24 hours, exact import/disposition proof, fresh queues and stable source paths; verified policy rejections require six hours. Abandoned working folders require 48 hours and two stable observations. SAB payloads retain a seven-day recovery window after a verified move; only eligible committed wrappers are purged under existing limits.

**Reporting.** Deliver one daily grouped account of actions, blockers, failures and recovery. Clearly distinguish native Arr sidecar handoff with expiry pending, script-managed SAB quarantine/purge and retirement without media movement. Native permanent deletion is not inferred from disappearance. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total. Attach the current readable TXT report to eligible emails; existing media health delivery retries remain the owner.


## media-health-monitor

Source: [media_health_monitor.sh](../user_script/media_health_monitor.sh).

**Purpose.** Monitor Sonarr, Radarr and SABnzbd health, downloads and imports, and reconcile issues using exact current evidence.

**Workflow.** Poll native APIs, classify queue/history/flow conditions, track issue lifecycle, and run bounded policy recovery: eligible import retries/searches, proven redundant handling, replacement and exact-accounted pack plans. Retire obsolete exact attempts when existing media meets minimum accepted policy, retaining independent upgrade goals; group related review entries without merging identities. Discover supported API contracts and retain exact native pack identities while visible. Discover SAB category paths and Arr namespace mappings; unavailable mappings hold path-dependent automation without suppressing API health collection.

**Coordination.** Coordinates with media_cleanup and media_integrity_audit using application leases, action budgets and recovery holds. Appdata maintenance defers dependent checks; expected SAB batching is not a stalled-download error. Dynamic role discovery protects path translation; resource/maintenance admission can defer new corrective actions while native health polling continues.

**Limits.** No title-only import proof or blanket dismissal. Mutations use fresh native SAB post-processing admission windows; uncertain ownership or required pack media prevents rejection. Historical warnings remain distinct from active faults.

**Reporting.** Group new/changed/reminder/restored and automated-action results. Weekly backlog review retains two reports; acknowledgement/dismissal commands are documented separately. Rejection reports distinguish download-client disposition from native Arr recycling; library media remains unchanged by rejection. Unchanged backlog is included by media_stack_report; no separate weekly report or recurring backlog email is produced. Attach only the current readable TXT report to eligible emails; preserve native browser/push routing and existing notification suppression. Frozen pending report delivery is retried by the existing media health schedule.


## media-integrity-audit

Source: [media_integrity_audit.sh](../user_script/media_integrity_audit.sh).

**Purpose.** Check dynamically discovered eligible Arr/Plex media roots for genuine corruption with bounded, resumable verification and optional Arr-native replacement.

**Workflow.** Use Bazarr FFprobe/FFmpeg/Python for cached inventory and beginning/middle/end samples. Discover Intel decode profiles, prefer GPU video with adaptive range budgets and separate CPU audio, and confirm suspected primary-video damage through matching normal CPU/GPU checks. Track sampled and fully decoded coverage separately; tool, resource and protocol limitations do not establish corruption. Discover the unique Bazarr worker role and current Arr/Plex roots within its verified media boundary; retain out-of-scope evidence inactive and hold recovery outside the current scope. Explicit private/quarantine exclusions remain in force.

**Coordination.** Coordinates backup, Mover/array load, Bazarr and Plex workloads. Audio-only, software-video and idle throttled Plex sessions may coexist with GPU verification; active hardware video yields the GPU while CPU checks continue. Shares recovery holds with media_health_monitor and media_cleanup; new replacement requires fresh host-health evidence and supported Arr APIs. Fresh maintenance-horizon evidence caps work admission and host pressure reduces threads within configured ceilings.

**Limits.** Automatic recovery remains controlled by AUTO_RECOVERY_ENABLED. Two separate matching normal CPU/GPU primary-video confirmations and exact monitored Arr identities gate native release selection. Clean-decoder witnesses, audio-only defects, playable alternate video, host faults, incomplete evidence and unresolved audit limitations veto replacement. Originals remain for native Arr import/recycling; successful import alone does not prove integrity.

**Reporting.** Group required replacement, actions, blockers and verified completion; report truthful coverage/progress and delegate unchanged unresolved findings to media_stack_report while successful routine checks stay quiet. Native Arr recycle-bin movement remains explicitly unverified by this audit; configured retention is not movement proof. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention. Attach only the current readable TXT report to eligible emails; preserve native browser/push routing and existing notification suppression. Frozen pending report delivery is retried by the existing media health schedule.


## media-stack-report

Source: [media_stack_report.sh](../user_script/media_stack_report.sh).

**Purpose.** Review media application findings, health, integrity, cleanup, torrent movement, Plex maintenance, backup/restore protection and media-container updates in one weekly report.

**Workflow.** Read bounded native findings, watchdog catalogues, health state and maintenance, backup, restore and update receipts. Group similar reasons with counts, examples and next steps. Keep observed cleanup totals and two reports; render through Kometa or ImageMaid. Discover the MetaFusion export through its installed bind mount; unknown paths remain unverified. Read the torrent manager rolling receipt for seven-day completed files/bytes and logical destination change after replacements; mark incomplete coverage and never equate these totals with physical allocated space. Use MetaFusion native actionable counts and title examples; passive provider waits are diagnostic-only. Collect bounded read-only Seerr, Arr, Bazarr and primary Plex API evidence using discovered native configuration. Group exact-parent request, import, subtitle and visibility stages; retain small rolling event/observation counters in the existing report state. Separate current action groups, native automation in progress, completed actions and historical/unverified findings. A newer current-boot PID/start-verified backup execution supersedes an older failed-attempt label without establishing copy success. Align the weekly delivery deadline with the enabled native User Scripts cron and include retirement approvals, blockers and outcomes. Compare native schedules with recent completed runtimes; group potential overlaps separately from maintenance-protected waits without changing schedules. Derive evidence freshness from native cadence and measured completed runtimes when sufficiently sampled; completion-driven vault/restore evidence retains its independent meaning. Publish a small derived maintenance-horizon receipt for media work admission.

**Coordination.** Producers retain urgent alerts and corrective actions. The report consumes local completion/verification evidence and bounded native API reads without waking ISS, scanning media or running updates; backup/update coordination protects only active reporting and its renderer. Owns the sole weekly notification for media health, integrity and Plex database maintenance; producers retain immediate new/changed incident and verified-action delivery.

**Limits.** Stale and unsupported evidence stays unverified. Backup execution, verified copy and sampled restore are separate results. Only completed coordinator-verified installations count as updated; candidate age does not prove a continuous lock. Missing Plex identity requires repeated complete observations and 24-hour grace; unreleased, unmonitored and retired requests are excluded. Wanted subtitles remain waiting, not failures. Native history limits and first-enrollment coverage remain explicit.

**Reporting.** Send one bounded Sunday review with at most eight priority action groups in the email, followed by compact automation and completed-action summaries. Group native parent IDs across pipeline/health; never join by similar titles. Keep historical Kometa warnings and lifecycle closures separate from current blockers and verified recoveries. The latest readable TXT follows the same grouping, retains specific evidence and two report generations; ordinary acquisition/update-window waits do not imply failure. Preserve existing notification delivery, retry ownership and suppression.


## media-plex-dbrepair

Source: [media_plex_dbrepair.sh](../user_script/media_plex_dbrepair.sh).

**Purpose.** Run verified DBRepair checks and configured maintenance for discovered installed Plex instances while preserving their original container state.

**Workflow.** Validate the DBRepair tool, acquire per-instance maintenance protection, journal the operation, perform checks/eligible repair, then verify database results and restore the original service state.

**Coordination.** Shares maintenance evidence with docker_service_watchdog, backup_cache_appdata and update coordination so intentional Plex downtime is not treated as an outage.

**Limits.** This is database maintenance, not a replacement for appdata backups or a Docker image update. Interrupted operations retain recovery evidence; a running container alone does not prove database health.

**Reporting.** Report database findings, changes, advisories requiring review and recovery failures in operational language; harmless check banners do not become warnings. Unchanged findings are reviewed by media_stack_report; no separate weekly reminder is sent. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention. Attach only the current readable TXT report to eligible emails; preserve native browser/push routing and existing notification suppression. Frozen pending report delivery is retried by the existing media health schedule.


## media-torrent-management

Source: [media_torrent_management.sh](../user_script/media_torrent_management.sh).

**Purpose.** Prepare completed configured qBittorrent payloads and move them into their final Plex locations, with a separate bounded VueTorrent refresh.

**Workflow.** Check active torrent ownership, remove configured unwanted source files, normalize confidently identified JAV codes before rsync, then move completed payloads. Incoming same-name files replace destination names; uncertain codes retain their names. Discover download/category and active alternate-WebUI locations from native settings and Docker mounts. Journal exact remaining-file identities for safe interrupted-transfer resumption and check discovered destination storage before movement. Discover the installed qBittorrent role and admit new payloads only within the current bounded work budget; an active transfer is not killed at that boundary.

**Coordination.** Works with the qBittorrent completion/category workflow and Plex agent naming. Mover guards protect movement; source preparation happens before files reach the array. Publish one bounded rolling movement receipt for media_stack_report; no extra destination scan is needed.

**Limits.** Incomplete downloads and unconfigured categories are not bulk-cleaned. No title scraping, duplicate-name suffixes or original-name archive is added. VueTorrent staging is validated separately.

**Reporting.** Console-only action, timing and backlog reporting; no direct email. The weekly media_stack_report consumes confirmed transfer totals and logical destination change; failed/partial units remain explicitly uncounted.


## ram-logs-watchdog

Source: [ram_logs_watchdog.sh](../user_script/ram_logs_watchdog.sh).

**Purpose.** Keep dedicated RAM-log storage ready and preserve bounded recent logs on persistent storage for diagnosis.

**Workflow.** Check RAM-log readiness and capacity, checkpoint logs to vault, verify retained archives periodically, and use the clean-stop hook for a final archive. After power loss, preserve the last completed checkpoint. Discover installed RAM-log consumers from bind mounts; pre-Docker preparation can use the last complete inventory. Boot preparation also validates and restores the persistent quiet-SSH syslog include; stock SSH/PAM and rsyslog configuration files are not edited. Check RAM logs; use native cadence and bounded archive timing; verify and retain two snapshots plus current protection evidence.

**Coordination.** Boot preparation supports applications using RAM-log mounts; backup_health_audit and host_health_watchdog independently check checkpoint/execution freshness.

**Limits.** Keep only the configured latest two archives. Sudden power loss cannot capture logs written after the last checkpoint; old logs are never restored into live RAM logs.

**Reporting.** Report readiness, checkpoint/archive failures and recovery rather than every healthy checkpoint.


## system-update-coordinator

Source: [system_update_coordinator.sh](../user_script/system_update_coordinator.sh).

**Purpose.** Discover Unraid, Docker and plugin updates and install approved current Docker/plugin candidates within guarded maintenance windows.

**Workflow.** Reconcile dynamic inventory and native schedules, age candidates, check backups and active producers, archive recovery evidence, run one native installer, then verify digest/configuration/readiness before releasing holds. Inventory installed apps/plugins; discover producer backup roots and native schedules; admit bounded work; install and verify approved candidates.

**Coordination.** Coordinates backup producers, Docker watchdog, application leases and scheduled-job windows. Removed applications/plugins retire after complete inventories; new identities do not inherit broad approval.

**Limits.** Unraid OS updates are notification-only. Direct Plex playback and queued downloads do not inherently block updates; active transcodes, post-processing or protected maintenance can. Uncertain outcomes are reconciled, not blindly replayed; image rollback cannot reverse database migrations.

**Reporting.** Group installed, failed and genuinely pending/deferred updates; omit up-to-date items. Successful updates include observed before/after versions and build revisions; unavailable versions are explicit. One outcome group per application replaces intermediate event repetition. Critical/uncertain outcomes bypass ordinary batching; delivery keeps each underlying event ID until accepted. Detailed references stay in one overwritten report. Attach only the current readable TXT report to eligible emails; preserve native browser/push routing and existing notification suppression. Frozen pending report delivery is retried by the existing media health schedule.


## host-startup-audit

Source: [host_startup_audit.sh](../user_script/host_startup_audit.sh).

**Purpose.** Report Hubble readiness once after the first array start of each boot.

**Workflow.** Settle for 30 seconds, collect small host, storage, Docker, DNS, RAM-log and native scheduler checks concurrently, then poll every 15 seconds until two stable observations or the five-minute decision deadline. Discover expected installed containers from native autostart and watchdog policies. Use fresh current-boot evidence or bounded read-only adapters; record unsupported and deferred checks explicitly. Discover required startup services; run bounded parallel probes adjusted for load and prior timing; publish readiness after stable observations.

**Coordination.** Consumes host, Docker and DNS watchdog read-only adapters without invoking their normal recovery paths. Respects verified appdata maintenance and pending updates. The frequent host watchdog retries pending current-boot notification delivery and promotes RAM reports when durable storage becomes available; state publication honours backup export locks.

**Limits.** No SMART tests, media scan, backup or restore drill, ISS wake, repair, restart, update or application configuration change. Historical job findings and VPN egress remain owned by existing monitors. It cannot run before a failed array start. Sleeping-device temperatures remain explicitly deferred rather than waking disks.

**Reporting.** Send one grouped readiness report per boot after stable checks or deadline, retaining the latest two reports and bounded logs. A failed delivery stays pending; accepted reports do not repeat. --check performs one immediate diagnostic without mail, durable writes or a boot marker. Main operational logs use logs/current.log and compressed logs/archive/, retaining five runs total; failed and interrupted runs remain eligible for retention.

## Retained compatibility and archived references

Readers for existing state, backup manifests, generation ownership and supported
native interfaces remain when they have active callers. Removing them solely
because their format is older would risk losing recovery evidence. Superseded
standalone scripts remain in GitHub as reference material; they are outside the
19-script installed release inventory and must not be scheduled alongside their
replacement workflows.

Standalone files embed only shared helpers reachable by their callers. Full
shared module sources remain under tools/ for generation and fixture coverage.

## Operational details

See [operational evidence and performance](user-script-operational-evidence.md) for scoped repairs, cache validity, profiling and inspection semantics.
