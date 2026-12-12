#!/usr/bin/env bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
# Release scope: SABnzbd integration.
readonly SCRIPT_VERSION="2.0.0"
if [[ "${1:-}" == --version && $# == 1 ]]; then
  printf 'formula1_sabnzbd.sh %s\n' "$SCRIPT_VERSION"
  exit 0
fi

set -Eeuo pipefail
IFS=$'\n\t'
umask 002

# Formula 1 SABnzbd post-processing script.
#
# Requires the SABnzbd 5.2+ post-processing environment and FFmpeg tools.
# See docs/user-scripts-cli.md for configuration and operational behavior.

# ---------------------------------------------------------------------------
# User configuration
# ---------------------------------------------------------------------------

PREFERRED_FEED="${F1_PREFERRED_FEED:-F1TV}"
DEST_DIR="${F1_DEST_DIR:-/data/formula1}"

# Set the completed root and the dedicated category folder as seen by SABnzbd.
# Keep per-job folders enabled for this category.
SAB_COMPLETED_ROOT="${F1_SAB_COMPLETED_ROOT:-/data/net/complete}"
SAB_JOB_PARENT="${F1_SAB_JOB_PARENT:-${SAB_COMPLETED_ROOT%/}/formula1}"

# current:
#   F1 (2026)/Season 01/
#   S01E13 - Australia Grand Prix - Race.mkv
#
# kometa:
#   F1 (2026)/Season 01/
#   01x13 - Australia GP - Race Session.mkv
#
# Both profiles deliberately use the same stable 01-15 session slots so that
# changing the display convention does not silently remap Plex episodes.
NAMING_PROFILE="${F1_NAMING_PROFILE:-current}"

STATE_DIR="${F1_SCRIPT_STATE_DIR:-/config/scripts/state/formula1-sabnzbd}"

MIN_FILE_BYTES="${F1_MIN_FILE_BYTES:-52428800}"
SIZE_UPGRADE_PERCENT="${F1_SIZE_UPGRADE_PERCENT:-10}"
CLEANUP_RETRIES="${F1_CLEANUP_RETRIES:-3}"
CLEANUP_RETRY_SECONDS="${F1_CLEANUP_RETRY_SECONDS:-1}"

# Use the persistent tool bundle when present, or existing tools on PATH.
# Absolute executable paths can be supplied via F1_FFMPEG and F1_FFPROBE.
FFMPEG="${F1_FFMPEG:-}"
FFPROBE="${F1_FFPROBE:-}"
MEDIA_TOOLS_DIR=/config/formula1-tools
MEDIA_TIMEOUT=60

# ---------------------------------------------------------------------------
# Session definitions
# ---------------------------------------------------------------------------

declare -A EPISODE_NUMBER
declare -A CURRENT_LABEL
declare -A KOMETA_LABEL

EPISODE_NUMBER["Weekend.Warm-Up"]="01"
EPISODE_NUMBER["FP1"]="02"
EPISODE_NUMBER["Sprint.Qualifying"]="03"
EPISODE_NUMBER["Pre-Sprint.Show"]="04"
EPISODE_NUMBER["Sprint"]="05"
EPISODE_NUMBER["Post-Sprint.Show"]="06"
EPISODE_NUMBER["FP2"]="07"
EPISODE_NUMBER["FP3"]="08"
EPISODE_NUMBER["Pre-Qualifying.Show"]="09"
EPISODE_NUMBER["Qualifying"]="10"
EPISODE_NUMBER["Post-Qualifying.Show"]="11"
EPISODE_NUMBER["Pre-Race.Show"]="12"
EPISODE_NUMBER["Race"]="13"
EPISODE_NUMBER["Post-Race.Show"]="14"
EPISODE_NUMBER["Post-Race.Press.Conference"]="15"

CURRENT_LABEL["Weekend.Warm-Up"]="Weekend.Warm-Up"
CURRENT_LABEL["FP1"]="FP1"
CURRENT_LABEL["Sprint.Qualifying"]="Sprint.Qualifying"
CURRENT_LABEL["Pre-Sprint.Show"]="Pre-Sprint.Show"
CURRENT_LABEL["Sprint"]="Sprint"
CURRENT_LABEL["Post-Sprint.Show"]="Post-Sprint.Show"
CURRENT_LABEL["FP2"]="FP2"
CURRENT_LABEL["FP3"]="FP3"
CURRENT_LABEL["Pre-Qualifying.Show"]="Pre-Qualifying.Show"
CURRENT_LABEL["Qualifying"]="Qualifying"
CURRENT_LABEL["Post-Qualifying.Show"]="Post-Qualifying.Show"
CURRENT_LABEL["Pre-Race.Show"]="Pre-Race.Show"
CURRENT_LABEL["Race"]="Race"
CURRENT_LABEL["Post-Race.Show"]="Post-Race.Show"
CURRENT_LABEL["Post-Race.Press.Conference"]="Post-Race.Press.Conference"

KOMETA_LABEL["Weekend.Warm-Up"]="Weekend Warm-Up"
KOMETA_LABEL["FP1"]="Free Practice 1"
KOMETA_LABEL["Sprint.Qualifying"]="Sprint Qualifying Session"
KOMETA_LABEL["Pre-Sprint.Show"]="Pre-Sprint Buildup"
KOMETA_LABEL["Sprint"]="Sprint Session"
KOMETA_LABEL["Post-Sprint.Show"]="Post-Sprint Analysis"
KOMETA_LABEL["FP2"]="Free Practice 2"
KOMETA_LABEL["FP3"]="Free Practice 3"
KOMETA_LABEL["Pre-Qualifying.Show"]="Pre-Qualifying Buildup"
KOMETA_LABEL["Qualifying"]="Qualifying Session"
KOMETA_LABEL["Post-Qualifying.Show"]="Post-Qualifying Analysis"
KOMETA_LABEL["Pre-Race.Show"]="Pre-Race Buildup"
KOMETA_LABEL["Race"]="Race Session"
KOMETA_LABEL["Post-Race.Show"]="Post-Race Analysis"
KOMETA_LABEL["Post-Race.Press.Conference"]="Post-Race Press Conference"

# ---------------------------------------------------------------------------
# Logging and safety helpers
# ---------------------------------------------------------------------------

JOB_NAME="unknown"
FINAL_REPORTED=0
STAGED_FILE=""
STAGE_DIR=""
SCAN_RESULTS=""
SOURCE_ID=""
CLEANUP_ERROR=""

finish() {
  local outcome="$1"
  local detail="$2"
  FINAL_REPORTED=1
  printf '[Formula 1] Outcome: %s | Job: %s | %s\n' "$outcome" "$JOB_NAME" "$detail"
}

# Invoked by the EXIT trap.
# shellcheck disable=SC2329
on_exit() {
  local status=$?
  [[ -z "$STAGED_FILE" ]] || rm -f -- "$STAGED_FILE" || true
  [[ -z "$STAGE_DIR" ]] || rmdir -- "$STAGE_DIR" || true
  [[ -z "$SCAN_RESULTS" ]] || rm -f -- "$SCAN_RESULTS" || true
  if (( status != 0 && FINAL_REPORTED == 0 )); then
    printf '[Formula 1] Outcome: Failed | Job: %s | Unexpected script error (exit %d)\n' \
      "$JOB_NAME" "$status"
  fi
}
trap on_exit EXIT

canonical_path() {
  readlink -f -- "$1"
}

validate_removal_target() {
  local candidate="$1"
  local candidate_real basename suffix

  [[ "$candidate" == /* && -d "$candidate" && ! -L "$candidate" ]] || return 1
  candidate_real=$(canonical_path "$candidate") || return 1
  [[ "${candidate_real%/*}" == "$SAB_JOB_PARENT" ]] || return 1
  basename="${candidate_real##*/}"
  if [[ "$basename" != "$JOB_NAME" ]]; then
    suffix="${basename#"$JOB_NAME".}"
    [[ "$suffix" != "$basename" && "$suffix" =~ ^[0-9]+$ ]] || return 1
  fi
  if [[ -n "$SOURCE_ID" ]]; then
    [[ $(stat -c '%d:%i' -- "$candidate_real") == "$SOURCE_ID" ]] || return 1
  fi
}

remove_job_directory() {
  local candidate="$1"
  local attempt output

  CLEANUP_ERROR=""

  # On Unraid, SABnzbd or the FUSE layer can briefly recreate an entry while
  # rm is walking the directory. Retry a small number of times instead of
  # allowing one transient 'Directory not empty' result to abort the job.
  for ((attempt = 1; attempt <= CLEANUP_RETRIES; attempt++)); do
    [[ -e "$candidate" || -L "$candidate" ]] || return 0
    if ! validate_removal_target "$candidate"; then
      CLEANUP_ERROR="Safety check refused removal of source directory: $candidate"
      return 2
    fi
    if output=$(rm -rf --one-file-system -- "$candidate" 2>&1); then
      return 0
    fi
    CLEANUP_ERROR="${output:-rm returned a non-zero status}"
    if (( attempt < CLEANUP_RETRIES )); then
      sleep "$CLEANUP_RETRY_SECONDS"
    fi
  done

  return 1
}

fail_preserving_source() {
  finish "Failed" "$1; source preserved"
  exit 1
}

reject_and_remove() {
  local reason="$1" cleanup_status
  if remove_job_directory "$SRC_DIR"; then
    finish "Rejected" "$reason; validated SABnzbd job directory removed"
    exit 0
  else
    cleanup_status=$?
  fi

  if (( cleanup_status == 2 )); then
    finish "Failed" "$reason; $CLEANUP_ERROR"
    exit 1
  fi

  # The policy decision succeeded even if Unraid could not finish deleting
  # the source directory. Report the retained path without marking the whole
  # SABnzbd post-processing job as failed.
  finish "Rejected with warning" \
    "$reason; source cleanup incomplete and may be retried later: $SRC_DIR; $CLEANUP_ERROR"
  exit 0
}

normalize_words() {
  local value="$1"
  value=${value//./ }
  value=${value//_/ }
  value=$(printf '%s' "$value" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')
  printf '%s' "$value"
}

session_pattern() {
  local value="$1"
  value=${value//./[._[:space:]-]+}
  printf '%s' "$value"
}

source_feed() {
  local value="$1"
  value="${value^^}"
  # Some releases contain both F1LIVE and F1TV. In that case F1TV is the
  # actual source marker and must win regardless of its position in the name.
  if [[ "$value" =~ (^|[._[:space:]-])F1TV([._[:space:]-]|$) ]]; then
    printf '%s' "F1TV"
  elif [[ "$value" =~ (^|[._[:space:]-])F1LIVE([._[:space:]-]|$) ]]; then
    printf '%s' "F1LIVE"
  elif [[ "$value" =~ (^|[._[:space:]-])SKY([._[:space:]-]|$) ]]; then
    printf '%s' "SKY"
  else
    printf '%s' "UNKNOWN"
  fi
}

is_preferred_feed() {
  [[ "${1^^}" == "${PREFERRED_FEED^^}" ]]
}

state_key_for() {
  printf '%s' "$1" | cksum | awk '{print $1 "-" $2}'
}

state_value_for() {
  local state_file="$1" field="$2" fallback="$3" value
  [[ -f "$state_file" ]] || {
    printf '%s' "$fallback"
    return
  }
  value=$(awk -v wanted="$field=" 'index($0, wanted) == 1 {print substr($0, length(wanted) + 1); exit}' "$state_file")
  printf '%s' "${value:-$fallback}"
}

write_state() {
  local state_file="$1" target="$2" feed="$3" quality="$4"
  local quality_rank="$5" size="$6"
  local temporary file_id

  file_id=$(stat -c '%d:%i:%s:%y:%z' -- "$target") || return 1
  temporary=$(mktemp -- "${state_file}.XXXXXX") || return 1

  if {
    printf 'target=%s\n' "$target"
    printf 'feed=%s\n' "$feed"
    printf 'quality=%s\n' "$quality"
    printf 'quality_rank=%s\n' "$quality_rank"
    printf 'size=%s\n' "$size"
    printf 'file_id=%s\n' "$file_id"
  } > "$temporary" && chmod 0664 "$temporary" && mv -fT -- "$temporary" "$state_file"; then
    return 0
  fi
  rm -f -- "$temporary"
  return 1
}

media_size() {
  local size
  size=$(stat -c '%s' -- "$1") || return 1
  [[ "$size" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$size"
}

container_header_valid() {
  local file="$1" extension="$2" signature
  [[ -r "$file" ]] || return 2
  signature=$(od -An -tx1 -N16 -- "$file" 2>/dev/null | tr -d '[:space:]') || return 2
  case "$extension" in
    mkv) [[ "$signature" == 1a45dfa3* ]] ;;
    mp4|m4v) [[ "${signature:8:8}" == "66747970" ]] ;;
    ts) [[ "${signature:0:2}" == "47" || "${signature:8:2}" == "47" ]] ;;
    *) return 1 ;;
  esac
}

resolve_media_tools() {
  if [[ -d "$MEDIA_TOOLS_DIR" ]]; then
    FFMPEG="${FFMPEG:-$MEDIA_TOOLS_DIR/ffmpeg}"
    FFPROBE="${FFPROBE:-$MEDIA_TOOLS_DIR/ffprobe}"
  else
    FFMPEG="${FFMPEG:-$(command -v ffmpeg || true)}"
    FFPROBE="${FFPROBE:-$(command -v ffprobe || true)}"
  fi
  if [[ "$FFMPEG" != /* || ! -f "$FFMPEG" || ! -x "$FFMPEG" || \
    "$FFPROBE" != /* || ! -f "$FFPROBE" || ! -x "$FFPROBE" ]] || ! command -v timeout >/dev/null; then
    fail_preserving_source "Media validation requires executable FFmpeg and FFprobe paths and the timeout command"
  fi
}

# Returns 1 for media rejected by the tools, or 2 for an inconclusive check.
validate_playback() {
  local file="$1" extension="$2" demuxer duration output offset result sample_index
  local -a offsets=(0)
  MEDIA_ERROR=""

  case "$extension" in
    mkv) demuxer=matroska ;;
    mp4|m4v) demuxer=mov ;;
    ts) demuxer=mpegts ;;
  esac

  probe_media "$file" "$demuxer" || return $?
  duration="$MEDIA_DURATION"
  if (( duration >= 30 )); then
    offsets+=("$((duration / 2))" "$((duration * 9 / 10))" \
      "$((duration * 3 / 4))" "$((duration * 3 / 5))")
  fi

  for sample_index in "${!offsets[@]}"; do
    offset="${offsets[$sample_index]}"
    if output=$(timeout -k 5 "$MEDIA_TIMEOUT" "$FFMPEG" -hide_banner -nostdin \
      -v error -xerror -abort_on empty_output_stream -ss "$offset" -threads 2 \
      -protocol_whitelist file -f "$demuxer" -i "$file" \
      -map 0:V:0 -map 0:a:0 -t 3 -f null - 2>&1); then
      if [[ -z "$output" ]]; then
        (( sample_index < 2 )) || return 0
        continue
      fi
      result=1
    else
      result=$?
    fi
    MEDIA_ERROR="ffmpeg at ${offset}s: ${output%%$'\n'*}"
    # Container duration can extend beyond the A/V tracks. Try earlier
    # fallback points for an empty late sample. Never treat it as corruption.
    if (( offset > 0 )) && [[ "$output" == *"Empty output stream"* ]]; then
      if (( sample_index >= 2 )); then continue; fi
      return 2
    fi
    classify_media_tool_failure "$result" "$output"
    return $?
  done
  if (( ${#offsets[@]} > 1 )); then
    printf '[Formula 1] Late seek returned no frames. Start and midpoint checks passed.\n'
  fi
  return 0
}

# Inspect the same primary streams selected for sample decoding. Keep the
# format diagnostics separate from the codec verdict, even when FFprobe
# prints a diagnostic and returns success.
probe_media() {
  local file="$1" demuxer="$2" output result line field codec tag kind attached
  local diagnostic="" duration="" video_found=0 audio_found=0
  local -a fields
  MEDIA_VIDEO_CODEC=""
  MEDIA_AUDIO_CODEC=""
  MEDIA_DURATION=0
  if output=$(timeout -k 5 "$MEDIA_TIMEOUT" "$FFPROBE" -v error \
    -protocol_whitelist file -f "$demuxer" \
    -show_entries 'format=duration:stream=codec_type,codec_name,codec_tag_string:stream_disposition=attached_pic' \
    -of compact=p=1:nk=0 -i "$file" 2>&1); then
    while IFS= read -r line; do
      case "$line" in
        stream\|*)
          codec="" tag="" kind="" attached=0
          IFS='|' read -r -a fields <<< "$line"
          for field in "${fields[@]}"; do
            case "$field" in
              codec_name=*) codec="${field#*=}" ;;
              codec_tag_string=*) tag="${field#*=}" ;;
              codec_type=*) kind="${field#*=}" ;;
              disposition:attached_pic=*) attached="${field#*=}" ;;
            esac
          done
          if [[ "$kind" == video && "$attached" == 0 && "$video_found" == 0 ]]; then
            video_found=1
            MEDIA_VIDEO_CODEC="$codec"
          elif [[ "$kind" == audio && "$audio_found" == 0 ]]; then
            audio_found=1
            MEDIA_AUDIO_CODEC="$codec"
          else
            continue
          fi
          if [[ "$tag" == encv || "$tag" == enca ]]; then
            MEDIA_ERROR="ffprobe: protected $kind track ($tag)"
            return 1
          fi
          ;;
        format\|duration=*) duration="${line#format|duration=}" ;;
        program\|*|program|"") ;;
        *) diagnostic="${diagnostic:-$line}" ;;
      esac
    done <<< "$output"
  else
    result=$?
    MEDIA_ERROR="ffprobe: ${output%%$'\n'*}"
    classify_media_tool_failure "$result" "$output"
    return $?
  fi
  if [[ -n "$diagnostic" ]]; then
    MEDIA_ERROR="ffprobe: $diagnostic"
    classify_media_tool_failure 1 "$output"
    return $?
  fi
  if (( video_found == 0 || audio_found == 0 )); then
    MEDIA_ERROR="ffprobe: missing primary video or audio stream"
    return 1
  fi
  if [[ -z "$MEDIA_VIDEO_CODEC" || "$MEDIA_VIDEO_CODEC" == unknown || \
    -z "$MEDIA_AUDIO_CODEC" || "$MEDIA_AUDIO_CODEC" == unknown ]]; then
    MEDIA_ERROR="ffprobe: could not identify the primary video or audio codec"
    return 2
  fi
  if [[ "$duration" =~ ^[0-9]{1,8}([.][0-9]+)?$ ]]; then
    MEDIA_DURATION=$((10#${duration%%.*}))
  elif [[ "$duration" != N/A ]]; then
    MEDIA_ERROR="ffprobe: unexpected duration output"
    return 2
  fi
  return 0
}

classify_media_tool_failure() {
  local result="$1" output="${2,,}"
  if (( (result >= 124 && result <= 127) || result == 137 || result == 143 )) || \
    [[ "$output" == *"input/output error"* || \
    "$output" == *"permission denied"* || "$output" == *"no such file"* || \
    "$output" == *"unrecognized option"* || "$output" == *"error loading shared"* || \
    "$output" == *"error relocating"* || "$output" == *"cannot allocate memory"* || \
    "$output" == *"decoder"*"not found"* ]]; then
    return 2
  fi
  return 1
}

quality_label_for() {
  local value="$1"
  value="${value,,}"
  if [[ "$value" =~ (^|[._[:space:]-])2160p([._[:space:]-]|$) ]]; then
    printf '2160p'
  elif [[ "$value" =~ (^|[._[:space:]-])1080p([._[:space:]-]|$) ]]; then
    printf '1080p'
  elif [[ "$value" =~ (^|[._[:space:]-])720p([._[:space:]-]|$) ]]; then
    printf '720p'
  else
    printf 'unknown'
  fi
}

quality_rank_for() {
  case "$1" in
    2160p) printf '3' ;;
    1080p) printf '2' ;;
    720p) printf '1' ;;
    *) printf '0' ;;
  esac
}

acquire_target_lock() {
  local requested="$1"
  # All processes must lock the same inode. Leave the empty lock file in place.
  [[ ! -L "$requested" && ( ! -e "$requested" || -f "$requested" ) ]] || return 1
  exec {TARGET_LOCK_FD}>>"$requested" || return 1
  flock -n -x "$TARGET_LOCK_FD"
}

# Returns 0 when a validated incoming release is a policy-approved upgrade.
# Resolution and feed preferences continue to use the existing release policy.
incoming_is_upgrade() {
  local incoming_feed="$1" existing_feed="$2"
  local incoming_rank="$3" incoming_size="$4"
  local existing_rank="$5" existing_size="$6" state_known="$7"

  if (( state_known == 1 )); then
    (( incoming_rank > existing_rank )) && return 0
    (( incoming_rank < existing_rank )) && return 1
  fi

  if is_preferred_feed "$incoming_feed" && \
    (( state_known == 1 )) && ! is_preferred_feed "$existing_feed"; then
    return 0
  fi
  if (( state_known == 1 )) && is_preferred_feed "$existing_feed" && \
    ! is_preferred_feed "$incoming_feed"; then
    return 1
  fi

  (( incoming_size >= existing_size * (100 + SIZE_UPGRADE_PERCENT) / 100 ))
}

# ---------------------------------------------------------------------------
# Load and validate the SABnzbd invocation before examining or deleting anything
# ---------------------------------------------------------------------------

if (( $# > 0 )); then
  fail_preserving_source "This release requires SABnzbd 5.2+ post-processing environment variables"
fi
if [[ -z "${SAB_COMPLETE_DIR:-}${SAB_FINAL_NAME:-}${SAB_PP_STATUS:-}${SAB_CAT:-}${SAB_SCRIPT:-}" ]]; then
  finish "Skipped" \
    "No SABnzbd post-processing context supplied; run this script through a SABnzbd category"
  exit 0
fi
JOB_NAME="${SAB_FINAL_NAME:-unknown}"
MISSING_CONTEXT=()
for field in SAB_COMPLETE_DIR SAB_FINAL_NAME SAB_CAT SAB_PP_STATUS; do
  [[ -n "${!field:-}" ]] || MISSING_CONTEXT+=("$field")
done
if (( ${#MISSING_CONTEXT[@]} > 0 )); then
  missing=$(IFS=' '; printf '%s' "${MISSING_CONTEXT[*]}")
  fail_preserving_source "Incomplete SABnzbd environment. Missing: $missing"
fi
SRC_DIR="$SAB_COMPLETE_DIR"
CATEGORY="$SAB_CAT"
POSTPROC_STATUS="$SAB_PP_STATUS"

case "${NAMING_PROFILE,,}" in
  current|kometa) NAMING_PROFILE="${NAMING_PROFILE,,}" ;;
  *)
    finish "Failed" "F1_NAMING_PROFILE must be current or kometa"
    exit 1
    ;;
esac

for numeric_setting in \
  "$MIN_FILE_BYTES" \
  "$SIZE_UPGRADE_PERCENT" \
  "$CLEANUP_RETRIES" \
  "$CLEANUP_RETRY_SECONDS"; do
  if [[ ! "$numeric_setting" =~ ^[0-9]+$ ]]; then
    finish "Failed" "File-size and cleanup settings must be non-negative integers"
    exit 1
  fi
done
if (( MIN_FILE_BYTES < 1 || CLEANUP_RETRIES < 1 )); then
  finish "Failed" \
    "Minimum file size and cleanup retries must be greater than zero"
  exit 1
fi

if [[ "${CATEGORY,,}" != "f1" && "${CATEGORY,,}" != "formula1" ]]; then
  finish "Skipped" "SABnzbd category is $CATEGORY; expected f1 or formula1"
  exit 0
fi

if [[ "$POSTPROC_STATUS" != "0" ]]; then
  finish "Failed" "SABnzbd post-processing status is $POSTPROC_STATUS; source preserved"
  exit 1
fi

if [[ ! -d "$SAB_COMPLETED_ROOT" || ! -d "$SAB_JOB_PARENT" ]]; then
  fail_preserving_source "Configured SAB completed root or job parent does not exist: $SAB_JOB_PARENT"
fi
SAB_COMPLETED_ROOT=$(canonical_path "$SAB_COMPLETED_ROOT")
SAB_JOB_PARENT=$(canonical_path "$SAB_JOB_PARENT")
if [[ "$SAB_COMPLETED_ROOT" == / || "$SAB_JOB_PARENT" != "$SAB_COMPLETED_ROOT/"* ]]; then
  fail_preserving_source "The job parent must be a dedicated subdirectory of the SAB completed root"
fi
SRC_DIR="${SRC_DIR%/}"
if ! validate_removal_target "$SRC_DIR"; then
  fail_preserving_source "Expected an individual job folder named for this job under $SAB_JOB_PARENT: $SRC_DIR"
fi
SRC_DIR=$(canonical_path "$SRC_DIR")
SOURCE_ID=$(stat -c '%d:%i' -- "$SRC_DIR")
DEST_DIR=$(realpath -m -- "$DEST_DIR")
STATE_DIR=$(realpath -m -- "$STATE_DIR")
for protected_path in "$DEST_DIR" "$STATE_DIR"; do
  if [[ "$protected_path/" == "$SAB_JOB_PARENT/"* || "$SAB_JOB_PARENT/" == "${protected_path%/}/"* ]]; then
    fail_preserving_source "Output or state directory overlaps the SAB category folder: $protected_path"
  fi
done
if ! command -v flock >/dev/null; then
  fail_preserving_source "flock is required to lock the Plex destination"
fi
mkdir -p -- "$DEST_DIR"
mkdir -p -- "$STATE_DIR" "$STATE_DIR/locks" "$STATE_DIR/targets"
chmod 0775 "$STATE_DIR" "$STATE_DIR/locks" "$STATE_DIR/targets"

# Testing is intentionally outside this workflow. Round 00 jobs are rejected
# and safely removed after the SAB source boundary has been validated.
if [[ "$JOB_NAME" =~ (^|[._[:space:]-])Round0*0([._[:space:]-]|$) ]]; then
  reject_and_remove "Pre-season testing (Round 00) is disabled"
fi

# ---------------------------------------------------------------------------
# Locate exactly one primary video
# ---------------------------------------------------------------------------

declare -a VIDEO_FILES=()
SCAN_RESULTS=$(mktemp -- "$STATE_DIR/.video-scan.XXXXXX")
if ! find "$SRC_DIR" -xdev -type f \
  \( -iname '*.mkv' -o -iname '*.mp4' -o -iname '*.m4v' -o -iname '*.ts' \) \
  -print0 > "$SCAN_RESULTS"; then
  fail_preserving_source "Could not scan the completed job directory"
fi
while IFS= read -r -d '' candidate; do
  basename_lower="${candidate##*/}"
  basename_lower="${basename_lower,,}"
  [[ "$basename_lower" == *sample* ]] && continue
  VIDEO_FILES+=("$candidate")
done < "$SCAN_RESULTS"

if (( ${#VIDEO_FILES[@]} == 0 )); then
  reject_and_remove "No supported primary video was found"
fi
if (( ${#VIDEO_FILES[@]} > 1 )); then
  fail_preserving_source "Multiple primary videos were found; multi-file jobs are unsupported"
fi

SAB_FILE="${VIDEO_FILES[0]}"
EXTENSION="${SAB_FILE##*.}"
EXTENSION="${EXTENSION,,}"

# ---------------------------------------------------------------------------
# Parse Formula1.YEAR.RoundNN.EVENT.PROGRAM... without assuming a one-word event
# ---------------------------------------------------------------------------

if [[ ! "$JOB_NAME" =~ ^Formula1[._[:space:]-]+((19|20)[0-9]{2})[._[:space:]-]+Round([0-9]{1,3})[._[:space:]-]+(.+)$ ]]; then
  reject_and_remove "Job name does not match Formula1.YEAR.RoundNN.EVENT.PROGRAM"
fi

YEAR="${BASH_REMATCH[1]}"
ROUND_NUMBER=$((10#${BASH_REMATCH[3]}))
REMAINDER="${BASH_REMATCH[4]}"

if (( ROUND_NUMBER == 0 )); then
  reject_and_remove "Pre-season testing (Round 00) is disabled"
fi
if (( ROUND_NUMBER < 1 || ROUND_NUMBER > 30 )); then
  reject_and_remove "Race round is outside the supported range 1-30"
fi

SESSION_KEY=""
EVENT_RAW=""
while IFS= read -r key; do
  pattern=$(session_pattern "$key")
  if [[ "$REMAINDER" =~ ^(.+)[._[:space:]-]+${pattern}([._[:space:]-]+.*)?$ ]]; then
    SESSION_KEY="$key"
    EVENT_RAW="${BASH_REMATCH[1]}"
    break
  fi
done < <(
  printf '%s\n' "${!EPISODE_NUMBER[@]}" |
    awk '{print length, $0}' |
    sort -rn |
    cut -d' ' -f2-
)

if [[ -z "$SESSION_KEY" || -z "$EVENT_RAW" ]]; then
  reject_and_remove "No supported Formula 1 programme could be identified"
fi

EVENT=$(normalize_words "$EVENT_RAW")
EVENT=$(printf '%s' "$EVENT" | sed -E 's/[[:space:]]+(Grand Prix|GP)$//I; s/[[:space:]]+$//')
if [[ -z "$EVENT" ]]; then
  reject_and_remove "Race event name is empty after normalization"
fi
if [[ "$EVENT" == */* || "$EVENT" =~ [[:cntrl:]] ]]; then
  fail_preserving_source "Race event name contains a path separator or control character"
fi

ROUND=$(printf '%02d' "$ROUND_NUMBER")
EPISODE="${EPISODE_NUMBER[$SESSION_KEY]}"
FEED=$(source_feed "$JOB_NAME")

SHOW_DIR="${DEST_DIR}/F1 ${YEAR}"
SEASON_DIR="${SHOW_DIR}/Season ${ROUND}"
if [[ $(realpath -m -- "$SEASON_DIR") != "$SEASON_DIR" ]]; then
  fail_preserving_source "The Plex season directory resolves outside its expected path: $SEASON_DIR"
fi
mkdir -p -- "$SEASON_DIR"
chmod 0775 "$SHOW_DIR" "$SEASON_DIR"

if [[ "$NAMING_PROFILE" == "current" ]]; then
  PROGRAM_LABEL="${CURRENT_LABEL[$SESSION_KEY]}"
  TARGET_STEM="S${ROUND}E${EPISODE} - ${EVENT} Grand Prix - ${PROGRAM_LABEL}"
else
  PROGRAM_LABEL="${KOMETA_LABEL[$SESSION_KEY]}"
  TARGET_STEM="${ROUND}x${EPISODE} - ${EVENT} GP - ${PROGRAM_LABEL}"
fi

TARGET_NAME="${TARGET_STEM}.${EXTENSION}"
TARGET="${SEASON_DIR}/${TARGET_NAME}"
TARGET_KEY=$(state_key_for "${SEASON_DIR}/${TARGET_STEM}")
TARGET_LOCK="${STATE_DIR}/locks/${TARGET_KEY}.flock"
STATE_FILE="${STATE_DIR}/targets/${TARGET_KEY}.state"

if ! acquire_target_lock "$TARGET_LOCK"; then
  finish "Failed" "Another job is already processing this Formula 1 episode; source preserved"
  exit 1
fi

# ---------------------------------------------------------------------------
# Validate the incoming media and decide whether it may replace an existing file
# ---------------------------------------------------------------------------

if ! IN_SIZE=$(media_size "$SAB_FILE"); then
  fail_preserving_source "Media size could not be read"
fi
INCOMING_ID=$(stat -c '%d:%i:%s:%y:%z' -- "$SAB_FILE")
if (( IN_SIZE < MIN_FILE_BYTES )); then
  fail_preserving_source "Media is smaller than the configured minimum of ${MIN_FILE_BYTES} bytes"
fi
if ! container_header_valid "$SAB_FILE" "$EXTENSION"; then
  fail_preserving_source "Media container header could not be verified for the .$EXTENSION extension"
fi
resolve_media_tools
if validate_playback "$SAB_FILE" "$EXTENSION"; then
  IN_STREAMS="$MEDIA_VIDEO_CODEC video, $MEDIA_AUDIO_CODEC audio"
else
  if (( $? == 2 )); then
    fail_preserving_source "Incoming playback check was inconclusive. $MEDIA_ERROR"
  fi
  fail_preserving_source "Incoming media did not pass playback validation. $MEDIA_ERROR"
fi

IN_QUALITY=$(quality_label_for "$JOB_NAME")
IN_QUALITY_RANK=$(quality_rank_for "$IN_QUALITY")

ACTION="Imported"
declare -a EXISTING_TARGETS=()
for existing_extension in mkv mp4 m4v ts; do
  existing_candidate="${SEASON_DIR}/${TARGET_STEM}.${existing_extension}"
  if [[ -L "$existing_candidate" || ( -e "$existing_candidate" && ! -f "$existing_candidate" ) ]]; then
    fail_preserving_source "Unexpected file type at the Plex destination: $existing_candidate"
  fi
  [[ -e "$existing_candidate" ]] && EXISTING_TARGETS+=("$existing_candidate")
done
if (( ${#EXISTING_TARGETS[@]} > 1 )); then
  fail_preserving_source "Multiple existing files claim the same Plex episode destination"
fi

EXISTING_TARGET=""
if (( ${#EXISTING_TARGETS[@]} == 1 )); then
  EXISTING_TARGET="${EXISTING_TARGETS[0]}"
  EXISTING_EXTENSION="${EXISTING_TARGET##*.}"
  EXISTING_EXTENSION="${EXISTING_EXTENSION,,}"
  if ! OLD_SIZE=$(media_size "$EXISTING_TARGET") || [[ ! -r "$EXISTING_TARGET" ]]; then
    fail_preserving_source "Existing Plex media could not be read: $EXISTING_TARGET"
  fi
  EXISTING_ID=$(stat -c '%d:%i:%s:%y:%z' -- "$EXISTING_TARGET")
  # A byte-identical match shares the incoming file's successful decode.
  if [[ "$IN_SIZE" == "$OLD_SIZE" ]]; then
    if cmp -s -- "$SAB_FILE" "$EXISTING_TARGET"; then
      if [[ $(stat -c '%d:%i:%s:%y:%z' -- "$SAB_FILE") != "$INCOMING_ID" || \
        $(stat -c '%d:%i:%s:%y:%z' -- "$EXISTING_TARGET") != "$EXISTING_ID" ]]; then
        fail_preserving_source "Media changed during the duplicate comparison"
      fi
      RECORDED_ID=$(state_value_for "$STATE_FILE" file_id "")
      if [[ "$RECORDED_ID" != "$EXISTING_ID" ]] && \
        ! write_state "$STATE_FILE" "$EXISTING_TARGET" "$FEED" \
          "$IN_QUALITY" "$IN_QUALITY_RANK" "$IN_SIZE"; then
        finish "Already imported with warning" "Destination: $EXISTING_TARGET | Could not rebuild state. Source preserved for retry."
        exit 0
      fi
      reject_and_remove "Byte-identical duplicate already exists at $EXISTING_TARGET"
    elif (( $? != 1 )); then
      fail_preserving_source "Could not compare the incoming and existing files"
    fi
  fi
  OLD_HEADER_STATUS=0
  container_header_valid "$EXISTING_TARGET" "$EXISTING_EXTENSION" || OLD_HEADER_STATUS=$?
  if (( OLD_HEADER_STATUS == 2 )); then
    fail_preserving_source "Existing Plex media header could not be read: $EXISTING_TARGET"
  fi
  if (( OLD_SIZE < MIN_FILE_BYTES || OLD_HEADER_STATUS == 1 )); then
    ACTION="Replaced invalid existing media"
  elif validate_playback "$EXISTING_TARGET" "$EXISTING_EXTENSION"; then
    STATE_KNOWN=0
    OLD_FEED=$(state_value_for "$STATE_FILE" feed UNKNOWN)
    OLD_QUALITY_RANK=$(state_value_for "$STATE_FILE" quality_rank 0)
    RECORDED_TARGET=$(state_value_for "$STATE_FILE" target "")
    RECORDED_SIZE=$(state_value_for "$STATE_FILE" size "")
    RECORDED_ID=$(state_value_for "$STATE_FILE" file_id "")
    if [[ "$RECORDED_TARGET" == "$EXISTING_TARGET" && "$RECORDED_SIZE" == "$OLD_SIZE" && \
      "$OLD_QUALITY_RANK" =~ ^[0-3]$ ]]; then
      if [[ "$RECORDED_ID" == "$EXISTING_ID" || ( -z "$RECORDED_ID" && ! "$EXISTING_TARGET" -nt "$STATE_FILE" ) ]]; then
        STATE_KNOWN=1
      fi
    fi

    if incoming_is_upgrade \
      "$FEED" "$OLD_FEED" \
      "$IN_QUALITY_RANK" "$IN_SIZE" \
      "$OLD_QUALITY_RANK" "$OLD_SIZE" "$STATE_KNOWN"; then
      ACTION="Upgraded"
    else
      reject_and_remove \
        "Existing destination was preserved because the incoming release is not a policy-approved upgrade"
    fi
  else
    if (( $? == 2 )); then
      fail_preserving_source "Playback check was inconclusive for the existing file. $MEDIA_ERROR"
    fi
    FAILED_CHECK="$MEDIA_ERROR"
    if validate_playback "$EXISTING_TARGET" "$EXISTING_EXTENSION" || (( $? == 2 )) || \
      [[ "${FAILED_CHECK%%:*}" != "${MEDIA_ERROR%%:*}" ]]; then
      fail_preserving_source "Could not reproduce the existing file's playback failure"
    fi
    printf '[Formula 1] Existing file failed playback validation. %s\n' "$MEDIA_ERROR"
    ACTION="Replaced invalid existing media"
  fi
fi

# Keep the download recoverable until the destination and state are published.
# A reflink is used when supported; otherwise this copies the file.
STAGE_DIR=$(mktemp -d -- "$SEASON_DIR/.formula1-stage.XXXXXX")
STAGED_FILE="$STAGE_DIR/media.partial"
if ! cp --reflink=auto -- "$SAB_FILE" "$STAGED_FILE" || ! chmod 0664 "$STAGED_FILE"; then
  fail_preserving_source "Could not stage the media in the Plex library"
fi

if ! STAGED_SIZE=$(media_size "$STAGED_FILE"); then
  finish "Failed" "Staged media size could not be verified; source was not published"
  exit 1
fi
if [[ "$STAGED_SIZE" != "$IN_SIZE" ]] || \
  ! container_header_valid "$STAGED_FILE" "$EXTENSION"; then
  finish "Failed" "Staged media changed or failed its container check; source was not published"
  exit 1
fi
if [[ $(stat -c '%d:%i:%s:%y:%z' -- "$SAB_FILE") != "$INCOMING_ID" ]]; then
  fail_preserving_source "The source video changed during validation or staging"
fi
if [[ -n "$EXISTING_TARGET" && $(stat -c '%d:%i:%s:%y:%z' -- "$EXISTING_TARGET") != "$EXISTING_ID" ]]; then
  fail_preserving_source "The existing Plex file changed during validation or staging"
fi

if ! mv -fT -- "$STAGED_FILE" "$TARGET"; then
  fail_preserving_source "Could not publish media at $TARGET"
fi
STAGED_FILE=""
if [[ -n "$EXISTING_TARGET" && "$EXISTING_TARGET" != "$TARGET" ]]; then
  if ! rm -f -- "$EXISTING_TARGET"; then
    finish "$ACTION with warning" "Destination: $TARGET | Could not remove previous file: $EXISTING_TARGET | Source preserved."
    exit 0
  fi
fi
if ! write_state "$STATE_FILE" "$TARGET" "$FEED" "$IN_QUALITY" \
  "$IN_QUALITY_RANK" "$IN_SIZE"; then
  finish "$ACTION with warning" "Destination: $TARGET | Could not record state. Source preserved for retry."
  exit 0
fi

if remove_job_directory "$SRC_DIR"; then
  CLEANUP_DETAIL="Source job directory removed"
else
  CLEANUP_STATUS=$?
  if (( CLEANUP_STATUS == 2 )); then
    CLEANUP_DETAIL="WARNING: imported successfully, but cleanup safety check refused the source path: $SRC_DIR"
  else
    CLEANUP_DETAIL="WARNING: imported successfully, but source cleanup is incomplete: $SRC_DIR; $CLEANUP_ERROR"
  fi
fi
finish "$ACTION" \
  "Invocation: environment | Profile: $NAMING_PROFILE | Feed: $FEED | Quality hint: $IN_QUALITY | Streams: $IN_STREAMS | Destination: $TARGET | Media check: FFmpeg sampled video and audio | Cleanup: $CLEANUP_DETAIL"
exit 0
