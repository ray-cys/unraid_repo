# Script release and production validation

The nineteen core scripts retain their existing schedules, explicit action limits,
private connection settings and user-owned Unraid descriptions. No new scheduler
or application configuration is introduced by this workflow.

## Before deployment

Run `python3 tools/release_gate.py --receipt /tmp/release-gate.json` on Linux.
It checks version hashes, Bash syntax, header/source contracts and isolated fixtures
for maintenance handoffs, retention, notifications, production proof and deployment
rollback. A failed check stops the gate. Weekly renderer fixtures use temporary program
files to avoid Linux command-argument limits; Docker readiness fixtures explicitly
route timed calls to their mocks and never require a real Docker daemon. GitHub Actions runs the same gate for pushes
and pull requests; its receipt is available as an artifact.

For a Mac review with Hubble GNU/Linux fixtures, run
`bash tools/run_native_release_checks.sh /tmp/native-gate.json` in an isolated public
checkout on Linux, copy its receipt back, then run
`python3 tools/release_gate.py --native-receipt /tmp/native-gate.json --receipt /tmp/release-gate.json`.
The merge checks exact public source hashes and all required native test names.
A static-only result cannot authorize a production deployment.

`tools/deploy_reviewed_script.sh` requires `DEPLOY_GATE_RECEIPT` pointing to a fresh
full gate receipt. It checks the public hash, the current reviewed live hash and the
script's runtime lock. It preserves only explicitly reviewed private assignments,
including media cleanup's `MC_*_API_KEY` settings, and preserves the live description
byte for byte. Recovery snapshots and per-script deployment times are retained.
`DEPLOY_FIXTURE_MODE` exists only for isolated rollback tests and is not used on Hubble.

## After deployment

The existing hourly backup audit enrolls reviewed, installed, active script roles
from the deployment registry. Removed or inactive roles drop out. Its bounded
`receipts/production-validation.json` separates waiting, active/deferred, passed,
unverified and failed outcomes. The shared execution receipt now carries the running
script version; an old run cannot validate a new release. A completed execution
is execution proof only, not archive, import, update or full-media certification.

Appdata still checks its new-generation manifest and minimum two retained verified
manifests. Integrity still requires a real baseline scan, complete inventory and
actual sample/decode progress; priority ticks, benchmarks and old receipts do not
qualify. Admission/preflight may reduce the worker budget without invalidating a
successful guarded scan. Existing schedule-aware overdue checks remain responsible
for missed opportunities. Event-only startup checks wait for a real array start.

## Restore coverage and performance

The weekly media stack report prefers the ISS-linked latest restore-drill receipt
when present. Invalid ISS evidence is reported, not hidden by an old standalone
success. New drill receipts record applications checked, boot-file count/checksum
and native database outcomes. The weekly overview states the sampled scope and
never claims a complete host restore.

Appdata publishes measured per-application compression/verification profiles to
`receipts/performance-latest.json`; the largest timing costs can be inspected without
expanding routine email. Compression settings and archive format remain unchanged.
Media cleanup reuses complete per-download Arr history responses for at most thirty
seconds inside one run. Current queue, source identity, destination and disposition
proofs remain fresh; no cached proof can authorize deletion on its own.

RAM-log maintenance rechecks at most two recognized retained archives weekly or
after their identities change. Each read-back is bounded to twelve seconds and
checks SHA-256 and gzip CRC. A timeout is an incomplete check, not corruption;
a real mismatch preserves archives and requests attention. Verification timestamps
are separate from archive creation/current-boot checkpoint freshness.

## Legacy handling

Obsolete sidecar-quarantine directory initialization and stale test assumptions
were removed. Reachability-aware projections retain only called shared helpers.
Supported SMART baseline conversion and native compatibility readers still have
active recovery callers and remain; deleting those would risk losing restored
counter history. No operational state or historical recovery evidence is deleted
by the release gate.
