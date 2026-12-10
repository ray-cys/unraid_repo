# Operational evidence and performance

The update coordinator publishes journal/policy/status documents through a fully
written, synced temporary sibling on the destination filesystem, then renames it
into place. Moving directly from RAM to the vault is not atomic. The Docker
watchdog reads one validated journal snapshot per maintenance decision, with three
bounded attempts for transient reads. An unreadable/invalid document blocks
automatic restart for that run and records one monitor finding, while retaining
the updater's original journal. Valid pending jobs still protect their target
applications; the normal two healthy scans resolve a transient monitor finding.

`media_cleanup --status` separates the latest invocation from the full scheduled
run and the latest terminal execute result per module. Preview results cannot
certify a repair. The receipt set is fixed in size; it does not create a report
per run. `backup_health_audit` can recognise a later exact-application repair of
a failed cleanup module, while retaining the original failed execution and
explicitly saying that the next complete scheduled confirmation remains pending.
Legacy module receipts require matching execute-mode start-log evidence.

Sidecar cache validity follows its rule contract, recognition settings, semantic
recovery holds, exact media evidence and filesystem fingerprints. A release bump
or an unchanged recovery-journal rewrite does not force every folder to be
recaptured. Pending work, periodic rotation, changed files and destructive
last-moment identity/hash checks retain their existing protections. Per-app
metrics count cache-miss reasons for subsequent tuning.

Appdata compression profiling times the existing compressor within its streaming
pipeline. Logs and the largest-archive report include input/output throughput,
compressor CPU core-equivalents, level and configured workers. It creates no trial
archive, second source traversal or additional payload copy. Low CPU use alone
does not identify which storage device is limiting throughput. Compression level,
thread policy, exclusions and verification are unchanged until measurements
support a deliberate tuning decision.

The Docker watchdog recognises partial native item failures only with complete,
consistent integer accounting, actual successful items and actual failed items.
Preflight failures, absent/unknown accounting and Docker availability failures
retain their stronger classification. Native whole-run failure and last successful
run are not rewritten as success. When the metadata audit has fresh usable
MetaFusion evidence, partial content findings use its weekly delivery; availability
and fatal errors retain immediate watchdog ownership. Reclassification is reported
as reclassification, not as successful completion.

MetaFusion ownership guidance uses exact Plex/provider identities. Its native
output preview/forget interface can release a proven deleted predecessor's claim
without deleting artwork. A targeted retry does not replace the earlier full-run
outcome. No Docker image, startup setting or application configuration change is
part of these script enhancements.

`backup_media_remote --evidence-status` distinguishes pending first native receipt,
valid transferred-data verification and invalid/unsupported evidence without
contacting ISS. `media_integrity_audit --evidence-status` distinguishes report time,
normal-scan evidence, decoding progress and incomplete coverage without accessing
media. Normal scheduled operations supply these baselines; a healthy report is
not proof that pending media was fully decoded or an entire mirror rehashed.

## Adaptive remote backups

`backup_media_remote` and `backup_vault_remote` share one embedded controller;
standalone User Scripts require no additional installed script, daemon or cron.
The shared ISS lease still prevents the two producers using ISS concurrently.
Within one producer, different labels may overlap, with a ceiling of two workers.
Destination trees must be disjoint and labels unique. Capacity estimation completes
before copying. Each result is collected only after its worker exits, checked as
JSON and merged into the parent's statistics. Missing or failed worker evidence
cannot publish a verified generation. Vault workers keep separate profiling records
until collection; aggregate stage durations may overlap in wall time.

Admission starts at one. Native CPU counters, runnable/blocked tasks and available
memory are sampled on both hosts every 30 seconds. Two consecutive contention
samples lower the affected priority; any pressure stops additional parallel
admission. Five quiet minutes recover CPU and I/O independently and permit two
jobs. Quiet/busy CPU nice values are 0/5/10; I/O is best-effort priority 4/6/7.
A missing/invalid sample or failed priority control restricts new admission to one
and is counted in the summary. Existing work drains normally; it is never paused
or killed just to reduce concurrency. High disk utilisation alone is not pressure.
The algorithm cannot attribute every stall to another workload; the finite ceiling
and conservative fallback limit its effect. I/O scheduler behaviour determines the
actual impact of `ionice`; requested/read-back priority is not a hard I/O cap.

Priorities apply only to verified PID/start-time descendants and registered remote
rsync/SHA workers belonging to the current run. New processes inherit current
worker priorities. Temporary helper files live in RAM on ISS and are invoked with
Bash because `/run` may be mounted noexec. Interrupt cleanup stops/reaps owned work
before releasing the lease. Cleanup uncertainty prevents automatic shutdown.
Remote control and telemetry calls have bounded SSH and command timeouts.

ISS-only Reconstruct Write is enabled by default as an eligible optimisation.
Hubble is the reader and its mode is untouched. ISS's current inventory has no
parity disks, so the optimisation reports an explicit skip and changes no mode.
The check is dynamic: a future parity-protected array must be started, healthy,
without active/paused resync or mover, without the CA Turbo Write controller and
with usable kernel write-command evidence before a temporary override is allowed.
`var.ini` alone does not establish a runtime override. Only known native mode
values are accepted. No change is made to `/boot/config/disk.cfg`.

A RAM journal records the original mode and the exact kernel apply receipt. Normal,
failed and interrupted runs restore that mode before shutdown. A short-lived ISS
guard restores after a lost lease or a heartbeat older than 120 seconds at the default polling interval (scaled to three sampling intervals plus 30 seconds for a longer configured interval); a new
exclusive backup lease reconciles stale helper evidence before starting. A later
administrator/controller write command takes precedence and is preserved. Missing
apply/read-back evidence is reported as unverified rather than claiming restoration.
The kernel command interface offers no atomic compare-and-set against an unrelated
administrator command; avoid manually changing mode during a managed backup.
Power loss clears the RAM override and the unchanged flash configuration supplies
boot settings. This does not add parity protection to a server that has none.

Native validation used two small simultaneous RAM-only transfers on Hubble 7.4.1
and ISS 7.2.9, including vault manifest creation, destination SHA read-back and result
aggregation. These fixtures establish functionality, not a full-backup duration or
2.5 Gb/s throughput guarantee. Scheduled real-run timings remain the tuning evidence.

## Media health: obsolete attempts and explicit automation holds

`media_health_monitor --review-status` reads saved state without producer locks,
API calls, email or acknowledgements. It groups by application, title and
classification for presentation only; download IDs and ACK IDs stay independent.
Weekly reviews retain two full reports, and INFO records stay separate from the
warning/error backlog. Normal runs print individual and grouped counts. Saved
blocker reasons include their observation time and are not presented as fresh API
checks. Identity-free historical attempts retain the 20-day inactivity rule and
repeated healthy absence checks; archival retains an UNKNOWN original outcome.

Exact historical attempts can close after two positive scans at least four minutes
apart prove healthy collectors, absent work, monitored parents/seasons/episodes,
valid native file identities, nonempty absolute-path file records, allowed profile
quality and at least the minimum custom-format score. Final upgrade cutoffs are
independent. The outcome is `target-satisfied`; no importedAt receipt is invented,
no physical media is accessed, and future native upgrade monitoring remains active.
API file records do not prove physical media integrity. Current work and integrity
recovery holds continue to veto closure.

Ordinary routing/request tags no longer veto policy, pack, import-retry and missing
search workflows. Every assigned ID must resolve in the native catalogue; unknown
IDs or an unavailable catalogue fail closed. `AUTOMATION_PROTECTED_TAG_LABELS`
retains explicit retirement/deletion, protected, manual-only and automation-hold
labels. Catalogues are cached only for the invocation; policy mutation refreshes
them before intent. No tags or application configuration are changed.

Policy eligibility/hold reasons can be collected between four-hour action windows.
Stable observations accumulated then authorise no mutation outside an eligible
window; the real clock is checked again immediately before HTTP. Completed Usenet
`importBlocked` and `importPending` are accepted only with the existing all-reasons
allowlist. Redundancy additionally requires the same allowed quality, existing
score at least as good and a noninferior known real/version revision. Unknown or
better incoming revisions, mixed reasons, packs, active SAB processing, incomplete
exact history and ambiguous earlier mutations remain held. Library files remain
untouched. Guarded disposal of rejected SAB payloads stays with `media_cleanup`
after verified native disposition; no direct library deletion was introduced.

The selected Sonarr v5 API represents single-episode queue identities using an
`episodeIds` array and may omit `episodeId`/`seasonNumber`. The queue adapter maps
only a positive numeric singleton to the canonical episode ID, retaining the
original array. Policy validation verifies the exact native episode/series and
reads its season from the episode API; any supplied queue season must match.
Multi-episode, conflicting and malformed arrays are never treated as a single
policy candidate. The original API root and queue ID remain paired for mutations;
there is no cross-version queue-ID translation or title-based identity inference.

Sonarr v5 also changes queue deletion parameters. The adapter uses `Ignore` with
`DoNotBlocklist` for redundant downloads, or `BlocklistOnly` for a bounded
replacement; it never selects client removal or a native automatic search.
Sonarr/Radarr v3 retain the established keep-client-data and skip-redownload flags.
Unsupported future mutation roots are held before creating an intent; queue IDs
are never mixed between API versions. Sources: [Sonarr v5 controller](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/Queue/QueueController.cs),
[removal modes](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/Queue/QueueRemovalMethod.cs),
[blocklist modes](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/Queue/QueueBlocklistMethod.cs).

## Shared Arr API contracts and tag preservation (29 November 2026)

`tools/arr_api_contract.sh` is embedded identically into `media_health_monitor`,
`media_cleanup`, `media_integrity_audit` and `docker_service_watchdog`. Regenerate
with `python3 tools/sync_arr_api_contract.py`; no new runtime service or schedule
is required. Each invocation independently discovers `/api`, probes known API
contracts and validates workflow responses. Sonarr v5/v3 and Radarr v3 are the
implemented adapters; a future advertised API is never blindly used for writes.
A still-supported tested compatibility API can be selected. Otherwise affected
operations defer through existing failure/reporting lifecycles. Generic status
success alone does not establish identity, ownership or mutation success.

Cleanup selects Sonarr v5 on Hubble and translates native subresource parameters.
It collects the complete paginated v5 import-list exclusion inventory, requiring
stable totals, unique IDs and complete coverage. Retirement still uses
`deleteFiles=false` and exact TVDB/TMDB exclusion read-back. New mutation intents
retain the actual API root; interrupted older intents use their original v3
contract and are never replayed against v5. Live GET checks confirmed the exact
same episode/file projection and all 160 exclusion records through both APIs.
The watchdog's native Arr readiness checks selected Sonarr v5/Radarr v3 and
reported both applications ready. These are API checks, not library-file scans or
proof that an arbitrary future native API will remain compatible.

Capability discovery is cached only in private run RAM, keyed by app/base/key.
Changes are rechecked each invocation; before new cleanup/health/recovery writes,
a fresh application-version check detects upgrades during planning and refuses
undispatched work. Cleanup/integrity retain one compact
`arr-api-capabilities.json` in their existing state roots; the health monitor
extends its existing `apiCapabilities`; watchdog update-readiness returns the
capability as evidence. No credential is included in that evidence. Deliberate
URL/API-key changes still belong to private script configuration; discovery does
not scrape credentials from arbitrary containers or guess remote server routes.
The watchdog already reads its local container's native connection settings.

Ordinary tags, including future labels added manually or by another application,
are resolved dynamically through the native catalogue and permit guarded
monitoring, cleanup and recovery. Unknown IDs/malformed catalogues defer work.
Explicit protection/lifecycle labels still veto automatic download disposal and
integrity replacement. Cleanup manages only Sonarr's configured deleted-season,
deleted-series and retirement-pending labels, or Radarr's configured deleted-movie
and retirement-pending labels. It never deletes tag definitions.

Immediately before a full-object tag PUT, cleanup re-reads the exact object and
catalogue, then merges only managed lifecycle IDs into the fresh assignments.
New ordinary tags survive; ordinary tags removed since planning are not restored;
unrelated current object configuration is retained. Bulk movie tagging remains
native `applyTags=add`. Verification accepts concurrent unrelated additions,
requires retained assignments and intended lifecycle changes, and still accounts
for proven native automatic-tag policies. Arr exposes no conditional atomic PUT
here: a simultaneous external change after the last read cannot be completely
eliminated. There is no blind retry to overwrite a concurrent edit.

Hubble Sonarr's `1080p` and `2160p` automatic-tag rules currently set
`removeTagsAutomatically=true` for `hd` and `uhd`. Scripts preserve those tags in
requests; Sonarr can independently remove them when native rule conditions no
longer match. Guaranteeing retention of those native-managed tags requires
changing those Sonarr rules, which this release does not do.

The monitor also captures each explicit valid native `episodeIds` pack target
while the queue is visible. Baseline file/season information requires an exact
matching embedded episode; malformed/conflicting arrays grant no target proof.
This ledger expansion never converts a pack into a single-item policy candidate.
Exact native ignored/failed/imported events remain durable recovery evidence;
absence alone never becomes a fabricated manual-removal or successful-import
receipt. Policy/pack/recovery evidence records the API root used for new actions.

Native API references: [episode subresources and monitoring](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/Episodes/EpisodeController.cs),
[series monitoring and removal](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/Series/SeriesController.cs),
[history parameters](https://github.com/Sonarr/Sonarr/blob/develop/src/Sonarr.Api.V5/History/HistoryController.cs).

## Host notification and cleanup handoff corrections (29 November 2026)

`host_health_watchdog` treats only the exact FCP ignored warning about
`/mnt/ramlogs` as expected when that path is positively verified as a dedicated
`tmpfs` mount. Other ignored FCP messages are not broadly excluded; critical
matches bypass the exception. Existing matching incident records retain their
original evidence and receive an explicit expected-managed-mount classification.
If the mount cannot be verified, the message remains eligible for notification.
Host emails put actual bounded syslog evidence before incident-storage details.

`media_cleanup` distinguishes a pre-dispatch retirement/write deferral from an
HTTP or verification failure for both Arr applications. The configured ten-item
retirement limit is unchanged. Completed removals are committed and the remaining
candidates stay eligible for the next scheduled pass; no failure is fabricated
for the first candidate beyond the budget. Native API failures still alert.

Sonarr `/data/series` and Radarr `/data/movies` are included in the default
completed-download import path maps. Cleanup still requires exact native retained
file identity, a nonempty host file inside the configured library roots, complete
queue/source accounting, stable source observations and Mover/recovery guards.
Tulsa King's retained native file ID 23018 was present; its previous handoff was
blocked because `/data/series` was missing from those mappings, not because the
native policy rejection needed another import. Failed policy proofs now record
the specific identity/control-tag/path stage in the durable cleanup receipt, so
`media_health_monitor` can present that reason without inventing a new failure.

## Dynamic FCP ignores and remote-backup start notices (29 November 2026)

The host watchdog honours an ordinary FCP event only when its source matches
FCP's native root/logger syslog format and it ends with ` ** Ignored`. The plugin
writes that suffix from its own ignore decision. Future ignored messages need no
new script pattern; messages from other applications and FCP messages without the
suffix remain eligible for ordinary matching. Critical matches bypass ignores;
independent temperature, storage, mount and other host probes stay active.
Existing ordinary incident evidence is retained and may be classified
`ignored-by-fcp`; critical records are never automatically downgraded by this rule.

Both remote producers send one normal startup notice immediately before the
first real payload rsync attempt, after readiness, capabilities, destinations,
space, leases and required manifests have passed. The notice identifies ISS,
wake outcome, readiness wait, configured sources, first transfer path and original
attempt time. It does not claim verified completion. A previously reachable ISS
needs no redundant wake packet. Existing etherwake/wakeonlan support is retained;
no replacement WoL sender or package/configuration change is introduced.

Shared code lives in `tools/backup_start_notification.sh`, embedded with
`python3 tools/sync_backup_start_notification.py`. Configure
`BACKUP_START_NOTIFY_ENABLED` and `BACKUP_START_NOTIFY_REMINDER_SECONDS` in each
producer's notification section. A shared per-run attempt marker/lock prevents
adaptive workers and rsync retries from generating duplicate startup mail.
`start-notification.json` in each existing log directory retains only the latest
startup delivery evidence. Vault retries of the same appdata request use a
24-hour accepted-delivery cooldown; a new request is independent. Idle checks,
failed preflight, dry runs and manifest hashing alone do not send startup notices.

Startup delivery calls the bounded native notification transport independently
of the producer's final-result latch and failure-incident cooldown. Missing/failed
startup delivery logs the problem and never stops copying or suppresses a later
failure/completion notification. Normal durable delivery retry machinery retains
the original timestamp/context. Notices apply to new invocations; a backup which
already started cannot be given a retrospective startup event.

## Backup and system dynamic policies

These policies read native configuration and measured results. They do not change User Scripts, Docker or application schedules. Existing safety policies remain authoritative. Each standalone script embeds only the shared functions it calls; `tools/system_dynamic_runtime.sh` is the reviewed source.

| Producer | Dynamic behavior | Limits retained |
| --- | --- | --- |
| `backup_cache_appdata` | Resolve approved appdata/system share pool mappings; recognize application roles from image/labels; estimate recovery target from successful executions and recorded lifecycle progress. | Explicit paths win; different source share names or ambiguous pools stop preflight; initially stopped/recreated containers are not started; at least two verified generations remain protected. |
| `backup_boot_disk` | Use successful runtime history to bound backend timeout. | Existing configured timeout is the ceiling; native archive and checksum validation remain required. |
| `backup_health_audit` | Combine native schedules with bounded measured finish grace, including RAM checkpoint work. | Execution, completed copy, remote acknowledgment, restore sampling and request polling remain distinct evidence. Event jobs are not treated as periodic jobs. |
| `backup_media_remote` | Record independent job/phase duration and throughput; observe owned worker I/O for unusually long inactivity. | Two workers maximum; telemetry uncertainty reduces admission; native rsync timeout, mount checks and per-mount deletion approvals remain. Elapsed time alone never aborts a copy. |
| `backup_vault_remote` | Record source manifest, copy and remote SHA timing, plus independent job throughput and inactivity evidence. | SHA verification and generation promotion remain mandatory. An hourly poll does not imply an hourly transfer. ISS ownership and shutdown checks remain shared. |
| `backup_restore_drill` | Reduce independent sample admission under load; use measured per-archive time before starting the next unit. | Existing archive count, byte, extraction and database validation limits remain. Deferred samples do not receive successful coverage. |
| `docker_service_watchdog` | Read native job schedules for completion/frequency expectations; recognize current image/label roles and learn bounded startup allowance. | Docker health and native job outcomes stay separate. Restart budgets, maintenance suppression and unknown-evidence holds remain. |
| `dns_redundancy_watchdog` | Discover exactly one Pi-hole role; compare custom-network address with the configured endpoint; poll recovery readiness up to its deadline. | Client-facing primary/fallback addresses remain explicit; ambiguous ownership or address disagreement prevents automatic primary recovery. |
| `host_health_monitor` | Apply the same native schedule and measured finish allowance to frequent host evidence. | Native hardware discovery, fault thresholds, SMART/scrub policies and critical probes remain unchanged. |
| `host_health_watchdog` | Share peer freshness rules; reduce optional syslog batch work during CPU/memory pressure. | Critical hardware probes and severity rules are never weakened by load; unread syslog resumes from the existing cursor. |
| `ram_logs_watchdog` | Align checkpoint recency with native invocation cadence; use measured bounded archive work. | Archive time/bytes ceilings, two retained snapshots, payload checks and clean-stop/crash protection remain. |
| `host_startup_audit` | Adjust parallel probe admission for load and bounded prior probe timing. | Array-start event ownership, stable observations and the overall decision deadline remain. Unsupported probes remain unverified. |
| `system_update_coordinator` | Discover verified producer backup roots; use native schedule and bounded completion grace; reduce optional discovery admission under pressure. | Installer limits, approved windows, backup requirements, app activity checks, digest/readiness verification and rollback evidence remain explicit. Pending outcomes are reconciled before optional discovery. |

### Timing evidence and tuning

Timing is stored at each producer's `state/dynamic-timing.json`. Only successful observations contribute; keep at most 12 observations per key, 128 keys and 90 days. Records contain duration and logical bytes, not credentials. Recording is atomic, optional and coordinated with state exports; failure to record timing cannot fail an otherwise successful backup. Failed work never establishes a healthy timing baseline.

Allowances use the largest retained duration plus 30 percent and 30 seconds, constrained by each caller's explicit floor and ceiling. Fewer than three observations cannot shorten the fallback. Appdata can bootstrap from its current and previous successful execution receipts. Cold or unverified evidence uses conservative fallbacks; it does not count as proof of health.

`APPDATA_MAINTENANCE_MAX_SECONDS` defaults to 14400. The recovery target is advisory, not an abort timer. `DRILL_ADMISSION_SECONDS` defaults to 5400 and stops admission between archives; an already admitted sample remains governed by its existing extraction limits. Boot backup, RAM archives and readiness checks retain their configured timeout ceilings. Adjust explicit policies deliberately when hardware or operational needs change; discovery never grants broader deletion, restart or update authority.

Transfer rates are logical bytes divided by recorded job duration, not a 2.5 Gb/s link benchmark. Worker process I/O proves observed activity only, not remote durability. A long quiet interval is logged once per job; successful rsync/SHA completion remains the actual copy evidence.

## Weekly backup notification wording

`media_stack_report` summarizes media copies, vault generations and standalone restore samples independently. Email shows the copy/verification result, any remaining follow-up and whether intervention is needed. Raw producer summaries, versions, phases and resource profiles stay in the attached evidence rather than the email.

A verified copy with an unverified restore sample is shown under automation in progress as **Restore check pending**, with the next native media-backup retry time when available. This does not claim a successful restore or a new backup. A live, process-verified retry supersedes the previous terminal attempt for presentation only. Confirmed copy, verification, retention, shutdown or restore failures still require review. A missed eligible media retry escalates only after its native slot and finish allowance have passed. Vault consumer polls are not treated as promised new copies or restore samples. A newer local generation awaiting ISS confirmation is distinct from the previously SHA-verified generation; overdue delivery remains actionable.

Backup entries share one owner group, including coverage gaps and current outcomes. Historical detailed evidence retains its original observation time. No transfer, wake, restore, schedule change, suppression of an unrelated fault or corrective action is performed by weekly reporting.

## Weekly report focus across the media stack

The email uses three sections only when relevant: **Needs your attention**, **Automation in progress**, and **Completed this week**. Every entry gives a meaningful finding, a recorded action when one exists, and a specific next step when needed. Generic reporting disclaimers, raw run IDs, repeated instructions, zero counters and historical warnings stay out of the email. Unknown future native reasons and missing/stale evidence remain visible; presentation changes never authorize cleanup, imports, replacement or recovery.

Media health items with identical findings and instructions may share one email card with a count and affected-title examples. This is display grouping only: native identities, evidence and individual producer records remain separate in the attachment and state. Pipeline waits remain a compact total. MetaFusion explains ordering/layout/output blockers; unexported examples remain explicitly incomplete. Kometa retains current-versus-historical and verified-recovery distinctions. ImageMaid/Recyclarr show their native job message or verified recovery instead of internal finding IDs.

Integrity reports actionable verification/recovery findings without treating pending coverage as corruption. Cleanup reports positive action totals and readable space amounts. Matching cleanup/retirement summaries appear once, with catalogue removal distinguished from media deletion. Plex maintenance reports the affected failed checks or recorded repairs. Update candidates include their recorded hold and automatic next step; installed updates remain distinct from verified updates. Torrent movement is included among completed actions, retaining partial-coverage and logical-size qualifications; invalid movement evidence remains actionable.

Detailed evidence remains in the bounded attachment. Email grouping does not establish a shared identity, successful import, file integrity, applied correction or recovery where the producer did not prove one. Schedules and application settings remain unchanged.

## Cross-script automation and dynamic coordination

All seven improvements run inside existing User Scripts invocations. No cron, application schedule, Docker startup setting or additional scheduler is installed. Native producers retain action ownership.

| Improvement | Owner and behavior | Explicit boundaries |
| --- | --- | --- |
| Normalized work evidence | `backup_health_audit` adapts all installed producers into the existing overdue-work view, including `lastCompleteEpoch`/`finishedEpoch` from the daily host monitor. Separate proof scopes and copy/sample facets preserve what was actually verified. | Invocation, path rediscovery, completed archive, copied data, decoded media and restore checks are not interchangeable. Missing/future results remain unverified. |
| Deferred-work aging | The common work view retains blocked time and counts distinct observed eligible opportunities. Partial committed cleanup progress resets stalled-work aging. | Polls do not count repeatedly; planned/unknown maintenance is not called a missed eligible opportunity. Only explicit admission/budget evidence permits generic aging. The updater retains its own approved-window accounting. No guard is overridden. |
| Shared discovery | Media role/path readers reuse a credential-free complete Docker inventory for at most 15 seconds in `/run/user-script-discovery`. Container IDs, boot identity, mount metadata, Docker configuration and native container/template metadata invalidate reuse. | API credentials/configuration contents are not cached. Native configuration is reread; cache data is not application health or mutation proof. Exact identity, file and policy checks remain at action boundaries. |
| Opportunistic restore retry | A successful vault backup may ask `backup_media_remote` to retry one pending media sample under the already-owned ISS lease. | Current mirror-policy hash, remote identity, fresh complete-copy receipt, local lock and live lease must match. Maximum 180 seconds/one file within existing byte caps, adequate load and maintenance horizon, six-hour cooldown and three attempts per copied generation. No wake, new mirror, shutdown, library write or separate email. A later passed sample retains the original copy/execution time. |
| Fair admission | Cleanup visits older retirement holds first; media-health policy candidates use native age before estimated cost; integrity retains its old/new/library fairness while using bounded slice cost among similarly aged work; updater admits a smaller measured installer only after three completed observations. Restore drill retains least-covered/changed archive selection and per-unit admission. | Existing action, extraction, byte, runtime, installer, retention and confirmation caps remain. Incomplete units and unknown evidence do not become successful work. |
| Derived-data retirement | The existing audit confirms script absence twice and waits 30 days before removing only allowlisted derived timing/cache/previous-report files. Confirmed removed Docker apps may lose obsolete watchdog timing keys after the same hold and fresh complete absence verification. | Installed-but-disabled scripts remain because other owners may delegate to them. No configuration, backup, payload, main state or recovery/pending-operation journal is deleted. Links and uncertain identities are retained; current reports remain. |
| Shared mount incidents | The host watchdog publishes current confirmed mount incidents. A consumer may delegate a single exact local missing-mount notice only after the host incident was already notified. The host owner groups related workflows on its existing lifecycle. | Boot/expiry/owner checks apply. Mixed messages, remote failures, corruption, checksum, I/O, database, temperature and unknown causes notify independently. Related notifications do not prove a workflow recovered, change a journal or grant restart/repair authority. |

The common work view remains at `backup_health_audit/reports/overdue-work.json`; it is derived evidence, not a job queue. `receipts/disposable-retirement.json` records bounded absence tracking and removals. `backup_media_remote/state/opportunistic-drill.json` retains the cooldown and per-generation attempt count. A successful follow-up sample is linked to the exact copied run and policy in the media backup receipt, without pretending another copy occurred. RAM discovery and incident state expire with the boot.

The standalone scripts embed reachable helpers from `tools/operational_work.sh`, `tools/discovery_inventory_cache.php`, `tools/infrastructure_incidents.sh` and `tools/opportunistic_media_drill.sh`. `tools/sync_cross_script_automation.py` keeps these source projections aligned before the existing generators run. Invalid state, incomplete inventories, lease loss or uncertain action results retain existing evidence and defer new actions.


## Evidence precision, diagnostics and safe automation

Scan invocation is not decode progress. The common view records integrity's last
real attempt separately and advances decode progress only from `lastDecodeProgressAt`.
Producer copy verification and restore-sample verification remain independent.

Deferral eligibility is structured: `deferral.schema=1`, a known `code`, `owner`,
and boolean `eligible`. Runtime/read/write budgets and explicit action limits can
establish an eligible opportunity; message wording, maintenance waits, failed
probes and unknown reasons cannot. Distinct native due times are counted once.
Radarr confirmation admission orders the oldest saved `missingSince` first, then
uses the unchanged action cap. Other safety, retirement and API budgets remain.

Arr adapter evidence includes the native container ID/image and application
version. Read-only API routing can reuse a private-run observation for 15 seconds;
build/version changes invalidate it at the next refresh. Every issued mutation
still requires immediate native identity/version proof. Unknown response schemas
remain operation-specific deferrals. Unsupported API contracts are never learned
as write permissions. Credentials remain outside capability records.

Core cleanup publications, monitor state, integrity checkpoints and updater state
receive additional bounded JSON/semantic checks before native atomic publication.
Existing validated previous-state recovery remains authoritative. The updater
retains one `state/previous-state.json` by linking the immutable previous inode;
it never blindly loads that journal to replay an uncertain installer. Invalid
candidates preserve committed data. Disposable discovery caches are regenerated;
unknown action/recovery journals are retained.

`media_cleanup --state-retention` explains saved record age, absent-ID evidence and
sidecar-manifest protection without APIs or media inspection. `backup_health_audit
--explain SCRIPT` explains saved work and `--explain-download ID` explains exact
policy handoffs. These commands cannot grant disposal or establish current media
absence. Full usage is in [the CLI reference](user-scripts-cli.md).

Policy handoffs keep the exact application, download ID, target ID and original
policy start. Stages distinguish requested, accepted and verified; performed and
verified timestamps exist only when the committed source-removal proof passes.
A changed request identity invalidates the preceding handoff. Explicit admitted
companion opportunities count once; repeated monitor polls do not. Native
replacement/import verification remains separate from payload cleanup.

The existing weekly stack report includes automation effectiveness: distinct
exact-download reconciliations, explicitly automatic lifecycle closures (reported
separately to avoid double counting), verified cleanup handoffs, progressing work,
repeated eligible deferrals and the oldest blocked owner/reason. Stale/missing
work evidence is unknown. Administrative archival is never a recovery count.

Appdata, boot backup, update recovery and weekly-report creation publish a bounded
`receipts/space-headroom.json` with required/reserve/available/shortfall bytes.
Native producer checks remain authoritative; reports identify recorded preflight
shortfalls rather than claiming current free space. Existing retention, expired
partials and log/report cleanup perform any permitted reclamation. Two successful
appdata generations and unresolved recovery evidence remain protected; insufficient
capacity cannot silently lower retention. Report staging shortage preserves the
previous reports. No additional scheduler or application schedule change is used.

Repository fixtures simulate malformed and interrupted state, changed container
identity/API version, failed APIs, full destinations, stale/future evidence,
unmatched cleanup receipts and failed notification delivery. They use isolated
files/transports, never production replacement/deletion/update jobs.
