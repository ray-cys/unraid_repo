# User Script state and evidence layout

Hubble has 19 installed User Scripts. Their active file formats intentionally differ: a media replacement journal, compressed integrity catalogue and per-device health state are not interchangeable. Existing filenames remain stable so interrupted operations, restores and other scripts can still find their evidence.

## Consistent navigation

Open `/mnt/vault/cloud/logs/script/STATE_FILES.md` for the installed-script directory list. Every existing installed-script folder receives one `FILES.md` with its observed JSON filenames, purpose categories and shared/runtime references. No missing script folder is created merely for navigation.

The single machine-readable index is `/mnt/vault/cloud/logs/script/user_scripts_status/state-layout.json`. Its standard structure is `schema`, `owner`, `observedAt`, `scope` and `scripts`. The `shared` section also inventories shared receipts, deployment records and execution tracking, excluding the generated index itself. Shared navigation is available at `user_scripts_status/FILES.md`. Each script has `name`, logical `role`, `root`, `files`, `shared`, `external`, `complete` and `warnings`. File records contain paths, purpose, byte size, modification time and storage scope; no producer JSON contents, API credentials or media titles are copied into it.

`backup_health_audit` refreshes this derived inventory during its existing scheduled run. Installed-script discovery, including disabled scripts, remains dynamic. Removed scripts leave the active index on the next complete inventory; historical source files are retained. Inventories are bounded, skip symlinks and show incomplete coverage when a directory cannot be enumerated. Concurrent scripts may change file metadata immediately after observation. This catalogue does not prove file validity, freshness or successful execution.

```bash
script=/boot/config/plugins/user.scripts/scripts/backup_health_audit/script
/bin/bash "$script" --files
/bin/bash "$script" --files-json
/bin/bash "$script" --refresh-files
```

The first two read the saved index. The refresh command only publishes navigation; it does not run backup probes, email, wake ISS, inspect media, parse producer state contents or change operational state. Existing user-owned `FILES.md` or `STATE_FILES.md` files are preserved and cause publication to stop for review.

## File purpose categories

| Category | Meaning |
| --- | --- |
| workflow-state | Current progress, action budgets, pending operations and recovery journals; preserve |
| notification-state | Sent-message tracking, pending delivery and reminder suppression; preserve |
| discovery-contract | Discovered paths and API capabilities used by producers/readers; preserve |
| cached-evidence | Cached API/history evidence; retention belongs to the producing script |
| result-evidence | Completion, coverage, inventory and reporting results; retain according to producer policy |
| configuration | Persistent operating policy, such as update approvals |
| recovery-history | Previous versions, manual snapshots, dismissal records and recovery copies |
| specialized-state | Other purpose-specific JSON; consult its producer before changing it |

Classification is navigation guidance, never permission to delete or replay an action. Compressed JSON is listed without decompression. JSONL action history is included. Text logs, private configuration and TSV device history retain their existing formats and are outside the JSON inventory.

## Script contracts retained

| Script | Essential storage |
| --- | --- |
| backup_boot_disk | Log folder; backup-volume `.backup_boot_disk_state.json` and per-generation checksums; discovered backup roots registry |
| backup_cache_appdata | Source discovery; backup-generation manifests and container-recovery journals in the backup location; shared producer/ISS handoff |
| backup_media_remote | Logs and shared current/last-success receipts; backup session recovery evidence |
| backup_vault_remote | Notification tracking, restore-drill results and shared ISS request/delivery receipts; remote generation evidence |
| backup_restore_drill | Logs, shared completion receipt and drill-root coverage/results |
| backup_health_audit | `state.json`, execution inventory, RAM payload verification and overdue-work view |
| docker_service_watchdog | `state.json`, including dynamic container inventory and recovery evidence |
| dns_redundancy_watchdog | `state.json` and measured `latency.json` |
| host_health_monitor | Existing `state/` tree for devices, filesystems, notifications and history; `monitor_receipt.json` |
| host_health_watchdog | Persistent incidents and host-health result; `/run/host-health-receipt.json` for the current boot |
| host_startup_audit | Startup evidence and boot-scoped runtime tracking; no invented persistent state expected |
| media_cleanup | Separate `arr/`, `sab/`, `quarantine/` journals, notification outbox and full-scope completion receipts |
| media_health_monitor | `state.json`, policy/pack/automation journals, exact import receipts, caches and presentation evidence |
| media_integrity_audit | Compressed current/previous state, replacement recovery journal, notification state and progress/report evidence |
| media_plex_dbrepair | Notification tracking, interrupted-operation journals and shared completion receipt |
| media_stack_report | Weekly reporting state, pending delivery and bounded reports |
| media_torrent_management | Existing `state/` transfer checkpoint/discovery; shared rolling movement receipt |
| ram_logs_watchdog | `/run/ram_logs_watchdog/` state/checkpoint; persistent shared receipt and bounded archive payloads |
| system_update_coordinator | `state.json` installer/reconciliation journal and `policy.json`; recovery bundles remain in backup storage |

## Why files were not blindly renamed

`state.json`, `latest.json` and `receipt.json` are not synonyms. In particular, execution completion, last successful backup, pending destructive work and notification delivery must remain separate. Shared receipts under `user_scripts_status/` deliberately remain cross-script interfaces. Boot-scoped `/run` files deliberately expire on reboot. Payload manifests/checksums remain with backup generations so those generations can be restored independently.

One-off manual snapshots can be placed under the owning script's `archive/` after references and active locks are checked. Essential current/previous state, pending actions, import receipts and native backup manifests are not relocated or deleted by the catalogue. No duplicate operational JSON files or compatibility symlinks are created.
