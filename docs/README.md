# Documentation overview

These guides describe the personal Hubble/ISS automation system. Begin with the
operational guide to understand each script, use the CLI reference for commands,
and consult the recovery guide when restoring. The remaining documents explain
specific policies, coordination and limits. All links below open repository
Markdown pages on GitHub.

## Operating and maintaining the scripts

| Document | Description |
| --- | --- |
| [Operational guide for all 19 scripts](user-scripts-guide.md) | Purpose, workflow, dependencies, limitations and reporting responsibilities for each installed script. |
| [CLI reference](user-scripts-cli.md) | Supported commands and their effects, including previews, saved-status reads and guarded recovery operations. |
| [Maintenance policies and work tracking](hubble-automation-backlog.md) | Current schedules, retention, budgets and post-release production-validation rules. |
| [Operational evidence and performance](user-script-operational-evidence.md) | How completion receipts, performance measurements, caches and scoped runs should be interpreted. |
| [Release versioning](script-versioning.md) | Version bumps, source checksums, deployment records and safe release checks. |
| [State, reports and log layout](state-file-layout.md) | The common directory layout and the deliberate runtime/shared-evidence exceptions. |
| [Automatic path discovery](path-discovery.md) | How native settings and Docker mounts establish paths, and why uncertain mappings defer work. |
| [Reliability safeguards](hubble-script-reliability.md) | Detailed safety contracts for queues, actions, verification and failure recovery. |

## Backups and restoration

| Document | Description |
| --- | --- |
| [Restore Hubble from ISS](hubble-restore-guide.md) | Manual recovery sequence, required evidence and limits; no automatic destructive restore. |
| [Recovery inventory](recovery-inventory.md) | Captured Docker/runtime configuration and the distinction between configuration evidence and backed-up payloads. |
| [Backup and SAB recovery](backup-and-sab-recovery.md) | Interpreting backup failures and handling guarded SAB recovery situations. |

## Host and Docker coordination

| Document | Description |
| --- | --- |
| [Host-health coordination](host-health-coordination.md) | Ownership between the daily host monitor and frequent host watchdog. |
| [Host-health warm runs](host-health-warm-runs.md) | Baselines, maintenance evidence and interpretation of repeated observations. |
| [Unraid monitoring coordination](unraid-monitoring-coordination.md) | Shared maintenance protection and coordination between monitoring and application work. |
| [Docker job maintenance](docker-watchdog-job-maintenance.md) | Scheduled application-job evidence and the distinction between content findings and container availability. |
| [System update coordinator](../SYSTEM_UPDATES.md) | Automatic update decisions, maintenance holds, outcome verification and recovery evidence. |
| [External Hubble observer](../external_scripts/README.md) | Monitoring Hubble from the Raspberry Pi rather than relying on Hubble to report its own outage. |

## Media workflows and reporting

| Document | Description |
| --- | --- |
| [Weekly media stack report](media-stack-report.md) | The single weekly report, native producer evidence and compact per-title pipeline reporting. |
| [Media notifications](media-notifications.md) | Consistent findings, actions, next steps, grouping and noise suppression. |
| [Integrity audit](media-integrity-audit.md) | Sampling versus full decoding, GPU/CPU evidence, replacement safeguards and coverage limitations. |
| [Cleanup outcomes](media-cleanup-outcomes.md) | How cleanup results distinguish actions, deferrals, failures and file disposition. |
| [Retirement workflow](media-cleanup-retirement.md) | Monitoring/tag lifecycle, the 30-day hold and native Arr record removal. |
| [Cleanup performance design](media-cleanup-performance-proposal.md) | Design rationale for cached discovery and bounded cleanup; current behavior is defined by the operational guide and script. |
| [Torrent completion transfer](torrent-completion-transfer.md) | Pre-transfer renaming, unwanted-file handling, transfer behavior and resumability. |
| [One-time secure duplicate cleanup](secure-duplicate-cleanup.md) | A separately authorized bulk-cleanup workflow, its protected exclusions and review evidence; not a recurring User Script. |
| [Kometa configuration](../kometa_yml/README.md) | Repository configuration and overlay material associated with Kometa. |

## Current validation priorities

Cleanup runs daily at **22:50 Singapore time**, ahead of SAB's **23:30**
post-processing window and Mover at **00:10**. The hourly backup audit records
whether a new reviewed-release appdata backup retained two generations and whether
a current-release full-budget integrity scan produced real decode progress.
Pending checks are quiet; they are not reported as successful validation.

See [production validation](hubble-automation-backlog.md#production-validation-after-deployment)
for exact evidence requirements and the read-only status command. Documentation
is maintained in GitHub and is not deployed as navigation files on Hubble.
