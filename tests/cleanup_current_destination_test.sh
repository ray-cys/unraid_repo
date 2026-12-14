#!/bin/bash
# Exact native/file identity fixtures; no Docker, library or download actions.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
source "$repo/user_script/sabnzbd_cleanup.sh"
source "$repo/user_script/media_cleanup.sh"
trap - EXIT INT TERM HUP
f=$(mktemp -d /tmp/cleanup-current-destination.XXXXXX);trap 'rm -rf "$f"' EXIT
TMP_DIR="$f";IMPORT_RECEIPT_FILE="$f/receipt.json";SAB_COMPLETE_ROOT="$f";SAB_CONTAINER_COMPLETE_ROOT=/downloads
SONARR_URL=http://fixture;SONARR_API_KEY=fixture;RADARR_URL=http://fixture;RADARR_API_KEY=fixture
mkdir -p "$f/source" "$f/library";printf video >"$f/source/video.mkv";printf current >"$f/library/current.mkv"
SONARR_LIBRARY_ROOTS="$f/library";SONARR_IMPORT_PATH_MAPS="/library|$f/library";RADARR_LIBRARY_ROOTS="$f/library";RADARR_IMPORT_PATH_MAPS="$SONARR_IMPORT_PATH_MAPS"
source "$repo/tools/cleanup_destination_reconciliation.sh"
awk '/^verify_durable_import_receipt\(\) \{/{on=1} /^verify_policy_disposition\(\) \{/{exit} on{print}' "$repo/user_script/media_cleanup.sh" >"$f/current.sh"
source "$f/current.sh"
awk '/^resolve_imported_path\(\) \{/{on=1} /^newest_path_mtime\(\) \{/{exit} on{print}' "$repo/user_script/media_cleanup.sh" >"$f/resolver.sh"
source "$f/resolver.sh"
fixture_job='{"nzo_id":"abc-123","name":"Show","storage":"/downloads/source","completed":123,"category":"tv"}'
make_receipt(){
 jq -n --argjson job "$fixture_job" '{version:1,receipts:{"Sonarr:abc-123":{app:"Sonarr",downloadId:"abc-123",conflict:false,sab:$job,targets:{one:{kind:"episode",targetId:11,parentId:1,fileId:21,parentExternalId:1001,seasonNumber:1,episodeNumber:1,pathAtImport:"/library/old.mkv",droppedPath:"/downloads/source/video.mkv",importedAt:1000}}}}}' >"$IMPORT_RECEIPT_FILE"
}
make_receipt
native_target='{"id":11,"seriesId":1,"seasonNumber":1,"episodeNumber":1,"hasFile":true,"episodeFileId":22}'
native_file='{"id":22,"seriesId":1,"path":"/library/current.mkv","size":7,"dateAdded":"1970-01-01T00:33:20Z"}'
native_parent='{"id":1,"tvdbId":1001}'
native_preview='[]'
orphan_has_live_reference(){ return 1; }
arr_get(){
 case "$1" in */manualimport) printf '%s' "$native_preview" >"$3";;*/episode/11|*/movie/100) printf '%s' "$native_target" >"$3";;*/episodefile/22|*/moviefile/32) printf '%s' "$native_file" >"$3";;*/series/1|*/movie/100-parent) printf '%s' "$native_parent" >"$3";;*) return 1;;esac
}
verify(){ verify_durable_import_receipt Sonarr abc-123 "$f/source" "$f/proof.json" "$fixture_job"; }
hold(){ if verify;then echo 'Unsafe changed-file proof accepted';exit 1;fi; }
verify
jq -e '.destinationReconciled==true and .importReceipt.targets.one.fileId==21 and .currentTargets[0].fileId==22' "$f/proof.json" >/dev/null
cleanup_current_targets_still_valid "$f/proof.json"
native_target=$(jq '.episodeFileId=23' <<<"$native_target")
if cleanup_current_targets_still_valid "$f/proof.json";then exit 1;fi
native_target=$(jq '.episodeFileId=22|.seriesId=2' <<<"$native_target");hold
native_target=$(jq '.seriesId=1' <<<"$native_target")
native_file=$(jq 'del(.dateAdded)' <<<"$native_file");hold
native_file=$(jq '.dateAdded="1970-01-01T00:00:01Z"' <<<"$native_file");hold
native_file=$(jq '.dateAdded="1970-01-01T00:33:20Z"' <<<"$native_file")
native_parent=$(jq '.tvdbId=9999' <<<"$native_parent");hold
native_parent=$(jq '.tvdbId=1001' <<<"$native_parent")
printf extra >"$f/source/unaccounted.mkv";hold;rm "$f/source/unaccounted.mkv"
printf sample >"$f/source/sample.mkv";hold;rm "$f/source/sample.mkv"
ln -s "$f/library/current.mkv" "$f/source/linked.mkv";hold;rm "$f/source/linked.mkv"
mv "$f/library/current.mkv" "$f/library/away";hold;mv "$f/library/away" "$f/library/current.mkv"
native_target=$(jq '.hasFile=false' <<<"$native_target");hold
native_target=$(jq '.hasFile=true' <<<"$native_target")
verify
# Collision names require a complete exact native preview, never suffix guessing.
mv "$f/source/video.mkv" "$f/source/video.1.mkv"
native_preview='[{"path":"/downloads/source/video.1.mkv","size":5,"series":{"id":1,"tvdbId":1001},"episodes":[{"id":11}],"downloadId":null,"rejections":[{"reason":"notCustomFormatUpgrade"}]}]'
verify
jq -e '.sourcePreview[0].rejectionReasons==["notCustomFormatUpgrade"]' "$f/proof.json" >/dev/null
cleanup_current_targets_still_valid "$f/proof.json"
preview_saved=$native_preview
native_preview=$(jq '.[0].rejections=[]' <<<"$preview_saved");hold
if cleanup_current_targets_still_valid "$f/proof.json";then exit 1;fi
native_preview=$(jq '.[0].episodes[0].id=12' <<<"$preview_saved");hold
native_preview=$(jq '.[0].downloadId="another-job"' <<<"$preview_saved");hold
native_preview=$(jq '.[0].size=999' <<<"$preview_saved");hold
native_preview=$preview_saved
printf extra >"$f/source/another.mkv";hold;rm "$f/source/another.mkv"
orphan_has_live_reference(){ return 0; };hold
orphan_has_live_reference(){ return 1; }
verify
mv "$f/source/video.1.mkv" "$f/source/video.mkv";native_preview='[]'
# Movie replacement uses exact TMDb identity and the same temporal/source proof.
fixture_job=$(jq '.category="movies"' <<<"$fixture_job")
jq --argjson job "$fixture_job" '.receipts={"Radarr:abc-123":(.receipts["Sonarr:abc-123"]+{app:"Radarr",sab:$job,targets:{one:{kind:"movie",targetId:100,parentId:100,fileId:31,parentExternalId:999,pathAtImport:"/library/old.mkv",droppedPath:"/downloads/source/video.mkv",importedAt:1000}}})}' "$IMPORT_RECEIPT_FILE" >"$f/new";mv "$f/new" "$IMPORT_RECEIPT_FILE"
native_target='{"id":100,"tmdbId":999,"hasFile":true,"movieFileId":32}'
native_file='{"id":32,"movieId":100,"path":"/library/current.mkv","size":7,"dateAdded":"1970-01-01T00:33:20Z"}'
verify_durable_import_receipt Radarr abc-123 "$f/source" "$f/movie-proof.json" "$fixture_job"
cleanup_current_targets_still_valid "$f/movie-proof.json"
jq -e '.currentTargets[0].kind=="movie" and .currentTargets[0].parentExternalId==999' "$f/movie-proof.json" >/dev/null
echo 'Exact Sonarr/Radarr replacements reconcile; stale IDs, dates, source extras, symlinks, absent media and final target changes remain protected'

awk '/^verify_download_cleanup_proof\(\) \{/{on=1} /^# A malformed\//{exit} on{print}' "$repo/user_script/media_cleanup.sh" >"$f/wrapper.sh"
# Stop immediately after the wrapper instead of sourcing any workflow entry.
sed -n '1,/^}/p' "$f/wrapper.sh" >"$f/wrapper-only.sh"
source "$f/wrapper-only.sh"
verify_arr_import(){ return 12; }
verify_durable_import_receipt(){ return 13; }
rc=0;verify_download_cleanup_proof Sonarr abc-123 "$f/source" "$f/test.json" "$fixture_job" || rc=$?
[[ "$rc" == 13 ]]
echo 'Current-file proof failures retain their correct source-accounting classification'

# Advisory handoffs explain a hold but never authorize disposal, even when they
# report a native non-upgrade. Exact job binding and freshness are mandatory.
CLEANUP_HANDOFF_FILE="$f/handoff.json"
jq -n --argjson job "$fixture_job" --argjson now "$(date +%s)" '{schema:1,authority:"report-only",downloads:{"abc-123":{schema:1,authority:"report-only",app:"Sonarr",downloadId:"abc-123",checkedAt:$now,sab:$job,status:"preserved_importable",reason:"Native preview remains importable; downloaded copy preserved"}}}' >"$CLEANUP_HANDOFF_FILE"
cleanup_handoff_reason Sonarr abc-123 "$fixture_job"
[[ "$POLICY_PROOF_REASON" == *'remains importable'* ]]
! cleanup_handoff_reason Radarr abc-123 "$fixture_job"
verify_arr_import(){ return 11; };verify_durable_import_receipt(){ return 11; };verify_policy_disposition(){ return 11; }
rc=0;verify_download_cleanup_proof Sonarr abc-123 "$f/source" "$f/held.json" "$fixture_job" || rc=$?
[[ "$rc" == 11 ]]
echo 'Exact advisory handoff explains preservation and supplies no disposal authority'
