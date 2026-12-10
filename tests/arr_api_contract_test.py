"""Offline contract selection, unknown APIs, schemas and dynamic tag preservation."""
from pathlib import Path
import os, subprocess, tempfile
r=Path(__file__).resolve().parents[1]
cleanup=(r/'user_script/media_cleanup.sh').read_text()
a=cleanup.index('mc_arr() (\n')+len('mc_arr() (\n'); b=cleanup.index('\nmain "$@"\n',a)
with tempfile.TemporaryDirectory() as t:
 p=Path(t)
 (p/'transports.sh').write_text(cleanup[cleanup.index('sab_get() {'):cleanup.index('fetch_sab_history() {')])
 (p/'cleanup.sh').write_text(cleanup[:cleanup.index('\n# MODULE: ARR')]+ '\n'+cleanup[a:b])
 code=r'''
source "$2/tools/arr_api_contract.sh"
work="$1"
fixture_identity=old
arr_contract_identity(){ jq -nc --arg id "$fixture_identity" '{id:$id,image:"sha256:fixture"}'; }
printf '{"current":"v5","deprecated":["v3"]}' >"$work/info"
printf '{"version":"5.0.0.3041"}' >"$work/status"
arr_contract_get(){
 printf '%s\n' "$1" >>"$work/reads"
 case "$1" in */api) cp "$work/info" "$3";;*/api/v5/system/status|*/api/v3/system/status) cp "$work/status" "$3";;*) return 1;;esac
}
arr_contract_cached Sonarr http://fixture secret "$work" "$work/Sonarr-contract.json"
jq -e '.selected=="v5" and .advertised=="v5"' "$work/Sonarr-contract.json" >/dev/null
[[ $(wc -l <"$work/reads") == 2 ]]
arr_contract_cached Sonarr http://fixture secret "$work" "$work/Sonarr-contract.json"
[[ $(wc -l <"$work/reads") == 2 ]]
fixture_identity=new
for cache in "$work"/arr-contract-*.json;do jq '.checkedAt=0' "$cache" >"$work/expired";mv "$work/expired" "$cache";done
arr_contract_cached Sonarr http://fixture secret "$work" "$work/Sonarr-contract.json"
jq -e '.containerIdentity.id=="new"' "$work/Sonarr-contract.json" >/dev/null
[[ $(wc -l <"$work/reads") == 4 ]]
arr_contract_assert_current Sonarr http://fixture/api/v5 secret "$work"
printf '{"version":"5.1.0"}' >"$work/status"
if arr_contract_assert_current Sonarr http://fixture/api/v5 secret "$work";then exit 1;fi
printf '{"current":"v99","deprecated":[]}' >"$work/info"
arr_contract_discover Sonarr http://fixture secret "$work" "$work/future"
jq -e '.selected=="v5" and .advertised=="v99"' "$work/future" >/dev/null
if arr_contract_url Sonarr http://fixture/api/v99 /queue;then exit 1;fi
if arr_contract_write_allowed Sonarr http://fixture/api/v99 PUT /series/1;then exit 1;fi
arr_contract_write_allowed Sonarr http://fixture/api/v5 PUT /series/1
if arr_contract_write_allowed Sonarr http://fixture/api/v5 DELETE /episodefile/1;then exit 1;fi
[[ $(arr_contract_url Sonarr http://fixture/api/v5 '/api/v3/episode?seriesId=1&includeEpisodeFile=true') == 'http://fixture/api/v5/episode?seriesId=1&includeSubresources=EpisodeFile' ]]
[[ $(arr_contract_url Sonarr http://fixture/api/v5 '/api/v3/queue?includeSeries=true&includeEpisode=true') == 'http://fixture/api/v5/queue?includeSubresources=Series&includeSubresources=Episodes' ]]
printf '{"tags":[1,42]}' >"$work/object"
printf '[{"id":1,"label":"hd"},{"id":42,"label":"my-future-tag"},{"id":3,"label":"retirement-pending"}]' >"$work/tags"
arr_contract_tags_allow "$work/object" "$work/tags" "$(arr_contract_protected_labels)"
printf '{"tags":[1,42,3]}' >"$work/object"
if arr_contract_tags_allow "$work/object" "$work/tags" "$(arr_contract_protected_labels)";then exit 1;fi
printf '{"tags":[100]}' >"$work/object"
if arr_contract_tags_allow "$work/object" "$work/tags" "$(arr_contract_protected_labels)";then exit 1;fi
printf '<html>login</html>' >"$work/invalid"
if arr_contract_validate Sonarr /queue "$work/invalid" 2>/dev/null;then exit 1;fi
# Native v5 exclusions are paginated; preserve actual objects, reject drift.
arr_contract_get(){
 case "$1" in
  *page=1*) printf '{"totalRecords":3,"records":[{"id":1},{"id":2}]}' >"$3";;
  *page=2*) printf '{"totalRecords":3,"records":[{"id":3}]}' >"$3";;
  *) return 1;;esac
}
printf '{"totalRecords":3,"records":[]}' >"$work/exclusions"
arr_contract_normalize_read Sonarr http://fixture/api/v5 secret /importlistexclusion "$work/exclusions" "$work"
jq -e 'type=="array" and map(.id)==[1,2,3]' "$work/exclusions" >/dev/null
arr_contract_get(){ printf '{"totalRecords":4,"records":[{"id":1}]}' >"$3"; }
printf '{"totalRecords":3,"records":[]}' >"$work/exclusions"
if arr_contract_normalize_read Sonarr http://fixture/api/v5 secret /importlistexclusion "$work/exclusions" "$work";then exit 1;fi
source "$2/tools/media_health_review.sh"
printf '{"records":[{"id":44,"seriesId":10,"downloadId":"pack-exact","episodeIds":[11,12],"episodes":[{"id":11,"seriesId":10,"seasonNumber":1,"episodeNumber":1,"episodeFileId":9},{"id":12,"seriesId":10,"seasonNumber":1,"episodeNumber":2,"episodeFileId":0}]}]}' >"$work/pack"
media_queue_ledger_records Sonarr "$work/pack" | jq -se 'map(.episodeId)==[11,12] and .[0].episode.episodeFileId==9 and .[1].episode.episodeFileId==0' >/dev/null
jq '.records[0].episodeIds=[11,11]' "$work/pack" >"$work/invalid-pack"
media_queue_ledger_records Sonarr "$work/invalid-pack" | jq -se 'all(.[];.episodeId==null and .episode==null)' >/dev/null
source "$1/cleanup.sh"
APP_CONTEXT=SONARR;VERIFY_RUNTIME_DIR="$work";RUNTIME_DIR="$work"
PLEX_DELETED_SEASON_TAG=plex-deleted-season;PLEX_DELETED_SERIES_TAG=plex-deleted-series;PLEX_DELETED_MOVIE_TAG=plex-deleted
SONARR_RETIREMENT_PENDING_TAG=retirement-pending;RADARR_RETIREMENT_PENDING_TAG=retirement-pending
api_get_json_uncached(){ case "$1" in
 /api/v3/tag) cat "$work/tags";;
 /api/v3/series/10) printf '{"id":10,"title":"Fresh title","monitored":true,"tags":[1,42,3],"qualityProfileId":99,"seasons":[{"seasonNumber":1,"monitored":true}]}' ;;
 *) return 1;;esac; }
# Planning used obsolete ordinary tag 88; user added 42 and removed 88 before
# dispatch. Only managed tag 3 is intentionally cleared. All other config fresh.
payload='{"id":10,"title":"Stale title","monitored":false,"tags":[1,88],"qualityProfileId":1,"seasons":[{"seasonNumber":1,"monitored":false}]}'
arr_rebase_managed_tags /api/v3/series/10 "$payload" >"$work/rebased"
jq -e '.tags==[1,42] and .qualityProfileId==99 and .title=="Fresh title" and .monitored==false and .seasons[0].monitored==false' "$work/rebased" >/dev/null
ARR_VERIFY_MANAGED_TAG_IDS='[3]'
printf '{"id":10,"monitored":false,"tags":[1,42,77],"seasons":[{"seasonNumber":1,"monitored":false}]}' >"$work/actual"
arr_expected_fields_match_strict "$work/rebased" "$work/actual" 10
jq '.tags+=[3]' "$work/actual" >"$work/bad"
if arr_expected_fields_match_strict "$work/rebased" "$work/bad" 10;then exit 1;fi
jq '.tags=[1]' "$work/actual" >"$work/bad"
if arr_expected_fields_match_strict "$work/rebased" "$work/bad" 10;then exit 1;fi
# Exercise both real cleanup transport wrappers: SAB keeps its own schema;
# Arr validates its response using the selected adapter, never SAB variables.
source "$work/transports.sh"
SAB_URL=http://sab;SAB_API_KEY=fixture;SONARR_URL=http://sonarr;RADARR_URL=http://radarr
mc_arr_contract_root(){ printf 'http://sonarr/api/v5'; }
run_curl(){
 local output="" previous="" arg
 for arg in "$@";do [[ "$previous" != -o ]] || output="$arg";previous="$arg";done
 printf '%s' "$transport_response" >"$output"
}
transport_response='{"queue":{"slots":[]}}'
sab_get queue "$work/sab-result"
transport_response='{"records":[],"totalRecords":0}'
arr_get http://sonarr/api/v3/queue fixture "$work/arr-result"
transport_response='{"wrong":"queue shape"}'
if arr_get http://sonarr/api/v3/queue fixture "$work/arr-result";then exit 1;fi
printf '[PASS] Known contract discovery; version change blocks writes; future APIs refused; new ordinary tags pass; fresh merge preserves user tag additions/removals and unrelated configuration\n'
'''
 subprocess.run([os.environ.get('BASH_BIN','/opt/homebrew/bin/bash'),'-euo','pipefail','-c',code,'fixture',t,str(r)],check=True)
