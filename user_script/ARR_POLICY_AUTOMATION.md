# Guarded Arr policy automation

`media_health_monitor` decides whether a completed download has a narrowly proven
native import-policy outcome. `media_cleanup` separately decides whether its
retained payload can be quarantined. The monitor does not delete library media,
lower custom-format requirements or bypass native import rules.

## Eligible decisions

| Evidence | Permitted workflow |
| --- | --- |
| Explicit redundant/no-upgrade rejection and exact acceptable current file | Ignore the exact redundant download without blocklisting or a replacement search; existing media remains. |
| Explicit supported below-minimum rejection, exact target/current policy and an eligible missing monitored requirement | Journal bounded native rejection and an exact replacement search. |
| Completely accounted pack with exact native target/source mapping | Use the dedicated pack plan and per-component disposition; preserve required or unproven components. |
| Mixed, unknown, permission, identity, storage or inconsistent policy evidence | Preserve data and report the precise blocker. |

A lower score alone is not disposal authority. Current quality/profile goals,
monitoring, configured protection/retirement tags, healthy collectors, exact grab
identity, completion grace and repeated observations must agree. Complete queues
and current policy are rechecked before writes. Unknown outcomes are not replayed.
Native application-managed tag rules are distinguished from unrelated user tags.

## Handoff and completion

A verified rejection receipt is not an import receipt. Cleanup verifies its exact
SAB identity and target/file/policy, checks the physical existing file where
required, accounts for source videos, and refreshes active queues before moving
eligible payloads. SAB quarantine is seven days; this does not use the Arr bin.

A replacement search is pending work. Proven native import and required
post-import evidence establish completion. Search/scan command completion, a
similar title, elapsed age or absence from a queue does not establish success.
Restored payloads, changed policy and ambiguous mutation journals retain holds.

Budgets and action windows are shared with other media automation. Read-only
reconciliation can resolve independent outcomes while new actions are held.
The existing five-minute health schedule and daily cleanup schedule remain the
owners; no separate policy cron or script is required.

- [Policy and automation inspection commands](../docs/user-scripts-cli.md#12-media_health_monitor)
- [Current settings](../docs/user-script-settings.md#media_health_monitor)
- [Full exact-ID/pack contracts](../docs/hubble-script-reliability.md)
- [Notifications and outcome wording](../docs/media-notifications.md)
- [Cooperating workflows](ARR_AUTOMATION.md)
