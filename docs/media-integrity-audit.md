# Media Integrity Audit

`user_script/media_integrity_audit.sh` installs as `media_integrity_audit` on Hubble.
It finds unusual decoder/read faults without treating full-library decoding as
routine maintenance. It uses Python, FFprobe and FFmpeg already inside Bazarr;
no host package, Docker image, startup setting or application configuration changes.

## Schedule and scope

User Scripts custom schedule: `30 8 * * 1,3,5` — Monday, Wednesday and Friday at 08:30
Asia/Singapore. The original two-hour deadline includes preflight, inventory,
workload pauses and decoding. The weekly backlog is reported only by `media_stack_report`; new/changed
incidents and replacement actions retain their grouped operational alerts.
Healthy unchanged runs do not send email. There is no supplementary cron.

A baseline reserves its turn for up to 32 minutes if a priority worker owns the
shared lock. New priority dispatches and recovery ticks yield to that reservation;
the current worker finishes normally. Waiting counts within the same two-hour
deadline. A timeout records admission deferral without claiming scan completion
or changing coverage. Duplicate baseline invocations yield to the existing waiter.
The RAM-only reservation checks the owner process, process-start token, boot ID,
expiry and held admission lock; stale/crashed reservations do not block work.

Native Docker bind/configuration discovery identifies media and download paths.
Scope is `movies`, `series` and `formula1` under the verified media root. Secure
libraries, downloads/quarantine, symlinks, disk images, standalone audio and
subtitles are outside the normal audit. Library reads can spin up array disks.

The scheduled audit accepts bounded read-only follow-up requests from the
Formula 1 SABnzbd importer. It discovers the existing SABnzbd mounts and
matches the inode, size and timestamps before prioritizing deep verification
of the exact current file. Changed files and requests older than 30 days are
ignored. Requests signal missing coverage only and cannot authorize native
recovery or library mutations.

## Normal workflow

1. Validate mounts, array state, worker tools and committed state. Preserve the
   last valid checkpoint if current state cannot be read safely.
2. Inventory regular video files and compare exact device/inode/size and
   nanosecond modification/change timestamps. A changed file invalidates its
   earlier coverage. Let recently changed files settle before reading them.
3. Probe new/changed files for usable streams and duration. Front-loading probes
   is limited to one minute; remaining files are probed when selected for decoding.
4. For healthy files, decode up to 30 seconds near the beginning, middle and end.
   Select the default primary video/audio streams, falling back to the first
   ordinary stream of each type. Short files use fewer distinct positions.
5. Save each successful position. A complete sample cycle is separate from
   continuous deep coverage. Skip unchanged current sample cycles for 180 days;
   the next cycle rotates the interior position while retaining beginning/end
   checks. Work rotates between libraries and files.
6. Suspicious files and imported replacements bypass ordinary sampling and use
   the deeper workflow below. A difficult file cannot monopolize the invocation:
   normal sampling has a 90-second file slice, deep work a 120-second slice.
   A timeout is deferred resource work, not damaged media. Routine samples retry
   in smaller contiguous pieces and retain each successful piece; a planned
   position passes only when its entire intended interval has decoded. Deep
   coverage is never inferred from these samples. Old timeout-only notices are
   retained as bounded resource history, without reporting a media recovery or
   promoting the file into deep verification. Repeated scan-wide lack of progress
   is reported through the existing aggregate verifier-health check.

Sampling can miss damage between checked positions. Valid decoding cannot detect
all visual/editorial problems, such as incorrect cropping or poor compression.
Successful FFprobe results alone do not establish playable integrity. The audit
never labels sample coverage as full verification.

## Deep verification and corruption evidence

Deep work checks selected video/audio streams in overlapping resumable ranges.
Save a range only after the file identity remains unchanged and FFmpeg reports
positive frames plus complete expected duration. Partial/interrupted ranges get
no credit. Small tails are checked rather than silently skipped.

A strict decoder failure is not enough to authorize replacement. Recheck with
additional seek context and normal stream decoding; distinguish primary-stream
failures from benign diagnostics, recoverable defects, auxiliary-track faults,
unsupported tools, read/access errors and resource/time limits. Replacement
eligibility requires reproducible primary-stream failures on the same exact file,
range, streams and toolchain in separate scheduled invocations. Restarting a worker
within one invocation cannot supply another independent confirmation.

Suspicious intervals retain their exact boundaries for rechecking. Successful
rechecks resolve the original interval only after the required complete repeat
checks; other parts of the file remain independently unverified. Failed files
back off instead of being retried continuously in the same run.

Full verification remains necessary for imported replacements. An import event,
queue disappearance, successful sample or completed search command cannot complete
replacement verification. Existing continuous range progress is preserved.

## Resources, pausing and coordination

One decoder worker uses up to four video threads, one audio/filter thread, nice 15
and best-effort I/O priority 7. Each decoder has a 2-GiB virtual-address-space limit;
this is not a Docker memory setting. Scheduler support determines I/O-priority
behavior. GPU-first video checks retain separate software audio verification.
One parent commits state. It may launch two isolated sample readers only after
`--benchmark-workers` measures at least a 15% throughput improvement. The profile
expires after 30 days or a decoder/image/kernel/driver fingerprint change; low
available host memory (below 8 GiB), insufficient container memory headroom, playback/host controls or an absent/incomplete
benchmark retain one reader. Quiet broad scans renew expired profiles within a bounded three-minute allowance; failed renewals back off for seven days and never delay queued imports or replacements. Confirmation and full replacement checks stay serial.

Active Plex playback transcoding and remote-backup locks reduce subsequent decoder
commands to one video thread. Direct playback and verified background Plex analysis
can coexist. Unverified Plex session evidence remains protected.

The host checks CPU utilization between observations, available RAM and Linux I/O
pressure. High CPU/I/O pressure or low memory reduces work; severe pressure pauses
it. These are live controls, not disk-failure predictions. Missing mounts, Mover,
active parity/rebuild I/O and appdata/decoder maintenance retain their safeguards.

The supervisor writes a token-specific control file in the worker's `/tmp`.
Pause terminates the incomplete decoder command; the worker checkpoints, waits
with heartbeats and resumes when safe, within the original deadline. Thread changes
apply to subsequent decoder commands. Pauses do not accuse media of corruption.
If maintenance ends Docker exec, the supervisor can relaunch from committed state
when the runtime returns within the remaining invocation budget. Same-run progress
and independent-confirmation identity survive that relaunch. Control/state failure
preserves prior evidence rather than guessing a successful result.

## Intel GPU decoding

`GPU_SAMPLING_ENABLED=true` prefers Intel VAAPI for supported ordinary video
samples. Discover accessible Intel `/dev/dri/renderD*` devices from vendor identity;
probe driver initialization once per worker invocation. The worker requires actual
VAAPI hardware frames, positive video/frame progress and complete sample duration.
Video and primary audio are checked separately, with audio decoded in software;
audio duration cannot conceal incomplete GPU video coverage. Each saved position
records its backend and observation time.

No accessible device/driver, unsupported formats, missing hardware-frame proof or
GPU errors fall back to software. An arbitrary GPU failure never authorizes replacement. Driver, unsupported-format
and resource failures use CPU fallback. CPU-detected faults retain context retry,
stream isolation and separate-invocation proof. Deep checks and imported replacements use GPU-first decoding for every supported
video stream and software decoding for every audio stream. Full coverage additionally
requires CPU checks at the beginning, middle, end and original damaged position.
Suspicious intervals retain CPU strict/context detection, followed by independent
normal-handling confirmation on controlled Intel GPU or software. Supported codecs/formats are gated conservatively; incompatible
variants stay on CPU. Runtime fallback does not change library media or app settings.

When Plex playback transcoding is observed, do not start new GPU samples; yield an
in-flight GPU command and retry it on CPU. Other pressure/maintenance safeguards
remain. Reports distinguish GPU/CPU sample counts, fallbacks and playback yields.
Unavailable GPU configuration is an operational finding with bounded reminders,
while successful unchanged checks remain silent.

Hubble's approved Bazarr setup retains its original image and uses:

```text
Extra Parameters: --device=/dev/dri:/dev/dri
DOCKER_MODS=linuxserver/mods:universal-package-install
INSTALL_PACKAGES=intel-media-driver
```

The LinuxServer package mod reinstalls the distro-compatible driver during future
container startup/recreation. The audit itself never installs packages. Device
permissions and driver initialization must work for audit user `99:100`; merely
listing a compiled hardware decoder does not prove usability. This setup accesses
the Intel media hardware through VAAPI. Existing Tailscale, mounts, ports and other
container settings are preserved. `GPU_SAMPLING_ENABLED=false` selects CPU sampling.

## Optional native Arr replacement

`AUTO_RECOVERY_ENABLED=true` is enabled after validated user approval. Merely running this audit never
moves/deletes library media, changes monitoring or forces imports. When explicitly
enabled, exact native Sonarr/Radarr IDs, current monitored targets, profile/quality
rules, capacity, release selection and shared mutation windows/budgets must agree.
Unknown/manual/storage failures remain protected. Original damaged media remains
in place until native Arr replacement. Arr owns imports and native recycling;
this audit does not assert bin placement without evidence.

Native recovery permits up to four new grabs per invocation, twelve per rolling day
and thirty-six per rolling week, with at most three active jobs and two qualified
attempts per damaged version chain. Ordinary media automation retains its separate
two-per-run/four-per-day lane. Unknown outcomes continue to consume their reservation.
Only native-approved releases without rejection reasons qualify; an equivalent-quality
release rejected at cutoff remains blocked rather than forcing an import. Uncertain API mutations are reconciled rather than
blindly replayed. Imported files receive priority deep verification. Existing
recovery holds remain consumed by media cleanup and health automation, preventing
conflicting retirement or disposal of protected targets.

## State, logs and notifications

All persistent audit data is under the configured `STATE_DIR`; live Hubble uses
`/mnt/vault/cloud/logs/script/media_integrity_audit`.

- `state.json.gz` and `state.previous.json.gz`: current/previous validated
  checkpoints, exact file identities, sample plans, passed positions, deep offsets,
  findings and bounded same-invocation progress. Do not manually reset them to
  clear a fault; that loses evidence rather than proving recovery.
- `recovery.json` and its previous copy: bounded native Arr recovery journal.
- `latest-report.txt`: latest detailed report, replaced each run.
- `logs/current.log`: bounded 1-MiB main run log; four prior runs are compressed
  under `logs/archive/` (five runs total). The priority worker keeps its separate
  bounded rolling output.
- `notified.json` and `pending-notification.json`: accepted delivery tracking and
  failed-delivery retry evidence; they do not authorize media actions.
- `path-discovery.json`: discovered source/worker mappings.

Emails prioritize confirmed faults and review items, group related media outcomes,
explain action taken and the next step, then give concise scan progress: files
passing samples, remaining sample coverage, deep work and decode/wait time. Weekly
unchanged findings retain their reminder bound. Successful unchanged checks stay
silent; verified replacement outcomes still notify. Full technical evidence remains
in state and the latest report. `media_stack_report` consumes the same saved sample
and deep coverage without touching media. Backup/host audits consume execution and
progress freshness separately from healthy-file verification.

## CLI

Run with Bash on Unraid. Replace `script` below with the installed script path,
for example `/boot/config/plugins/user.scripts/scripts/media_integrity_audit/script`.

```bash
bash script --version          # Version only; no locks, state or media access
bash script --help             # Current usage and safeguards
bash script --status           # Saved producer receipt only
bash script --evidence-status  # Saved scan/decode/sample evidence only
bash script --inventory-only   # Inventory/stat paths; no decoding or routine email
bash script --recovery-status  # Exact saved recovery jobs and transition history
bash script --recover-only     # Bounded native recovery/priority verification;
                               # no action while recovery is disabled
```

Normal execution without options performs the scheduled audit. Internal
`--recovery-tick` performs bounded API-only follow-up and import-receipt admission;
it does not replace the normal audit schedule or start an inventory/full scan.

## Prompt confirmation and retention-priority verification

The existing five-minute media health monitor performs a short API-only tick and
dispatches a detached, single-instance priority worker only when needed. It releases
monitor locks before the worker runs; no persistent cron is added. Each worker has
a 30-minute ceiling and resumable per-file slices. Confirm suspicious intervals in
a separate invocation after 30 minutes rather than waiting for the next broad scan.
New grabs require the fresh native SAB resume-slot policy published by the media
health monitor. The final three minutes of the permitted action window remain
reserved for in-flight work. Verification and reconciliation can continue outside
new-grab windows, subject to host/backup/playback controls. Existing cooldowns
and import grace are unchanged.

After a proven native replacement import, prioritize all-stream full verification with a six-hour
goal, shortened further for smaller native retention. Alert when that goal is missed;
retain the actual retention deadline separately. Do not admit additional repairs
when verification is overdue. Native bins may expire regardless: no rollback or
verification-before-purge guarantee is implied. Hubble currently retains Arr bins
for two days. Queued post-processing is intentional. Current native scheduling evidence defines
expected waits; an unverified wait never authorizes another download.

A replacement independently confirmed corrupt can be rebased onto its exact current
Arr file, with unchanged profile/target proof, failed-release exclusion and a four-hour
cooldown. The two-attempt chain limit still applies. Original/current media stays
in place until native replacement. Different episodes do not share a series-wide
repair cooldown. Unknown/global media-changing commands still block recovery;
unrelated positively scoped work and ordinary indexer/update warnings do not.

`--dispatch-priority` is an internal cheap dispatcher; `--priority-work` runs the
bounded targeted worker. The normal Mon/Wed/Fri 08:30 User Scripts schedule supplies baseline coverage.
`media_integrity_priority.json` stores targeted coverage separately from genuine broad
scan freshness; the weekly report consumes newer priority results. The dispatcher
record is `priority-dispatch.json`; its worker log rotates at 1 MiB with one old copy.

## Independent GPU/software confirmation

Current corruption proof is version 7. Confirmation keys bind the decoder-environment fingerprint; changed environments require fresh independent confirmation. On CPU-detected suspicious ranges, Intel
H.264/HEVC video can use a separate normal-handling VAAPI process to confirm the
fault. First generate a tiny same-codec/bit-depth known input in container shared
memory and prove hardware decoding and complete progress. A real hardware-frame
trace and a repeatable primary-stream bitstream failure are required. Missing
encoders, failed controls, unavailable drivers and unsupported formats select CPU.
Audio remains software decoded. The control runs only for suspicious confirmation,
not every healthy file; all temporary controls are removed.

A complete successful check on either backend vetoes a conflicting corruption
claim. A disagreement remains unverified for review; it does not trigger replacement.
Controlled GPU evidence can complete confirmation when the normal CPU check is
unavailable, provided the original strict/context CPU detections matched. Two
separate invocations still have to agree on exact file identity, interval, streams
and normalized failure signature. GPU/software runs can count together when those
proof keys agree. State retains the backend history, not just a confirmation count.
Old corruption evidence must be reconfirmed under this contract; valid inventory
and healthy coverage are retained. No new global download or deletion permission
is added. Current host watchdog GPU faults select CPU through the existing worker
control; the host watchdog owns the fault notification.

Integrity email follows cleanup presentation: one heading per exact media entity,
related episode/file scopes together, concise finding/action/next step and counts.
Advanced recovery progress supersedes its matching old corruption notice, while
independent storage/container findings remain visible. A short progress footer
includes inspected files, sample/full coverage, decoder counts and the last file.
Detailed range/library diagnostics remain in the report/state rather than repeated
in every email. Healthy unchanged checks and duplicate outcomes remain suppressed.


## Ordinary imports, queues and performance

The existing monitor tick reads its exact native import receipts. Conflict-free
records are shortlisted by native application, parent, target and file ID; the
current target/file ownership and current mapped path are re-read through Arr.
Renames follow the current native path. Superseded IDs close only that sample
request; no import, deletion or repair is inferred. At most eight receipts are
checked within an eight-second admission budget. Completed exact-file receipts
are indexed once and skipped. The bounded `state/import-priority.json` queue
retains at most 2,000 requests for 14 days; older or overflow media remains in normal library coverage.

Ordinary imports enter targeted **sampling**, not replacement/full-proof work.
The ten-minute file settle guard remains. Sampling works even when automatic
replacement is disabled. Queue and application reads never grant mutation
permission. One heap-based queue is built per inventory; only the affected file
is requeued. Earliest replacement deadlines get priority, with bounded service
shares for imports, baseline coverage and investigations. Quiet decoder/tool,
short/empty-range and auxiliary-track findings stay in sampling. They cannot
promote routine files into all-stream full decoding. Genuine primary failures,
read faults, explicit full follow-ups and replacements retain their safeguards.

`stats.phaseWallSeconds` separates probing, hardware video, software audio,
software video/audio and GPU setup. Startup-to-first-progress and checkpoint
serialization time are measured separately; startup includes seeking and decoder
initialization, not pure disk latency. Whole-run GPU totals and fallback categories
remain separate from the current device state. A real device failure is not hidden
because some earlier ranges passed. Partial decoded progress prevents false
scan-stalled warnings even before an entire sample cycle completes.

`bash script --benchmark-workers` performs a warm-up followed by an ABBA comparison (one, two, two,
one readers) over four unchanged probed files using five-second samples. Each
phase must complete; incomplete, noisy or insufficient results select one reader.
No benchmark sample is credited to production coverage. The same guards, native
single-run lock, low priorities, cancellation and decoder cleanup apply. Only the
profile and benchmark execution evidence are published; normal scan/decode
freshness is retained. No new cron or Docker configuration is installed.

A matching primary-decoder failure affecting at least three different title
folders after a decoder-environment change pauses **new replacement admissions**.
The hold is journalled in `replacementCircuit`; it remains while those findings
are unresolved. Existing replacement verification and read-only diagnosis continue.
Clean rechecks or complete-inventory removal of the affected findings release the
hold; elapsed time alone is not approval to resume uncertain replacements.

Saved decode freshness uses actual recorded broad/priority decoder activity.
Priority checks never advance the broad-scan timestamp. Inventory and benchmark
reports preserve the newest proven decode timestamp rather than hiding it behind
an older broad-scan receipt. `--evidence-status` reads both saved producers only.

### Unconfirmed decoder findings

An intermittent decoder failure, or a first corruption observation awaiting
independent confirmation, stays in saved evidence for automatic rechecking; it
does not trigger an attention email. This is pending verification, not a claim
that the entire file is healthy. Confirmed primary-video corruption retains the
exact replacement safeguards. Storage read faults and persistent verifier/tool
failures can still notify without being classified as corruption. Routine GPU
use versus an API-only tick does not create a new incident notification.

### Decoder allocation failures

A decoder allocation failure is a verifier resource limitation, never corruption
proof. After the normal 2 GiB address-space allowance fails, the same unchanged
range may retry with one decoder thread at 4 GiB and then 8 GiB. Each step needs
host and container memory headroom plus a 2 GiB reserve. All attempts share the
original tool, file and run deadlines and respect playback/maintenance controls.
This does not change Bazarr's container memory settings. Exhausted allocation
retries wait for a later scheduled check; shortening the range does not fix the
decoder's frame-buffer allocation. Resource findings appear as one counted group
in email, with bounded individual evidence in the attached report. Two complete
unchanged-file rechecks must cover a held interval before that limitation clears;
this does not certify the rest of the file or authorize replacement.

Video-only GPU checks ignore only the exact unmapped-audio probing advisories
`Guessed Channel Layout` and `unspecified sample format`. Selected audio still
requires its own software decode; unknown diagnostics and actual decode/resource
errors remain unverified. A packet-proven end-of-file can bound an existing
resource-limited interval when the container header extends past the actual
video/audio timeline. Two complete rechecks are still required.
