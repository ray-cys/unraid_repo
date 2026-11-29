"""Read-only weekly adapter for optional schema-1 MetaFusion Plex observations.

Embedded in media_metadata_audit's existing Python reporter. The enclosing
reporter supplies safe(), stamp(), iso_epoch(), now, cutoff and saved.
"""


def metafusion_event_key(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


def metafusion_delivery_ledger(name):
    ledger = saved.get(name, {})
    if not isinstance(ledger, dict) or any(
        not isinstance(key, str) or not re.fullmatch("[a-f0-9]{64}", key)
        or type(at) is not int or not 0 < at <= now + 300 for key, at in ledger.items()
    ):
        raise ValueError("invalid MetaFusion delivery tracking; original state retained")
    return {key: at for key, at in ledger.items() if at >= now - 45 * 86400}


def metafusion_bound_ledger(ledger, updates, maximum):
    merged = {**ledger, **updates}
    kept = dict(sorted(merged.items(), key=lambda item: (item[1], item[0]), reverse=True)[:maximum])
    return kept, max(0, len(merged) - len(kept))


def metafusion_readback_identity(row):
    return tuple(str(row.get(k, "")) for k in (
        "server_id", "library_uuid", "plex_rating_key", "output_root",
        "output", "written_at", "checked_at",
    ))


def metafusion_readback_review(run, histories):
    since = max(cutoff, saved.get("lastReportAt", 0) + 1)
    ledger = metafusion_delivery_ledger("metafusionReadbackDelivered")
    updates = {}
    confirmed_keys = set()
    runs = {r["run_id"]: r for r in histories}
    runs[run["run_id"]] = run
    observations = {}
    invalid = 0
    available_runs = 0
    missing_runs = 0
    conflicts = set()
    for source in sorted(runs.values(), key=lambda value: value["finished_at"]):
        published = iso_epoch(source["finished_at"])
        if published < cutoff:
            continue
        if "plex_readback" not in source:
            missing_runs += int(published >= since)
            continue
        available_runs += 1
        rows = source["plex_readback"]
        if not isinstance(rows, list):
            invalid += 1
            continue
        for row in rows:
            try:
                if not isinstance(row, dict) or not all(
                    isinstance(row.get(k), str) and row[k]
                    for k in ("output", "observed", "written_at", "checked_at")
                ):
                    raise ValueError("invalid observation")
                written = iso_epoch(row["written_at"])
                checked = iso_epoch(row["checked_at"])
                if written > checked + 300 or checked > published + 300:
                    raise ValueError("inconsistent observation timestamps")
                if row.get("next_eligible_at") is not None:
                    iso_epoch(row["next_eligible_at"], future=True)
                for key in ("server_id", "library_uuid", "plex_rating_key", "output_root"):
                    if not isinstance(row.get(key), (str, int)) or isinstance(row[key], bool) or not str(row[key]).strip():
                        raise ValueError("invalid exact identity")
                sequence = row.get("sequence")
                if sequence is not None and (type(sequence) is not int or sequence <= 0):
                    raise ValueError("invalid native observation sequence")
                # A durable outbox can publish an OLD check in a NEW run. For
                # sequenced records delivery identity replaces the check-age filter.
                if sequence is None and checked < since:
                    continue
                identity = metafusion_readback_identity(row) + (sequence,)
                if identity in observations and observations[identity]["observed"] != row["observed"]:
                    conflicts.add(identity)
                observations[identity] = dict(row, checkedEpoch=checked, publishedEpoch=published)
            except (ValueError, TypeError, OverflowError):
                invalid += 1
    for identity in conflicts:
        observations[identity]["observed"] = "conflicting_observations"
    invalid += len(conflicts)
    counts = {"confirmed": 0, "different": 0, "unverifiable": 0, "unknown": 0}
    details = []
    historical = 0
    for identity, row in sorted(observations.items(), key=lambda item: (-item[1]["publishedEpoch"], -item[1]["checkedEpoch"], item[1]["output"])):
        outcome = row["observed"]
        event = metafusion_event_key([identity, outcome])
        if event in ledger:
            continue
        updates[event] = now
        if outcome == "confirmed":
            confirmed_keys.add(metafusion_event_key(metafusion_readback_identity(row)))
        historical += int(row["checkedEpoch"] < since)
        counts[outcome if outcome in counts else "unknown"] += 1
        interpretation = {
            "confirmed": "Plex readback matched this exact output at its recorded check time; this does not certify other outputs or imply an earlier incident.",
            "different": "Plex exposed a different value or artwork selection. MetaFusion retains this output for its native eligible retry.",
            "unverifiable": "The check did not establish whether this output reached Plex; it is not a confirmed mismatch.",
        }.get(outcome, "Unrecognized/conflicting readback outcome retained for review; no success or recovery inferred.")
        details.append([
            "", "[MetaFusion] PLEX READBACK | " + safe(outcome, 80),
            "Library: " + safe(row.get("library") or "unknown", 180) + "; item: " + safe(row.get("title") or "use exact Plex ID", 220),
            "Identity: server=" + safe(row.get("server_id") or "unknown", 120) + "; library UUID=" + safe(row.get("library_uuid") or "unknown", 120) + "; Plex=" + safe(row.get("plex_rating_key") or "unknown", 50) + "; season=" + safe(row.get("season_number"), 20),
            "Output: " + safe(row["output"], 1000) + "; output root: " + safe(row.get("output_root") or "not supplied", 500),
            "Written: " + stamp(iso_epoch(row["written_at"])) + "; checked: " + stamp(row["checkedEpoch"]) + "; published run: " + stamp(row["publishedEpoch"]) + "; native sequence: " + safe(row.get("sequence", "not supplied"), 40),
            "Next eligible native retry: " + (stamp(iso_epoch(row["next_eligible_at"], future=True)) if row.get("next_eligible_at") else "not scheduled by this observation"),
            interpretation,
        ])
        if row["checkedEpoch"] < since:
            details[-1].append("Historical check newly published from the durable outbox; this is not current Plex verification.")
    capability = "available" if "plex_readback" in run else "not exported by latest producer"
    if run.get("mode") == "plex":
        capability = "not applicable to native Plex mode; direct-write verification is reported separately"
    summary = [
        "MetaFusion Plex readback: " + capability + "; newly reviewed recorded checks=" + str(sum(counts.values())) +
        "; confirmed=" + str(counts["confirmed"]) + "; different=" + str(counts["different"]) +
        "; unverifiable=" + str(counts["unverifiable"]) + "; unknown=" + str(counts["unknown"]) + "; historical checks newly published=" + str(historical) + ".",
        "Readback coverage: " + str(available_runs) + " retained run(s) export observations; " + str(missing_runs) +
        " older run(s) have no readback field. Empty/missing observations do not prove every output reached Plex or that no first check is pending.",
        "Readback confirmations include first-time successes; only recently_resolved findings count as incident recoveries. Exact observation details are retained in the full weekly report.",
    ]
    warning = None
    if invalid or counts["unknown"]:
        warning = "Plex readback coverage unverified: invalid records/collections=" + str(invalid) + "; unknown outcomes=" + str(counts["unknown"]) + ". Other valid findings and observations were retained."
    stats = dict(counts, exported="plex_readback" in run, recordedChecks=sum(counts.values()), invalid=invalid,
                 historicalChecks=historical,runsWithObservationsField=available_runs, legacyRunsWithoutField=missing_runs)
    return details, summary, warning, stats, updates, confirmed_keys
