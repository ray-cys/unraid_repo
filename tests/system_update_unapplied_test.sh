#!/bin/bash
# Native evidence is stubbed; no installer, registry or real notification runs.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/system_update_coordinator.sh"
f=$(mktemp -d);trap 'rm -rf "$f"' EXIT
TMP_DIR=$f;STATE_DIR=$f;STATE_FILE=$f/state;LOG_FILE=$f/log;STATE_EXPORT_LOCK=$f/export
mkdir "$f/recovery"
jq -n --arg path "$f/recovery" '{schema:1,items:{"docker:bazarr":{identity:"repo",candidate:"new"}},jobs:{old:{kind:"docker",name:"bazarr",item:"docker:bazarr",identity:"repo",candidate:"new",previous:"old",status:"ATTENTION",oldId:"container-old",oldImage:"image-old",nativeExit:0,installerFinishedVerified:true,recoveryPath:$path}},outbox:[]}' >"$STATE_FILE"
printf '{"id":"container-old","imageId":"image-old","runtimeImage":"repo","templateHash":"same","running":true,"definition":{"host":{"Binds":["a:b:rw"]}}}' >"$f/native"
cp "$f/native" "$f/recovery/definition-before.json"
local_digest=old
adapter(){ case "$1" in definition) cat "$f/native";;docker-local) jq -nc --arg d "$local_digest" '{local:$d}';;docker-check) printf '{"available":true,"remote":"new"}';;*) return 1;;esac; }
readiness(){ return 0; };native_installer_idle(){ return 0; }
event(){ printf '%s\n' "$*" >>"$f/events"; }
if job_verified old;then exit 1;fi
[[ "$VERIFY_REASON" == image_not_applied ]]
local_digest=third
if job_verified old;then exit 1;fi
[[ "$VERIFY_REASON" == digest_mismatch ]]
before=$(sha256sum "$STATE_FILE")
if request_unapplied_retry old;then exit 1;fi
[[ "$before" == "$(sha256sum "$STATE_FILE")" ]]
local_digest=old
jq '.templateHash="changed"' "$f/native" >"$f/next";mv "$f/next" "$f/native"
if request_unapplied_retry old;then exit 1;fi
[[ "$before" == "$(sha256sum "$STATE_FILE")" ]]
jq '.templateHash="same"' "$f/native" >"$f/next";mv "$f/next" "$f/next.tmp";mv "$f/next.tmp" "$f/native"
request_unapplied_retry old
jq -e '.jobs.old.status=="DEFERRED" and .jobs.old.noOpProof.id=="container-old" and .jobs.old.nativeExit==0 and .jobs.old.lastVerification.gate=="image_not_applied"' "$STATE_FILE" >/dev/null
if request_unapplied_retry old;then exit 1;fi
mutate '.jobs.child=(.jobs.old+{status:"ATTENTION",retryOf:"old",noOpRetryApprovedAt:0})'
if request_unapplied_retry child;then exit 1;fi
mutate '.jobs.child.status="COMPLETED" | .jobs.child.verifiedAt=100'
record_verified_installation child
jq -e '.jobs.old.status=="CLOSED_BY_OPERATOR" and .jobs.child.status=="COMPLETED"' "$STATE_FILE" >/dev/null
# Idempotent retry requests for an already verified install do not fail or replay.
request_unapplied_retry child
[[ "$SUMMARY" == *'already verified; no retry queued'* ]]
# A pending job whose approved image has since arrived also needs no reinstall.
mutate '.jobs.arrived=(.jobs.old+{status:"ATTENTION",retryOf:null,noOpRetryApprovedAt:0})'
local_digest=new
jq '.id="container-new"|.imageId="image-new"' "$f/native" >"$f/next";mv "$f/next" "$f/native"
request_unapplied_retry arrived
[[ "$SUMMARY" == *'already installed and ready; no retry queued'* ]]
printf 'Unchanged-image classification, third-image hold, configuration proof, one-shot retry and linked verified closure passed\n'
# A timeout must not be marked successful or retried from one observation.
mutate '.jobs.timeout=(.jobs.old+{status:"ATTENTION",nativeExit:124,nativeFinishedAt:1,installerFinishedVerified:false,noOpRetryApprovedAt:0,retryOf:"",oldId:"container-old",oldImage:"image-old"})'
local_digest=old
jq '.id="container-old"|.imageId="image-old"' "$f/native" >"$f/next";mv "$f/next" "$f/native"
if job_verified timeout;then exit 1;fi
[[ "$VERIFY_DETAIL" == *'exit=124'* ]]
if verify_unapplied_installer_completion timeout;then exit 1;fi
jq -e '.jobs.timeout.installerFinishedVerified==false and .jobs.timeout.installerNoOpObservation.at>0' "$STATE_FILE" >/dev/null
if request_unapplied_retry timeout;then exit 1;fi
mutate '.jobs.timeout.installerNoOpObservation.at-=61'
job_verified timeout && exit 1
verify_unapplied_installer_completion timeout
request_unapplied_retry timeout
jq -e '.jobs.timeout.status=="DEFERRED" and .jobs.timeout.nativeExit==124 and .jobs.timeout.installerNoOpVerifiedAt>0' "$STATE_FILE" >/dev/null
printf 'Timed-out installer requires separated unchanged-image/settings/readiness/idle proof; retry stays one-shot and never claims success\n'
