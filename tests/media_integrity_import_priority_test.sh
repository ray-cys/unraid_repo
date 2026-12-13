#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd);source "$repo/tools/media_integrity_imports.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
STATE_DIR=$f;TMP_DIR=$f/tmp;mkdir -p "$f/state" "$TMP_DIR"
STATE_EXPORT_LOCK=$f/export;RECOVERY_DEADLINE=0;INTEGRITY_IMPORT_RECEIPTS=$f/imports.json
MEDIA_HOST_ROOT=/media;INTEGRITY_LIBRARY_OWNERS='[{"source":"sonarr","native":"/data/series","host":"/media/series"}]'
printf '{"schema":1,"files":{}}' >"$TMP_DIR/state.json"
now=$(date +%s)
jq -n --argjson now "$now" '{version:1,receipts:{r:{app:"Sonarr",downloadId:"exact",conflict:false,targets:{t:{kind:"episode",fileId:4,parentId:2,targetId:1,pathAtImport:"/data/series/Show/old-name.mkv",importedAt:($now-1000)}}}}}' >"$INTEGRITY_IMPORT_RECEIPTS"
integrity_native_relative(){ printf '%s\n' "${2#/data/}"; }
integrity_scope_allows(){ [[ "$1" == series/* ]]; }
recovery_connection(){ return 0; }
mode=good
recovery_api(){
 RECOVERY_HTTP=200
 case "$2" in
 /episode/1) if [[ "$mode" == changed ]];then printf '{"id":1,"seriesId":2,"episodeFileId":99}';else printf '{"id":1,"seriesId":2,"episodeFileId":4}';fi;;
 /episodefile/4) printf '{"id":4,"seriesId":2,"path":"/data/series/Show/renamed.mkv"}';;
 *) return 1;;esac >"$3"
}
integrity_import_refresh
jq -e '.candidateCount==1 and .requests["Sonarr:4"].status=="ready" and .requests["Sonarr:4"].path=="series/Show/renamed.mkv"' "$f/state/import-priority.json" >/dev/null
printf '{"paths":["series/Other/replacement.mkv"],"evidencePaths":[]}' >"$TMP_DIR/recovery-schedule.json"
integrity_import_plan
jq -e '(.paths|length)==2 and .deepPriority==["series/Other/replacement.mkv"] and .newImports["series/Show/renamed.mkv"].fileId==4' "$TMP_DIR/recovery-schedule.json" >/dev/null
# A successful exact file is removed from pending work; repeated receipts cannot
# endlessly redispatch the same import or refresh sample evidence timestamps.
jq -n --argjson now "$now" '{schema:1,files:{p:{sample:{verifiedAt:($now-10)},importSource:{app:"Sonarr",fileId:4,importedAt:($now-1000)},importSampleVerifiedAt:$now}}}' >"$TMP_DIR/state.json"
integrity_import_refresh
jq -e '.candidateCount==0 and (.requests|length)==0' "$f/state/import-priority.json" >/dev/null
# A different current native file ID supersedes the old receipt without a scan,
# mutation, inferred import, or automatic replacement.
printf '{"schema":1,"files":{}}' >"$TMP_DIR/state.json";mode=changed
integrity_import_refresh
jq -e '.requests["Sonarr:4"].status=="superseded"' "$f/state/import-priority.json" >/dev/null
integrity_import_refresh
jq -e '.candidateCount==0' "$f/state/import-priority.json" >/dev/null
printf 'Exact native target/file/parent IDs, renamed paths, sample-only dispatch, durable completion and superseded import receipts passed\n'
