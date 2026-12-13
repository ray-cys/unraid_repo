#!/usr/bin/env bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
# Release scope: SABnzbd integration.
readonly SCRIPT_VERSION="2.3.0"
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
CMP_TIMEOUT="${F1_COPY_VERIFY_TIMEOUT_SECONDS:-180}"
CLEANUP_RETRIES="${F1_CLEANUP_RETRIES:-3}"
CLEANUP_RETRY_SECONDS="${F1_CLEANUP_RETRY_SECONDS:-1}"

# Use the persistent tool bundle when present, or existing tools on PATH.
# Absolute executable paths can be supplied via F1_FFMPEG and F1_FFPROBE.
FFMPEG="${F1_FFMPEG:-}"
FFPROBE="${F1_FFPROBE:-}"
MEDIA_TOOLS_DIR=/config/formula1-tools
MEDIA_TIMEOUT=30
VALIDATION_BUDGET="${F1_VALIDATION_BUDGET_SECONDS:-120}"
FINGERPRINT_TIMEOUT=45
STATUS_ONLY=false
VERIFY_TOOLS=false
SELF_TEST=false
if [[ "${1:-}" == --verify-tools && $# == 1 ]]; then
  VERIFY_TOOLS=true
  shift
elif [[ "${1:-}" == --self-test && $# == 1 ]]; then
  SELF_TEST=true
  shift
elif [[ "${1:-}" == --status && $# == 1 ]]; then
  STATUS_ONLY=true
  shift
fi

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

# Longer labels precede their constituent words during token matching.
SESSION_NAMES=(
  "Post-Race.Press.Conference" "Post-Qualifying.Show" "Pre-Qualifying.Show"
  "Sprint.Qualifying" "Pre-Sprint.Show" "Post-Sprint.Show"
  "Pre-Race.Show" "Post-Race.Show" "Weekend.Warm-Up"
  "Free.Practice.1" "Free.Practice.2" "Free.Practice.3"
  "Practice.1" "Practice.2" "Practice.3" "Sprint.Shootout"
  "FP1" "FP2" "FP3" "Qualifying" "Sprint" "Race"
)

canonical_session() {
  case "$1" in
    *Practice.1) printf 'FP1' ;;
    *Practice.2) printf 'FP2' ;;
    *Practice.3) printf 'FP3' ;;
    Sprint.Shootout) printf 'Sprint.Qualifying' ;;
    *) printf '%s' "$1" ;;
  esac
}

if [[ "${1:-}" == --session-aliases && $# == 1 ]]; then
  for alias in "${SESSION_NAMES[@]}"; do
    slot=$(canonical_session "$alias")
    printf '%s\t%s\n' "${EPISODE_NUMBER[$slot]}" "$alias"
  done
  exit 0
fi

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
  if [[ -n "${RECEIPT_FILE:-}" ]]; then
    write_receipt "$outcome" "$detail" || printf '[Formula 1] Could not save outcome receipt.\n'
  fi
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

parse_session() {
  local LC_ALL=C IFS=' '
  local text="${1//[-._]/ }" word alias label haystack event="" tail=""
  local index length end=0 start=-1
  local -a words label_words
  IFS=' ' read -r -a words <<< "$text"
  for index in "${!words[@]}"; do
    word="${words[index],,}"
    case "$word" in
      f1tv|f1live|f1kids|antp|sky|web|webrip|1080p|2160p|720p|h264|h265|x264|x265|hevc) break ;;
      live) if (( start >= 0 )); then break; fi ;;
    esac
    (( index < end )) && continue
    haystack="${words[*]:index}"
    haystack="${haystack,,} "
    for alias in "${SESSION_NAMES[@]}"; do
      label="${alias//[-.]/ }"
      [[ "$haystack" == "${label,,} "* ]] || continue
      (( start == -1 )) || return 1
      start="$index"
      IFS=' ' read -r -a label_words <<< "$label"
      length="${#label_words[@]}"
      end=$((index + length))
      SESSION_KEY=$(canonical_session "$alias")
      break
    done
    if (( start == -1 )); then
      event+="${event:+ }${words[index]}"
    elif (( index >= end )); then
      tail+="${tail:+ }${word}"
    fi
  done
  (( start > 0 )) || return 1
  [[ "$tail" =~ ^((session|proper|repack|rerip|internal|v[0-9]+)([[:space:]]|$))*$ ]] || return 1
  EVENT_RAW="$event"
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
  elif [[ "$value" =~ (^|[._[:space:]-])ANTP([._[:space:]-]|$) ]]; then
    printf '%s' "ANTP"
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

write_receipt() {
  local outcome="$1" detail="$2" temp
  temp=$(mktemp -- "${RECEIPT_FILE}.XXXXXX") || return 1
  if {
    printf 'time=%s\noutcome=%s\njob=%s\n' "$(date -u +%FT%TZ)" "$outcome" "$JOB_NAME"
    printf 'reason=%s\nretain_until=%s\n' "${detail//$'\n'/ }" "${RETAIN_UNTIL:-}"
  } > "$temp" && mv -fT -- "$temp" "$RECEIPT_FILE"; then
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

request_library_audit() {
  local path="$1" identity temp
  identity=$(TZ=UTC stat -c '%i:%s:%y:%z' -- "$path") || return 1
  temp=$(mktemp -- "$STATE_DIR/audit/.request.XXXXXX") || return 1
  # Different containers can mount the same share with different device IDs.
  # The reader must check this inode/size/timestamp identity on its own path.
  if printf 'media=%s\nidentity=%s\nrequested=%s\n' "$path" "$identity" "$(date +%s)" > "$temp" && \
    chmod 0640 "$temp" && mv -fT -- "$temp" "$STATE_DIR/audit/$TARGET_KEY.request"; then
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

report_status() {
  resolve_media_tools
  printf 'Validation tools: %s\n' "$TOOL_LABEL"
  printf 'Tool fingerprint: %s\n' "$TOOL_ID"
  printf 'Receipts by outcome (one latest result per job):\n'
  local path
  local -a receipts=()
  for path in "$STATE_DIR"/receipts/*.result; do
    [[ -f "$path" && ! -L "$path" ]] && receipts+=("$path")
  done
  if (( ${#receipts[@]} == 0 )); then
    printf 'No job receipts recorded.\n'
    return 0
  fi
  awk '/^outcome=/ {count[substr($0,9)]++} END {for (key in count) print count[key], key}' "${receipts[@]}" | sort -nr
  printf 'Held-media review dates reached: '
  awk -v today="$(date -u +%F)" '/^retain_until=20/ && substr($0,14) <= today {count++} END{print count+0}' "${receipts[@]}"
  printf 'Latest job receipts:\n'
  awk -F= '/^time=/{stamp=substr($0,6)} /^outcome=/{outcome=substr($0,9)} /^job=/{job=substr($0,5)} /^reason=/{reason=substr($0,8)} /^retain_until=/{print stamp " | " outcome " | " job " | " reason (length($0)>13 ? " | Review after " substr($0,14) : "")}' "${receipts[@]}" | sort -r | sed -n '1,8p'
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
  local encoder decoder manifest=""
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
  MEDIA_DEADLINE=$((SECONDS + VALIDATION_BUDGET))
  encoder=$(media_command "$FFMPEG" -version 2>&1) || fail_preserving_source "FFmpeg version check failed"
  decoder=$(media_command "$FFPROBE" -version 2>&1) || fail_preserving_source "FFprobe version check failed"
  TOOL_LABEL="${encoder%%$'\n'*} | ${decoder%%$'\n'*}"
  if [[ "$FFMPEG" == "$MEDIA_TOOLS_DIR/ffmpeg" && "$FFPROBE" == "$MEDIA_TOOLS_DIR/ffprobe" && -r "$MEDIA_TOOLS_DIR/manifest.sha256" ]]; then
    manifest=$(sha256sum -- "$MEDIA_TOOLS_DIR/manifest.sha256") || return 1
  fi
  TOOL_ID=$(printf '%s\n' "$SCRIPT_VERSION" "$encoder" "$decoder" "$manifest" \
    "$(file_identity "$FFMPEG")" "$(file_identity "$FFPROBE")" | sha256sum)
  TOOL_ID="${TOOL_ID%% *}"
}

media_command() {
  local remaining=$((MEDIA_DEADLINE - SECONDS))
  (( remaining > 0 )) || { printf 'Validation time budget exhausted\n' >&2; return 124; }
  if (( remaining > MEDIA_TIMEOUT )); then remaining="$MEDIA_TIMEOUT"; fi
  timeout -k 2 "$remaining" "$@"
}

file_identity() {
  stat -Lc '%d:%i:%s:%y:%z' -- "$1"
}

publish_identity() {
  stat -c '%d:%i:%s:%y' -- "$1"
}

read_cached_media() {
  local cache="$1" id duration video audio height fps depth coverage video_ms audio_ms language
  [[ -f "$cache" && ! -L "$cache" ]] || return 1
  IFS='|' read -r id duration video audio height fps depth coverage video_ms audio_ms language < "$cache" || return 1
  [[ "$id" == "$CACHE_KEY" && "$duration" =~ ^[0-9]+$ && "$height" =~ ^[0-9]+$ && \
    "$fps" =~ ^[0-9]+$ && "$depth" =~ ^[0-9]+$ && "$video" =~ ^[a-zA-Z0-9_]+$ && \
    "$audio" =~ ^[a-zA-Z0-9_]+$ && "$coverage" =~ ^(start|start-mid|start-mid-late)$ && \
    "$video_ms" =~ ^[0-9]+$ && "$audio_ms" =~ ^[0-9]+$ ]] || return 1
  MEDIA_DURATION="$duration" MEDIA_VIDEO_CODEC="$video" MEDIA_AUDIO_CODEC="$audio"
  MEDIA_HEIGHT="$height" MEDIA_FPS="$fps" MEDIA_DEPTH="$depth" MEDIA_COVERAGE="$coverage"
  MEDIA_VIDEO_MS="$video_ms" MEDIA_AUDIO_MS="$audio_ms"
  MEDIA_AUDIO_LANGUAGE="$language"
}

cache_media() {
  local file="$1" extension="$2" identity="$3" key temp
  [[ $(file_identity "$file") == "$identity" ]] || return 1
  key=$(printf '%s\n' "$TOOL_ID" "$extension" "$identity" | sha256sum) || return 1
  key="${key%% *}"
  temp=$(mktemp -- "$STATE_DIR/validation/.result.XXXXXX") || return 1
  if printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$key" "$MEDIA_DURATION" "$MEDIA_VIDEO_CODEC" \
    "$MEDIA_AUDIO_CODEC" "$MEDIA_HEIGHT" "$MEDIA_FPS" "$MEDIA_DEPTH" "$MEDIA_COVERAGE" \
    "$MEDIA_VIDEO_MS" "$MEDIA_AUDIO_MS" "$MEDIA_AUDIO_LANGUAGE" > "$temp" && \
    mv -fT -- "$temp" "$STATE_DIR/validation/$key.pass"; then
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

validate_cached() {
  local file="$1" extension="$2" initial CACHE_KEY
  MEDIA_ERROR="" MEDIA_FAILURE_KEY=""
  initial=$(file_identity "$file") || { MEDIA_ERROR="File identity is unreadable"; return 2; }
  CACHE_KEY=$(printf '%s\n' "$TOOL_ID" "$extension" "$initial" | sha256sum) || return 2
  CACHE_KEY="${CACHE_KEY%% *}"
  if read_cached_media "$STATE_DIR/validation/$CACHE_KEY.pass"; then
    printf '[Formula 1] Reused validation for unchanged file.\n'
  else
    local verdict=0
    validate_playback "$file" "$extension" || verdict=$?
    [[ $(file_identity "$file") == "$initial" ]] || { MEDIA_ERROR="File changed during validation"; return 2; }
    (( verdict == 0 )) || return "$verdict"
    cache_media "$file" "$extension" "$initial" || printf '[Formula 1] Could not save validation cache.\n'
  fi
  [[ $(file_identity "$file") == "$initial" ]] || { MEDIA_ERROR="File changed during validation"; return 2; }
}

confirm_media_failure() {
  local file="$1" extension="$2" identity="$3" sample="${4:-}"
  local first_key="$MEDIA_FAILURE_KEY" verdict=0
  [[ -n "$first_key" && $(file_identity "$file") == "$identity" ]] || return 1
  validate_playback "$file" "$extension" "$sample" || verdict=$?
  [[ "$verdict" == 1 && "$MEDIA_FAILURE_KEY" == "$first_key" && \
    $(file_identity "$file") == "$identity" ]]
}

bad_payload_receipt() {
  local file="$1" detail="$2" bytes stamp checksum receipt temp
  bytes=$(media_size "$file") || return 1
  stamp=$(file_identity "$file") || return 1
  checksum=$(timeout -k 2 "$FINGERPRINT_TIMEOUT" sha256sum < "$file") || return 1
  [[ $(file_identity "$file") == "$stamp" ]] || return 1
  checksum="${checksum%% *}"
  receipt="$STATE_DIR/bad/$bytes/$checksum.bad"
  RETAIN_UNTIL=$(date -u -d '+14 days' +%F)
  if [[ -f "$receipt" && ! -L "$receipt" ]]; then
    BAD_DETAIL="Previously confirmed bad payload (SHA-256 ${checksum:0:12}); $detail"
    return 0
  fi
  temp=$(mktemp -- "$STATE_DIR/bad/.result.XXXXXX") || return 1
  if printf 'sha256=%s\nsize=%s\ntool_id=%s\nreason=%s\n' "$checksum" "$bytes" "$TOOL_ID" "$detail" > "$temp" && \
    mv -fT -- "$temp" "$receipt"; then
    BAD_DETAIL="$detail (SHA-256 ${checksum:0:12})"
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

known_bad_payload() {
  local file="$1" bytes="$2" id="$3" checksum record
  local -a prior=("$STATE_DIR/bad/$bytes/"*.bad)
  [[ -f "${prior[0]}" ]] || return 1
  checksum=$(media_command sha256sum < "$file") || return 1
  [[ $(file_identity "$file") == "$id" ]] || return 1
  record="$STATE_DIR/bad/$bytes/${checksum%% *}.bad"
  [[ -f "$record" && ! -L "$record" ]] || return 1
  [[ $(state_value_for "$record" tool_id "") == "$TOOL_ID" ]] || return 1
  BAD_DETAIL=$(state_value_for "$record" reason "previously failed decoding")
  RETAIN_UNTIL=$(date -u -d '+14 days' +%F)
}

# Returns 1 for media rejected by the tools, or 2 for an inconclusive check.
validate_playback() {
  local file="$1" extension="$2" sample="${3:-}" demuxer duration output offset result sample_index
  local -a offsets=(0)
  MEDIA_ERROR="" MEDIA_FAILURE_KEY=""
  MEDIA_COVERAGE=start

  case "$extension" in
    mkv) demuxer=matroska ;;
    mp4|m4v) demuxer=mov ;;
    ts) demuxer=mpegts ;;
  esac

  probe_media "$file" "$demuxer" || return $?
  duration="$MEDIA_DURATION"
  if [[ -n "$sample" ]]; then
    offsets=("$sample")
  elif (( duration >= 30 )); then
    offsets+=("$((duration / 2))" "$((duration * 9 / 10))" \
      "$((duration * 3 / 4))" "$((duration * 3 / 5))")
  fi

  for sample_index in "${!offsets[@]}"; do
    offset="${offsets[$sample_index]}"
    if output=$(media_command "$FFMPEG" -hide_banner -nostdin \
      -v error -xerror -abort_on empty_output_stream -ss "$offset" -threads 2 \
      -protocol_whitelist file -f "$demuxer" -i "$file" \
      -map 0:V:0 -map 0:a:0 -t 3 -f null - 2>&1); then
      if [[ -z "$output" ]]; then
        if (( sample_index == 1 )); then MEDIA_COVERAGE="start-mid"; fi
        if (( sample_index >= 2 )); then MEDIA_COVERAGE="start-mid-late"; return 0; fi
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
    classify_media_tool_failure "$result" "$output" "decode:$offset"
    return $?
  done
  if (( ${#offsets[@]} > 1 )); then
    printf '[Formula 1] Late seek returned no frames. Start and midpoint checks passed.\n'
  fi
  return 0
}

duration_ms() {
  local value="$1" hours=0 minutes=0 seconds fraction
  if [[ "$value" =~ ^([0-9]{1,3}):([0-5][0-9]):([0-5][0-9])(\.([0-9]{1,9}))?$ ]]; then
    hours="${BASH_REMATCH[1]}" minutes="${BASH_REMATCH[2]}"
    seconds="${BASH_REMATCH[3]}" fraction="${BASH_REMATCH[5]}"
  elif [[ "$value" =~ ^([0-9]{1,8})(\.([0-9]{1,9}))?$ ]]; then
    seconds="${BASH_REMATCH[1]}" fraction="${BASH_REMATCH[3]}"
  else
    printf '0'
    return 0
  fi
  fraction="${fraction}000"
  printf '%s' "$(( (10#$hours * 3600 + 10#$minutes * 60 + 10#$seconds) * 1000 + 10#${fraction:0:3} ))"
}

# Inspect the same primary streams selected for sample decoding. Keep the
# format diagnostics separate from the codec verdict, even when FFprobe
# prints a diagnostic and returns success.
probe_media() {
  local file="$1" demuxer="$2" output result line field codec tag kind attached
  local diagnostic="" duration="" video_found=0 audio_found=0 height rate depth pix_fmt
  local stream_duration tag_duration stream_index stream_ms
  local -a fields
  MEDIA_VIDEO_CODEC=""
  MEDIA_AUDIO_CODEC=""
  MEDIA_AUDIO_LANGUAGE=""
  MEDIA_DURATION=0
  MEDIA_VIDEO_MS=0 MEDIA_AUDIO_MS=0
  MEDIA_HEIGHT=0 MEDIA_FPS=0 MEDIA_DEPTH=0
  if output=$(media_command "$FFPROBE" -v error \
    -protocol_whitelist file -f "$demuxer" \
    -show_entries 'format=duration:stream=index,codec_type,codec_name,codec_tag_string,height,avg_frame_rate,r_frame_rate,bits_per_raw_sample,pix_fmt,duration:stream_disposition=attached_pic:stream_tags=DURATION,language' \
    -of compact=p=1:nk=0 -i "$file" 2>&1); then
    while IFS= read -r line; do
      case "$line" in
        stream\|*)
          codec="" tag="" kind="" attached=0 height="" rate="" depth="" pix_fmt=""
          stream_duration="" tag_duration="" stream_index="" language=""
          IFS='|' read -r -a fields <<< "$line"
          for field in "${fields[@]}"; do
            case "$field" in
              codec_name=*) codec="${field#*=}" ;;
              codec_tag_string=*) tag="${field#*=}" ;;
              codec_type=*) kind="${field#*=}" ;;
              index=*) stream_index="${field#*=}" ;;
              duration=*) stream_duration="${field#*=}" ;;
              tag:DURATION=*|tag:duration=*) tag_duration="${field#*=}" ;;
              tag:language=*) language="${field#*=}" ;;
              height=*) height="${field#*=}" ;;
              r_frame_rate=*) rate="${field#*=}" ;;
              avg_frame_rate=*) [[ "${field#*=}" == 0/0 ]] || rate="${field#*=}" ;;
              bits_per_raw_sample=*) depth="${field#*=}" ;;
              pix_fmt=*) pix_fmt="${field#*=}" ;;
              disposition:attached_pic=*) attached="${field#*=}" ;;
            esac
          done
          stream_ms=$(duration_ms "$stream_duration")
          if (( stream_ms == 0 )); then stream_ms=$(duration_ms "$tag_duration"); fi
          if [[ "$kind" == video && "$attached" == 0 && "$video_found" == 0 ]]; then
            video_found=1
            MEDIA_VIDEO_CODEC="$codec"
            MEDIA_VIDEO_MS="$stream_ms"
            if [[ "$height" =~ ^[1-9][0-9]{0,4}$ ]]; then MEDIA_HEIGHT="$height"; fi
            if [[ "$rate" =~ ^([1-9][0-9]{0,6})/([1-9][0-9]{0,6})$ ]]; then
              MEDIA_FPS=$((1000 * BASH_REMATCH[1] / BASH_REMATCH[2]))
            fi
            if [[ "$depth" =~ ^(8|9|10|12|14|16)$ ]]; then
              MEDIA_DEPTH="$depth"
            elif [[ "$pix_fmt" =~ (9|10|12|14|16)(le|be)$ ]]; then
              MEDIA_DEPTH="${BASH_REMATCH[1]}"
            elif [[ "$pix_fmt" =~ ^yuvj?(420|422|444)p$ ]]; then
              MEDIA_DEPTH=8
            fi
          elif [[ "$kind" == audio && "$audio_found" == 0 ]]; then
            audio_found=1
            MEDIA_AUDIO_CODEC="$codec"
            MEDIA_AUDIO_MS="$stream_ms"
            MEDIA_AUDIO_LANGUAGE="${language,,}"
          else
            continue
          fi
          if [[ "$tag" == encv || "$tag" == enca ]]; then
            MEDIA_ERROR="ffprobe: protected $kind track ($tag)"
            MEDIA_FAILURE_KEY="probe:protected:$kind:$stream_index:$tag"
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
    classify_media_tool_failure "$result" "$output" probe
    return $?
  fi
  if [[ -n "$diagnostic" ]]; then
    MEDIA_ERROR="ffprobe: $diagnostic"
    classify_media_tool_failure 1 "$output" probe
    return $?
  fi
  if (( video_found == 0 || audio_found == 0 )); then
    MEDIA_ERROR="ffprobe: missing primary video or audio stream"
    return 2
  fi
  if [[ -z "$MEDIA_VIDEO_CODEC" || "$MEDIA_VIDEO_CODEC" == unknown || \
    -z "$MEDIA_AUDIO_CODEC" || "$MEDIA_AUDIO_CODEC" == unknown ]]; then
    MEDIA_ERROR="ffprobe: could not identify the primary video or audio codec"
    return 2
  fi
  if (( MEDIA_VIDEO_MS > 0 && MEDIA_AUDIO_MS > 0 )); then
    MEDIA_DURATION=$(( (MEDIA_VIDEO_MS < MEDIA_AUDIO_MS ? MEDIA_VIDEO_MS : MEDIA_AUDIO_MS) / 1000 ))
  elif [[ "$duration" =~ ^[0-9]{1,8}([.][0-9]+)?$ ]]; then
    MEDIA_DURATION=$((10#${duration%%.*}))
  elif [[ "$duration" != N/A ]]; then
    MEDIA_ERROR="ffprobe: unexpected duration output"
    return 2
  fi
  return 0
}

classify_media_tool_failure() {
  local result="$1" output="${2,,}" phase="$3" line candidate stream=""
  if (( (result >= 124 && result <= 127) || result == 137 || result == 143 )) || \
    [[ "$output" == *"input/output error"* || \
    "$output" == *"permission denied"* || "$output" == *"no such file"* || \
    "$output" == *"unrecognized option"* || "$output" == *"error loading shared"* || \
    "$output" == *"error relocating"* || "$output" == *"cannot allocate memory"* || \
    "$output" == *"resource temporarily unavailable"* || \
    "$output" == *"decoder"*"not found"* ]]; then
    return 2
  fi
  if [[ "$phase" == probe && ( "$output" == *"ebml header parsing failed"* || \
    "$output" == *"moov atom not found"* || "$output" == *"invalid data found when processing input"* ) ]]; then
    MEDIA_FAILURE_KEY="probe:malformed-container"
    return 1
  fi
  if [[ "$phase" == decode:* ]]; then
    while IFS= read -r line; do
      [[ "$line" =~ \[(vist|aist)\#([0-9]+:[0-9]+) ]] || continue
      candidate="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
      [[ "$line" == *"error submitting packet to decoder"* || "$line" == *"error while decoding"* || \
        "$line" == *"invalid data found when processing input"* ]] || continue
      [[ -z "$stream" || "$stream" == "$candidate" ]] || return 2
      stream="$candidate"
    done <<< "$output"
    if [[ -n "$stream" ]]; then
      MEDIA_FAILURE_KEY="$phase:$stream"
      return 1
    fi
  fi
  return 2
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
compare_programme_duration() {
  local a="$1" b="$2" tolerance diff
  (( a > 0 && b > 0 )) || return 2
  tolerance=$((b / 20))
  if (( tolerance < 5000 )); then tolerance=5000; fi
  if (( tolerance > 90000 )); then tolerance=90000; fi
  diff=$((a - b))
  (( diff >= -tolerance && diff <= tolerance ))
}

incoming_is_upgrade() {
  local existing_feed="$1" state_known="$2"
  if (( IN_HEIGHT > 0 && MEDIA_HEIGHT > 0 && IN_HEIGHT != MEDIA_HEIGHT )); then
    (( IN_HEIGHT > MEDIA_HEIGHT ))
    return $?
  fi

  if (( IN_FPS > 0 && MEDIA_FPS > 0 )); then
    (( IN_FPS >= MEDIA_FPS - 1000 )) || return 1
    (( IN_FPS <= MEDIA_FPS + 1000 )) || return 0
  fi
  # Prefer the compatibility of an existing 8-bit AVC encode at equal
  # resolution and rate. Higher bit depth alone is not an upgrade.
  if [[ "$MEDIA_VIDEO_CODEC" == h264 && "$MEDIA_DEPTH" == 8 ]] && \
    [[ "$IN_VIDEO_CODEC" != h264 || "$IN_DEPTH" != 8 ]]; then
    return 1
  fi
  if [[ "$IN_VIDEO_CODEC" == h264 && "$IN_DEPTH" == 8 ]] && \
    [[ "$MEDIA_VIDEO_CODEC" != h264 || "$MEDIA_DEPTH" != 8 ]]; then
    return 0
  fi
  if (( state_known == 1 )); then
    if is_preferred_feed "$FEED" && ! is_preferred_feed "$existing_feed"; then return 0; fi
    if is_preferred_feed "$existing_feed" && ! is_preferred_feed "$FEED"; then return 1; fi
  fi
  return 1
}

slot_media_file() {
  local file="$1" name="${1##*/}" stem ext
  ext="${name##*.}"
  case "${ext,,}" in mkv|mp4|m4v|ts) ;; *) return 1 ;; esac
  stem="${name%.*}"
  [[ "${stem^^}" =~ ^(S${ROUND}E${EPISODE}|${ROUND}X${EPISODE})([^[:alnum:]]|$) ]]
}

record_publish() {
  local temp new_id
  new_id=$(publish_identity "$STAGED_FILE") || return 1
  temp=$(mktemp -- "${JOURNAL}.XXXXXX") || return 1
  if printf 'old=%s\nold_id=%s\nnew=%s\nnew_id=%s\nfeed=%s\nquality=%s\nrank=%s\nsize=%s\n' \
    "${EXISTING_TARGET##*/}" "$EXISTING_ID" "${TARGET##*/}" "$new_id" \
    "$FEED" "$IN_QUALITY" "$IN_QUALITY_RANK" "$IN_SIZE" > "$temp" && \
    mv -fT -- "$temp" "$JOURNAL"; then
    return 0
  fi
  rm -f -- "$temp"
  return 1
}

recover_publish() {
  local key value old="" new="" old_id="" new_id="" feed="" quality="" rank="" size=""
  [[ -e "$JOURNAL" || -L "$JOURNAL" ]] || return 0
  [[ -f "$JOURNAL" && ! -L "$JOURNAL" ]] || return 1
  while IFS='=' read -r key value; do
    case "$key" in
      old) old="$value" ;; new) new="$value" ;;
      old_id) old_id="$value" ;; new_id) new_id="$value" ;;
      feed) feed="$value" ;; quality) quality="$value" ;;
      rank) rank="$value" ;; size) size="$value" ;;
      *) return 1 ;;
    esac
  done < "$JOURNAL"
  [[ -n "$old" && -n "$new" && "$old" != "$new" && "$old" != */* && "$new" != */* && \
    -n "$old_id" && -n "$new_id" && "$rank" =~ ^[0-3]$ && "$size" =~ ^[0-9]+$ ]] || return 1
  slot_media_file "$old" && slot_media_file "$new" || return 1
  old="$SEASON_DIR/$old"
  new="$SEASON_DIR/$new"
  [[ ! -L "$old" && ! -L "$new" ]] || return 1
  if [[ ! -e "$new" ]]; then
    [[ -f "$old" && $(file_identity "$old") == "$old_id" ]] || return 1
    rm -f -- "$JOURNAL"
    return $?
  fi
  [[ -f "$new" && $(publish_identity "$new") == "$new_id" ]] || return 1
  if [[ -e "$old" ]]; then
    [[ -f "$old" && $(file_identity "$old") == "$old_id" ]] || return 1
    rm -f -- "$old" || return 1
  fi
  write_state "$STATE_FILE" "$new" "$feed" "$quality" "$rank" "$size" || return 1
  rm -f -- "$JOURNAL" || return 1
  printf '[Formula 1] Recovered an interrupted replacement: %s\n' "$new"
}

# ---------------------------------------------------------------------------
# Load and validate the SABnzbd invocation before examining or deleting anything
# ---------------------------------------------------------------------------

if [[ ! "$VALIDATION_BUDGET" =~ ^[1-9][0-9]{0,2}$ ]] || (( VALIDATION_BUDGET > 300 )); then
  fail_preserving_source "F1_VALIDATION_BUDGET_SECONDS must be between 1 and 300"
fi
if [[ "$STATUS_ONLY" == true ]]; then
  report_status
  exit 0
fi
if [[ "$VERIFY_TOOLS" == true ]]; then
  resolve_media_tools
  if [[ "$FFMPEG" == "$MEDIA_TOOLS_DIR/ffmpeg" && "$FFPROBE" == "$MEDIA_TOOLS_DIR/ffprobe" ]]; then
    [[ -r "$MEDIA_TOOLS_DIR/manifest.sha256" ]] || fail_preserving_source "Approved bundle checksum manifest is missing"
    if ! (cd -- "$MEDIA_TOOLS_DIR" && sha256sum --check --quiet manifest.sha256); then
      fail_preserving_source "Approved bundle checksum verification failed"
    fi
  fi
  printf 'Verified tools: %s\nTool fingerprint: %s\n' "$TOOL_LABEL" "$TOOL_ID"
  exit 0
fi
if [[ "$SELF_TEST" == true ]]; then
  # Run the real importer against a disposable source and library.
  (
    fixture=$(mktemp -d)
    trap 'rm -rf -- "$fixture"' EXIT
    resolve_media_tools
    export F1_FFMPEG="$FFMPEG" F1_FFPROBE="$FFPROBE"
    export F1_DEST_DIR="$fixture/library" F1_SAB_COMPLETED_ROOT="$fixture/complete"
    export F1_SAB_JOB_PARENT="$fixture/complete/formula1" F1_SCRIPT_STATE_DIR="$fixture/state"
    export F1_MIN_FILE_BYTES=16 F1_NAMING_PROFILE=current
    fixture_title=Formula1.2027.Round01.Example.Sprint.Shootout.F1TV.English-MWR
    fixture_source="$F1_SAB_JOB_PARENT/$fixture_title"
    mkdir -p -- "$fixture_source"
    media_command "$FFMPEG" -v error -nostdin -f lavfi -i 'testsrc2=size=96x54:rate=10' \
      -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 4 -c:v libx264 -preset ultrafast \
      -c:a aac -metadata:s:a:0 language=eng "$fixture_source/check.mkv"
    SAB_CAT=f1 SAB_PP_STATUS=0 SAB_NZO_ID=synthetic-f1-check SAB_FINAL_NAME="$fixture_title" \
      SAB_COMPLETE_DIR="$fixture_source" "${BASH_SOURCE[0]}"
    [[ -s "$F1_DEST_DIR/F1 2027/Season 01/S01E03 - Example Grand Prix - Sprint.Qualifying.mkv" ]]
    [[ ! -e "$fixture_source" ]]
    printf 'Formula 1 synthetic import passed.\n'
  )
  exit 0
fi
if (( $# > 0 )); then
  fail_preserving_source "This release requires SABnzbd 5.2+ post-processing environment variables"
fi
if [[ -z "${SAB_COMPLETE_DIR:-}${SAB_FINAL_NAME:-}${SAB_PP_STATUS:-}${SAB_CAT:-}${SAB_SCRIPT:-}" ]]; then
  finish "Skipped" \
    "No SABnzbd post-processing context supplied; run this script through a SABnzbd category"
  exit 0
fi
JOB_NAME="${SAB_FINAL_NAME:-unknown}"
[[ ! "$JOB_NAME" =~ [[:cntrl:]/] ]] || fail_preserving_source "Invalid job name"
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
  "$CMP_TIMEOUT" \
  "$CLEANUP_RETRIES" \
  "$CLEANUP_RETRY_SECONDS"; do
  if [[ ! "$numeric_setting" =~ ^(0|[1-9][0-9]{0,11})$ ]]; then
    finish "Failed" "File-size and cleanup settings must be non-negative integers"
    exit 1
  fi
done
if (( MIN_FILE_BYTES < 1 || CLEANUP_RETRIES < 1 || CMP_TIMEOUT < 1 || CMP_TIMEOUT > 3600 )); then
  finish "Failed" \
    "Minimum file size and cleanup retries must be positive; copy verification timeout must be 1–3600 seconds"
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
mkdir -p -- "$STATE_DIR"/{locks,targets,validation,receipts,bad,audit}
RECEIPT_FILE="$STATE_DIR/receipts/$(state_key_for "${SAB_NZO_ID:-$SRC_DIR}")-$SOURCE_ID.result"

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
  fail_preserving_source "No supported primary video was found"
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
  fail_preserving_source "Job name does not match Formula1.YEAR.RoundNN.EVENT.PROGRAM"
fi

YEAR="${BASH_REMATCH[1]}"
ROUND_NUMBER=$((10#${BASH_REMATCH[3]}))
REMAINDER="${BASH_REMATCH[4]}"

if (( ROUND_NUMBER == 0 )); then
  reject_and_remove "Pre-season testing (Round 00) is disabled"
fi
if (( ROUND_NUMBER < 1 || ROUND_NUMBER > 30 )); then
  fail_preserving_source "Race round is outside the supported range 1-30"
fi

SESSION_KEY=""
EVENT_RAW=""
if ! parse_session "$REMAINDER"; then
  fail_preserving_source "Unsupported or ambiguous Formula 1 session"
fi

EVENT=$(normalize_words "$EVENT_RAW")
EVENT=$(printf '%s' "$EVENT" | sed -E 's/[[:space:]]+(Grand Prix|GP)$//I; s/[[:space:]]+$//')
if [[ -z "$EVENT" ]]; then
  fail_preserving_source "Race event name is empty after normalization"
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

if [[ "$NAMING_PROFILE" == "current" ]]; then
  PROGRAM_LABEL="${CURRENT_LABEL[$SESSION_KEY]}"
  TARGET_STEM="S${ROUND}E${EPISODE} - ${EVENT} Grand Prix - ${PROGRAM_LABEL}"
else
  PROGRAM_LABEL="${KOMETA_LABEL[$SESSION_KEY]}"
  TARGET_STEM="${ROUND}x${EPISODE} - ${EVENT} GP - ${PROGRAM_LABEL}"
fi

TARGET_NAME="${TARGET_STEM}.${EXTENSION}"
TARGET="${SEASON_DIR}/${TARGET_NAME}"
TARGET_KEY=$(state_key_for "${DEST_DIR}/${YEAR}/${ROUND}/${EPISODE}")
TARGET_LOCK="${STATE_DIR}/locks/${TARGET_KEY}.flock"
STATE_FILE="${STATE_DIR}/targets/${TARGET_KEY}.state"
JOURNAL="${STATE_DIR}/targets/${TARGET_KEY}.publish"

if ! acquire_target_lock "$TARGET_LOCK"; then
  finish "Failed" "Another job is already processing this Formula 1 episode; source preserved"
  exit 1
fi
recover_publish || fail_preserving_source "Interrupted publish needs review for slot S${ROUND}E${EPISODE}"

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
if known_bad_payload "$SAB_FILE" "$IN_SIZE" "$INCOMING_ID"; then
  finish "Held: repeated bad media" "Previously confirmed bad payload; $BAD_DETAIL; source preserved"
  exit 1
fi
if validate_cached "$SAB_FILE" "$EXTENSION"; then
  IN_STREAMS="$MEDIA_VIDEO_CODEC video, $MEDIA_AUDIO_CODEC audio"
else
  if (( $? == 2 )); then
    fail_preserving_source "Incoming playback check was inconclusive. $MEDIA_ERROR"
  fi
  if ! confirm_media_failure "$SAB_FILE" "$EXTENSION" "$INCOMING_ID"; then
    fail_preserving_source "Incoming media failure could not be confirmed at the same stream and position"
  fi
  BAD_DETAIL="$MEDIA_ERROR"
  mkdir -p -- "$STATE_DIR/bad/$IN_SIZE"
  bad_payload_receipt "$SAB_FILE" "$BAD_DETAIL" || printf '[Formula 1] Could not fingerprint the held file.\n'
  finish "Held: invalid media" "Incoming media did not pass playback validation. $BAD_DETAIL; source preserved"
  exit 1
fi
if [[ ! "$JOB_NAME" =~ (^|[._[:space:]-])[Mm][Ww][Rr]([._[:space:]-]|$) && \
      ! "$MEDIA_AUDIO_LANGUAGE" =~ ^(eng|en)([-_][a-z0-9]+)*$ ]]; then
  finish "Held: English audio unverified" "Alternate release requires an English-tagged primary audio track (found ${MEDIA_AUDIO_LANGUAGE:-untagged}); source preserved"
  exit 1
fi
IN_AUDIO_LANGUAGE="$MEDIA_AUDIO_LANGUAGE"
IN_VIDEO_CODEC="$MEDIA_VIDEO_CODEC"
IN_DURATION="$MEDIA_DURATION" IN_AUDIO_CODEC="$MEDIA_AUDIO_CODEC"
IN_VIDEO_MS="$MEDIA_VIDEO_MS" IN_AUDIO_MS="$MEDIA_AUDIO_MS"
IN_HEIGHT="$MEDIA_HEIGHT" IN_FPS="$MEDIA_FPS" IN_DEPTH="$MEDIA_DEPTH" IN_COVERAGE="$MEDIA_COVERAGE"

IN_QUALITY=$(quality_label_for "$JOB_NAME")
IN_QUALITY_RANK=$(quality_rank_for "$IN_QUALITY")

ACTION="Imported"
declare -a EXISTING_TARGETS=()
for existing_candidate in "$SEASON_DIR"/*; do
  slot_media_file "$existing_candidate" || continue
  if [[ -L "$existing_candidate" || ( -e "$existing_candidate" && ! -f "$existing_candidate" ) ]]; then
    fail_preserving_source "Unexpected file type at the Plex destination: $existing_candidate"
  fi
  [[ -e "$existing_candidate" ]] && EXISTING_TARGETS+=("$existing_candidate")
done
if (( ${#EXISTING_TARGETS[@]} > 1 )); then
  fail_preserving_source "Multiple existing files claim the same Plex episode destination slot"
fi

EXISTING_TARGET=""
if (( ${#EXISTING_TARGETS[@]} == 1 )); then
  EXISTING_TARGET="${EXISTING_TARGETS[0]}"
  [[ ! "$EXISTING_TARGET" =~ [[:cntrl:]] ]] || fail_preserving_source "Existing destination contains a control character"
  # Retain the library's current display name across event aliases or
  # profile changes. Only replace its extension when the format changes.
  if [[ "${EXISTING_TARGET##*.}" == "$EXTENSION" ]]; then
    TARGET="$EXISTING_TARGET"
  else
    TARGET="${EXISTING_TARGET%.*}.$EXTENSION"
  fi
  EXISTING_EXTENSION="${EXISTING_TARGET##*.}"
  EXISTING_EXTENSION="${EXISTING_EXTENSION,,}"
  if ! OLD_SIZE=$(media_size "$EXISTING_TARGET") || [[ ! -r "$EXISTING_TARGET" ]]; then
    fail_preserving_source "Existing Plex media could not be read: $EXISTING_TARGET"
  fi
  EXISTING_ID=$(stat -c '%d:%i:%s:%y:%z' -- "$EXISTING_TARGET")
  # A byte-identical match shares the incoming file's successful decode.
  if [[ "$IN_SIZE" == "$OLD_SIZE" ]]; then
    if timeout -k 2 "$CMP_TIMEOUT" cmp -s -- "$SAB_FILE" "$EXISTING_TARGET"; then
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
  AUDIT_OFFSET=""
  RECOVERY_FILE="$STATE_DIR/rss-recovery.tsv"
  if [[ -f "$RECOVERY_FILE" && ! -L "$RECOVERY_FILE" ]]; then
    while IFS=$'\t' read -r recovery_path recovery_id recovery_offset; do
      if [[ "$recovery_path" == "$EXISTING_TARGET" && "$recovery_id" == "$EXISTING_ID" && \
        "$recovery_offset" =~ ^[0-9]{1,6}$ ]]; then
        AUDIT_OFFSET="$recovery_offset"
        break
      fi
    done < "$RECOVERY_FILE"
  fi
  if [[ -n "$AUDIT_OFFSET" ]]; then
    AUDIT_VERDICT=0
    validate_playback "$EXISTING_TARGET" "$EXISTING_EXTENSION" "$AUDIT_OFFSET" || AUDIT_VERDICT=$?
    if (( AUDIT_VERDICT != 1 )) || \
      ! confirm_media_failure "$EXISTING_TARGET" "$EXISTING_EXTENSION" "$EXISTING_ID" "$AUDIT_OFFSET"; then
      fail_preserving_source "Could not independently reproduce the library audit failure at ${AUDIT_OFFSET}s"
    fi
    ACTION="Replaced invalid existing media"
  elif validate_cached "$EXISTING_TARGET" "$EXISTING_EXTENSION"; then
    STATE_KNOWN=0
    OLD_STATE_FILE="$STATE_FILE"
    if [[ ! -f "$OLD_STATE_FILE" ]]; then
      OLD_STATE_FILE="$STATE_DIR/targets/$(state_key_for "${EXISTING_TARGET%.*}").state"
    fi
    OLD_FEED=$(state_value_for "$OLD_STATE_FILE" feed UNKNOWN)
    OLD_QUALITY_RANK=$(state_value_for "$OLD_STATE_FILE" quality_rank 0)
    RECORDED_TARGET=$(state_value_for "$OLD_STATE_FILE" target "")
    RECORDED_SIZE=$(state_value_for "$OLD_STATE_FILE" size "")
    RECORDED_ID=$(state_value_for "$OLD_STATE_FILE" file_id "")
    if [[ "$RECORDED_TARGET" == "$EXISTING_TARGET" && "$RECORDED_SIZE" == "$OLD_SIZE" && \
      "$OLD_QUALITY_RANK" =~ ^[0-3]$ ]]; then
      if [[ "$RECORDED_ID" == "$EXISTING_ID" || ( -z "$RECORDED_ID" && ! "$EXISTING_TARGET" -nt "$OLD_STATE_FILE" ) ]]; then
        STATE_KNOWN=1
      fi
    fi

    if ! compare_programme_duration "$IN_VIDEO_MS" "$MEDIA_VIDEO_MS" || \
       ! compare_programme_duration "$IN_AUDIO_MS" "$MEDIA_AUDIO_MS"; then
      finish "Held: programme completeness" "Primary stream runtimes differ or are unavailable (incoming video/audio ${IN_VIDEO_MS}/${IN_AUDIO_MS} ms, library ${MEDIA_VIDEO_MS}/${MEDIA_AUDIO_MS} ms). Source preserved"
      exit 1
    fi
    if incoming_is_upgrade "$OLD_FEED" "$STATE_KNOWN"; then
      ACTION="Upgraded"
    elif (( IN_SIZE == OLD_SIZE )); then
      finish "Held: same size, different contents" "Both files passed sampled validation. No automatic upgrade was selected; source preserved"
      exit 1
    else
      reject_and_remove \
        "Existing destination was preserved because the incoming release is not a policy-approved upgrade"
    fi
  else
    if (( $? == 2 )); then
      fail_preserving_source "Playback check was inconclusive for the existing file. $MEDIA_ERROR"
    fi
    if ! confirm_media_failure "$EXISTING_TARGET" "$EXISTING_EXTENSION" "$EXISTING_ID"; then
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
STAGE_STARTED="$SECONDS"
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
STAGED_ID=$(file_identity "$STAGED_FILE")
if ! timeout -k 2 "$CMP_TIMEOUT" cmp -s -- "$SAB_FILE" "$STAGED_FILE"; then
  fail_preserving_source "Staged copy byte verification failed or timed out"
fi
if [[ $(file_identity "$STAGED_FILE") != "$STAGED_ID" ]]; then
  fail_preserving_source "The staged copy changed during byte verification"
fi
if [[ $(stat -c '%d:%i:%s:%y:%z' -- "$SAB_FILE") != "$INCOMING_ID" ]]; then
  fail_preserving_source "The source video changed during validation or staging"
fi
if [[ -n "$EXISTING_TARGET" && $(stat -c '%d:%i:%s:%y:%z' -- "$EXISTING_TARGET") != "$EXISTING_ID" ]]; then
  fail_preserving_source "The existing Plex file changed during validation or staging"
fi
if [[ ( -z "$EXISTING_TARGET" || "$EXISTING_TARGET" != "$TARGET" ) && ( -e "$TARGET" || -L "$TARGET" ) ]]; then
  fail_preserving_source "A destination appeared while media was being staged"
fi
if [[ -n "$EXISTING_TARGET" && "$EXISTING_TARGET" != "$TARGET" ]] && ! record_publish; then
  fail_preserving_source "Could not record replacement journal"
fi

STAGED_PUBLISH_ID=$(publish_identity "$STAGED_FILE")
if ! mv -fT -- "$STAGED_FILE" "$TARGET"; then
  fail_preserving_source "Could not publish media at $TARGET"
fi
STAGED_FILE=""
PUBLISHED_ID=$(file_identity "$TARGET") || PUBLISHED_ID=""
if [[ -z "$PUBLISHED_ID" || $(publish_identity "$TARGET") != "$STAGED_PUBLISH_ID" ]]; then
  finish "$ACTION with warning" "Destination: $TARGET | Published identity could not be verified. Source preserved"
  exit 0
fi
if [[ "$IN_COVERAGE" != start-mid-late || "$ACTION" == "Replaced invalid existing media" ]]; then
  if request_library_audit "$TARGET"; then
    printf '[Formula 1] Library audit requested for S%sE%s, sample coverage %s.\n' "$ROUND" "$EPISODE" "$IN_COVERAGE"
  else
    printf '[Formula 1] Could not save library audit request. Destination: %s\n' "$TARGET"
  fi
fi
# Validation belongs to the exact published file identity. Copy contents
# passed staging checks and the input identity was unchanged through publish.
MEDIA_DURATION="$IN_DURATION" MEDIA_VIDEO_CODEC="$IN_VIDEO_CODEC" MEDIA_AUDIO_CODEC="$IN_AUDIO_CODEC"
MEDIA_AUDIO_LANGUAGE="$IN_AUDIO_LANGUAGE"
MEDIA_HEIGHT="$IN_HEIGHT" MEDIA_FPS="$IN_FPS" MEDIA_DEPTH="$IN_DEPTH" MEDIA_COVERAGE="$IN_COVERAGE"
MEDIA_VIDEO_MS="$IN_VIDEO_MS" MEDIA_AUDIO_MS="$IN_AUDIO_MS"
cache_media "$TARGET" "$EXTENSION" "$PUBLISHED_ID" || printf '[Formula 1] Could not save published-file validation cache.\n'
if [[ -n "$EXISTING_TARGET" && "$EXISTING_TARGET" != "$TARGET" ]]; then
  if ! recover_publish; then
    finish "$ACTION with warning" "Destination: $TARGET | Previous file or state needs recovery. Source preserved."
    exit 0
  fi
elif ! write_state "$STATE_FILE" "$TARGET" "$FEED" "$IN_QUALITY" \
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
  "Invocation: environment | Profile: $NAMING_PROFILE | Feed: $FEED | Streams: $IN_STREAMS, ${IN_HEIGHT}p $((IN_FPS / 1000)).$(printf '%03d' "$((IN_FPS % 1000))") fps, ${IN_DEPTH}-bit | Destination: $TARGET | Media check: FFmpeg sampled video and audio ($IN_COVERAGE) | Published ${IN_SIZE} bytes, staging-to-cleanup $((SECONDS - STAGE_STARTED))s | Cleanup: $CLEANUP_DETAIL"
exit 0
