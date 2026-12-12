# User Script release versions

The [complete CLI reference](user-scripts-cli.md) lists commands for all 19 scripts.

Each of the 19 live scripts declares its release version immediately below the
interpreter line. `--version` returns before logging, locking, state access,
Docker calls or network activity. Run the installed User Script through Bash:

```bash
/bin/bash /boot/config/plugins/user.scripts/scripts/media_stack_report/script --version
```

The current release inventory is [versions.json](../user_script/versions.json).
It pairs each script's release number with its SHA-256 code hash. The live
`user_scripts_status/deployments.json` records the deployed release, code hash
and Git commit; execution receipts reflect the release when their producer next
runs. Existing historical receipts are retained as historical evidence.

For every code change, bump the script's release number: patch for fixes or
presentation changes, minor for new behavior and major for incompatible changes.
Keep release declarations outside embedded shared-code blocks so generators do
not overwrite them. `media_cleanup` has one public wrapper release; embedded
component releases describe those components separately.

Before deployment, regenerate and check the inventory:

```bash
python3 tools/script_versions.py --write
python3 tools/script_versions.py
```

The check compares all release hashes, parses Bash syntax and runs each version
query with an empty command search path. Existing User Scripts descriptions,
schedules, application configuration and operational state are independent of
release metadata and must be preserved.

## Headers and documentation ownership

Keep a short purpose/workflow/safety/coordination summary and documentation link
in each standalone script. That context is available in Unraid’s editor and in
a recovery copy even when GitHub is unavailable. The full CLI/settings guides
belong in GitHub, not repeated in every header. `tools/user_script_purposes.json`
and its generator maintain the shared operational summaries. The live Unraid UI
`description` is separately user-owned and must not be regenerated during routine
code/documentation work. Documentation-only edits do not change the deployed
script release unless its code or header is also edited.

## Reviewed media deployment

For `media_health_monitor`, `media_cleanup` and `media_stack_report`, stage
`tools/deploy_reviewed_script.sh` beside `tools/prepare_live_script.php` on Hubble
and supply the script name, public source path and full reviewed Git commit.
The deployer checks the existing registry checksum, preserves each allowlisted
private assignment by occurrence, and keeps the live description byte for byte.
New/removed private assignments stop deployment for review. Private values never
appear in deployment output or GitHub. The public-source and private-live code
hashes are recorded separately.

Media-health deployment requires fresh authenticated Sonarr, Radarr and SAB
checks before and after the atomic install. Failed post-install validation
restores the previous script without updating its deployment record. A process
exit alone is not successful service validation. Existing run/state locks remain
in force; no application, Docker or schedule change is performed.
