# Hubble backup and maintenance work tracking

The hourly `backup_health_audit` publishes the latest `overdue-work.json` and
`overdue-work.txt` in its existing log/state directory. These are overwritten,
not appended. `bash /boot/config/plugins/user.scripts/scripts/backup_health_audit/script --overdue`
prints the saved JSON without probes, notifications or actions.

The view discovers current installed scripts and their native User Scripts
schedule. Removed scripts drop out; disabled jobs are identified. Restore drills
remain delegated to successful backup sessions. Each row separates last invocation,
producer outcome and useful progress, with the retained blocker, deferral count
where supplied, and next eligible schedule. Unknown evidence is not a successful
completion. Specialized backup/health findings still decide overdue protection;
the common view never grants an action or replaces individual safety guards.

## Integrity scan opportunities

The Monday/Wednesday/Friday 08:30 Singapore-time baseline scan may wait up to one hour for recognized temporary
blockers: Plex transcoding, backup locks, Mover, active parity I/O or Bazarr
maintenance. It checks every 30 seconds, inside the existing two-hour invocation
budget. The remaining time is available for scanning. Missing mounts, invalid
state or unverified runtime conditions stop rather than waiting blindly. Update
handoffs still take priority. Receipts retain blocker, consecutive deferrals,
wait/retry counts and genuine scan/decode evidence separately. Guarded automatic replacement is enabled on Hubble; a scan or warning alone
does not authorize replacement. No additional cron entry is installed.

## Appdata archive and retention policy

Appdata uses installed `gzip`, level 1 by default (`GZIP_LEVEL`, range 1–9), with
one actual worker. Unsupported pigz thread configuration was removed. The streamed
`.tar.gz` format and existing archive checks remain unchanged. Level 1 favors
shorter compression/downtime; the actual gain and archive growth must be measured
on the next real backup. Existing capacity/staging checks remain responsible for
larger output. `zstd` is available on Hubble but is not enabled: changing format
requires coordinated producer, restore and verification changes.

`MAX_BACKUPS=2` retains two verified successful generations by default; values
below two are rejected. Surplus copies are pruned after promotion. If a verified
staged replacement needs space, preserve the newest previous vault generation
while retiring only older copies; an interrupted transfer retains staging too.
Deploying this policy does not delete a backup or start a new run.

## Native Plex verification

Plex database checks use a checksum-verified private copy of the already-installed
Plex SQLite launcher, server dispatch executable and its runtime libraries. These
run in SQLite mode on isolated restored copies only. No Plex service is started,
no production database is opened and no Docker image/startup/configuration changes
are made. The loader and all files are verified before execution; an unavailable
or incompatible runtime leaves an explicit unverified result.

During a due ISS drill the vault producer transfers this private runtime under its
existing remote lease; ISS needs no installed package or reverse SSH connection.
Only the current and one prior managed runtime are retained. Receipts record when
the native verifier was used. Earlier tokenizer-limited attempts become eligible
for another drill on a subsequent real vault backup. A successful quick_check is
not an application startup or complete-server restore test.

## Cleanup and mirror limits

Cleanup independently allows up to 30 Sonarr and 25 Radarr retirement DELETEs per
invocation, within the existing 50-mutation per-application ceiling and runtime
limit. These count whole Arr records, not episodes. Exact identity, monitoring,
7-day hold, tag preservation and native read-back checks remain required. Metrics
separate complete catalogue discovery from completed actions; a budget deferral
retains remaining work without reporting an API error.

The media mirror inspects a complete dry-run deletion plan before real transfer,
including every retry and total-size preflight mode. Policies match exact ISS
backup destinations, independently of their common `/mnt/user` filesystem:

| ISS destination | Deleted entries | Deleted-entry percentage | Byte cap |
| --- | --- | --- | --- |
| `/mnt/user/media` | 2,000 | 20% | Disabled |
| `/mnt/user/secure` | 2,000 | 20% | Disabled |
| Other/unconfigured destinations | 500 | 5% | 100 GiB |

The percentage uses source-plus-deleted entry counts, including directories; it is
not a percentage of physical disk capacity. Large shows or files over 100 GiB can
be removed automatically in media/secure while share-wide deletion remains guarded.
No remote per-file byte sizing is performed when that destination's byte cap is
disabled. Configure `MIRROR_DELETION_POLICIES` as `destination|entries|percent|bytes`;
only bytes accepts zero to disable that cap. Duplicate/invalid matching policies,
exceeded limits or incomplete planning withhold the affected job. Retired job
policies are not acted on; new destinations inherit conservative fallback limits. The existing rsync
10,000-deletion ceiling remains secondary protection during real transfers only;
dry-run planning has no rsync deletion ceiling so the complete plan reaches the
count/percentage guard. `MIRROR_PROTECTED_PATHS` hides and receiver-protects
`/mnt/user/secure/photos/`; that older ISS photo copy is outside this media mirror,
while current photos are backed up by `backup_vault_remote`. This is not a filesystem
transaction: changes after planning remain possible. No automatic bypass exists;
review intentional bulk removals before changing the configured thresholds.

## Reporting

The Docker watchdog emits unchanged successful readiness/job evidence only on
change or a six-hour heartbeat; checks still run every five minutes. Failures and
recovery retain their existing observation, notification and restart safeguards.
Media health groups repeated historical reasons once per weekly title/classification
while keeping individual download/ack IDs. Guarded cleanup warnings include the
current exact-ID cleanup blocker. Historical unknown outcomes retain the existing
20-day guarded archival policy; they are not relabelled successful imports.

## Runtime code pruning

All 19 installed scripts were checked for obsolete paths and unreferenced shell
helpers. The Arr contract and Plex verifier generators now embed only helpers
reachable from their actual consumers. The complete canonical modules remain
available for tests and future callers; production scripts stay standalone.

The watchdog uses only `RECOVER_UNEXPECTED_EXITS` for stopped-container recovery,
with the same native crash proof. Obsolete DBRepair shell archival/log cleanup is
removed; only the validated native executable is used. Backup audit freshness
requires the structured media-mirror receipt, and repair reconciliation requires
explicit execute-mode evidence rather than old console logs. Missing proof stays
unverified. State normalization and adapters needed for retained backups remain.
No stored journal, backup, application setting or description is deleted by this
code cleanup.

## Cleanup before Mover

The native User Scripts slot is **22:50 daily** (`50 22 * * *`), before Hubble's
current 00:10 Mover schedule and ahead of SAB’s 23:30 post-processing window.
Updates may still be admitted until 23:00; existing shared leases coordinate
that short overlap. The measured 19m32s cleanup run now has about 40 minutes
before SAB resumes, rather than about 30 seconds.
There is one scheduled invocation and one grouped daily delivery.

An execute-mode full cleanup runs Arr first. When fresh, complete native results
show missing media awaiting its second observation or newly discovered sidecars
awaiting an unchanged-file observation, it waits five minutes and performs another
fresh native Arr pass. At most three passes are admitted: one detects missing media,
a second can confirm it and discover remaining sidecars, and a third can confirm
those sidecars. Sidecars already recorded before deletion normally need fewer
passes. If no confirmation is pending, there is no extra wait/pass.

The passes share the same 45-minute deadline, API/read/write budgets and native
journals; no new cron, reduced confirmation count or automatic guard bypass is
introduced. A follow-up needs at least ten minutes of remaining runtime after its
wait. Failed/deferred native results do not authorize blind retries. Each pass has
fresh read caches and outcome receipts, so early failure cannot reuse prior proof.
Only observations made during the current pass admit another confirmation pass;
absent catalogue IDs and stale pending state do not trigger repeated inventory.

Actions across all passes are totaled once in a single Arr outcome, retaining each
pass's evidence. Missing final metrics remain incomplete; successful earlier actions
stay recorded. Remaining confirmation records are reported as deferred. SAB cleanup
and SAB quarantine retention execute once afterward; email delivery occurs at the end.
Scoped Arr CLI commands and previews remain single-pass.

This improves same-evening confirmation for eligible files; it cannot promise all
files are processed before Mover. Age/stability thresholds, native API availability,
Mover activity, files returning/changing, runtime/action budgets and other safety
holds still protect affected items. Bin/quarantine folders inside the media share
are not exempted from subsequent Mover processing by this scheduling change.

## Production validation after deployment

The existing hourly backup audit checks two bounded pieces of evidence in
`receipts/production-validation.json`. Read it with
`bash /boot/config/plugins/user.scripts/scripts/backup_health_audit/script --production-validation`.
No additional cron, backup, media scan or container action is triggered.

- Appdata: after a new backup from the reviewed release, require at least two
  completed generation directories with valid manifest checksums. Partial or
  damaged manifests do not count. This does not rehash archive payloads.
- Integrity: require a receipt from the reviewed release, normal scan mode, a
  configured budget of at least two hours, complete inventory and actual sampled
  or deep decode progress for a nonempty library. A short validation run, metadata
  probes or an older release cannot satisfy it. The run need not consume the
  whole two hours if eligible work ends earlier. Individual media findings remain
  with the integrity script; passing this check does not certify every media file.

Before eligible production evidence exists, status is `WAITING_PRODUCTION_RUN`;
this is not an error or successful validation. Real retention or scan-progress
failures become grouped backup-audit findings. Routine successful validation and
healthy audits stay silent. Release changes reset validation prospectively.

The [release validation guide](script-release-validation.md) describes the current gate and dynamic execution-proof enrollment for all active reviewed roles. Integrity validates bounded real baseline progress; admission/preflight deductions do not require an exact 7,200-second worker budget.
