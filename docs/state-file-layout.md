# User Script storage layout

All 19 installed Hubble scripts use this storage contract. Durable script-owned files are categorized; their JSON schemas remain purpose-specific.

```text
/mnt/vault/cloud/logs/script/<script>/
  FILES.md       Generated navigation
  state/         Current/previous state, pending actions, notification tracking, policy
  receipts/      Completion/action evidence and coverage results
  reports/       Human-readable and rendered JSON reports; existing bounded retention
  logs/          Diagnostic logs and their existing rotations
  cache/         Cached API/history evidence and other regenerable working data
  archive/       Manual snapshots, dismissal records and retained state backups
```

Media cleanup keeps separate `arr/`, `sab/` and `quarantine/` sections beneath the appropriate category. Its operational log remains one combined file in `logs/`. The host monitor keeps its device/filesystem/history/notification organization beneath `state/`; its completion receipt is in `receipts/` and retained state snapshots are in `archive/state/`.

## Deliberate exceptions

- Shared receipts, execution tracking, deployment hashes, notification delivery queues and ISS handoff files remain under `user_scripts_status/`. These are shared contracts, not duplicate per-script databases.
- Boot-scoped cursors, health heartbeats, process coordination and leases stay in `/run` or `/tmp`. They must not survive a reboot as valid current evidence.
- Backup-generation manifests/checksums, the boot-backup retention checkpoint, extracted restore databases and application databases remain with their owning backup/application. The layout migration does not relocate application data.
- Existing audit/report lock files retain their coordinated lock paths. The cleanup module's directory lock is boot-scoped at `/run/media_cleanup-arr.lock`.
- Atomic staging files may briefly appear beside their owner's state/report during a write. They are not additional completed reports.

Torrent management already used a `state/` folder and console-only logging; its rolling movement receipt remains shared. RAM-log monitoring already used boot-scoped state and its existing bounded archive store. No duplicate persistent state is added for these exceptions. Device counter files that use a `.log` extension remain under `state/`: they are baselines, not diagnostic logs.

## Navigation and CLI

Open `/mnt/vault/cloud/logs/script/STATE_FILES.md`, then the owning script's `FILES.md`. Shared records have their own `user_scripts_status/FILES.md`. The machine-readable index is `user_scripts_status/state-layout.json` with `schema`, `owner`, `layoutVersion`, `observedAt`, `scripts` and `shared`.

`backup_health_audit` refreshes navigation during its existing scheduled run. Discovery includes disabled installed scripts and drops removed scripts from the active index after the next complete inventory. Historical source files are retained. Inventory is bounded, does not follow symlinks or parse producer state contents, and lists incomplete coverage explicitly. Presence alone does not establish validity, freshness or completion.

```bash
script=/boot/config/plugins/user.scripts/scripts/backup_health_audit/script
/bin/bash "$script" --files
/bin/bash "$script" --files-json
/bin/bash "$script" --refresh-files
```

The first two commands read the saved index. Refresh only publishes navigation; it does not run backup probes, email, wake ISS, inspect media or change operational state. User-owned navigation documents are preserved. Existing live User Scripts descriptions remain unchanged.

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

The operations-state backup export preserves the new relative folders and excludes logs, caches, reports and archives. Required journals still gate export completion. Restore state together with the matching script/application versions. Earlier backup generations retain their original layout; use their matching script versions or review the migration mapping before resuming automation. Historical notification text can retain paths valid at the original observation time; FILES.md shows current locations.

Configured `/mnt/user/SHARE/...` roots also support Unraid's native exclusive-share
alias. The directory initializer resolves the actual pool, requires the same
`SHARE/...` suffix on a mounted `/mnt/<pool>`, and creates categories at that
verified destination. It refuses unrelated redirects and absent mounts. No
compatibility symlink or second copy of state is created.
