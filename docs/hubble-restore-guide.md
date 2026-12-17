# Restore Hubble from ISS

Manual recovery guide, reviewed against the repository on 2026-12-01. This is
documentation only: no restore job, live deployment or schedule is installed.
Choose the sections needed for the actual failure; commands are examples to review
at recovery time, not a script to execute from top to bottom.

## What is protected

| Backup | Location | Restore scope and limits |
| --- | --- | --- |
| Versioned vault backup on ISS | `/mnt/user/backup/vault_versions/hubble-*` | Completed generations contain logical `appdata`, `flash`, `user_scripts`, `arr_backup`, `photos` and `operations_state` sections. Current policy retains three generations. Inspect the selected generation rather than assuming all older generations have the same contents. |
| Media mirror on ISS | `/mnt/user/media/` | Separate from vault generations; current source policy excludes `/net/`. It is a mirror, not a version history or protection against every propagated deletion. |
| Secure mirror on ISS | `/mnt/user/secure/` | Separate mirror; current source policy excludes `/torrent/`. Restore only explicitly selected paths. |
| Local appdata backup on Hubble | `/mnt/vault/backup/cache_backup/backup_*` | May be usable if the vault pool survived. One successful generation is retained; archives and manifest describe actual coverage. |
| Local boot backup on Hubble | `/mnt/vault/backup/boot_disk_backup/` | Boot ZIP and checksum sidecar; also copied into a completed ISS generation's `flash` section. |

The appdata producer discovers application directories and external Plex database
backup sources. Both Plex instances' `Media` directories are now included, but
older backups may exclude them. Other exclusions still apply. Use
`appdata/backup_manifest.tsv` and its `source_discovery` header to identify the
actual archives and external source mappings. Archive names do not always equal
their original directory basenames.

`operations_state/recovery/` contains private configuration evidence:
`RESTORE.md`, `inventory.json`, `containers.json`, `images.json`, `networks.json`,
`volumes.json`, `files.json`, `coverage.json`, `policies.json`, boot control files
and `SHA256SUMS`. Inspect and mount definitions are not backups of Docker image
layers or named-volume payloads. GitHub contains public script sources, not a
replacement for this private bundle, application credentials or runtime state.

## 1. Contain the failure and establish access

1. Preserve failed disks and the original backups. Decide whether this is one
   application, missing media, a boot-device failure or a replacement server.
2. Before starting a recovered array, review disk serials, assignments, mounts and
   network settings. Do not blindly reuse `super.dat` on different disks or format
   a disk just because the replacement system reports it unmountable. Review the
   applicable Unraid installation/licensing procedure at recovery time.
3. Keep Docker autostart and User Scripts schedules disabled during recovery.
   Pause automatic updates, backup consumers, cleanup/retirement, download/import,
   integrity recovery and metadata jobs. Existing jobs must finish or be stopped
   deliberately before replacing their files; disabling a schedule alone does not
   stop an active job. Do not delete live locks to force a restore.
4. Power on ISS manually and confirm its array is mounted. Prevent scheduled backup
   jobs from starting transfers or shutting ISS down during the restore.

Normal recovery pulls from Hubble/replacement host to ISS as `root@192.168.50.3`.
Reverse ISS-to-Hubble login is not required. The 2026-12-01 SSH test passed in the
normal direction; reverse login stopped at host-key verification. On a replacement
host, recover the private SSH identity securely or authorize a new key on ISS.
Verify ISS's host-key fingerprint against a trusted record/console before accepting
it. Do not bypass host verification. Never place private keys or the recovery
bundle in GitHub.

## 2. Select and verify a generation

Run these read-only examples from the recovery host after SSH access is ready:

```bash
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes root@192.168.50.3 \
  'mountpoint -q /mnt/user && find /mnt/user/backup/vault_versions -mindepth 2 -maxdepth 2 -type f -name completed.txt -print'
```

Select a dated generation from before the fault. A partial staging directory,
including `.hubble-resume.partial`, is unfinished and is not restore-ready. A `completed.txt`
marker records promotion after verification; it is not a fresh read-back of every
byte. Read that marker and `manifests/restore-sources.tsv`. The latter uses logical
`@producer:...` references for appdata/flash; resolve those using the producer
manifest and recovery evidence, not as literal filesystem paths.

On ISS, set `generation` to the exact selected directory, then verify only the
sections required for recovery. For example:

```bash
generation='/mnt/user/backup/vault_versions/hubble-REPLACE_WITH_TIMESTAMP'
test -d "$generation" && test ! -L "$generation" && test -f "$generation/completed.txt" || exit 1
cat "$generation/completed.txt"
cat "$generation/manifests/restore-sources.tsv"
(cd "$generation/appdata" && sha256sum -c "$generation/manifests/appdata.sha256")
(cd "$generation/appdata" && sha256sum -c backup_manifest.tsv.sha256)
```

Repeat the section-level check with, for example, `flash` or `operations_state`
in both paths. Hashing large archives can take considerable time. Any failed or
missing checksum blocks use of that section until investigated or another verified
generation is chosen. Inspect manifest paths before checking a recovered/untrusted
copy. Checksums detect changes relative to the stored manifest; they do not prove
application consistency or authenticity against deliberate modification.

If the private recovery bundle is present, also check its internal `SHA256SUMS`
from inside `operations_state/recovery`. Check restore-drill receipts under
`/mnt/user/backup/vault_versions/restore_drill/`: selected-archive passes do not
certify every application. Plex SQLite extension/tokenizer limitations can produce
an unverified database check without establishing corruption. Final validation
requires the compatible Plex application itself.

## 3. Restore one application's appdata

1. Identify the exact owning container(s), original host mount and required image
   version from the private inventory. Stop the application and dependent writers.
   For Plex, include consumers such as Kometa, MetaFusion and ImageMaid as relevant.
   Only containers that were running before recovery should be started afterward.
2. Pull the selected `.tar.gz` into a private staging directory with enough space.
   Read its entry in `backup_manifest.tsv`: columns are raw bytes, archive bytes,
   SHA-256 and archive name. Compare the copied archive's `sha256sum` with that row.
3. List archive members before extraction. Application archives include their
   source directory as the top-level member. External Plex database archives may
   have a different source basename; consult `source_discovery` and recorded mounts.
4. Extract into a fresh staging directory, never directly over live appdata.

Example on the recovery host, after substituting the exact generation/archive:

```bash
umask 077
restore_stage=$(mktemp -d /mnt/cache/restore-review.XXXXXX) || exit 1
rsync -a --protect-args -e 'ssh -o BatchMode=yes -o StrictHostKeyChecking=yes' \
  'root@192.168.50.3:/mnt/user/backup/vault_versions/hubble-REPLACE_WITH_TIMESTAMP/appdata/REPLACE_APP.tar.gz' \
  "$restore_stage/"
# Compare this digest with the verified manifest before proceeding.
sha256sum "$restore_stage/REPLACE_APP.tar.gz"
tar -tzf "$restore_stage/REPLACE_APP.tar.gz"
# Continue only after the checksum and member list have been reviewed.
mkdir "$restore_stage/extracted"
tar -xzpf "$restore_stage/REPLACE_APP.tar.gz" -C "$restore_stage/extracted" \
  --numeric-owner --keep-old-files --delay-directory-restore
```

Use an actual mounted pool with sufficient capacity if `/mnt/cache` is unavailable.
Completed local boot/appdata backup directories use `nobody:users` with mode
`750`; archives, manifests and checksum files use `640`. This applies only to
finished backup artifacts. Private state/recovery records remain restricted.
Changing the archive file's external owner/mode does not rewrite its contents.
For appdata, root extraction using the command above restores the numeric owners
and permission bits recorded when that archive was created. It does not copy
permissions from today's live appdata. The extraction/database drill intentionally
uses restricted temporary permissions and is not the production restore procedure.

Do not continue following a failed copy, checksum, listing or extraction. Run
extraction as root when restoring original numeric ownership; do not apply a blanket
`nobody` ownership change or recursive permissive modes to application databases.

With all relevant writers stopped, preserve the existing appdata directory outside
the active mount path and place the reviewed extracted directory at the exact host
mount. Same-filesystem renames avoid an extra full copy; a move across filesystems
is a copy and needs additional capacity. Do not merge old and restored database
trees. Start the owning application alone with a compatible image, check its logs,
database access, settings and real mount paths, then bring up dependencies.
Restore external Plex database-backup archives to their separately recorded host
mounts when needed; they are not substitutes for the complete Plex appdata archive.

## 4. Restore missing media or other vault files

For media, select the exact missing movie/series directory. Preview the pull before
performing it; the commands below intentionally contain no deletion option:

```bash
rsync -a --protect-args --ignore-existing --dry-run --itemize-changes \
  -e 'ssh -o BatchMode=yes -o StrictHostKeyChecking=yes' \
  'root@192.168.50.3:/mnt/user/media/movies/EXACT_MOVIE_DIRECTORY/' \
  '/mnt/user/media/movies/EXACT_MOVIE_DIRECTORY/'
```

After reviewing the paths and destination mount, repeat without `--dry-run`.
`--ignore-existing` is suitable for missing-file recovery and deliberately skips
existing damaged files; those need separate staging, verification and an explicit
replacement decision. Do not reverse the scheduled backup script or use
`--delete`. An incomplete download excluded from the mirror is not recoverable
from it. Secure content remains private; no whole-library scan is required.

Restore photos from `photos/` and verify the section manifest. Older generations may
include `github/`. Keep development checkouts and Git credentials off Hubble,
including when restoring an older flash backup. Recover projects on the Mac.
For a restored media file, confirm Arr's exact file association and Plex playback;
an rsync success alone is not a decode or import check.

## 5. Recover boot configuration, Docker and User Scripts

* Verify the selected boot ZIP against its checksum/section manifest, inspect its
  contents and extract it to staging. Follow the current Unraid boot recovery
  procedure. Review disk assignments, IP settings and licensing for the replacement
  hardware before applying settings or starting the array.
* Use Docker templates and the private runtime inventory to reconstruct networks,
  mounts and applications. Confirm pool names, custom IPs and device mappings first.
  Recorded image IDs/digests identify the old software but do not guarantee it is
  still downloadable. Do not automatically replay captured inspect/environment
  content or assume an older application can open a database upgraded by a newer one.
* `user_scripts/` contains the saved User Scripts configuration. The boot backup
  and recovery bundle supplement this with other control files; inspect coverage
  for the enhanced plugin's category/settings files. Restore private script settings
  from the private backup rather than overwriting them with public GitHub defaults.
  Review descriptions, schedules and script versions with schedules still disabled.
* Match operational state to the restored applications. Keep action journals for
  exact-ID reconciliation, but do not blindly resume old queued mutations,
  notification outboxes, heartbeats, PIDs, `/run` locks or maintenance leases.
  Review update/recovery journals and deployment hashes before permitting automation
  to act; changed databases may make recorded file/object IDs stale.

## 6. Validate and resume deliberately

Confirm required mounts and DNS, then application readiness, Plex libraries,
Sonarr/Radarr paths and download-client connectivity. Verify the selected restored
files and databases using their native applications. A restore drill checks bounded
payloads in temporary storage; it does not restore production or prove a full boot.

Resume monitoring first and check that its findings describe the restored state.
Then restore the four-hour import/metadata workflow and other schedules deliberately.
Enable cleanup/retirement, automatic replacement, updates and backup transfers only
after their state and destinations have been reviewed. Keep ISS's recovery copy
protected from an unintended first mirror/deletion pass until recovery is accepted.
Create and verify a new backup baseline before removing temporary recovery copies.
Return ISS to its normal power policy after recovery work finishes.

Related references: [private recovery inventory](recovery-inventory.md),
[backup behavior and discovery](backup-and-sab-recovery.md),
[script CLI reference](user-scripts-cli.md). No credentials or private inventory
contents belong in this guide.
