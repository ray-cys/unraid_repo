# Hubble and ISS backup operations

The backup system has distinct owners: boot/appdata producers create local
protection; the media mirror and versioned vault copier protect ISS data; the
restore drill tests bounded samples; the health audit inspects their evidence.
See the per-script reference map for each owner's commands and settings.

## Local generations and completion-driven transfer

Appdata retains at least two successful generations. A verified staged
replacement can reclaim surplus vault copies only while preserving the newest
prior vault generation; failed handovers retain staging and recovery evidence.
A successful new appdata generation publishes the ISS handoff only after required
verification and container recovery. Two local generations are not two ISS generations.

`backup_vault_remote` checks the handoff hourly. Idle/delivered requests exit
without waking ISS. A fresh request copies all configured generation labels,
verifies their SHA-256 evidence, promotes the generation, then acknowledges
remote delivery. Photos/GitHub/boot changes alone do not initiate a generation
in completion-driven mode. Failed transfer requests remain eligible for retry.

ISS keeps three completed vault generations by default; owned abandoned partials
have a separate policy. The current resumable partial is retained. No Btrfs
snapshots or hard-linked generations are required. Mutable Git/photos sources
are not a transactional cross-application snapshot.

## Media mirror and transfer safety

`backup_media_remote` mirrors configured source/destination pairs. Source
removals can propagate, so each attempt validates source roots, remote identity,
capacity and the complete bounded deletion plan. Per-destination count/percentage
limits remain when a byte cap is intentionally disabled. A mirror is not
historical media versioning; never blindly reverse it with deletion enabled.

Both remote scripts use bounded retries and adaptive CPU/I/O/job admission.
They start one job and admit at most two after sustained quiet. Temporary ISS
Reconstruct Write requires parity/healthy-array evidence and restores its previous
runtime value; Hubble's mode is unchanged. Feature fixtures establish rsync
compatibility instead of imposing an exact version or an ISS OS upgrade.

Measure recorded inventory/hash/transfer/verify durations before changing speed
controls. A 2.5 GbE link has a theoretical 312.5 MB/s line rate before overhead;
small files, disks, encryption and verification can dominate instead of network.

## Verification, restoration and shutdown

Copy, checksum verification, retention, restore sample and shutdown are separate
outcomes. A failed restore sample does not erase a verified delivered generation.
Remote unreachability confirms an offline observation, not electrical power-off.
Mere parity checking does not automatically veto shutdown; critical writes,
leases and active Mover still have their defined protections.

A due restore drill uses isolated extracted files and native Plex SQLite runtime
where needed. Extraction/database limits and skipped oversized archives remain
explicit; a sample is not a full service start or USB-boot test. Read the manual
recovery guide before restoring into replacement storage.

- [Backup settings](../docs/user-script-settings.md)
- [Commands and side effects](../docs/user-scripts-cli.md)
- [Retention, schedules and production validation](../docs/hubble-automation-backlog.md)
- [Adaptive controls and measurements](../docs/user-script-operational-evidence.md)
- [Recovery inventory](../docs/recovery-inventory.md)
- [Manual recovery from ISS](../docs/hubble-restore-guide.md)
