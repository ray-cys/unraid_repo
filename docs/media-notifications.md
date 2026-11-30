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
