# Media cleanup: retirement verification and reporting

Sonarr's native automatic-tag rules can add/remove unrelated tags during a
series update. In particular, a rule requiring monitored series may remove its
`hd` tag when cleanup correctly unmonitors a completely deleted series.
[Sonarr's native implementation](https://github.com/Sonarr/Sonarr/blob/develop/src/NzbDrone.Core/AutoTagging/AutoTaggingService.cs)
explicitly permits automatic removal when a rule stops matching.

Cleanup first requires an exact read-back. If a Sonarr full-object replacement
only differs in native automatic tags, it reads `/api/v3/autotagging` and the tag
catalogue. Only IDs owned by validated `removeTagsAutomatically=true` rules may
vary. Manual tags, monitoring, seasons and reserved lifecycle/exemption tags
remain strict. Missing/invalid rule evidence retains the checkpoint as unverified;
no write is blindly replayed. Radarr and explicit tag add/remove operations keep
their existing exact verification. Policy evidence is scoped to the application
and current cleanup invocation.

A retained accepted-action checkpoint is re-read on the next run. Successful
verification closes it and records the reason. Fresh retirement eligibility,
complete-deletion evidence, queue/recovery holds and cleanup completion are still
required before recording the hold. This does not shorten the 7-day retirement
period or delete media. Removal later affects the Arr entry with `deleteFiles=false`
and requires a verified import-list exclusion.

Specific application errors and aggregate counts stay in the daily report.
Generic wrapper/retirement errors are omitted only when the corresponding detailed
error is already queued. Without such evidence, fallback errors remain visible.
Failed outcomes stay failed in receipts and the current-run footer. Raw progress
log tails no longer overwhelm the generic failure message. Undelivered older
successful actions keep their original observation time; they are historical
actions, not new failures. Upcoming retirement notices are advance warnings,
not unsuccessful removal attempts.

The retirement hold is **7 days**, with an advance notice two days before eligibility.
Existing hold start times are preserved. Candidates already seven days old may
be removed on the next eligible cleanup pass after all safeguards are rechecked.
Native recycle-bin expiry remains independent and is discovered per application; Hubble uses Sonarr two days and Radarr four days.

Continuing Sonarr series require `retire-series` to start the hold, on every
cleanup reevaluation, and on a fresh exact-object check before removal. Removing
permission cancels the hold and clears `retirement-pending`; re-adding permission
can start a fresh seven-day hold after eligibility checks. It never resumes the
old timer. `keep-in-arr` overrides permission for both continuing and ended
series. Ended series do not require `retire-series`. Detection occurs on scheduled
cleanup runs, not through a continuous tag-change listener. Unrelated tags remain
preserved. `SONARR_RETIRE_CONTINUING_SERIES=false` enables this opt-in policy;
setting it true explicitly permits continuing-series retirement without the tag.

## Final lifecycle tags and concise outcomes

One shared payload builder replaces only the application's reserved lifecycle
tag assignments. `keep-in-arr`, `retire-series`, native automatic tags and other
user/application tags are preserved; fresh native rebasing also preserves
unrelated tags added concurrently. Tag-only reconciliation preserves monitoring.
The active stage is exclusive: Sonarr partial-season deletion uses
`plex-deleted-season`; confirmed whole-series deletion without a hold uses
`plex-deleted-series`; Radarr uses `plex-deleted`; an active whole-item hold
replaces deletion markers with `retirement-pending`. Returned media clears
obsolete lifecycle assignments. Shared tag definitions are not deleted.

Radarr records confirmed deletion evidence in state before deciding retirement.
It no longer adds an intermediate deletion tag immediately before replacing it
with the pending tag. An arbitrary tag assignment does not establish deletion
evidence or permit a new retirement. Existing hold dates remain unchanged.
Current files and monitoring reset the current deletion-confirmation cycle.
Native writes remain journalled and read-back verified; state is not advanced
to successful retirement after an unverified write.

Current waiting reasons (permission, incomplete sidecar/folder cleanup or queue
activity/uncertainty) are stored beside each entity and included with stage
changes. A mature hold blocked by queue activity is reported as waiting for a
scheduled retry. Unchanged reasons do not generate a new daily stage message.
Cancellation reports state the reason, retention of the Arr entry, and that
monitoring is not automatically re-enabled. Permission cancellation allows a
new seven-day hold after re-approval; other cancellation suppression remains
unchanged.

Email and attached cleanup reports group exact application/entity IDs under
one title heading. They show the latest recorded lifecycle stage, distinct
completed cleanup/monitoring actions and the next step, rather than repeating
intermediate tags or superseded hold notices. Full events, original timestamps,
journals and bounded lifecycle history remain available as evidence. Attention
records are retained; grouping never treats an uncertain action as successful.
Retirement continues to remove only the native catalogue entry with file
deletion disabled and an import-list exclusion. Sidecar native-bin expiry and
separate SAB payload quarantine are unchanged.

## Scoped confirmation follow-ups

The first pass retains complete discovery. Follow-ups select exact parent IDs
whose deletion observations or late sidecars still need confirmation; they do
not repeat healthy per-series episode/sidecar work. Every pass still fetches a
complete current catalogue for absence/pruning safety and refreshes target,
queue, lease and filesystem evidence before any action. The five-minute
separation, shared mutation/runtime budgets, original timers and one daily
notification remain unchanged. Receipts retain initial scanned counts and
separate follow-up counts. Unavailable scope evidence defers the follow-up.

SAB cleanup publishes bounded exact-download blocker receipts for the health
monitor, including missing import paths, unmappable/unreadable current destinations
and unaccounted source video. A receipt explains preservation; it never authorises
deletion or proves that a stale blocker remains current.

## Entries already removed outside cleanup

After each application supplies a complete, validated catalogue, cleanup closes
an active retirement hold whose exact native ID is absent. It clears the active
`startedAt`, records `closedAt` and `closureReason=absent_from_complete_catalogue`,
and retains the original hold start in the entity's bounded retirement history.
The record remains historical, not an active retirement or pending discovery job.
Only stale retirement waiting reasons are cleared; sidecar manifests, media
observations, unrelated tags and unfinished action journals are retained.

The grouped outcome says **Hold closed; Arr entry already absent**. It does not
claim cleanup deleted the entry, created an import-list exclusion, moved media
or used a recycle bin. Missing/incomplete/invalid catalogues and unresolved native
action journals cannot authorize this reconciliation. Preview mode leaves holds
unchanged, and unchanged closed holds do not generate repeated outcomes. A title
re-added under another ID is a separate entity; its normal eligibility checks and
a new full hold still apply. Closed orphan hold records obey the existing 14-day
absence retention, while saved sidecar manifests continue to protect them.
