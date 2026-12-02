"""Weekly reporting from MetaFusion's compact schema-2 summary only."""


def metafusion_review():
    wrapper = data.get("metafusion") or {"status": "missing"}
    blocks, summaries, coverage, changes = [], [], {}, {}
    total = 0
    problems = []
    try:
        snapshot = wrapper.get("snapshot")
        if wrapper.get("status") != "available":
            raise ValueError(str(wrapper.get("status", "missing")))
        if (not isinstance(snapshot, dict) or type(snapshot.get("schema_version")) is not int
                or snapshot["schema_version"] != 2 or snapshot.get("kind") != "summary"):
            raise ValueError("expected compact schema-2 summary")
        total = snapshot.get("open_count")
        reasons = snapshot.get("open_by_reason")
        groups = snapshot.get("issue_groups")
        gaps = snapshot.get("provider_field_gaps")
        if (type(total) is not int or total < 0 or not isinstance(reasons, dict)
                or any(not isinstance(k, str) or not k or type(v) is not int or v < 0 for k, v in reasons.items())
                or sum(reasons.values()) != total or not isinstance(groups, dict)
                or type(gaps) is not int or not 0 <= gaps <= total):
            raise ValueError("invalid compact findings counts")
        for key, value in groups.items():
            if (not isinstance(key, str) or not isinstance(value, dict)
                    or type(value.get("count")) is not int or value["count"] < 0
                    or not isinstance(value.get("examples"), list)
                    or any(not isinstance(v, str) for v in value["examples"])):
                raise ValueError("invalid compact issue group")
        generated = iso_epoch(snapshot.get("generated_at"))
        run = snapshot.get("run")
        if (not isinstance(run, dict) or run.get("status") not in ("completed", "incomplete")
                or not isinstance(run.get("run_id"), str) or not run["run_id"]):
            raise ValueError("invalid run envelope")
        finished = iso_epoch(run.get("finished_at"))
        if abs(generated - finished) > 300:
            raise ValueError("export and run timestamps disagree")
        changes = run.get("changes", {})
        if (not isinstance(changes, dict)
                or any(not isinstance(k, str) or type(v) is not int or v < 0 for k, v in changes.items())):
            raise ValueError("invalid latest-run change counts")
        if now - min(generated, finished) > 8 * 3600:
            problems.append("Latest findings export is older than eight hours; these counts are historical, not current verification.")
        if run["status"] != "completed":
            problems.append("Latest MetaFusion run is incomplete; these counts do not establish complete coverage.")
        if run.get("unreadable_audits"):
            problems.append("MetaFusion reported unreadable application audits; inspect native reports.")
        summaries = [
            "MetaFusion native findings: " + str(total) + " open; provider field gaps=" + str(gaps) + ".",
            "MetaFusion open reasons: " + safe(json.dumps(reasons, ensure_ascii=False), 1800),
            "MetaFusion export: " + stamp(generated) + "; latest run: " + run["status"] + "; mode: " + safe(run.get("mode", "unknown"), 30) + ".",
            "Latest native run changes: " + safe(json.dumps(changes, ensure_ascii=False), 1500) + ". These are this run's counts, not weekly totals or independently verified recoveries.",
            "Latest run libraries: " + safe(json.dumps(run.get("libraries", {}), ensure_ascii=False), 1500),
            "Latest run field actions: " + safe(json.dumps(run.get("fields_by_action", {}), ensure_ascii=False), 800),
            "Latest artwork-present actions: " + safe(json.dumps(run.get("artwork_present_by_action", {}), ensure_ascii=False), 800),
            "Latest cleanup counts: " + safe(json.dumps(run.get("cleanup", {}), ensure_ascii=False), 800),
            "Enabled operations: " + safe(json.dumps(run.get("enabled_operations", {}), ensure_ascii=False), 1000),
            "MetaFusion producer build: " + safe(json.dumps(run.get("build", {}), ensure_ascii=False), 600),
            "Native issue groups: " + safe(json.dumps(groups, ensure_ascii=False), 2500),
            "Summary counts do not identify every affected item, prove Plex applied an output, or establish a weekly recovery total. MetaFusion owns corrective actions.",
        ]
        extraction_summary, extraction_problem, coverage = metafusion_extraction_review(run)
        summaries.extend(extraction_summary)
        if extraction_problem:
            problems.append(extraction_problem)
        for reason, count in sorted(reasons.items(), key=lambda pair: (-pair[1], pair[0])):
            if not count:
                continue
            group = groups.get(reason, {})
            blocks.append([
                "", "[MetaFusion] " + safe(reason, 120) + " | " + str(count) + " open finding(s)",
                "Finding: Native summary count; per-item details are maintained by MetaFusion.",
                "Action taken: Reported the current native finding count; no media, metadata or artwork was modified.",
                "Recommended next step: " + ("Allow native provider rechecks; review persistent gaps affecting required metadata/artwork."
                    if reason in ("source_missing", "awaiting_provider_episode") else
                    "Review this reason and exact affected items in MetaFusion before taking corrective action."),
                "Reference: native finding examples=" + safe(json.dumps(group.get("examples", [])), 500),
            ])
    except (ValueError, TypeError, KeyError, OverflowError) as error:
        problems = ["Native findings unavailable/unverified: " + safe(error, 200) + ". Await a current compact summary from MetaFusion; no missing or unsupported export is interpreted as a clean result."]
        blocks, coverage, changes, total = [], {}, {}, 0
        summaries = ["MetaFusion findings coverage: UNVERIFIED."]
    if problems:
        blocks.insert(0, ["", "[MetaFusion] COVERAGE UNVERIFIED", " ".join(problems),
            "Recommended next step: Check the producer run and compact findings export; no automatic fix was inferred."])
    return blocks, summaries, total, bool(problems), coverage, changes
