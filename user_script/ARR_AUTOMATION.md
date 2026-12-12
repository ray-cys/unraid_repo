# Arr automation and cleanup

The active owners are `media_health_monitor`, `media_cleanup` and
`media_integrity_audit`; `media_stack_report` provides their weekly review.
The former standalone Arr/SAB/quarantine scripts remain reference files in
GitHub and must not be scheduled alongside `media_cleanup`.

## Download and import workflow

The health monitor polls Sonarr, Radarr and SABnzbd, retains exact download/native
media identities, and classifies every reason before considering an action.
Guarded transient and missed-import scans use native Auto import decisions,
not forced imports. Completed SAB jobs missing from Arr queues can be recovered
only when exact grab/ledger IDs agree, every target remains monitored/missing,
all source videos map in a rejection-free preview, and no competing job or
prior deletion/import is present. Two stable observations precede dispatch;
three total import attempts per exact download, six-hour completion grace and
four-hour retry spacing remain. Single episodes, entirely missing packs and
movies are supported; ambiguous or partially imported packs are preserved. Missing-media searches protect the pre-existing ambiguous backlog,
intentional deletion evidence, monitoring and configured protection tags.

New actions follow ten-minute admission windows derived from the current
verified native SAB post-processing schedule. Monitoring and read-only
reconciliation continue outside those windows; no extra scheduler is installed. Shared budgets, profile-change holds and unknown-action journals
can further defer work. A completed command alone is not an import receipt.
All missed-import targets need fresh valid file records after the request on two
separated scans. Import initiator is left unproven unless native receipts prove
it. Progress and verified outcomes use the existing grouped notification outbox.
`--automation-status` shows saved attempts and missed-import blockers. Recovery
reads only isolated completed-download folders through SAB for source proof;
it does not scan library directories on Hubble or authorize payload disposal.

## SAB progress alerts

The native global pause is checked independently of per-job labels. SAB can
retain `Downloading` on waiting or globally paused slots. Download-stall clocks
run only for an eligible physical queue head (excluding native duplicate,
encrypted and per-job pause holds); explicit Force priority can bypass a global
pause. Measured queue throughput resets the download clock rather than blaming
a waiting job. Pauses, queue waits and unobserved maintenance gaps start a fresh
baseline. Post-processing stage checks remain independent of download pauses.

Confirmed pause/wait classifications retire obsolete stall alerts without a
per-episode recovery-email flood. This records a monitor classification change,
not completed downloads or imports. Genuine alerts display the no-progress
interval and a specific next step. The monitor never resumes SAB, changes its
schedule or rejects/replaces media because of a stall alone.

## Cleanup and retirement

The daily consolidated cleanup consumes verified native history and durable
import/policy/pack receipts. Exact current targets, active queues, source
stability, filesystem boundaries and Mover remain safety gates. Native Arr owns
library imports and its recycle bin; SAB download payloads use script-managed
quarantine because SAB has no native recycle bin.

Ordinary SAB leftovers need at least 24 hours completed age and 24-hour path
stability before eligibility, followed by seven days in quarantine. Verified
policy rejections have a separate six-hour eligibility grace. Abandoned working
folders retain the 48-hour/two-observation safeguards. Metadata sidecars move to
the shared native Arr recycle bin with collision and
current-library safeguards. Sonarr/Radarr own their configured retention; the
monitor does not independently purge these sidecars.
A folder name or elapsed age alone never authorizes disposal.

Whole-item retirement holds eligible unmonitored, fully deleted Arr records for
seven days. Partial season removal does not retire a surviving series. Exact native
read-back verifies lifecycle tags and preserves unrelated tags; removal requests
library-file deletion disabled and an import-list exclusion. See the retirement
guide for scope and limits.

## Evidence and intervention

Unknown ownership, conflicting receipts, uncertain writes and unsupported policy
remain explicit review cases. API absence alone does not authorize filesystem
deletion. Interrupted intents are reconciled before a new mutation, and no
journal should be deleted to make an action repeat. Manual restore protects the
payload from automatic re-quarantine.

- [All supported Arr/cleanup commands](../docs/user-scripts-cli.md)
- [Settings and effective budgets](../docs/user-script-settings.md#media_health_monitor)
- [Policy decisions](ARR_POLICY_AUTOMATION.md)
- [Pack and exact-proof contracts](../docs/hubble-script-reliability.md)
- [Retirement](../docs/media-cleanup-retirement.md)
- [Quarantine/file disposition](../docs/media-cleanup-outcomes.md)
- [State and recovery files](../docs/state-file-layout.md)

Download-ledger issue evaluation resumes after its last evaluated ID when the runtime budget expires. This is deferred coverage, not a ledger failure or proof of recovery; unvisited issues remain protected. Actual JSON/state/notification failures remain errors. The saved position is internal state and requires no manual acknowledgement.

Performance and deferred work: issue evaluation parses each ledger row once; lifecycle checks exclude issues already seen before reading their details; notification delivery uses one read-only presentation snapshot. Exact-history and exact-file reconciliation finish together per candidate and checkpoint before the next candidate, with least-recent-attempt ordering and unchanged two-scan proof requirements. A partial slice preserves completed proofs and unseen issues. Due SAB completed-source slices alternate priority with the ledger within existing invocations; their own item/time and mount safeguards still apply. No additional scheduler or increased runtime/action allowance is installed.

`state/state.json` retains `monitor.workProgress` for reconciliation, ledger-issue and filesystem slices (checked counts, deferred work/cursors), and at most four `monitor.recentRuns` with completed phase timings. `phaseTimings` retains the last completed observation during the next scan. A candidate or slice checkpoint is not proof of download/import completion.

Stable historical ledger notices are reevaluated at most once per three expected monitor intervals (normally 15 minutes), unless their identity, queue/history outcome, exact proof, collector health, or recovery note changes. Cached unresolved issues remain seen, so this optimization cannot clear them. Live health/queue collection, exact reconciliation, native action admission and read-back continue independently on the existing schedule. The cache is presentation bookkeeping, never import or deletion authorization.

A newly recorded native import wakes older attempts for the same exact series/episode or movie IDs before the normal hourly reconciliation retry. It only prioritizes fresh API checks; the import event alone does not close another attempt, bypass file identity/freshness checks, or replace the two separate confirmation scans. Failed API attempts return to fair least-recent-attempt ordering.

Final pipeline totals are derived from all retained active issue records after lifecycle resolution, including deferred/cached rows. The health receipt separately records how many active issues await fresh evaluation. A partial scan must not report a healthy/zero-error pipeline merely because it did not revisit the outstanding rows.

Exact reconciliation receives at most half of the optional time still available (capped at 60 seconds). Completed candidates are retained; the remaining time is reserved for issue-review progress. This prevents a large API reconciliation batch from starving the historical-review cache. The overall runtime reserve and native action/identity safeguards are unchanged.

Historical ledger review/reconciliation excludes download IDs freshly observed in either native queue. Those jobs remain covered by live queue monitoring; old completion timestamps cannot turn an actively downloading/requeued job into a missed import. Cosmetic display-title/release-name changes do not invalidate the historical-notice cache; exact IDs, targets, outcomes, collector health, source status and recovery proof still do.

## Recovery preparation and exact ownership

A fresh, RAM-only queue index identifies native download IDs and exact episode/movie
owners once per invocation. A target already covered by another tracked job is
**waiting for that job**, not a manual-recovery failure. It does not consume one
of the two expensive missed-import assessments. Unknown pack scope, conflicting
application ownership and unmapped same-category SAB jobs retain explicit holds.
Every command guard refreshes the queues again before submission.

Read-only source preparation starts within three expected monitor intervals of
the next verified SAB resume window (normally 15 minutes), and during admission.
At most two eligible unowned jobs receive expensive assessment per invocation,
with a 30-second soft envelope checked between operations. Separate stable
observations remain necessary; a closed window retains ready proof for a later
scan. Actual submissions still require the ten-minute native admission window,
all current source/identity checks and the existing shared limits of two actions
per invocation and four per day. No scheduler, forced import, or filesystem
shortcut was added. Individual API calls retain their own bounded timeouts.

Conflicting monitoring identities may be repaired only after two independent,
matching API proofs at least four minutes apart. Complete exact-download grab
history must identify one native parent and consistent provider/target IDs;
terminal/mixed history, active action journals and conflicting live queue scope
hold correction. Existing pre-download file baselines are preserved, unknown
baselines stay unknown, and the last four corrections retain original targets.
Previously reviewed stale history cannot reintroduce discarded mappings; genuinely
new native conflicts are retained for fresh review. This updates monitoring state,
never Sonarr/Radarr library records. `--review` explains pending/conflicting proof.

Existing state records contain the evidence:

- `monitor.workProgress.missedImportAssessment`: assessed, waiting-owner,
  unowned and review counts, with preparation/admission status.
- `monitor.identityReview` / `monitor.identityCorrections`: pending proof,
  bounded correction history and original targets.
- `automation-actions.json` search `acquisitionState`: native command state,
  completed search awaiting acquisition, tracked download, file confirmation
  pending, verified import, or follow-up ended without verified import.

A completed search does not prove acquisition or import. Search progress uses the
same grouped outbox and emits changes rather than repeating an unchanged state.
An ended follow-up is not a recovery. Native queue/policy faults remain separately
monitored. The existing import-attempt limits, six-hour initial grace, four-hour
retry spacing and two-scan file verification remain in force.

## Queue-processing cost

Known, message-free healthy native queue states bypass issue classification.
Unknown states and every warning/error still pass through all reason rules. One
projection replaces repeated field extraction; exact-input classifier and
normalization results are reused only within the current invocation. Severity and
age thresholds are still evaluated for each row. Negative historical API retries
are staggered by at most one expected cadence; new native imports and positive
confirmation checks are not delayed. RAM indexes and caches confer no mutation
permission and are removed with the invocation's temporary workspace.

## Incremental missing-media discovery

Missing-media catalogue preparation is read-only and runs on the existing monitor
invocations, including outside action windows. It reads at most one 500-record
native page per application per invocation, with a 20-second soft preparation
envelope checked between applications. Individual API timeouts remain bounded.
Successful pages are checkpointed in `automation-actions.json` under
`missing.<application>.survey`; failed pages retry from the same cursor. Changing
totals, duplicate IDs, incomplete coverage or unsupported identities do not
publish a replacement catalogue. A partial scan never authorizes a search.

A complete compact catalogue retains IDs and parent IDs, rather than full native
responses. The weekly survey interval and 5,000-record ceiling are unchanged.
Existing `baselineIds`, selections, rotation cursor and action history are
preserved. Discovery refreshes in advance of the next weekly selection deadline;
a catalogue prewarmed days earlier cannot substitute for this fresh pass. Catalogue expiry starts a new bounded pass; stale or partial evidence
cannot be used for dispatch. A stalled partial pass restarts after enough expected
cadences to cover the configured record ceiling plus two grace scans.

`--automation-status` shows catalogue age/count, next page, collected count and
survey errors without printing all cached IDs. New searches still require an
approved native action window, the four-candidate/application selection limit,
shared action budgets, seven-day target cooldown, two independent observations,
and repeated fresh monitoring/history/queue/file/protection checks. No additional
scheduler or native application configuration is introduced.

## Batched lifecycle checkpoints

The monitor retains each source-specific resolution guard and filters issues seen
this run. Eligible transitions are then saved together, preserving acknowledgement
reset and flapping behaviour. A shared `monitor.pendingResolutions` delivery journal
is saved with the transition before notification preparation. Interrupted delivery
resumes through the existing durable outbox; a failed checkpoint publishes no
resolution notification. The journal is cleared after successful preparation.
Already-cleared pending notices do not count as newly resolved issues on retry.

## Bounded notification delivery and retained-source classification

Routine download/import/policy/cleanup findings, reminders and recorded outcomes
share one accepted consolidated email per 24 hours (`ROUTINE_NOTIFICATION_INTERVAL_HOURS`).
The five-minute collector/recovery cadence and action safeguards are unchanged.
Pending notifications stay in the durable outbox; inactive undelivered attention
is removed and already-reported unchanged conditions remain deduplicated.
Deployment seeds the first daily slot from the previous successful delivery, so
installing the policy does not generate another immediate email burst.

Confirmed error-level service/API, native health and monitor state/control-plane failures can
bypass the routine interval. Changing timeout text is not a new incident.
A recurrence of the same service has a six-hour urgent repeat limit
(`URGENT_NOTIFICATION_REPEAT_HOURS`); failed/uncertain submissions back off for
at least one hour. The accepted slot is checkpointed before acknowledgement work.
A large delivery produces one bounded email body with remaining details in the
latest text attachment; continuation emails are no longer used. Delivery records
are acknowledged together only after successful submission.

SAB source files remaining after import do not establish a missing import.
An exact, non-conflicting receipt must bind the SAB UUID, name, source storage,
completion/category and every saved native target before the monitor labels a
retained source `SAB_IMPORTED_PAYLOAD_PENDING`. Previous two-scan exact-file proof
has a separate `SAB_RECONCILED_SOURCE_PENDING` classification; it never proves
that particular download imported or that a current file/disposal is safe.
These are informational cleanup-assessment states. Complete source mapping,
current destination proof and disposal remain owned by `media_cleanup`.
Partial packs, changed source identity and conflicting receipts remain protected.

Native grab/import series or episode disagreements are presented explicitly as
`DOWNLOAD_FLOW_IDENTITY_REVIEW`. The monitor retains their targets and does not
select a parent from grab history alone, force import or delete an uncertain
payload. A reporting correction is not an import or a filesystem recovery.

## Reviewed historical notices

`--settle-reviewed` provides a preview and exact-count execution for historical
notices the operator has already verified. Active queue jobs, uncertain dispatched
actions, current service faults and health alerts cannot be selected. Execution
rechecks the complete selection and records administrative closure, not a native
import, cancellation or source disposal. One grouped confirmation uses the existing
daily delivery gate. The latest preview is replaced; the last four detailed audit
receipts are retained, alongside lightweight active source baselines.

Completed SAB paths use current Docker mapping and exact native storage paths,
including duplicate-number suffixes. Similar release names are never substituted.
A reviewed source baseline binds the exact SAB ID/native metadata and a sorted
file-path/size/modification-time inventory, without reading media contents.
Unchanged old sources remain closed; new IDs or changed native/source metadata
return to ordinary monitoring. Old historical failure signatures stay closed;
changed signatures remain reportable. Already settled download attempts are not
retried or searched. Native health/service alerts are unaffected.
