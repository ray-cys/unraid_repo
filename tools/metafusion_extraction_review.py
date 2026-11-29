"""Present native output coverage without turning a sample into a full audit."""


def metafusion_extraction_review(run):
    if "extraction_coverage" not in run:
        return ["MetaFusion extraction coverage: not exported by this producer; no complete-output verification inferred."], None, {}
    coverage = run["extraction_coverage"]
    if not isinstance(coverage, dict):
        return [], "MetaFusion extraction coverage is invalid; other native findings retained.", {}
    if not coverage:
        return ["MetaFusion extraction coverage: no library coverage supplied in this run; targeted/skipped work is not a full inventory audit."], None, {}
    summary = []
    valid = {}
    invalid = 0
    for library, entry in sorted(coverage.items()):
        if not isinstance(library, str) or not isinstance(entry, dict):
            invalid += 1
            continue
        if not all(isinstance(entry.get(group), dict) and all(
            isinstance(key, str) and type(value) is int and value >= 0
            for key, value in entry[group].items()
        ) for group in ("fields", "posters")) or not all(
            type(entry.get(key)) is int and entry[key] >= 0
            for key in ("unknown_child_inventories", "managed_files_sampled")
        ):
            invalid += 1
            continue
        valid[library] = entry
        fields, posters = entry["fields"], entry["posters"]
        label = safe(library, 180)
        def states(values):
            labels = {"verified": "current native evidence", "previously_verified": "previously verified",
                      "source_missing": "provider value unavailable", "local_missing": "managed file missing/empty",
                      "deferred": "deferred", "policy_protected": "policy protected", "never_checked": "never checked"}
            return "; ".join(labels.get(key, "unrecognized native state " + safe(key, 80)) + "=" + str(value)
                             for key, value in sorted(values.items())) or "no output counts supplied"
        summary.append("MetaFusion " + label + " metadata-output coverage: " + states(fields) + ".")
        summary.append("MetaFusion " + label + " poster-output coverage: " + states(posters) +
                       "; managed files sampled=" + str(entry["managed_files_sampled"]) +
                       "; unknown child inventories=" + str(entry["unknown_child_inventories"]) + ".")
    if valid:
        summary += [
            "Coverage counts describe configured outputs, not unique titles. Previously verified outputs were not necessarily checked this run; policy-protected and deferred outputs are not processing failures.",
            "Managed-file coverage uses a rotating native sample, not a complete filesystem scan. Local file presence does not establish Plex image selection. In Kometa mode metadata-output evidence concerns generated output; Plex readback is reported separately.",
        ]
    warning = "MetaFusion extraction coverage has " + str(invalid) + " invalid library record(s); valid coverage and findings retained." if invalid else None
    return summary, warning, valid
