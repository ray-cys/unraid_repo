# Cleanup outcome notifications

`media_cleanup` emits one outcome for each verified retirement completion or
cancellation. That same record closes prior retirement attention; a second
"hold resolved" notice is not emitted. Application and native movie/series ID
identify the outcome, rather than title matching. Retirement started, cancelled
and completed remain distinct transitions.

A completed sidecar/folder action also resolves its prior folder blocker in the
same record. Partial work remains an action with outstanding blockers; it cannot
close the warning. Preview notices never resolve attention or claim a real move.

The daily grouped delivery limit is unchanged. Full file paths and operation
evidence remain in the existing retained delivery receipts. Structured outcomes
keep their full details in one file-backed record instead of turning long detail
into several email sections. Failed delivery leaves the event pending.

## File disposition

- **Retirement:** the verified native removal uses `deleteFiles=false`. The Arr
  entry is removed and an import-list exclusion is added; this operation moves
  or deletes no files and does not invoke native recycling.
- **Sidecars:** approved files move through private `.sidecar_handoff` staging
  directly into `/mnt/user/media/bin/<title>/<original-subfolders>/<filename>`. Native
  configuration and Docker mapping must prove that this is the relevant Arr
  recycle bin with positive retention. SHA-256 and a fresh last-write timestamp
  are verified before handoff; source directories are removed only with `rmdir`.
  Notifications identify the native handoff and pending native expiry (currently
  two days). Existing names are preserved; collisions use `_2`, `_3`, etc. without
  overwriting or retiming existing bin files. A collision after intent creation
  updates the durable destination before publishing the staged file.
  The script does not purge or restore sidecars; receipts/journals stay
  outside the bin. A missing recycled file alone does not identify its deleter.
- **Downloads:** reported quarantine is managed by `media_cleanup`. SABnzbd has
  no native recycle bin. Backup-file deletion and quarantine purges retain their
  explicit action counts; a quarantine location does not imply every reported
  item was moved there.
- **Native replacement:** media-health rejection leaves library media unchanged.
  Integrity recovery uses Arr's own replacement/import workflow. The audit does
  not move library files and reports native-bin movement as unverified; a
  configured recycling directory or retention period is not move evidence.

Sonarr and Radarr own sidecar expiry; SAB quarantine remains independent and
script-managed with a seven-day recovery window after a verified move. Current
CLI commands are in [the CLI reference](user-scripts-cli.md#11-media_cleanup).
Already delivered messages remain historical evidence.


## Disk access and sidecar verification

Ordinary settled-title discovery is API/state-first and can skip media-directory
metadata reads entirely. Logs/receipts distinguish `sidecar-api-skipped` from
`sidecar-refresh-deferred`; deferred optional discovery is not a verified physical
inventory or an error by itself. Recognition of external sidecar-only changes can
wait while disks sleep. Saved capture timestamps advance only after a real stable
capture, never after API hint reuse.

Physical verification is scoped to each actual cleanup candidate, not a library
wide filesystem scan. It checks that no video remains (including untracked media),
then verifies recognized sidecars before native-bin handoff. Arr API absence alone
cannot authorize disposal. Removing these checks cannot make a physical move
require no disk access. Source or destination array disks may wake for actual
cleanup; SSD/NVMe-only paths do not require a spinning disk. Keeping candidate
cleanup before Mover or batching it while disks are already awake avoids additional
wake cycles without removing proof. Scheduling and destructive-action policies
remain unchanged.

## Current-file reconciliation for leftover SAB downloads

A missing historical import path is not proof that the episode/movie is missing.
For both Sonarr and Radarr, cleanup can follow a durable exact-download receipt
to the same native episode/movie and its current file. A changed file ID requires
matching saved TVDB/TMDB identity, original season/episode identity where applicable,
a nonempty readable file in the approved library mapping, and a file `dateAdded`
at or after the original import. Every remaining source video must match an exact
recorded dropped path. A collision-renamed leftover can instead be accounted for
by a fresh native read-only import preview: every video must map to saved exact
native/external IDs, match its real path/size, and receive only the explicit
`notCustomFormatUpgrade` rejection. Importable/upgrade-eligible files, unknown
rejections, extra unmapped videos, symlinks or another active job sharing the
folder remain protected. This preview is rechecked before quarantine; no import,
queue removal, blocklisting or search is submitted by this fallback. The SAB job identity must still match the saved receipt.

The original receipt is never rewritten to claim the new file was downloaded by
the old job. The quarantine manifest records both original proof and current target
proof, the reconciliation reason and verified current paths. Current target IDs,
file IDs, external IDs, paths and source/queue protections are checked again before
moving a download. No title-only match, forced import, library deletion, unmonitoring
or exclusion is performed by this recovery. A successful move resolves the saved
cleanup blocker; normal source-removal receipts allow media-health reporting to
reconcile on subsequent scans. Ambiguous/missing current media remains protected.

This uses existing daily execution, action limits, maintenance guards and separate
seven-day SAB quarantine. It does not use the native Arr recycle bin for SAB payloads.

## Notification vocabulary

Successful API compatibility negotiation is log-only. Previously queued successful
check notices are retired without generating an email; unsupported operations and
attention events remain visible. **Actions completed** contains recorded outcomes,
not routine compatibility checks. SAB summaries distinguish downloaded copies moved
to quarantine, expired downloaded copies permanently deleted from quarantine, expired
backup files deleted, and downloaded copies preserved for guarded retry. Library
videos are unchanged by SAB cleanup. Source details and original proof remain in
local receipts and the existing attached report; normal grouped delivery limits
remain unchanged.

## Missing-media search release safeguards

Media Health Monitor requires Radarr movies to have a valid digital or physical
release timestamp that has passed, in addition to native availability, monitoring,
24-hour newly-added grace, history, queue, deletion-intent and recovery checks.
Announced status, cinema dates, generic release dates and missing dates do not
authorize a routine missing-movie search. Selection and final submission both
recheck eligibility. Radarr application settings remain unchanged.

Completed movie-search follow-ups are reassessed read-only in bounded batches
(four per scan, six-hour recheck). Future or unknown release dates are recorded
as awaiting release and omitted from routine progress emails. These release waits
continue to be reassessed beyond the normal 30-day search follow-up. Once released,
the hold clears; subsequent searches retain the existing catalogue rotation,
approved action windows, seven-day retry spacing and exact-target safeguards.
The release gate applies to missing-media searches only; native downloads, imports
and import retries are not blocked by it. Only obsolete
undelivered acquisition-progress notices for those exact actions are retired;
original command history and actual failure/import outcomes remain retained.
Tracked downloads and verified imports take precedence over release waits.
Sonarr requires a known episode air date at least 24 hours old at both selection
and final submission; future and unknown air dates remain protected.
