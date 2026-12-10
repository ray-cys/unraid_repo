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
