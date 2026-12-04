# Operational logs and notifications

Installed scripts embed the relevant operations-contract functions. They keep
native command/JSON formats for machine interfaces and use a common operational
line for human diagnostics:

```text
TIMESTAMP | LEVEL | script | run=IDENTITY | phase=PHASE | Recorded finding or action
```

INFO describes ordinary work and safe deferrals; WARNING needs review; ERROR is a
failed operation; CRITICAL retains urgent faults. Deferred or unverified work is
not successful work. Log sizes/counts differ by workload and remain bounded.
`clearLog=true` concerns the User Scripts UI console, not retained operational logs.

## Email concept

Messages lead with current attention, actual actions and specific next steps.
Related native identities are grouped for presentation while retaining separate
underlying proof and delivery tracking. A reported command request, accepted
command and verified outcome are distinct. Native diagnostic details and exact
references remain in saved reports when omitted from a compact email.

Healthy notification policy is producer-specific. The backup health audit is
quiet when healthy; real backups/updates/replacements can notify successful
actions. Torrent management is console-only. `media_stack_report` is the sole
weekly media email owner. Immediate failures and meaningful actions remain with
the owning producer; a stale report handoff restores the watchdog’s fallback.

Expected Kometa empty-overlay and exact scheduled-file-skip notices are
informational. Similar wording in ERROR/FATAL messages, missing image files or
invalid filters remains actionable. Blanket suppression of arbitrary warnings
is not implemented.

## State and maintenance

Notifications have bounded execution/durable retry semantics. Acceptance by
Unraid's helper is not guaranteed mailbox delivery. Journals and pending exact
bodies must not be deleted merely to silence an alert. Appdata maintenance pauses
dependent observations without inventing recovery; earlier real failures remain.

The weekly report performs no metadata/YAML reconciliation. MetaFusion owns that
work. Integrity replacement follows the exact evidence/policy controls in its
guide; reporting itself does not delete or replace files.

- [Media notification presentation](../docs/media-notifications.md)
- [File disposition and quarantine](../docs/media-cleanup-outcomes.md)
- [Per-script log/state locations](../docs/state-file-layout.md)
- [Settings and retention controls](../docs/user-script-settings.md)
- [Operations evidence](../docs/user-script-operational-evidence.md)
