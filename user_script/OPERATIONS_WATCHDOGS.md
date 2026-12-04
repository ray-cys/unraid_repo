# Host, Docker and DNS watchdogs

These owners complement each other rather than reporting the same probe as
independent proof of recovery.

| Script | Scope | Action boundary |
| --- | --- | --- |
| `docker_service_watchdog` | Installed Docker availability/readiness and scheduled-job evidence. | Guarded opted-in container recovery; processing warnings alone do not restart a container. |
| `dns_redundancy_watchdog` | Primary Pi-hole and RPi fallback DNS, with UDP/TCP/local identity evidence. | Separately enabled guarded resolver recovery; planned maintenance remains protected. |
| `host_health_watchdog` | Frequent syslog/host/storage/mount/temperature/GPU/coverage observations. | Monitoring and grouped incidents; no automatic filesystem repair or driver reload. |
| `host_health_monitor` | Daily storage identity, SMART/NVMe/wear, capacity and maintenance/test evidence. | Controlled test admission and daily assessment; not a prediction of future disk failure. |
| `host_startup_audit` | First-array-start readiness after reboot. | Read-only bounded probes and a per-boot outcome; no repairs or service starts. |

## Docker policy and native job evidence

`SERVICE_SPECS` and native installed inventory establish exact identity and
permissions. Current global `AUTO_RESTART` is true, but does not authorize every
service or every stopped container. Service permission, native event/readiness
proof, confirmation scans, maintenance, shared-outage/flapping checks, cooldowns
and budgets still apply. Removed apps retire; failed inventory does not mean an
app was removed. Pi-hole is delegated to the DNS owner.

A Docker healthcheck, application API response and recognizable web UI provide
different coverage. Authentication/redirect/transport ambiguity cannot be
promoted to healthy backend readiness. `--readiness` evaluates startup health;
`--update-readiness` evaluates pre-update safe idle conditions. Neither performs
an update or restart. Use only the documented diagnostic commands.

Kometa/ImageMaid/Recyclarr/MetaFusion job outcomes are independent of container
availability. Whole-job terminal evidence and exact native identities determine
what can be claimed; uptime or a per-item completion banner cannot prove success.
Weekly content findings are delegated only while a fresh reporting handoff exists.

## Host and DNS evidence

The daily monitor owns slow storage maintenance; the frequent host watchdog owns
rapid fault and freshness reporting. Critical syslog/storage conditions remain
visible even when ordinary FCP terminal ignores are recognized. GPU presence or
its bound driver is not proof a container can use the device or decode a file.

A DNS timeout can be a network/access issue, not a stopped Pi-hole. Resolver
recovery remains conditional on native container/SSH evidence and maintenance.
The external RPi observer monitors Hubble from outside Hubble; it is not another
self-monitor inside a failing host.

- [Commands](../docs/user-scripts-cli.md)
- [Settings](../docs/user-script-settings.md)
- [Host coordination](../docs/host-health-coordination.md)
- [Docker job maintenance](../docs/docker-watchdog-job-maintenance.md)
- [VPN and monitoring interfaces](../docs/unraid-monitoring-coordination.md)
- [External observer](../external_scripts/README.md)
