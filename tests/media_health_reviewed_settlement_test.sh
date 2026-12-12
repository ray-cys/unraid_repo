#!/usr/bin/env bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source <(awk '/^# LOCK$/{exit}{print}' "$repo/user_script/media_health_monitor.sh")
trap - EXIT INT TERM HUP
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;START_TIME=$(date +%s)
SONARR_QUEUE=$f/sonarr;RADARR_QUEUE=$f/radarr;SAB_QUEUE=$f/queue;SAB_HISTORY=$f/history
mkdir "$f/downloads"
printf 'video' >"$f/downloads/episode.mkv";touch -d '2020-01-01' "$f/downloads/episode.mkv"
printf '{"records":[]}' >"$SONARR_QUEUE";cp "$SONARR_QUEUE" "$RADARR_QUEUE";printf '{"queue":{"slots":[]}}' >"$SAB_QUEUE"
jq -n --arg path "$f/downloads" '{history:{slots:[{nzo_id:"source",name:"Release",storage:$path,category:"tv",status:"Completed",completed:1000}]}}' >"$SAB_HISTORY"
jq -n '{issues:{"SAB:source":{active:true,signature:("a"*64),ackId:"111111111111",firstSeen:1,title:"Release",classification:"SAB_STRANDED_MEDIA"},"FLOW:DOWNLOAD:old":{active:true,signature:("b"*64),ackId:"222222222222",firstSeen:1,title:"Episode",classification:"DOWNLOAD_FLOW_IMPORT_MISSING"},"Sonarr:history:failure":{active:true,signature:("c"*64),ackId:"333333333333",firstSeen:1,title:"Old event",classification:"ARR_DOWNLOAD_FAILED_HISTORY"},"Sonarr:service-api":{active:true,signature:("d"*64),firstSeen:1,classification:"SERVICE_API_UNAVAILABLE"}},downloadLedger:{old:{id:"old",app:"Sonarr",release:"Release",sabCompletedAt:1000,targets:{}},source:{id:"source",app:"Sonarr"}},monitor:{notification:{outbox:{old:{issueKey:"SAB:source"},service:{issueKey:"Sonarr:service-api"}}}}}' >"$STATE_FILE"
settlement_collect_native(){ return 0; };sab_category_root(){ printf '%s' "$f"; };resolve_sab_path(){ printf '%s' "$f/downloads"; }
log(){ :; };save_state(){ [[ "${fail_save:-false}" != true ]] || return 1;mv "$1" "$STATE_FILE"; }
settle_reviewed_notices
manifest="$STATE_DIR/reports/reviewed-settlement-preview.json"
jq -e '(.records|length)==3 and (.skipped|length)==0' "$manifest" >/dev/null
jq -e '.issues["SAB:source"].active==true and .monitor.reviewedNotices==null' "$STATE_FILE" >/dev/null
# Any native job becoming active invalidates the reviewed plan.
printf '{"records":[{"downloadId":"old"}]}' >"$SONARR_QUEUE"
if settle_reviewed_notices --execute --manifest "$manifest" --confirm-count 3 --reason 'User verified settled';then exit 1;fi
jq -e '.issues["FLOW:DOWNLOAD:old"].active==true' "$STATE_FILE" >/dev/null
printf '{"records":[]}' >"$SONARR_QUEUE"
# A file metadata change after preview also vetoes execution.
printf 'changed' >>"$f/downloads/episode.mkv"
if settle_reviewed_notices --execute --manifest "$manifest" --confirm-count 3 --reason 'User verified settled';then exit 1;fi
touch -d '2020-01-01' "$f/downloads/episode.mkv";settle_reviewed_notices
settle_reviewed_notices --execute --manifest "$manifest" --confirm-count 3 --reason 'User verified settled'
jq -e '.issues["SAB:source"].active==false and .issues["FLOW:DOWNLOAD:old"].active==false and .issues["Sonarr:service-api"].active==true and .downloadLedger.old.manuallyDismissedAt>0 and (.downloadLedger.old.arrImportedAt // 0)==0 and .monitor.notification.outbox.old==null and .monitor.notification.outbox.service!=null' "$STATE_FILE" >/dev/null
# Reporting must never count administrative closure as a native recovery.
jq -e '.issues["SAB:source"].resolutionKind=="manual-dismissal" and .issues["FLOW:DOWNLOAD:old"].resolutionReason=="User verified settled"' "$STATE_FILE" >/dev/null
# Repair only this feature's older closed record when its reporting fields are absent.
jq 'del(.issues["SAB:source"].resolutionKind)' "$STATE_FILE" >"$f/old-schema";mv "$f/old-schema" "$STATE_FILE"
queue_group_notification(){ printf '%s\n' "$1" >>"$f/summaries"; }
queue_reviewed_settlement_events
jq -e '.issues["SAB:source"].resolutionKind=="manual-dismissal" and .issues["Sonarr:service-api"].active==true' "$STATE_FILE" >/dev/null
[[ $(wc -l <"$f/summaries") == 1 ]]
item=$(jq -c '.history.slots[0]' "$SAB_HISTORY");stats=$(analyze_sab_path "$f/downloads")
reviewed_source_matches source "$item" "$stats"
reviewed_history_matches Sonarr:history:failure "$(printf '%064d' 0|tr 0 c)"
# Same old source stays closed despite elapsed age. Changed inventory reopens
# only that source; new download IDs are not suppressed by a title match.
START_TIME=$((START_TIME+86400));reviewed_source_matches source "$item" "$stats"
if reviewed_source_matches new-id "$item" "$stats";then exit 1;fi
printf 'new source' >"$f/downloads/new.mkv";stats=$(analyze_sab_path "$f/downloads")
if reviewed_source_matches source "$item" "$stats";then exit 1;fi
jq -e '.monitor.reviewedNotices["SAB:source"].reopenedAt>0' "$STATE_FILE" >/dev/null
# Even a crafted preview cannot settle a service outage.
jq --argjson now "$START_TIME" --slurpfile state "$STATE_FILE" '{schema:1,kind:"user-reviewed-notices",previewAt:$now,scopeCutoff:$now,records:[{key:"Sonarr:service-api"}]}' "$STATE_FILE" >"$manifest"
if settle_reviewed_notices --execute --manifest "$manifest" --confirm-count 1 --reason 'No service exclusion allowed';then exit 1;fi
jq -e '.issues["Sonarr:service-api"].active==true' "$STATE_FILE" >/dev/null
printf 'Reviewed notice preview/confirmation, active-job/source-change veto, truthful administrative closure, source baseline and service exclusion passed\n'
