# Read-only inspection of saved state; never treats API absence as media absence.
mc_state_retention_inspect() {
    local app="${1:-all}" root="${MC_ROOT:-/mnt/vault/cloud/logs/script/media_cleanup}" file now days="${MC_STATE_PRUNE_ABSENT_DAYS:-14}"
    [[ "$app" == all || "$app" == sonarr || "$app" == radarr ]] || return 2
    now=$(date +%s)
    for file in "$root/state/arr/sonarr-state.json" "$root/state/arr/radarr-state.json";do
      [[ "$app" == all || "${file##*/}" == "$app-state.json" ]] || continue
      [[ -f "$file" && ! -L "$file" ]] || { printf 'Saved state unavailable: %s\n' "${file##*/}" >&2;return 1; }
      jq --argjson now "$now" --argjson days "$days" --arg app "${file##*/}" '
        . as $s|[(.episodes // .movies // {})|to_entries[]|
          (.value.seriesId // .key|tostring) as $parent|
          {id:.key,parentId:$parent,absentSince:(.value.absentFromArrEpoch // 0),
           ageDays:(if (.value.absentFromArrEpoch // 0)>0 then (($now-.value.absentFromArrEpoch)/86400|floor) else 0 end),
           disposition:(if $s.sidecarManifests[$parent]!=null then "protected_sidecar_manifest"
             elif (.value.absentFromArrEpoch // 0)<=0 then "present_or_absence_unproven"
             elif .value.absentFromArrEpoch>$now-$days*86400 then "retention_hold" else "age_and_manifest_checks_passed" end)}] as $rows|
        {schema:1,application:$app,readOnly:true,retentionDays:$days,records:($rows|length),
         counts:($rows|group_by(.disposition)|map({key:.[0].disposition,value:length})|from_entries),
         shown:([$rows[]]|length|if .>200 then 200 else . end),items:($rows|sort_by(.absentSince,.id)|.[:200]),
         nextStep:"Scheduled pruning requires a fresh complete Arr catalogue; pending action journals remain separate and are never removed by this command"}' "$file" || return 1
    done
}
