# Cleanup outcome notifications

`media_cleanup` emits one outcome for each verified retirement completion or
cancellation. That same record closes prior retirement attention; a second
"hold resolved" notice is not emitted. Application and native movie/series ID
identify the outcome, rather than title matching. Retirement started, cancelled
and completed remain distinct transitions.

A completed sidecar/folder action also resolves its prior folder blocker in the
same record. Partial work remains an action with outstanding blockers; it cannot
close the warning. Preview notices never resolve attention or claim a real move.

The daily grouped delivery limit is unchanged. Full file paths and operation
evidence remain in the existing retained delivery receipts. Structured outcomes
keep their full details in one file-backed record instead of turning long detail
into several email sections. Failed delivery leaves the event pending.

## File disposition

- **Retirement:** the verified native removal uses `deleteFiles=false`. The Arr
  entry is removed and an import-list exclusion is added; this operation moves
  or deletes no files and does not invoke native recycling.
- **Sidecars:** notifications show the actual moved count, script-managed
  quarantine root, and empty directories removed with `rmdir`. The native Arr
  recycle bin is not used for these script moves.
- **Downloads:** reported quarantine is managed by `media_cleanup`. SABnzbd has
  no native recycle bin. Backup-file deletion and quarantine purges retain their
  explicit action counts; a quarantine location does not imply every reported
  item was moved there.
- **Native replacement:** media-health rejection leaves library media unchanged.
  Integrity recovery uses Arr's own replacement/import workflow. The audit does
  not move library files and reports native-bin movement as unverified; a
  configured recycling directory or retention period is not move evidence.

These changes alter reporting, not destinations, native recycling settings,
retention, deletion eligibility, monitoring policy or recovery enablement.
Already delivered messages remain historical evidence. No pending retirement
messages needed migration at deployment.
