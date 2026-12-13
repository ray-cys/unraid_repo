#!/usr/bin/env bash
# Run on Linux with Bash, GNU coreutils, flock, FFmpeg and FFprobe.
set -Eeuo pipefail
repo=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
script="${F1_TEST_SCRIPT:-$repo/user_script/formula1_sabnzbd.sh}"
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export F1_DEST_DIR="$fixture/library"
export F1_SAB_COMPLETED_ROOT="$fixture/complete"
export F1_SAB_JOB_PARENT="$F1_SAB_COMPLETED_ROOT/formula1"
export F1_SCRIPT_STATE_DIR="$fixture/state"
export F1_MIN_FILE_BYTES=16
export F1_CLEANUP_RETRY_SECONDS=0
export F1_FFMPEG="${F1_FFMPEG:-$(command -v ffmpeg)}"
export F1_FFPROBE="${F1_FFPROBE:-$(command -v ffprobe)}"
unset SAB_COMPLETE_DIR SAB_FINAL_NAME SAB_CAT SAB_PP_STATUS SAB_SCRIPT
mkdir -p "$F1_SAB_JOB_PARENT" "$fixture/assets" "$fixture/bin"
find_bin=$(command -v find)
mv_bin=$(command -v mv)
rm_bin=$(command -v rm)
TEST_REAL_CP="$(command -v cp)"
export TEST_REAL_CP
# The shell expressions in these templates run in the generated fixtures.
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nif [[ "${TEST_SCAN_FAILURE:-}" == 1 ]]; then\n  %q "$@"\n  exit 1\nfi\nexec %q "$@"\n' \
  "$find_bin" "$find_bin" > "$fixture/bin/find"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nif [[ "${TEST_STATE_FAILURE:-}" == 1 && "${!#}" == "$F1_SCRIPT_STATE_DIR"/targets/*.state ]]; then exit 1; fi\nexec %q "$@"\n' \
  "$mv_bin" > "$fixture/bin/mv"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nif [[ "${TEST_CLEANUP_FAILURE:-}" == 1 && "${!#}" == "$F1_SAB_JOB_PARENT"/* ]]; then printf "directory not empty\\n" >&2; exit 1; fi\nif [[ "${TEST_REPLACEMENT_FAILURE:-}" == 1 && "${!#}" == "$F1_DEST_DIR"/*.mkv ]]; then exit 1; fi\nexec %q "$@"\n' \
  "$rm_bin" > "$fixture/bin/rm"
cat > "$fixture/bin/protected-ffprobe" <<'PROBE'
#!/usr/bin/env bash
if [[ "${!#}" == *protected*.mp4 ]]; then
  printf '%s\n' 'mov FourCC not found encv.' >&2
  printf '%s\n' 'stream|codec_name=unknown|codec_type=video|codec_tag_string=encv|disposition:attached_pic=0'
  printf '%s\n' 'stream|codec_name=aac|codec_type=audio|codec_tag_string=mp4a|disposition:attached_pic=0'
  printf '%s\n' 'format|duration=36.000'
  exit 0
fi
exec "$TEST_REAL_FFPROBE" "$@"
PROBE
cat > "$fixture/bin/cp" <<'COPY'
#!/usr/bin/env bash
set -e
"$TEST_REAL_CP" "$@"
if [[ "${TEST_BAD_COPY:-}" == 1 && "${!#}" == */media.partial ]]; then
  printf '%s' 'same-size copy error' | dd of="${!#}" bs=1 seek=512 conv=notrunc status=none
fi
COPY
cat > "$fixture/bin/uncertain-ffprobe" <<'PROBE'
#!/usr/bin/env bash
if [[ "${!#}" == "$F1_DEST_DIR/"* ]]; then
  printf '%s\n' 'Resource temporarily unavailable' >&2
  exit 1
fi
exec "$TEST_REAL_FFPROBE" "$@"
PROBE
export TEST_REAL_FFPROBE="$F1_FFPROBE"
chmod +x "$fixture"/bin/*
for ext in mkv mp4 ts; do
  "$F1_FFMPEG" -v error -nostdin -f lavfi -i 'testsrc2=size=160x90:rate=10' \
    -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 36 \
    -pix_fmt yuv420p -c:v libx264 -g 10 -preset ultrafast -c:a aac -metadata:s:a:0 language=eng "$fixture/assets/healthy.$ext"
done
head -c 8 "$fixture/assets/healthy.mkv" > "$fixture/assets/bad.mkv"
truncate -s "$(stat -c '%s' "$fixture/assets/healthy.mkv")" "$fixture/assets/bad.mkv"
"$F1_FFMPEG" -v error -nostdin -i "$fixture/assets/healthy.mkv" -t 12 -c copy "$fixture/assets/short.mkv"
cp -- "$fixture/assets/healthy.mkv" "$fixture/assets/larger.mkv"
truncate -s "+$(($(stat -c '%s' "$fixture/assets/healthy.mkv") / 4))" "$fixture/assets/larger.mkv"

new_job() {
  job="$1"
  source="$F1_SAB_JOB_PARENT/$job"
  mkdir -p "$source"
  cp -- "$fixture/assets/$2" "$source/$2"
}
run_job() {
  SAB_CAT=f1 SAB_PP_STATUS=0 SAB_FINAL_NAME="$job" SAB_COMPLETE_DIR="$source" "$script"
}
expect() {
  local wanted="$1" message="$2" status=0 output
  shift 2
  output=$("$@" 2>&1) || status=$?
  if [[ "$status" != "$wanted" || "$output" != *"$message"* ]]; then
    printf 'Expected exit %s and %s, got exit %s\n%s\n' "$wanted" "$message" "$status" "$output" >&2
    exit 1
  fi
  printf 'PASS %s\n' "$message"
}
expect 0 'formula1_sabnzbd.sh 2.3.0' "$script" --version
expect 0 'Verified tools:' "$script" --verify-tools
expect 0 'Formula 1 synthetic import passed' "$script" --self-test
expect 0 $'03\tSprint.Shootout' "$script" --session-aliases
expect 0 'No SABnzbd post-processing context' "$script"
expect 1 'requires SABnzbd 5.2+' "$script" test.nzb test test '' f1 '' 0
expect 1 'Incomplete SABnzbd environment' env SAB_SCRIPT=formula1_sabnzbd.sh "$script"

"$F1_FFMPEG" -v error -nostdin -i "$fixture/assets/healthy.mkv" -map 0 -c copy \
  -metadata:s:a:0 language=spa "$fixture/assets/spanish.mkv"
new_job Formula1.2027.Round01.Example.Race.F1TV.1080p-ANTP spanish.mkv
expect 1 'Held: English audio unverified' run_job
test -f "$source/spanish.mkv"
new_job Formula1.2027.Round02.Example.Race.F1TV.1080p-ANTP healthy.mkv
expect 0 'Outcome: Imported' run_job

(
  # shellcheck disable=SC1090
  source <(sed -n '/^classify_media_tool_failure()/,/^}/p; /^confirm_media_failure()/,/^}/p' "$script")
  diagnostic='[vist#0:0/h264 @ 0x1] Error submitting packet to decoder'
  expect 2 '' classify_media_tool_failure 1 'Unexpected codec worker error' decode:100
  expect 2 '' classify_media_tool_failure 1 "$diagnostic"$'\nResource temporarily unavailable' decode:100
  status=0
  classify_media_tool_failure 1 "$diagnostic" decode:100 || status=$?
  test "$status" -eq 1 && test "$MEDIA_FAILURE_KEY" = decode:100:vist:0:0
  # These stubs are invoked by the sourced confirmation function.
  # shellcheck disable=SC2329
  file_identity() { printf 'unchanged'; }
  # shellcheck disable=SC2329
  validate_playback() { MEDIA_FAILURE_KEY="$second_key"; return 1; }
  second_key=decode:100:aist:0:1
  expect 1 '' confirm_media_failure fixture mkv unchanged
  second_key=decode:110:vist:0:0
  expect 1 '' confirm_media_failure fixture mkv unchanged
  second_key=decode:100:vist:0:0
  expect 0 '' confirm_media_failure fixture mkv unchanged
  printf 'PASS confirmation requires the same stream and sample position\n'
)

press=Formula1.2026.Round23.Abu.Dhabi.Post-Race.Press.Conference.F1TV.1080p-MWR
new_job "$press" healthy.mkv
press_target="$F1_DEST_DIR/F1 2026/Season 23/S23E15 - Abu Dhabi Grand Prix - Post-Race.Press.Conference.mkv"
expect 1 'requires executable FFmpeg' env F1_FFMPEG="$fixture/missing" \
  SAB_CAT=f1 SAB_PP_STATUS=0 SAB_FINAL_NAME="$job" SAB_COMPLETE_DIR="$source" "$script"
test -f "$source/healthy.mkv"
expect 0 'Streams: h264 video, aac audio' run_job
cmp -s "$press_target" "$fixture/assets/healthy.mkv"

guard=Formula1.2026.Round16.Australia.Race.F1LIVE.1080p-MWR
new_job "$guard" healthy.mkv
expect 0 'Outcome: Imported' run_job
guard_target="$F1_DEST_DIR/F1 2026/Season 16/S16E13 - Australia Grand Prix - Race.mkv"
new_job "${guard/F1LIVE/F1TV}" short.mkv
expect 1 'Held: programme completeness' run_job
test -f "$source/short.mkv"
cmp -s "$guard_target" "$fixture/assets/healthy.mkv"
new_job "$guard" larger.mkv
expect 0 'not a policy-approved upgrade' run_job
cmp -s "$guard_target" "$fixture/assets/healthy.mkv"
new_job "${guard/F1LIVE/F1TV}.PROPER" healthy.mp4
F1_FFPROBE="$fixture/bin/uncertain-ffprobe" expect 1 'Playback check was inconclusive for the existing file' run_job
test -f "$source/healthy.mp4"
TEST_BAD_COPY=1 PATH="$fixture/bin:$PATH" expect 1 'Staged copy byte verification failed' run_job
test -f "$source/healthy.mp4"
cmp -s "$guard_target" "$fixture/assets/healthy.mkv"
test ! -e "${guard_target%.mkv}.mp4"

new_job "$press" healthy.mkv
expect 0 'Byte-identical duplicate' run_job
test ! -e "$source"
cp -- "$fixture/assets/bad.mkv" "$press_target"
new_job "$press" bad.mkv
expect 1 'Incoming media did not pass playback validation' run_job
test -f "$source/bad.mkv"
cmp -s "$press_target" "$source/bad.mkv"
expect 1 'Previously confirmed bad payload' run_job
printf '%s\t%s\t%s\n' "$press_target" "$(stat -c '%d:%i:%s:%y:%z' "$press_target")" 0 \
  > "$F1_SCRIPT_STATE_DIR/rss-recovery.tsv"
new_job "${press/1080p/720p}" healthy.mkv
expect 0 'Replaced invalid existing media' run_job
cmp -s "$press_target" "$fixture/assets/healthy.mkv"
audit_request=("$F1_SCRIPT_STATE_DIR"/audit/*.request)
test -f "${audit_request[0]}"
grep -Fx "media=$press_target" "${audit_request[0]}"
grep -Fx "identity=$(TZ=UTC stat -c '%i:%s:%y:%z' "$press_target")" "${audit_request[0]}"

new_job Formula1.2026.Round23.UAE.Post-Race.Press.Conference.F1TV.1080p-MWR healthy.mkv
F1_NAMING_PROFILE=kometa expect 0 'Byte-identical duplicate' run_job
test -f "$press_target"
test "$(find "$F1_DEST_DIR/F1 2026/Season 23" -type f | wc -l)" -eq 1

new_job Formula1.2026.Round18.United.States.Free.Practice.1.F1TV.1080p-MWR healthy.mkv
expect 0 'S18E02 - United States Grand Prix - FP1.mkv' run_job
new_job Formula1.2026.Round18.United.States.Race.Qualifying.F1TV.1080p-MWR healthy.mkv
expect 1 'Unsupported or ambiguous Formula 1 session' run_job
test -f "$source/healthy.mkv"

new_job Formula1.2026.Round23.Abu.Dhabi.Post-Race.Press.Conference.F1TV.2160p-MWR healthy.mp4
mv -- "$source/healthy.mp4" "$source/protected.mp4"
F1_FFPROBE="$fixture/bin/protected-ffprobe" expect 1 'protected video track (encv)' run_job
test -f "$source/protected.mp4"
cmp -s "$press_target" "$fixture/assets/healthy.mkv"

new_job Formula1.2026.Round19.Mexico.Qualifying.F1TV.1080p-MWR healthy.mp4
F1_NAMING_PROFILE=kometa expect 0 'Invocation: environment' run_job
cmp -s "$F1_DEST_DIR/F1 2026/Season 19/19x10 - Mexico GP - Qualifying Session.mp4" "$fixture/assets/healthy.mp4"
new_job Formula1.2026.Round20.Brazil.Race.F1TV.1080p-MWR healthy.ts
expect 0 'FFmpeg sampled video and audio' run_job
cmp -s "$F1_DEST_DIR/F1 2026/Season 20/S20E13 - Brazil Grand Prix - Race.ts" "$fixture/assets/healthy.ts"

new_job Formula1.2026.Round21.Qatar.Race.F1TV.1080p-MWR healthy.mkv
job_source="$source"
source="$F1_SAB_JOB_PARENT"
expect 1 'Expected an individual job folder' run_job
source="$job_source"
TEST_SCAN_FAILURE=1 PATH="$fixture/bin:$PATH" expect 1 'Could not scan the completed job' run_job
test -f "$source/healthy.mkv"
TEST_STATE_FAILURE=1 PATH="$fixture/bin:$PATH" expect 0 'Could not record state' run_job
test -f "$source/healthy.mkv"
expect 0 'Byte-identical duplicate' run_job
test ! -e "$source"

new_job Formula1.2026.Round22.Las.Vegas.Race.F1TV.1080p-MWR healthy.mkv
lock_stem="$F1_DEST_DIR/2026/22/13"
key=$(printf '%s' "$lock_stem" | cksum | awk '{print $1 "-" $2}')
exec 9>>"$F1_SCRIPT_STATE_DIR/locks/$key.flock"
flock -x -n 9
expect 1 'Another job is already processing' run_job
test -f "$source/healthy.mkv"
flock -u 9
exec 9>&-
TEST_CLEANUP_FAILURE=1 PATH="$fixture/bin:$PATH" expect 0 'source cleanup is incomplete' run_job
test -f "$source/healthy.mkv"
expect 0 'Byte-identical duplicate' run_job
test ! -e "$source"

new_job Formula1.2026.Round24.Example.Race.F1LIVE.1080p-MWR healthy.mkv
expect 0 'Outcome: Imported' run_job
old_file="$F1_DEST_DIR/F1 2026/Season 24/S24E13 - Example Grand Prix - Race.mkv"
new_file="${old_file%.mkv}.mp4"
new_job Formula1.2026.Round24.Alias.Race.F1TV.1080p-MWR healthy.mp4
TEST_REPLACEMENT_FAILURE=1 PATH="$fixture/bin:$PATH" expect 0 'Previous file or state needs recovery' run_job
test -f "$old_file" && test -f "$new_file" && test -f "$source/healthy.mp4"
expect 0 'Recovered an interrupted replacement' run_job
test ! -e "$old_file" && test -f "$new_file"
test ! -e "$source"
expect 0 'Receipts by outcome' "$script" --status

audit_script="${F1_TEST_AUDIT_SCRIPT:-$repo/user_script/media_integrity_audit.sh}"
if [[ -r "$audit_script" ]] && command -v jq >/dev/null; then
  # shellcheck disable=SC1090
  source <(sed -n '/^integrity_scope_allows()/,/^}/p; /^formula1_audit_requests()/,/^}/p' "$audit_script")
  # shellcheck disable=SC2034
  LIBRARY_SUBDIRS=(formula1)
  FORMULA1_AUDIT_REQUEST_DIR="$F1_SCRIPT_STATE_DIR/audit"
  MEDIA_HOST_ROOT="$fixture/media-root"
  TMP_DIR="$fixture"
  relative='formula1/F1 2026/Season 23/S23E15 - Test.mkv'
  mkdir -p -- "$MEDIA_HOST_ROOT/${relative%/*}"
  cp -- "$press_target" "$MEDIA_HOST_ROOT/$relative"
  requested=$(date +%s)
  printf '{"files":{}}\n' > "$TMP_DIR/state.json"
  printf 'media=/data/%s\nidentity=%s\nrequested=%s\n' "$relative" \
    "$(TZ=UTC stat -c '%i:%s:%y:%z' "$MEDIA_HOST_ROOT/$relative")" "$requested" \
    > "$FORMULA1_AUDIT_REQUEST_DIR/exact.request"
  formula1_audit_requests | jq -e --arg path "$relative" --argjson requested "$requested" '.=={($path):$requested}'
  printf 'x' >> "$MEDIA_HOST_ROOT/$relative"
  formula1_audit_requests | jq -e '.=={}'
fi
