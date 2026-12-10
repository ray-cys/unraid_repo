"""Weekly reporting from MetaFusion's compact schema-2 summary only."""


def metafusion_review():
    wrapper = data.get("metafusion") or {"status": "missing"}
    blocks, summaries, coverage, changes = [], [], {}, {}
    total = actionable = new_actionable = 0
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
        actionable = snapshot.get("actionable_count")
        new_actionable = snapshot.get("new_actionable_count")
        examples = snapshot.get("actionable_examples")
        if (type(actionable) is not int or not 0 <= actionable <= total
                or type(new_actionable) is not int or not 0 <= new_actionable <= actionable
                or not isinstance(examples, list) or len(examples) > 12 or len(examples) > actionable):
            raise ValueError("current compact actionability contract missing or invalid")
        seen = set()
        for item in examples:
            if (not isinstance(item,dict) or not isinstance(item.get("finding_id"),str) or not item["finding_id"]
                    or item["finding_id"] in seen or not isinstance(item.get("title"),str) or not item["title"]
                    or not isinstance(item.get("reason_code"),str) or not item["reason_code"]
                    or item.get("library") is not None and not isinstance(item["library"],str)):
                raise ValueError("invalid actionable title example")
            iso_epoch(item.get("last_checked_at"))
            seen.add(item["finding_id"])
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
        if now - min(generated, finished) > data.get('scheduleConflicts',{}).get('dynamicPolicy',{}).get('freshness',{}).get('metafusion',{}).get('maxAgeSeconds',8*3600):
            problems.append("Latest findings export is older than eight hours; these counts are historical, not current verification.")
        if run["status"] != "completed":
            problems.append("Latest MetaFusion run is incomplete; these counts do not establish complete coverage.")
        if run.get("unreadable_audits"):
            problems.append("MetaFusion reported unreadable application audits; inspect native reports.")
        def readable_counts(value):
            if not isinstance(value, dict):
                return "not supplied"
            entries=[]
            for key, val in sorted(value.items()):
                label=safe(key.replace("_", " "),100)
                if isinstance(val, dict):
                    entries.append(label+" ["+readable_counts(val)+"]")
                elif isinstance(val, (str, int, float, bool)):
                    entries.append(label+"="+safe(str(val).lower() if isinstance(val,bool) else val,180))
            return "; ".join(entries) or "no counts supplied"
        summaries = [
            "MetaFusion native findings: " + str(total) + " open; provider field gaps=" + str(gaps) + ".",
            "MetaFusion open reasons: " + safe("; ".join(k+"="+str(v) for k,v in sorted(reasons.items())), 1800),
            "MetaFusion export: " + stamp(generated) + "; latest run: " + run["status"] + "; mode: " + safe(run.get("mode", "unknown"), 30) + ".",
            "Latest native run changes: " + safe(readable_counts(changes), 1500) + ". These are this run's counts, not weekly totals or independently verified recoveries.",
            "Latest run libraries: " + safe(readable_counts(run.get("libraries", {})), 1500),
            "Latest run field actions: " + safe(readable_counts(run.get("fields_by_action", {})), 800),
            "Latest artwork-present actions: " + safe(readable_counts(run.get("artwork_present_by_action", {})), 800),
            "Latest cleanup counts: " + safe(readable_counts(run.get("cleanup", {})), 800),
            "Summary counts do not identify every affected item, prove Plex applied an output, or establish a weekly recovery total. MetaFusion owns corrective actions.",
        ]
        extraction_summary, extraction_problem, coverage = metafusion_extraction_review(run)
        summaries.extend(extraction_summary)
        if extraction_problem:
            problems.append(extraction_problem)
        summaries.insert(0, "MetaFusion actionable findings: "+str(actionable)+"; new in latest native run="+str(new_actionable)+". Passive provider waits are excluded from attention.")
        grouped = defaultdict(list)
        for item in examples:
            grouped[(item.get("library") or "Library not recorded", item["title"])].append(item)
        for (library,title),items in sorted(grouped.items()):
            counts = Counter(item["reason_code"] for item in items)
            blocks.append(["", "[MetaFusion] "+safe(title,180)+" | "+safe(library,80),
                "Related native findings: "+str(len(items))+"; "+"; ".join(safe(k,100)+"="+str(v) for k,v in sorted(counts.items())),
                "Finding: "+("Episode ordering cannot be resolved safely." if "episode_order_unresolved" in counts else "Plex output differs from the intended result." if "different" in counts else "Native processing requires review."),
                "Action taken: MetaFusion retained these findings; this report performed no corrective action.",
                "Recommended next step: "+("Review the affected series episode ordering in MetaFusion; do not force a mapping." if "episode_order_unresolved" in counts else "Check MetaFusion's native finding and automatic retry result; intervene only if the mismatch or processing failure persists."),
                "Last native check: "+stamp(max(iso_epoch(item["last_checked_at"]) for item in items)),
                "Reference: MetaFusion findings; "+", ".join(safe(item["finding_id"],12) for item in items)])
        if actionable > len(examples):
            blocks.append(["", "[MetaFusion] Additional actionable findings", "Finding: "+str(actionable-len(examples))+" findings exceed the producer example limit.",
                "Recommended next step: Review the remaining actionable queue in MetaFusion; no titles or resolutions were inferred."])
    except (ValueError, TypeError, KeyError, OverflowError) as error:
        problems = ["Native findings unavailable/unverified: " + safe(error, 200) + ". Await a current compact summary from MetaFusion; no missing or unsupported export is interpreted as a clean result."]
        blocks, coverage, changes, total, actionable, new_actionable = [], {}, {}, 0, 0, 0
        summaries = ["MetaFusion findings coverage: UNVERIFIED."]
    if problems:
        blocks.insert(0, ["", "[MetaFusion] COVERAGE UNVERIFIED", " ".join(problems),
            "Recommended next step: Check the producer run and compact findings export; no automatic fix was inferred."])
    return blocks, summaries, actionable, bool(problems), coverage, changes, total, new_actionable
