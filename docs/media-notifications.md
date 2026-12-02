# Media notification presentation

Media Health Monitor, Media Cleanup, Media Integrity Audit, Plex DBRepair and
Media Stack Report use **Finding**, **Action taken**, **Recommended next step**
and a reference where useful. Startup/control-plane failures use the same labels.
The shared presentation helper is embedded into standalone scripts with
`python3 tools/sync_media_notification_presentation.py`; no helper installation
or additional scheduled script is required on Hubble.

Presentation does not change severity, reminder limits, delivery acknowledgements,
automation eligibility, API/maintenance locks, quarantine retention or schedules.
Unknown outcomes stay unverified. A submitted search, completed command or
import event is not presented as verified media integrity or completed cleanup.

- **Media Health Monitor:** concise grouped issue/action updates, exact per-record
  references and same-run policy deferral evidence. Technical detail remains in
  pending records and producer state/log evidence; weekly review parts retain
  their complete supplied text.
- **Media Cleanup:** one daily grouped email with concise event summaries and
  current module outcomes. Complete selected original messages are retained in
  `notification-latest.json` and `notification-previous.json` under the existing
  media cleanup state/log directory. These are the last two accepted delivery
  receipts. Summarized events are acknowledged as complete; raw diagnostic tails
  no longer cause repeated daily parts. Events not selected within the email
  budget and failed deliveries remain queued. Native source journals/logs and
  purge receipts keep their existing retention. Historical resolved events are
  labelled separately from current attention. Collection time is not proof of a
  new action; original observation wording remains in the recorded description.
- **Media Integrity Audit:** email includes attempted/verified counts, remaining
  coverage, last attempted file, library/folder progress, actionable findings and
  replacement outcomes. The full `latest-report.txt` and published producer body
  retain ranges, stream details and transition evidence. Notification signatures,
  displayed-finding IDs and acknowledged recovery notices remain unchanged.
- **Plex DBRepair:** per-container finding, actual maintenance action and verified
  final service state. Full diagnostics, tool release details and original
  container-state evidence remain in the existing run report/journal. Healthy
  unchanged runs remain silent.
- **Media Stack Report:** weekly owner/reason/outcome grouping with concise email
  labels and important uncertainty/coverage context. `weekly-report.txt` retains
  the complete producer evidence. Reporting does not perform corrective actions.
- **Media Torrent Management:** remains console-only; no email was introduced.

The common Unraid Status/Summary envelope remains consistent with infrastructure
scripts. No Docker image, application configuration, startup setting or live
User Scripts description is changed by this notification update.

Related media findings now share one entry within each email/report: media name,
pending/review/completed counts, findings, actions taken, file disposition where
applicable, next steps and original references. Media Health Monitor uses exact
Arr parent IDs from its download ledger where available; cleanup uses its native
entity IDs, and integrity uses the exact library directory. Unknown identities
use an exact presentation label only; this never permits an action or merges
download/acknowledgement state. Different known IDs stay separate even when
titles match. The weekly report combines current and cleared health findings
under the same media heading. MetaFusion metadata/artwork findings use the exact
server, library UUID and Plex rating key as one media heading, with separate
per-output reasons and native recovery evidence beneath it.

A cleared TBA warning for one download cannot close a lower-score warning for
another. Only repeat transitions of the same issue are collapsed for display;
original delivery records, action evidence and acknowledgements remain separate.
A media group normally stays on one page. Exceptionally large groups may continue
on another bounded email page without truncating or dropping records. Cleanup
still sends at most one daily email and retains overflow for its next delivery.
Weekly chunks keep their complete supplied text. Failed sends acknowledge nothing.

This is presentation grouping, not a central mail scheduler. Immediate health
alerts, daily cleanup and weekly reporting retain their existing delivery times.
No producer waits for another script before delivering urgent attention. No extra
persistent script, cron entry or state directory is introduced. Canonical entity
presentation is embedded with `python3 tools/sync_media_entity_notification.py`.
