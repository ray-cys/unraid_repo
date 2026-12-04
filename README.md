# Hubble Unraid automation

Personal automation for Hubble and its ISS backup server: verified backups and
restore checks, host and Docker monitoring, coordinated updates, media management
and one compact weekly media report. Scripts coordinate through leases and saved
evidence so maintenance is distinguished from unexpected failures.

## Documentation

| Start here | What it explains |
| --- | --- |
| [Documentation overview](docs/README.md) | A clickable catalogue describing every guide in this repository. |
| [Per-script reference map](docs/script-reference-map.md) | One row per script linking purpose, CLI, settings and detailed guides. |
| [Settings explained](docs/user-script-settings.md) | Important configuration controls, source defaults versus live policy, and safe override rules. |
| [All 19 scripts: purpose and workflow](docs/user-scripts-guide.md) | What each installed script does, its limits and how it works with other scripts. |
| [CLI commands](docs/user-scripts-cli.md) | Commands, safety conditions and side effects for the installed scripts. |
| [Backup and maintenance policies](docs/hubble-automation-backlog.md) | Scheduling, retention, work budgets and automatic production validation. |
| [Restore Hubble from ISS](docs/hubble-restore-guide.md) | A manual recovery guide; it is documentation, not a live restore job. |
| [State and logging layout](docs/state-file-layout.md) | Where operational state, receipts, reports, logs and recovery history belong. |
| [Release/version inventory](user_script/versions.json) | Reviewed release numbers and public-source checksums for the 19 installed scripts. |

## Repository contents

- [User Scripts](user_script/README.md): installed automation plus retained reference scripts.
- [Kometa configuration](kometa_yml/README.md): repository copies of configuration and overlays.
- [External observer](external_scripts/README.md): monitoring Hubble from outside Hubble.
- [Update coordinator guide](SYSTEM_UPDATES.md): coordinated Docker/plugin updates and recovery evidence.
- [Tools](tools/): shared development sources and generators embedded into standalone scripts.
- [Tests](tests/): isolated safety, evidence and presentation checks.

The live Unraid description files remain the user's authoritative wording.
Documentation stays in GitHub; it is not required on Hubble for scripts to run.
The installation inventory is `versions.json`, not every shell file in the repo.
Private live settings are not supplied by the public-source checksum inventory.
