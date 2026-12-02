# Native path discovery

Sources follow current application settings and Docker bind mounts. Backup
consumers follow verified producer records. Scripts remain standalone; the shared
implementation is maintained in `tools/path_discovery.sh`, and
`tools/sync_path_discovery.py` embeds only each script's required functions.
Discovery does not change Docker images, startup settings, application settings,
media, destinations, schedules or retention policies.

| Script | Source of paths |
|---|---|
| backup_cache_appdata | Enumerated appdata directories; Plex preferences and installed Docker mappings. Publishes its verified generation location for consumers. |
| backup_boot_disk | Configured backup destination remains authoritative. Publishes its completed ZIP location after native archive/checksum validation. |
| backup_health_audit | Verified appdata and boot producer records. Compact manifest/sidecar evidence only; no payload rehash for discovery. |
| backup_restore_drill | Verified local producer records. Explicit `--generation-root` selects the independent ISS generation; no Hubble registry is required on ISS. Explicit root environment overrides remain supported. |
| backup_vault_remote | Producer records resolve appdata and boot source jobs before request/path validation. Other personal source jobs and the ISS destination remain explicit. |
| media_cleanup | Sonarr/Radarr rootfolder APIs plus bind mappings; native SAB settings/categories and bind mappings for backups and completed downloads. Quarantine retention uses the last verified library scopes solely as exclusion guards. |
| media_health_monitor | Native SAB category paths, translated into each Arr container's namespace for import/retry limits. Host mount guard follows the resolved completed directory. API health polling continues when discovery fails; path-dependent automation is held and reported. |
| media_stack_report | MetaFusion's published `/config/reports/findings-latest.json` contract translated through its installed container mount. An explicit file override remains available. |
| media_torrent_management | Native qBittorrent save/incomplete paths and category save destinations establish the completed tree and data mapping. Alternate WebUI follows its native setting, including a read-only symlink resolution when needed. Sorting destinations and category policy stay configured. |
| media_integrity_audit | Bazarr's selected native media mount and SAB's native download folders. Configured library suffixes still limit scans. API-only follow-up loads verified prior mappings without inspecting media/Bazarr; missing records defer follow-up. |
| ram_logs_watchdog | Complete installed Docker inventory, including stopped containers, determines RAM-log application folders. Early boot can use the last complete recorded inventory while Docker is unavailable. No removed container is recreated and no old log directory is deleted. |

## Validation and failure behaviour

The most specific native mount wins. An unsupported named-volume/tmpfs mount
cannot fall back to a broader bind. Ambiguous reverse mappings, unbound paths,
parent traversal and invalid native configuration stop the affected operation.
Container arguments are passed directly, never evaluated as shell text.
Native path translation does not recursively inspect media or hash media bytes.

SAB categories retain their configured names. A relative category folder is
resolved beneath SAB's absolute completed directory. Required base folders must
be explicit absolute native paths; unsupported relative/disabled settings are
reported for review rather than guessed. qBittorrent category/default paths must
establish one safe completed tree; incompatible layouts defer transfer instead
of choosing an arbitrary parent. A frontend without a persistent host mapping
still gets a GitHub check, but no unrelated host checkout is updated.

Arr's complete native library-root catalogue defines the allowed library scopes.
Mapping a series/movie path outside these roots is rejected. Sidecar and import
proof, native identity checks, Mover/maintenance guards, action limits and existing
quarantine ownership/permissions remain in force. Common parent directories do
not authorize cleanup outside the individual native library roots.

Read-only help/version/saved-state commands retain their existing behaviour.
Discovery adds no recurring jobs and does not bypass appdata/update maintenance.
Unknown paths do not become empty successful scans. Missing native metadata is
reported as deferred/unverified, not as media deletion or corruption.

## Records and backups

Each consumer keeps at most one `path-discovery.json` in its existing state
location. Unchanged mappings are not rewritten merely to update timestamps;
execution receipts establish run freshness separately. Plex retains its existing
`source-discovery.json`, including mappings in generation manifests.

The existing shared status directory contains:

- `producer-paths.json`: appdata/boot producer roots, verified artifact locations,
  artifact kind and publication time. Updated atomically under its own lock.
- `ram-log-bindings.json`: the latest complete installed RAM-log binding inventory.

Successful backup producers publish verified roots and completed artifacts.
Retention may remove the prior recorded appdata generation: consumers can use
the exact completed generation in `iss-backup-request.json` within the same
enrolled root, after checking its manifest against both checksum sidecar and
request digest. They do not scan for guessed replacements or alter producer
records. Existing backups retain their original names and remain restorable.
A missing or invalid producer record is an explicit consumer finding; there is
no fallback to a retired hard-coded backup root and no whole-server search.

Log/state roots, quarantine/bin destinations, mirror destinations, personal
backup selections, torrent sorting/exclusions and scan scope remain deliberate
configuration. Required mount monitoring also retains its expected-mount policy;
merely discovering currently mounted storage must not hide a missing mount.
