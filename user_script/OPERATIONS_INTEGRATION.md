# Script integration and ownership

The 19 installed User Scripts are standalone. Shared development helpers are
embedded in each release; Hubble does not need a separate sourced repository
library to run them. Existing state, leases and journals remain runtime inputs.

## Maintenance and recovery coordination

Appdata owns its producer lock and the exclusive Arr/appdata gate while stopping
required owners. Consumers finish existing work before yielding and honor the
bounded post-backup recovery grace. Whole-run maintenance evidence protects
watchdog and media reporting from declaring intentional downtime a new failure.
Plex DBRepair and updates coordinate with the relevant producers and containers.

Docker recovery requires explicit permission, native evidence, confirmed failure,
healthy coordination state, cooldown and budget. Intentional stops, content/job
warnings and ambiguous readiness never grant restart permission by themselves.
Updater installation and post-install verification are separate outcomes.

## Persistence and restoration

`backup_vault_remote` exports required operational journals/state under the shared
state-export lease. Pending mutations/recovery holds cannot be discarded merely
to fit optional audit state. Recovery inventory captures configuration/templates
and runtime metadata separately from application payload archives.

RAM-log checkpoints preserve a bounded crash-recovery window and retain two
managed archives. Shutdown hooks improve orderly-shutdown coverage; sudden power
loss can lose changes since the last completed checkpoint. `host_startup_audit`
checks post-array readiness on the first array start after reboot; it is not a
recurring heartbeat or a repair/update job.

## Media and reporting ownership

| Owner | Responsibility |
| --- | --- |
| `media_health_monitor` | Arr/SAB health, import flow and exact-proof automation. |
| `media_cleanup` | Deletion follow-up, lifecycle tags/retirement, guarded SAB residue and quarantine purge. |
| `media_integrity_audit` | Sample/deep decoder evidence and guarded native replacement follow-up. |
| MetaFusion application | Metadata/artwork production and reconciliation. |
| `media_stack_report` | Sole weekly media review using producer evidence and bounded read-only pipeline GETs. |
| `media_torrent_management` | Completed torrent preprocessing/transfer/VueTorrent checks; console-only reporting. |

Removed Docker apps and retired/disabled schedules follow complete native
inventories. Unknown inventories are not proof of removal. No compatibility claim
is made for a future Unraid interface without validating its required capability.

- [Every script’s purpose and companions](../docs/script-reference-map.md)
- [Maintenance and failure contracts](../docs/hubble-script-reliability.md)
- [Dynamic schedules](DYNAMIC_SCHEDULES.md)
- [State layout](../docs/state-file-layout.md)
- [Recovery inventory](../docs/recovery-inventory.md)
- [Host ownership](../docs/host-health-coordination.md)
