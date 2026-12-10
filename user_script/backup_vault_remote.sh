#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.36.0"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'backup_vault_remote.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN SHARED PATH DISCOVERY
pd_backup_artifact_valid() {
    local root="$1" artifact="$2" kind="$3" expected
    [[ "$root" == /*/* && "$artifact" == "$root/"* && "$artifact" != *'/../'* && "$artifact" != */.. && ! -L "$root" && ! -L "$artifact" && $(realpath -m "$root") == "$root" && $(realpath -m "$artifact") == "$artifact" ]] || return 1
    case "$root" in /mnt/user|/mnt/cache|/mnt/vault|/boot|/tmp|/mnt) return 1;;esac
    if [[ "$root" == /mnt/* ]];then
        local actual_mount
        actual_mount=$(findmnt -rn -T "$root" -o TARGET) || return 1
        [[ "$actual_mount" == /mnt/* && ( "$root" == "$actual_mount" || "$root" == "$actual_mount/"* ) ]] || return 1
    fi
    if [[ "$kind" == appdata ]];then
        [[ -f "$artifact/backup_manifest.tsv" && -f "$artifact/backup_manifest.tsv.sha256" && ! -L "$artifact/backup_manifest.tsv" && ! -L "$artifact/backup_manifest.tsv.sha256" ]] &&
        grep -Eq '^[a-fA-F0-9]{64}  backup_manifest.tsv$' "$artifact/backup_manifest.tsv.sha256" &&
        (cd "$artifact" && sha256sum -c --status backup_manifest.tsv.sha256)
    elif [[ "$kind" == boot ]];then
        [[ -f "$artifact" && -f "$artifact.sha256" && ! -L "$artifact.sha256" ]] || return 1
        expected=$(awk 'NR==1 {sub(/^[a-fA-F0-9]+  /,"");print}' "$artifact.sha256")
        [[ "$expected" == "${artifact##*/}" ]] && grep -Eq '^[a-fA-F0-9]{64}  [^/]+$' "$artifact.sha256"
    else return 1;fi
}

pd_backup_root() {
    local role="$1" override="${2:-}" file="${PATH_DISCOVERY_REGISTRY:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/producer-paths.json}" record root artifact kind
    if [[ -n "$override" ]];then printf '%s\n' "$override";return 0;fi
    [[ -f "$file" && ! -L "$file" ]] || { printf 'Verified backup path registry unavailable: %s\n' "$file" >&2;return 1; }
    record=$(jq -ec --arg role "$role" 'select(.schema==1)|.producers[$role]|select(.verified==true and (.root|type)=="string" and (.artifact|type)=="string" and (.kind|IN("appdata","boot")))' "$file") || { printf '%s: producer discovery record missing or invalid\n' "$role" >&2;return 1; }
    root=$(jq -r .root <<<"$record");artifact=$(jq -r .artifact <<<"$record");kind=$(jq -r .kind <<<"$record")
    case "$role:$kind" in backup_cache_appdata:appdata|backup_boot_disk:boot) ;;*) return 1;;esac
    # Retention can remove the previously recorded generation while a newly
    # completed generation is already published in the producer request. Use
    # that exact manifest identity within the enrolled root; never scan guesses.
    if [[ "$kind" == appdata ]];then
        local request="${ISS_REQUEST_FILE:-${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/iss-backup-request.json}" candidate digest
        if [[ -f "$request" && ! -L "$request" ]];then
            candidate=$(jq -er 'select(.schema==1 and (.completedAt|type)=="number" and .completedAt>0 and (.manifestSha256|type)=="string" and (.manifestSha256|test("^[a-f0-9]{64}$")))|.generation|select(type=="string")' "$request" 2>/dev/null) || candidate=''
            if [[ "$candidate" == "$root"/backup_* && "${candidate##*/}" =~ ^backup_[0-9]{8}_[0-9]{6}$ && $(realpath -e "$candidate" 2>/dev/null) == "$candidate" ]] &&
               pd_backup_artifact_valid "$root" "$candidate" appdata;then
                digest=$(jq -r .manifestSha256 "$request")
                [[ $(sha256sum "$candidate/backup_manifest.tsv"|awk '{print $1}') != "$digest" ]] || artifact="$candidate"
            fi
        fi
    fi
    # Only compact producer evidence is verified, never the archive payload.
    pd_backup_artifact_valid "$root" "$artifact" "$kind" || { printf '%s: recorded backup artifact unavailable or its manifest/checksum is invalid: %s\n' "$role" "$artifact" >&2;return 1; }
    printf '%s\n' "$root"
}
# END SHARED PATH DISCOVERY
# BEGIN SYSTEM DYNAMIC POLICIES
# Bounded measured timing and native role discovery; safety ceilings remain explicit.
sd_timing_path() {
    local role="${1:-${OPS_SCRIPT_ID:-}}" root="${SD_TIMING_ROOT:-/mnt/vault/cloud/logs/script}"
    [[ "$role" =~ ^[a-z][a-z0-9_]*$ && "$root" == /* && ! -L "$root/$role" && ! -L "$root/$role/state" ]] || return 1
    printf '%s/%s/state/dynamic-timing.json\n' "${root%/}" "$role"
}

sd_record_timing() (
    local key="$1" duration="$2" rc="${3:-0}" role="${4:-${OPS_SCRIPT_ID:-}}" bytes="${5:-0}" file tmp fd export_fd now
    [[ "$key" =~ ^[A-Za-z0-9_./:-]{1,120}$ && "$duration" =~ ^[0-9]+$ && "$rc" == 0 ]] || return 0
    ((duration>0&&duration<=172800)) || return 0
    [[ "$bytes" =~ ^[0-9]+$ && ${#bytes} -le 16 ]] || return 0
    if [[ -z "${SD_TIMING_ROOT:-}" ]];then
        case "$0" in /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;; *) return 0;;esac
        mountpoint -q /mnt/vault || return 0
    fi
    file=$(sd_timing_path "$role") || return 0
    [[ ! -L "$file" ]] || return 0
    mkdir -p "${file%/*}" || return 0
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 0;flock -s -n "$export_fd" || return 0
    exec {fd}>"$file.lock" || return 0;flock -n "$fd" || return 0
    now=$(date +%s);tmp=$(mktemp "${file%/*}/.timing.XXXXXX") || return 0
    if [[ -f "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then cat "$file" >"$tmp";else printf '{"schema":1,"samples":{}}' >"$tmp";fi
    jq -ce --arg key "$key" --argjson bytes "$bytes" --argjson seconds "$duration" --argjson at "$now" '
      select(.schema==1 and (.samples|type)=="object")|.samples[$key]=(((.samples[$key]//[])+[{at:$at,seconds:$seconds,bytes:$bytes,logicalBytesPerSecond:($bytes/$seconds)}])|unique_by(.at)|sort_by(.at)|.[-12:])|
      .samples|=with_entries(.value|=map(select(.at>=$at-7776000 and .at<=$at)))|
      .samples|=with_entries(select(.value|length>0))|.samples|= (to_entries|.[-128:]|from_entries)|.observedAt=$at' "$tmp" >"$tmp.next" && chmod 600 "$tmp.next" && mv "$tmp.next" "$file"
    rm -f "$tmp" "$tmp.next"
    return 0
)

sd_allowance() {
    local key="$1" fallback="$2" floor="$3" ceiling="$4" role="${5:-${OPS_SCRIPT_ID:-}}" file evidence='[]' execution
    file=$(sd_timing_path "$role") || { printf '%s\n' "$fallback";return; }
    if [[ -f "$file" && ! -L "$file" ]] && (( $(stat -c %s "$file")<=524288 ));then
        evidence=$(jq -ce --arg key "$key" --argjson now "$(date +%s)" '[.samples[$key][]?|select((.seconds|type)=="number" and .seconds>0 and .seconds<=172800 and .at>=$now-7776000 and .at<=$now)]' "$file") || evidence='[]'
    fi
    if [[ "$key" == total ]];then
        execution="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}/execution/$role.json"
        if [[ -f "$execution" && ! -L "$execution" ]] && (( $(stat -c %s "$execution")<=262144 ));then
            evidence=$(jq -c --argjson known "$evidence" --arg role "$role" --argjson now "$(date +%s)" '$known + (if .name==$role then [.,.previousRun]|map(select((.executionStatus//.status)=="COMPLETED" and (.lastExitCode//.exitCode)==0 and .finishedAt<=$now and .finishedAt>=$now-7776000 and .durationSeconds>0 and .durationSeconds<=172800)|{at:.finishedAt,seconds:.durationSeconds}) else [] end)|unique_by(.at)' "$execution") || evidence='[]'
        fi
    fi
    jq -nr --argjson rows "$evidence" --argjson fallback "$fallback" --argjson floor "$floor" --argjson cap "$ceiling" '
      (if ($rows|length)>0 then (($rows|map(.seconds)|max)*1.30+30|ceil) else $fallback end) as $measured|
      (if ($rows|length)<3 then [$measured,$fallback]|max else $measured end)|[.,$floor]|max|[.,$cap]|min'
}

sd_supervise() {
    local started=$(date +%s) rc=0
    usr_ops_supervise "$@" || rc=$?
    if ((rc==0));then
        case "$OPS_SCRIPT_ID" in backup_boot_disk|backup_cache_appdata|backup_media_remote|backup_vault_remote) ;;
          *) sd_record_timing total "$(( $(date +%s)-started ))" 0 || true;;esac
    fi
    return "$rc"
}
# END SYSTEM DYNAMIC POLICIES
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Copy completed local backups and configured vault data to restorable ISS generations.
# WORKFLOW: Validate completed producer paths; wake ISS; adapt transfers; profile manifest, copy
#   and SHA phases; publish and confirm shutdown.
# SAFETY LIMITS: Reject unverified producer paths; acknowledge only verified copies; retain
#   prior evidence and restore temporary remote settings.
# COORDINATION: Consume appdata/boot discovery and completion evidence; share the ISS lease with
#   backup_media_remote and report to audits.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
# BEGIN PER-RUN LOGGING
# Shared per-run operational logging. Caller acquires its normal script lock first.
# current.log is the latest run; archive/ contains up to RUN_LOG_KEEP-1 prior runs.
RUN_LOG_KEEP="${RUN_LOG_KEEP:-5}"
RUN_LOG_MAX_BYTES="${RUN_LOG_MAX_BYTES:-2097152}"

usr_run_log_bound() {
    local file="$1" max="${2:-2097152}" size temp
    [[ "$max" =~ ^[1-9][0-9]*$ ]] && ((max>=4096)) || return 1
    [[ -f "$file" && ! -L "$file" && $(stat -c %h "$file") == 1 ]] || return 1
    size=$(stat -c %s "$file") || return 1
    ((size<=max)) && return 0
    temp=$(mktemp "${file%/*}/.run-log-tail.XXXXXX") || return 1
    { printf '[Earlier output omitted by the per-run size safeguard]\n'; tail -c "$((max-128))" -- "$file"; } >"$temp" || { rm -f -- "$temp";return 1; }
    # Keep the inode: an existing tee/append descriptor must not become detached.
    cat "$temp" >"$file";local rc=$?;rm -f -- "$temp";return "$rc"
}

usr_run_log_prune() {
    local logs="$1" keep="${RUN_LOG_KEEP:-5}" retain file
    local -a entries=()
    [[ "$keep" =~ ^[1-9][0-9]*$ && -d "$logs/archive" && ! -L "$logs/archive" ]] || return 1
    retain=$keep;[[ ! -f "$logs/current.log" ]] || retain=$((keep-1))
    mapfile -t entries < <(find "$logs/archive" -maxdepth 1 -type f -name 'run-*.log.gz' -printf '%T@\t%f\n' | sort -nr | cut -f2-)
    local i
    for ((i=retain;i<${#entries[@]};i++));do
        file=${entries[$i]}
        [[ "$file" =~ ^run-[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+\.log\.gz$ && ! -L "$logs/archive/$file" ]] || return 1
        rm -f -- "$logs/archive/$file" || return 1
    done
}

usr_run_log_begin() (
    # A short lock protects publication only. No inherited lock can strand workers.
    local root="$1" logs="$1/logs" fd id old='' pid='' stamp='' boot='' current_boot current_stamp temp archive permissions mask
    [[ "$RUN_LOG_KEEP" =~ ^[1-9][0-9]*$ && "$RUN_LOG_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] && ((RUN_LOG_MAX_BYTES>=4096)) || return 1
    [[ -d "$root" && ! -L "$root" && ! -L "$logs" ]] || return 1
    mkdir -p -- "$logs" || return 1
    for temp in "$logs/archive" "$logs/current.log" "$logs/.current-run" "$logs/.run-log.lock";do [[ ! -L "$temp" ]] || return 1;done
    mkdir -p -- "$logs/archive" || return 1
    exec {fd}>"$logs/.run-log.lock" || return 1
    flock -w 5 "$fd" || return 75
    current_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || current_boot=unavailable
    if [[ -f "$logs/.current-run" ]];then
        IFS='|' read -r old pid stamp boot <"$logs/.current-run" || return 1
        [[ "$old" =~ ^[0-9]{8}_[0-9]{6}_[0-9]+_[0-9]+$ && "$pid" =~ ^[0-9]+$ && "$stamp" =~ ^[0-9]+$ && "$boot" =~ ^[a-zA-Z0-9-]+$ ]] || return 1
        if [[ "$boot" == "$current_boot" ]] && kill -0 "$pid" 2>/dev/null;then
            current_stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || current_stamp=0
            [[ -n "$current_stamp" ]] || current_stamp=0
            # Parent Bash owns this call; the helper itself is a short subshell.
            if [[ "$stamp" == "$current_stamp" ]];then
                [[ "$pid" == "${USR_RUN_LOG_OWNER:-}" ]] && return 0
                printf 'Run log is owned by an active invocation; no archive/truncation performed.\n' >&2;return 75
            fi
        fi
    fi
    mask=$(umask);permissions=$(printf '%o' "$((0666 & ~(8#$mask)))")
    if [[ -f "$logs/current.log" ]];then
        permissions=$(stat -c %a "$logs/current.log") || return 1
        [[ $(stat -c %h "$logs/current.log") == 1 ]] || return 1
        [[ -n "$old" ]] || old="$(date '+%Y%m%d_%H%M%S')_0_$RANDOM"
        archive="$logs/archive/run-$old.log.gz"
        if [[ -e "$archive" ]];then
            [[ -f "$archive" && ! -L "$archive" ]] && gzip -t -- "$archive" || return 1
            [[ $(gzip -dc -- "$archive" | sha256sum) == $(sha256sum <"$logs/current.log") ]] || return 1
        else
            temp=$(mktemp "$logs/archive/.run-log.XXXXXX") || return 1
            gzip -n -1 -c -- "$logs/current.log" >"$temp" && gzip -t -- "$temp" || { rm -f -- "$temp";return 1; }
            chmod "$permissions" "$temp" && mv -T -- "$temp" "$archive" || { rm -f -- "$temp";return 1; }
        fi
    fi
    pid="${USR_RUN_LOG_OWNER:?Caller process identity missing}"
    stamp=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}') || stamp=0
    [[ -n "$stamp" ]] || stamp=0
    id="$(date '+%Y%m%d_%H%M%S')_${pid}_$RANDOM"
    temp=$(mktemp "$logs/.run-log-meta.XXXXXX") || return 1
    printf '%s|%s|%s|%s\n' "$id" "$pid" "$stamp" "$current_boot" >"$temp" && chmod 600 "$temp" && mv -T -- "$temp" "$logs/.current-run" || { rm -f -- "$temp";return 1; }
    temp=$(mktemp "$logs/.run-log-current.XXXXXX") || return 1
    chmod "$permissions" "$temp" && mv -T -- "$temp" "$logs/current.log" || { rm -f -- "$temp";return 1; }
    usr_run_log_prune "$logs"
)

usr_run_log_start() {
    # Export only to the helper subshell, not to application workers.
    USR_RUN_LOG_OWNER="${BASHPID:-$$}" usr_run_log_begin "$1" || return $?
    USR_RUN_LOG_STARTED=true
}
# END PER-RUN LOGGING

# SECTION: Producer discovery
# Accept verified backup roots instead of guessing source locations.
vault_discover_backup_jobs() {
    local descriptor label source resolved
    local -a jobs=()
    for descriptor in "${BACKUP_JOBS[@]}";do
        label=${descriptor%%|*};source=${descriptor#*|}
        if [[ "$source" == @producer:* ]];then
            resolved=$(pd_backup_root "${source#@producer:}") || { printf 'Backup source unverified for %s; no remote wake/transfer started.\n' "$label" >&2;return 1; }
            jobs+=("$label|$resolved")
        else jobs+=("$descriptor");fi
    done
    BACKUP_JOBS=("${jobs[@]}")
}

clearLog=true

###############################################################################
# Hubble -> ISS: completion-driven vault backup consumer
#
# GitHub source: user_script/backup_vault_remote.sh
# Installed Unraid User Scripts entry: backup_vault_remote (its file is "script").
#
# PURPOSE
# Keep a separately restorable copy on ISS if Hubble or its local vault fails.
# Back up the newest completed appdata generation, flash backup, User Scripts,
# GitHub working directories, photos and compact operational state. This script
# transfers existing backups; backup_cache_appdata.sh remains the appdata producer.
#
# WHY IT IS SCHEDULED HOURLY
# Use 10 * * * * (hourly at minute 10, Singapore time). Each invocation is a short
# queue check, not a resident daemon or an unconditional hourly full backup.
# backup_cache_appdata.sh publishes iss-backup-request.json only after completing and
# verifying a local generation and checking container restart requirements.
# With no request, or an already acknowledged generation, exit before transport,
# WOL, backup log creation, payload enumeration, pruning or notifications.
#
# REAL BACKUP WORKFLOW (only for a new, valid, fresh request)
# 1. Validate the exact producer generation/manifest; acquire producer/state
#    locks and prepare the compact operational-state export.
# 2. Wake ISS if needed; wait for SSH/array readiness and acquire the shared ISS
#    backup lease, also used by the separate backup_media_remote.sh media mirror.
# 3. Transfer every configured BACKUP_JOBS source into a hidden .partial remote
#    generation; verify regular files against the expected SHA-256 manifest.
# 4. Atomically promote the verified generation and acknowledge its request.
# 5. Prune only after success (REMOTE_KEEP=3); perform a bounded restore drill on
#    ISS when its seven-day interval is due, then request guarded clean shutdown.
# 6. Retain bounded logs/status and send the operational result notification.
# Generations are independent: no Btrfs snapshot or cross-generation hard-link
# dependency. Existing source hard links may be preserved within one generation.
#
# RETRIES AND LIMITS
# An undelivered request is checked again next hour after a producer/transport/
# verification failure. Malformed, changed, future-dated or >72-hour-old requests
# require investigation/a fresh successful producer run; they are not bypassed.
# Acknowledgement occurs BEFORE retention/drill/shutdown. Those later warnings do
# not automatically recopy an already verified generation on the next poll.
# GitHub/photos/flash changes alone do not trigger a new generation in this mode;
# their current contents are included with the next appdata completion request.
#
# CLI (help/version do not acquire locks, contact ISS or start backup work)
#   bash script             Consume a new completion request, otherwise no-op.
#   bash script --help      Explain scheduling, triggers and operational limits.
#   bash script --version   Show this script version.
#   bash script --force     Repeat delivery of the current valid request even if
#                           acknowledged; still enforce freshness/integrity.
# --force may wake ISS and transfer all jobs. It cannot manufacture a request.
# Production transfers enabled. Set DRY_RUN=true only for an intentional preview.
###############################################################################

# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="backup_vault_remote"
# shellcheck shell=bash
# Shared operational logs, notifications and execution receipts.
usr_ops_now_ms() {
    local stamp="${EPOCHREALTIME:-}"
    if [[ "$stamp" =~ ^[0-9]+\.[0-9]{6}$ ]];then stamp=${stamp/./};printf '%s\n' "${stamp:0:${#stamp}-3}"
    else stamp=$(date +%s%N) || return 1;printf '%s\n' "${stamp:0:${#stamp}-6}";fi
}

usr_ops_log_line() {
    local level="${1^^}" phase="$2" message="$3" line LC_ALL=C
    case "$level" in WARN) level=WARNING;; ERR|FATAL) level=ERROR;; NOTICE) level=INFO;; esac
    message=${message//$'\r'/};message=${message//$'\n'/ | }
    printf -v line '%s | %s | %s | run=%s | phase=%s | %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$OPS_SCRIPT_ID" "${OPS_RUN_ID:-$$}" "$phase" "$message"
    if ((${#line}>4096));then line="${line:0:4050} ... [truncated]";fi
    printf '%s\n' "$line"
}

usr_ops_incident_route() (
    [[ "${OPS_SCRIPT_ID:-}" != host_health_watchdog && "${1:-}" =~ ^(warning|alert)$ ]] || return 1
    local summary="$2" message="$3" diagnostic root="${USR_INFRA_ROOT:-/run/user-script-incidents}" file fd tmp id path now boot
    [[ ! -L "$root" && -f "$root/state.json" && ! -L "$root/state.json" ]] || return 1
    # Corruption, hardware, storage errors and unknown causes remain independent.
    if grep -Eqi 'corrupt|I/O error|read.only|SMART|uncorrectable|database|overheat|temperature|checksum' <<<"$summary $message";then return 1;fi
    diagnostic=$(printf '%s\n' "$message" | sed -E '/^(Status|Summary|Actions and findings|Log|State|Runtime|Details|Next step|Action taken):/Id;/^[[:space:]]*$/d')
    # Never delegate a mixed grouped email: unrelated findings must still notify.
    [[ $(printf '%s\n' "$diagnostic"|wc -l) == 1 ]] || return 1
    grep -Eqi '\b(remote|ISS)\b' <<<"$diagnostic" && return 1
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id) || return 1
    file="$root/state.json"
    while IFS=$'\t' read -r id path;do
        [[ "$path" == /mnt/* || "$path" == /boot ]] || continue
        [[ "$diagnostic" == *"$path"* ]] || continue
        grep -Eqi 'not mounted|mount (is )?(missing|unavailable)|missing (required )?mount|required mount.*(missing|unavailable)' <<<"$diagnostic" || continue
        exec {fd}>"$root/state.lock";flock -w 1 "$fd" || return 1
        jq -e --arg id "$id" --arg boot "$boot" --argjson now "$now" '.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600 and any(.roots[];.id==$id and .notifiedAt>0)' "$file" >/dev/null || return 1
        tmp=$(mktemp "$root/.related.XXXXXX") || return 1
        jq --arg id "$id" --arg script "$OPS_SCRIPT_ID" --arg summary "${summary:0:250}" --argjson now "$now" '.related=((.related//[])|map(select(.at>=$now-86400))) | if any(.related[];.root==$id and .script==$script and .summary==$summary) then . else .related+= [{root:$id,script:$script,summary:$summary,at:$now,pending:true}] end | .related=.related[-64:]' "$file" >"$tmp" && mv "$tmp" "$file" || return 1
        printf 'Related mount failure delegated to the existing host incident: %s; %s\n' "$id" "$OPS_SCRIPT_ID" >&2
        return 0
    done < <(jq -r --arg boot "$boot" --argjson now "$now" 'select(.schema==1 and .owner=="host_health_watchdog" and .boot==$boot and .observedAt<=$now+60 and .expiresAt>=$now and .expiresAt<=.observedAt+600)|.roots[]|select(.notifiedAt>0)|[.id,.path]|@tsv' "$file")
    return 1
)

usr_ops_notify() {
    local -a args=("$@")
    local i importance=normal summary='' message='' index=-1 status=UPDATE
    for ((i=0;i<${#args[@]};i++));do
        case "${args[$i]}" in
          -i) importance="${args[$((i+1))]:-normal}";;
          -d) summary="${args[$((i+1))]:-}";;
          -m) index=$((i+1));message="${args[$index]:-}";;
        esac
    done
    if usr_ops_incident_route "$importance" "$summary" "$message";then return 0;fi
    case "$importance" in alert|warning) status=ATTENTION;;esac
    if [[ "$message" != 'Status: '* ]];then
        message="Status: $status"$'\n'"Summary: $summary"$'\n\n'"Actions and findings:"$'\n'"${message:-$summary}"
        if ((index>=0));then args[$index]="$message";else args+=(-m "$message");fi
    fi
    # Every notifier has a termination escalation, including legacy callers.
    if [[ "${args[0]##*/}" == timeout ]];then
        if [[ " ${args[*]} " != *' --kill-after'* ]];then args=("${args[0]}" --kill-after=5 "${args[@]:1}");fi
    else args=(timeout --signal=TERM --kill-after=5 30 "${args[@]}");fi
    local delivery_rc=0
    "${args[@]}" || delivery_rc=$?
    usr_ops_delivery_record "$delivery_rc" "$importance" "$summary" "$message" "${args[@]}" || printf 'Notification delivery evidence could not be queued; producer failure remains active.\n' >&2
    return "$delivery_rc"
}

usr_ops_delivery_record() (
    local rc="$1" importance="$2" summary="$3" message="$4" subject='' i key root fd tmp
    shift 4
    case "${OPS_SCRIPT_ID:-}" in backup_boot_disk|backup_cache_appdata|backup_media_remote|backup_vault_remote|backup_restore_drill|media_plex_dbrepair) ;; *) return 0;; esac
    local -a original=("$@")
    local native_delivery=false arg export_fd ram="${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}"
    for arg in "${original[@]}";do [[ "$arg" != /usr/local/emhttp/webGui/scripts/notify ]] || native_delivery=true;done
    [[ "$native_delivery" == true || -n "${USR_OPS_DELIVERY_ROOT:-}" ]] || return 0
    for ((i=0;i<${#original[@]};i++));do [[ "${original[$i]}" != -s ]] || subject="${original[$((i+1))]:-}";done
    root="${USR_OPS_DELIVERY_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/notification-outbox}"
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}"
    if ! mountpoint -q "${USR_OPS_VAULT_MOUNT:-/mnt/vault}" || ! flock -s -n "$export_fd";then root="$ram";fi
    [[ ! -L "$root" && $(realpath -m "$root") == "$root" ]] || return 1
    mkdir -p "$root" || return 1;chmod 700 "$root" || return 1
    exec {fd}>"${USR_OPS_DELIVERY_LOCK:-/run/user-script-delivery.lock}";flock -w 3 "$fd" || return 1
    key=$(printf '%s\0' "$OPS_SCRIPT_ID" "$importance" "$subject" "$summary" "$message"|sha256sum|cut -d ' ' -f1)
    if ((rc==0));then
        if [[ "$OPS_SCRIPT_ID" == backup_vault_remote && -n "${USR_OPS_DELIVERY_CONTEXT:-}" ]];then
            mkdir -p "$root/.delivery-receipts" || return 1
            tmp=$(mktemp "$root/.delivery-receipts/.accepted.XXXXXX") || return 1
            jq -n --arg context "$USR_OPS_DELIVERY_CONTEXT" --argjson at "$(date +%s)" '{schema:1,context:$context,acceptedAt:$at}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$root/.delivery-receipts/backup_vault_remote.json" || return 1
        fi
        rm -f -- "$root/$OPS_SCRIPT_ID.$key.json" "$ram/$OPS_SCRIPT_ID.$key.json";return
    fi
    (( $(find "$root" -maxdepth 1 -type f -name '*.json'|wc -l)<100 )) || [[ -f "$root/$OPS_SCRIPT_ID.$key.json" ]] || return 1
    tmp=$(mktemp "$root/.delivery.XXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    jq -n --arg context "${USR_OPS_DELIVERY_CONTEXT:-}" --arg id "$key" --arg script "$OPS_SCRIPT_ID" --arg importance "$importance" --arg subject "$subject" --arg summary "$summary" --arg message "$message" --argjson at "$(date +%s)" \
      '{schema:1,context:$context,id:$id,script:$script,importance:$importance,subject:$subject,summary:$summary,message:$message,queuedAt:$at}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$root/$OPS_SCRIPT_ID.$key.json"
)

usr_ops_vault_delivery_seen() {
    local context="$1" cutoff="${2:-0}" root file
    [[ -n "$context" ]] || return 1
    for root in "${USR_OPS_DELIVERY_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/notification-outbox}" "${USR_OPS_DELIVERY_RAM_ROOT:-/run/user-script-notification-outbox}";do
        file="$root/.delivery-receipts/backup_vault_remote.json"
        [[ -f "$file" && ! -L "$file" ]] || continue
        jq -e --arg context "$context" --argjson cutoff "$cutoff" --argjson now "$(date +%s)" '.schema==1 and .context==$context and .acceptedAt>=$cutoff and .acceptedAt<=$now+300' "$file" >/dev/null 2>&1 && return 0
    done
    return 1
}

usr_ops_execution_record() (
    local phase="$1" started="$2" pid="$3" rc="${4:-0}" process_start root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}" file tmp now boot old='{}' status
    [[ "${OPS_SCRIPT_ID:-}" =~ ^[a-z0-9_]+$ && ! -L "$root" ]] || return 1
    mkdir -p "$root" || return 1;file="$root/$OPS_SCRIPT_ID.json"
    [[ ! -L "$file" ]] || return 1
    if [[ -f "$file" ]];then old=$(jq -c 'select(.schema==1)' "$file") || old='{}';fi
    [[ -n "$old" ]] || old='{}'
    now=$(date +%s);boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf unknown)
    process_start=$(sed 's/.*) //' "/proc/$pid/stat" 2>/dev/null | awk '{print $20}')
    [[ "$phase" != finish ]] || process_start=$(jq -r '.processStart // ""' <<<"$old")
    status=RUNNING;[[ "$phase" != finish ]] || { status=COMPLETED;((rc==0)) || status=FAILED; }
    tmp=$(mktemp "$root/.execution.XXXXXX") || return 1;trap 'rm -f -- "$tmp"' EXIT
    jq -n --argjson old "$old" --arg processStart "$process_start" --arg name "$OPS_SCRIPT_ID" --arg boot "$boot" --arg status "$status" --argjson started "$started" --argjson at "$now" --argjson pid "$pid" --argjson rc "$rc" \
      '$old+{schema:1,name:$name,boot:$boot,executionStatus:$status,startedAt:$started,observedAt:$at,pid:$pid,processStart:$processStart,lastExitCode:$rc} |
       if $status!="RUNNING" then .finishedAt=$at|.durationSeconds=($at-$started)|.lastCompletedAt=$at|if $rc==0 then .lastSuccessAt=$at else . end
       else .previousRun={startedAt:$old.startedAt,finishedAt:$old.finishedAt,status:$old.executionStatus,exitCode:$old.lastExitCode,durationSeconds:$old.durationSeconds}|.finishedAt=null|.durationSeconds=null|.lastExitCode=null end' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$file" || return 1
    local persistent="${USR_OPS_EXECUTION_PERSISTENT_ROOT:-/mnt/vault/cloud/logs/script/user_scripts_status/execution}" fd export_fd
    mountpoint -q "${USR_OPS_VAULT_MOUNT:-/mnt/vault}" || return 0
    [[ ! -L "$persistent" && $(realpath -m "$persistent") == "$persistent" ]] || return 1
    exec {export_fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}";flock -s -n "$export_fd" || return 0
    mkdir -p "$persistent" || return 1
    tmp=$(mktemp "$persistent/.execution.XXXXXX") || return 1
    cp "$file" "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$persistent/$OPS_SCRIPT_ID.json"
)

usr_ops_supervise() {
    local script="$1" started pid='' interrupted='' rc=0 receipt_fd record_owner=false
    # Repository/fixture executions must never publish production evidence.
    # Explicit test roots opt into supervision for isolated regression checks.
    case "$script" in
      /boot/config/plugins/user.scripts/scripts/*/script|/tmp/user.scripts/tmpScripts/*/script) ;;
      *) if [[ -z "${USR_OPS_EXECUTION_ROOT:-}" ]];then USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" /bin/bash "$script";return $?;fi;;
    esac
    local execution_root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}"
    if [[ ! -L "$execution_root" ]] && mkdir -p "$execution_root";then
        exec {receipt_fd}>"$execution_root/$OPS_SCRIPT_ID.lock"
        flock -n "$receipt_fd" && record_owner=true
    fi
    # Register forwarding before launch or receipt I/O. Background Bash may
    # inherit ignored SIGINT, so interactive cancellation uses its TERM cleanup.
    trap 'interrupted=TERM;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' TERM HUP
    trap 'interrupted=INT;[[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true' INT
    started=$(date +%s)
    USR_OPS_SUPERVISED="$OPS_SCRIPT_ID" OPS_RUN_ID="${OPS_RUN_ID:-${started}_$$}" /bin/bash "$script" &
    pid=$!
    [[ -z "$interrupted" ]] || kill -TERM "$pid" 2>/dev/null || true
    [[ "$record_owner" != true ]] || usr_ops_execution_record start "$started" "$pid" || printf 'Execution receipt unavailable for %s; workflow continues.\n' "$OPS_SCRIPT_ID" >&2
    wait "$pid" || rc=$?
    # A signal can interrupt wait while the producer is still restoring state.
    if kill -0 "$pid" 2>/dev/null;then wait "$pid" || rc=$?;fi
    if [[ "$interrupted" == INT ]];then rc=130;elif [[ "$interrupted" == TERM ]];then rc=143;fi
    [[ "$record_owner" != true ]] || usr_ops_execution_record finish "$started" "$pid" "$rc" || printf 'Completion receipt unavailable for %s (exit=%s).\n' "$OPS_SCRIPT_ID" "$rc" >&2
    trap - TERM HUP INT
    return "$rc"
}

usr_ops_observe_shutdown() {
    local BACKUP_SSH_COMMAND_TIMEOUT=6
    local host="${REMOTE#*@}" deadline=$(( $(date +%s)+${REMOTE_SHUTDOWN_OBSERVE_SECONDS:-90} )) misses=0
    [[ "${REMOTE_SHUTDOWN_OBSERVE_SECONDS:-90}" != 0 ]] || { SHUTDOWN_RESULT=requested_observation_disabled;return 0; }
    while (( $(date +%s)<deadline ));do
        if timeout --kill-after=1 5 ping -c 1 -W 2 "$host" >/dev/null 2>&1 || backup_ssh true >/dev/null 2>&1;then misses=0
        else misses=$((misses+1));fi
        if ((misses>=3));then SHUTDOWN_RESULT=offline_observed;return 0;fi
        sleep 5
    done
    SHUTDOWN_RESULT=requested_still_reachable;REMOTE_SHUTDOWN_FAILED=1
    return 1
}
# END EMBEDDED OPERATIONS CONTRACT
# BEGIN STORAGE LAYOUT
# LOG_DIR/STATE_DIR settings remain owner-root handles.
# Category directories only; never migrate or delete producer data at runtime.
usr_ops_storage_prepare() {
    local root="$1" part mount old resolved pool suffix
    [[ "$root" == /*/* && "$root" != /mnt && "$root" != /mnt/vault && "$root" != /mnt/user && ! -L "$root" ]] || return 1
    if [[ "$root" == /mnt/* ]];then
        resolved=$(realpath -m -- "$root") || return 1
        if [[ "$resolved" != "$root" ]];then
            # Unraid exclusive shares expose a native /mnt/user/SHARE alias
            # to the same SHARE/rest beneath a mounted pool. No guessed path.
            [[ "$root" == /mnt/user/* && "$resolved" == /mnt/* && "$resolved" != /mnt/user/* ]] || return 1
            suffix=${root#/mnt/user/};pool=${resolved#/mnt/};pool=${pool%%/*}
            [[ "$resolved" == "/mnt/$pool/$suffix" ]] || return 1
        fi
        root="$resolved"
        mount=$(findmnt -rn -T "${root%/*}" -o TARGET) || return 1
        [[ "$mount" == /mnt/* ]] && mountpoint -q "$mount" || return 1
        # Restoring an older flat layout must never create a fresh empty journal.
        # Migration is explicit and coordinated, never attempted by a running job.
        for old in state.json state.json.gz policy.json recovery.json notification-state.json weekly-report-state.json automation-actions.json pack-actions.json action-budget.json host-health.json incidents.json arr/sonarr-state.json arr/radarr-state.json sab/pending-operations.json quarantine/pending-operations.json;do
            if [[ -e "$root/$old" || -L "$root/$old" ]];then
                printf 'Storage layout migration required: %s; existing state retained, workflow not started.\n' "$root/$old" >&2
                return 1
            fi
        done
    fi
    mkdir -p -- "$root" || return 1
    for part in state receipts reports logs cache archive;do
        [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
        mkdir -p -- "$root/$part" || return 1
    done
    if [[ "${OPS_SCRIPT_ID:-}" == media_cleanup ]];then
        for part in state/arr state/sab receipts/arr receipts/sab reports/arr reports/sab cache/arr cache/sab;do
            [[ ! -L "$root/$part" && ( ! -e "$root/$part" || -d "$root/$part" ) ]] || return 1
            mkdir -p -- "$root/$part" || return 1
        done
    fi
}
# END STORAGE LAYOUT
# BEGIN SCHEDULED EXECUTION SUPERVISOR
if [[ "${BASH_SOURCE[0]}" == "$0" && $# == 0 && "${USR_OPS_SUPERVISED:-}" != "$OPS_SCRIPT_ID" ]];then
    sd_supervise "$0";exit $?
fi
# END SCHEDULED EXECUTION SUPERVISOR
# BEGIN EMBEDDED USER SCRIPTS CATALOG
# Shared read-only installed User Scripts and native schedule catalogue.
usr_scripts_catalog() {
    local file="$1" root="${2:-$(dirname "$1")/scripts}" mode="${3:-live}" mapping='{}' native default_cron
    command -v php >/dev/null || { printf '{"schema":1,"valid":false,"detail":"Native PHP runtime unavailable"}\n';return 1; }
    if [[ "$mode" == live ]];then
        native=$(timeout --kill-after=2 8 crontab -c /etc/cron.d -l 2>/dev/null) || native=''
        default_cron=$(timeout --kill-after=2 8 crontab -l 2>/dev/null) || default_cron=''
        native+=$'\n'"$default_cron"
        mapping=$(awk 'NF>=6 && $0 !~ /^[[:space:]]*#/ && /run-parts/ {
          for(i=6;i<=NF;i++)if($i ~ /^\/etc\/cron\.(hourly|daily|weekly|monthly)$/){name=$i;sub(/^.*\./,"",name);print name "\t" $1 " " $2 " " $3 " " $4 " " $5}
        }' <<<"$native" | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")|{key:.[0],value:.[1]})|from_entries') || return 1
    fi
    php /dev/stdin "$file" "$root" "$mode" "$mapping" "${USER_SCRIPTS_RUNNING_ROOT:-/tmp/user.scripts/running}" <<'US_CATALOG_PHP'
<?php
try {
    [$file,$root,$mode,$mapping,$runningRoot]=array_slice($argv,1);
    $mapping=json_decode($mapping,true,512,JSON_THROW_ON_ERROR);
    if(is_link($file)||!is_file($file)||!is_readable($file)||is_link($root)||!is_dir($root)||!is_readable($root))throw new RuntimeException('Schedule file or scripts directory unavailable');
    $raw=file_get_contents($file);$decoded=json_decode($raw,false,512,JSON_THROW_ON_ERROR);
    if(!is_object($decoded))throw new RuntimeException('Schedule root must be an object');
    $data=json_decode($raw,true,512,JSON_THROW_ON_ERROR);$sha=hash('sha256',$raw);$st=stat($root);
    $prefix='/boot/config/plugins/user.scripts/scripts/';$legacy='/usr/local/emhttp/plugins/user.scripts/scripts/';$jobs=[];$installed=[];$roles=[];
    $dir=opendir($root);if(!$dir)throw new RuntimeException('Script inventory unreadable');
    while(($name=readdir($dir))!==false){
        if($name==='.'||$name==='..')continue;$path=$root.'/'.$name.'/script';
        if(is_file($path)&&!is_link($path)&&!is_link(dirname($path))){if(!is_readable($path))throw new RuntimeException('Installed script unreadable');$installed[]=$name;$head=file_get_contents($path,false,null,0,65536);$roles[$name]=preg_match('/^OPS_SCRIPT_ID="([a-z0-9_]+)"\s*$/m',$head,$m)?$m[1]:$name;}
    }closedir($dir);sort($installed);
    $runningNames=[];$uncertainNames=[];
    if($mode==='live'&&is_dir($runningRoot))foreach(glob($runningRoot.'/*')?:[] as $marker){
        $name=basename($marker);if(!is_file($marker)||is_link($marker)||filesize($marker)>64)continue;
        $pid=trim(file_get_contents($marker));if(!ctype_digit($pid)||(int)$pid<=1||!is_dir('/proc/'.$pid))continue;
        $cmd=@file_get_contents('/proc/'.$pid.'/cmdline');if($cmd===false){$uncertainNames[]=$name;continue;}
        if(in_array('/tmp/user.scripts/tmpScripts/'.$name.'/script',explode("\0",$cmd),true)&&str_contains($cmd,'startBackground.php'))$runningNames[]=$name;
    }
    foreach($data as $key=>$entry){
        if(!is_array($entry)||!is_string($entry['frequency']??null))throw new RuntimeException('Schedule entry schema invalid');
        $path=$entry['script']??$key;if(!is_string($path))throw new RuntimeException('Script reference invalid');
        if(str_starts_with($path,$legacy))$path=$prefix.substr($path,strlen($legacy));
        if(!str_starts_with($path,$prefix)||!str_ends_with($path,'/script'))throw new RuntimeException('Script reference outside User Scripts');
        $name=substr($path,strlen($prefix),-strlen('/script'));
        if($name===''||$name==='.'||$name==='..'||preg_match('~[/\\\\\x00-\x1f]~',$name))throw new RuntimeException('Unsafe script name');
        if(str_starts_with((string)$key,$prefix)&&$key!==$path)throw new RuntimeException('Ambiguous schedule key/script identity');
        $physical=$root.'/'.$name.'/script';$present=is_file($physical)&&!is_link($physical)&&!is_link(dirname($physical));
        if((file_exists($physical)||is_link($physical))&&!$present)throw new RuntimeException('Unsupported script file type');
        if($present&&!is_readable($physical))throw new RuntimeException('Script file unreadable');
        $frequency=strtolower(trim($entry['frequency']));$enabled=!in_array($frequency,['','disabled'],true);$event=in_array($frequency,['boot','start','stop'],true);$cron=null;
        if($frequency==='custom'){
            if(!is_string($entry['custom']??null))throw new RuntimeException('Custom schedule missing');
            $value=trim($entry['custom']);$macros=['@hourly'=>'0 * * * *','@daily'=>'0 0 * * *','@midnight'=>'0 0 * * *','@weekly'=>'0 0 * * 0','@monthly'=>'0 0 1 * *','@yearly'=>'0 0 1 1 *','@annually'=>'0 0 1 1 *'];
            if($value==='')$enabled=false;elseif($value==='@reboot')$event=true;else {
                $value=$macros[$value]??$value;$fields=preg_split('/\s+/',$value);
                if(count($fields)!==5||preg_match('~[^0-9A-Za-z*,/\-\s]~',$value))throw new RuntimeException('Custom cron syntax invalid');
                $months=['jan'=>1,'feb'=>2,'mar'=>3,'apr'=>4,'may'=>5,'jun'=>6,'jul'=>7,'aug'=>8,'sep'=>9,'oct'=>10,'nov'=>11,'dec'=>12];$days=['sun'=>0,'mon'=>1,'tue'=>2,'wed'=>3,'thu'=>4,'fri'=>5,'sat'=>6];
                foreach([3=>$months,4=>$days] as $i=>$names)$fields[$i]=preg_replace_callback('/[A-Za-z]+/',function($m)use($names){$n=strtolower($m[0]);if(!isset($names[$n]))throw new RuntimeException('Unknown cron name');return (string)$names[$n];},$fields[$i]);
                foreach([[0,59],[0,23],[1,31],[1,12],[0,7]] as $i=>$limits){foreach(explode(',',$fields[$i]) as $part){if(!preg_match('~^(\\*|[0-9]+(?:-[0-9]+)?)(?:/([0-9]+))?$~D',$part,$q))throw new RuntimeException('Invalid cron field');if(isset($q[2])&&(int)$q[2]<1)throw new RuntimeException('Invalid cron step');if($q[1]!=='*'){$r=explode('-',$q[1]);if((int)$r[0]<$limits[0]||(int)end($r)>$limits[1]||(int)$r[0]>(int)end($r))throw new RuntimeException('Invalid cron range');}}}
                $cron=implode(' ',$fields);
            }
        }elseif(in_array($frequency,['hourly','daily','weekly','monthly'],true))$cron=$mapping[$frequency]??null;
        elseif($enabled&&!$event)throw new RuntimeException('Unknown native schedule frequency');
        $running=in_array($name,$runningNames,true);$unknown=in_array($name,$uncertainNames,true);
        $job=['name'=>$name,'role'=>$roles[$name]??$name,'path'=>$path,'physicalPath'=>$physical,'keys'=>[(string)$key],'present'=>$present,'enabled'=>$enabled,'frequency'=>$frequency,'cron'=>$cron,'event'=>$event,'running'=>$running,'runningUnknown'=>$unknown];
        if(isset($jobs[$path])){foreach(['frequency','cron','event'] as $field)if($jobs[$path][$field]!==$job[$field])throw new RuntimeException('Conflicting duplicate schedule references');$job['keys']=array_merge($jobs[$path]['keys'],$job['keys']);}
        $jobs[$path]=$job;
    }
    if(hash_file('sha256',$file)!==$sha)throw new RuntimeException('Schedule changed during inventory');
    echo json_encode(['schema'=>1,'valid'=>true,'source'=>$file,'sourceSha256'=>$sha,'rootIdentity'=>$st['dev'].':'.$st['ino'],'scriptsRoot'=>$root,'roles'=>(object)$roles,'runningNames'=>$runningNames,'uncertainRunningNames'=>$uncertainNames,'observedAt'=>time(),'installed'=>$installed,'jobs'=>(object)$jobs],JSON_UNESCAPED_SLASHES|JSON_THROW_ON_ERROR);
} catch(Throwable $e) {
    echo json_encode(['schema'=>1,'valid'=>false,'detail'=>$e->getMessage()]);exit(1);
}
US_CATALOG_PHP
}
# END EMBEDDED USER SCRIPTS CATALOG
set -uo pipefail
export LC_ALL=C
umask 077


###############################################################################
# CONFIGURATION
###############################################################################

SRC_NAS="Hubble NAS"
DEST_NAS="ISS NAS"
REMOTE="root@192.168.50.3"
REMOTE_MAC="9C:6B:00:4B:BB:EE"
SSH_PORT=22

# This root must already exist on ISS. The script never creates it implicitly.
REMOTE_VERSION_ROOT="/mnt/user/backup/vault_versions"

# label|local source
BACKUP_JOBS=(
    "appdata|@producer:backup_cache_appdata"
    "flash|@producer:backup_boot_disk"
    # Native Arr/SAB backups live outside appdata and require their own ISS job.
    # Keep native retention local; SAB selection is configuration ZIPs only.
    "arr_backup|/mnt/vault/backup/arr_backup"
    "user_scripts|/boot/config/plugins/user.scripts"
    "github|/mnt/vault/cloud/github"
    "photos|/mnt/vault/cloud/photos"
    "operations_state|/mnt/vault/backup/operations_state"
)

# Each generation is a complete independent copy.
REMOTE_KEEP=3
ENABLE_WOL=true
MAX_SSH_WAIT=420
SSH_WAIT_INTERVAL=15
ARRAY_READY_WAIT=180
ARRAY_READY_INTERVAL=6
SHUTDOWN_REMOTE_ON_SUCCESS=true

# Independent remote-activity shutdown guards. Ordinary read/correcting parity
# checks may be interrupted by the clean shutdown after backup. More critical
# parity sync, rebuild, and disk-clear operations remain protected.
DEFER_REMOTE_SHUTDOWN_WHILE_MOVER=true
DEFER_REMOTE_SHUTDOWN_DURING_PARITY_CHECK=false
DEFER_REMOTE_SHUTDOWN_DURING_CRITICAL_ARRAY_OPERATION=true

# Keep true for the first manually reviewed run.
DRY_RUN=false
# Schedule: 10 * * * *. Poll for a producer request, not an hourly full copy.
# Same delivered identity/no request -> local no-op; no SSH/WOL or backup log.
# --force bypasses delivery deduplication only; a valid fresh request is required.
COMPLETION_DRIVEN=true
ISS_REQUEST_FILE="${ISS_REQUEST_FILE:-/mnt/vault/cloud/logs/script/user_scripts_status/iss-backup-request.json}"
ISS_DELIVERED_FILE="${ISS_DELIVERED_FILE:-/mnt/vault/cloud/logs/script/user_scripts_status/iss-backup-delivered.json}"
MAX_PRODUCER_AGE_SECONDS=$((72 * 3600))
ISS_REQUEST_ID=""
ISS_REQUEST_GENERATION=""
# Run a bounded drill on ISS itself once weekly, while it is already awake.
# The local User Scripts entry supplies the reviewed standalone drill script.
RUN_REMOTE_RESTORE_DRILL=true
RESTORE_DRILL_SCRIPT="${RESTORE_DRILL_SCRIPT:-/boot/config/plugins/user.scripts/scripts/backup_restore_drill/script}"
RESTORE_DRILL_INTERVAL_SECONDS=604800
# Compact operational state plus private recovery configuration (may contain
# credentials). No bulk logs/cache, databases or transient leases. Standalone.
OPERATIONS_STATE_ROOT="${OPERATIONS_STATE_ROOT:-/mnt/vault/backup/operations_state}"
OPERATIONS_STATE_MAX_BYTES=$((128 * 1024 * 1024))
OPERATIONS_STATE_MOUNT_ROOT="${OPERATIONS_STATE_MOUNT_ROOT:-/mnt/vault}"
OPERATIONS_SCRIPT_ROOT="${OPERATIONS_SCRIPT_ROOT:-/mnt/vault/cloud/logs/script}"
OPERATIONS_EXPORT_TEMP=""
# Required state for this personal installation; missing/renamed state must not
# become a silently empty "successful" export after an OS/path change.
OPERATIONS_REQUIRED_STATE_FILES=(
    media_health_monitor/state/state.json
    media_cleanup/state/arr/sonarr-state.json
    media_cleanup/state/arr/radarr-state.json
    media_cleanup/state/arr/pending-actions.json
    media_cleanup/state/sab/pending-operations.json
    media_cleanup/state/notification-outbox.json
    docker_service_watchdog/state/state.json
    system_update_coordinator/state/state.json
    system_update_coordinator/state/policy.json
    dns_redundancy_watchdog/state/state.json
)
RESTORE_DRILL_RESULT="not_due"
RESTORE_DRILL_EPOCH=0
RESTORE_DRILL_SUMMARY=""

USE_LOW_PRIORITY_IO=true

# Adaptive admission controls independent labels, not individual files.
# Start one job; admit at most two after five quiet minutes on BOTH hosts.
# CPU and I/O priorities adapt independently. Pressure drains running jobs.
# Unknown telemetry keeps one worker; this is priority control, not a hard cap.
BACKUP_ADAPTIVE_ENABLED="${BACKUP_ADAPTIVE_ENABLED:-true}"
BACKUP_ADAPTIVE_MAX_WORKERS="${BACKUP_ADAPTIVE_MAX_WORKERS:-2}"
BACKUP_ADAPTIVE_SAMPLE_SECONDS="${BACKUP_ADAPTIVE_SAMPLE_SECONDS:-30}"
BACKUP_ADAPTIVE_QUIET_SECONDS="${BACKUP_ADAPTIVE_QUIET_SECONDS:-300}"
# ISS only. Skip without parity, on unsafe/unknown array state, or a competing
# Turbo Write manager. Restore the prior runtime mode; never edit disk.cfg.
BACKUP_ISS_RECONSTRUCT_WRITE="${BACKUP_ISS_RECONSTRUCT_WRITE:-true}"

IONICE_CLASS=2
IONICE_PRIORITY=7
NICE_LEVEL=10

LOG_DIR="/mnt/vault/cloud/logs/script/backup_vault_remote"
STATUS_DIR="/mnt/vault/cloud/logs/script/user_scripts_status"
NOTIFY_BIN="/usr/local/emhttp/webGui/scripts/notify"
# One real-transfer start notice; no idle, dry-run or per-worker/retry notices.
BACKUP_START_NOTIFY_ENABLED=true
BACKUP_START_NOTIFY_REMINDER_SECONDS=86400 # Same vault request retry cooldown.
# Same pending generation + failure reason: initial alert, then one reminder/day.
# New generations/reasons/severity notify immediately; verified completion includes
# recovery in its normal report. Failed sends never consume the reminder budget.
VAULT_FAILURE_REMINDER_SECONDS=86400
VAULT_NOTIFICATION_STATE=""
VAULT_NOTIFICATION_REASON=""
LOCK_FILE="/run/backup_vault_remote.lock"

# Existing ISS generation .owner values are the stable vault_backup v1 format.
# Script/state names changed; verified remote archive ownership is preserved.
readonly SCRIPT_ID="backup_vault_remote"
readonly NOTIFY_SUBJECT="Backup Vault Remote"

###############################################################################
# SHARED ISS COORDINATION AND TRANSPORT (embedded; standalone User Script)
###############################################################################
# Both scripts must use the same remote lock. It is held by a live SSH process,
# not a stale PID file. Only the owner may request ISS shutdown.
REMOTE_BACKUP_LOCK="/run/hubble-iss-backup.lock"
REMOTE_LEASE_WAIT_SECONDS=1800
RSYNC_IO_TIMEOUT=300
MAX_MAIN_LOG_BYTES=$((1024 * 1024))
MAX_RAW_LOG_BYTES=$((2 * 1024 * 1024))
PRESERVE_HARD_LINKS=true
STATUS_DIR="/mnt/vault/cloud/logs/script/user_scripts_status"
BACKUP_RESULT=not_started
RETENTION_RESULT=not_started
VERIFICATION_RESULT=not_started
BACKUP_PHASE=startup
BACKUP_NOTIFIED=false
NOTIFICATION_RESULT=not_attempted
SHUTDOWN_RESULT=not_requested
BACKUP_STARTED=$(date +%s)
BACKUP_TMP=""
LEASE_PID=""
LEASE_INPUT=""
LEASE_TOKEN=""
TRANSPORT_OPTIONS=()

backup_transport_init() {
    local value flag
    [[ "$SSH_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && (( SSH_PORT <= 65535 )) || return 1
    [[ "$REMOTE_LEASE_WAIT_SECONDS" =~ ^(0|[1-9][0-9]*)$ ]] && (( REMOTE_LEASE_WAIT_SECONDS <= 86400 )) || return 1
    for value in "$RSYNC_IO_TIMEOUT" "$MAX_MAIN_LOG_BYTES" "$MAX_RAW_LOG_BYTES"; do [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1; done
    for flag in "$PRESERVE_HARD_LINKS" "$DRY_RUN" "$ENABLE_WOL" "$USE_LOW_PRIORITY_IO"; do [[ "$flag" == true || "$flag" == false ]] || return 1; done
    BACKUP_TMP=$(mktemp -d /tmp/iss-backup.XXXXXX) || return 1
    chmod 700 "$BACKUP_TMP" || return 1
    TRANSPORT_OPTIONS=(-p "$SSH_PORT" -o BatchMode=yes -o ConnectTimeout="${SSH_CONNECT_TIMEOUT:-8}"
        -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o Compression=no
        -o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$BACKUP_TMP/ssh")
    printf -v RSYNC_RSH '%q ' ssh "${TRANSPORT_OPTIONS[@]}"
    export RSYNC_RSH
}
backup_ssh() {
    local command
    if (( $# == 1 )); then command="$1"; else printf -v command '%q ' "$@"; fi
    if (( ${BACKUP_SSH_COMMAND_TIMEOUT:-0} > 0 )); then
        timeout --signal=TERM --kill-after=5 "$BACKUP_SSH_COMMAND_TIMEOUT" ssh "${TRANSPORT_OPTIONS[@]}" "$REMOTE" "export LC_ALL=C; $command"
    else
        ssh "${TRANSPORT_OPTIONS[@]}" "$REMOTE" "export LC_ALL=C; $command"
    fi
}
backup_source_ready() {
    local source="$1" mount canonical
    [[ "$source" == /* && "$source" != / && "$source" != *$'\n'* && "$source" != *$'\t'* && -d "$source" && ! -L "$source" ]] || return 1
    case "$source" in
      /boot/*) mount=/boot;;
      /mnt/*/*)
        mount=$(findmnt -rn -T "$source" -o TARGET) || return 1
        [[ "$mount" == /mnt/* && ( "$source" == "$mount" || "$source" == "$mount/"* ) ]] || return 1;;
      *) return 1;;
    esac
    mountpoint -q "$mount" || return 1
    canonical=$(realpath -e -- "$source") || return 1
    [[ "$canonical" == "$source" ]] || return 1
    [[ -n "$(find "$source" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 1
}
# Feature probe, deliberately independent of package/Unraid version numbers.
# Only private /tmp fixtures are touched; configured backup paths are not used.
backup_rsync_probe() (
    local side="$1" links="$2" probe result a b
    export LC_ALL=C
    probe=$(mktemp -d /tmp/hubble-rsync-capability.XXXXXX) || return 1
    trap 'rm -rf -- "$probe"' EXIT
    mkdir "$probe/source" "$probe/destination" || return 1
    printf 'Hubble ISS rsync capability fixture\n' >"$probe/source/file with spaces [1].txt"
    printf '%s: %s\n' "$side" "$(rsync --version | sed -n '1p')"
    local -a options=(-a --delete-delay --delete-excluded --partial --partial-dir=.rsync-partial --protect-args --stats --timeout=15 --max-delete=1 '--filter=P /.hubble-backup-identity')
    [[ "$links" != true ]] || options+=(-H)
    if ! rsync "${options[@]}" "$probe/source/" "$probe/destination/" >"$probe/result" 2>&1; then
        printf '%s rsync required-feature probe failed:\n' "$side" >&2
        tail -n 12 "$probe/result" >&2
        return 1
    fi
    a=$(sha256sum "$probe/source/file with spaces [1].txt");b=$(sha256sum "$probe/destination/file with spaces [1].txt")
    [[ "${a%% *}" == "${b%% *}" ]] || { printf '%s rsync probe content verification failed\n' "$side" >&2;return 1; }
    # Resumption/checksum repair is also used by the vault workflow.
    rsync "${options[@]}" --checksum --dry-run "$probe/source/" "$probe/destination/" >"$probe/result" 2>&1 || { printf '%s checksum probe failed\n' "$side" >&2;tail -n 12 "$probe/result" >&2;return 1; }
    printf '%s rsync required features and temporary copy verified\n' "$side"
)
backup_capabilities() {
    local cmd value
    for value in "$RSYNC_IO_TIMEOUT" "$MAX_MAIN_LOG_BYTES" "$MAX_RAW_LOG_BYTES"; do [[ "$value" =~ ^[1-9][0-9]*$ ]] || return 1; done
    [[ "$PRESERVE_HARD_LINKS" == true || "$PRESERVE_HARD_LINKS" == false ]] || return 1
    [[ "$SSH_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && (( SSH_PORT <= 65535 )) || return 1
    for cmd in ssh rsync jq timeout flock realpath sha256sum stat find findmnt sort awk sed tail head tee date mktemp xargs grep cat du mountpoint; do command -v "$cmd" >/dev/null || return 1; done
    # Version banners are diagnostic only. Native Unraid packages may differ
    # between Hubble and ISS; negotiate protocols normally and test real flags.
    if ! backup_rsync_probe Hubble "$PRESERVE_HARD_LINKS" >>"$LOG_FILE" 2>&1;then
        printf 'Hubble rsync feature validation failed; see %s\n' "$LOG_FILE" >&2;return 1
    fi
    local remote_boot
    remote_boot=$(BACKUP_SSH_COMMAND_TIMEOUT=30 backup_ssh 'cat /proc/sys/kernel/random/boot_id') || return 1
    [[ -n "$remote_boot" && "$remote_boot" != "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ]] || return 1
    {
        declare -f backup_rsync_probe
        cat <<'CAPABILITIES'
set -euo pipefail
export LC_ALL=C
for cmd in bash rsync flock realpath sha256sum stat find sort awk sed df mktemp du mv cat tail mkdir rm;do
    command -v "$cmd" >/dev/null || { printf 'ISS missing required command: %s\n' "$cmd" >&2;exit 1; }
done
CAPABILITIES
        printf 'backup_rsync_probe ISS %q\n' "$PRESERVE_HARD_LINKS"
    } | BACKUP_SSH_COMMAND_TIMEOUT=45 backup_ssh bash -s >>"$LOG_FILE" 2>&1 || {
        printf 'ISS command/rsync feature validation failed; see %s\n' "$LOG_FILE" >&2;return 1
    }

}
backup_acquire_lease() {
    local ready output_fd remote_script original_input original_output
    [[ "$REMOTE_BACKUP_LOCK" =~ ^/run/[A-Za-z0-9_.-]+$ && "$REMOTE_LEASE_WAIT_SECONDS" =~ ^[0-9]+$ ]] || return 1
    remote_script=$(cat <<'LEASE'
set -euo pipefail
exec 9>"$1"
printf '%s\n' "$BASHPID" >"$1.waiter.$3"
trap 'rm -f -- "$1.waiter.$3"' EXIT
flock -w "$2" 9 || exit 75
rm -f -- "$1.waiter.$3"
printf '%s\n' "$3" >"$1.owner"
trap 'rm -f -- "$1.owner"' EXIT
# A recently accepted shutdown must finish before another job starts. /run is
# cleared on reboot; failed shutdown reservations expire after fifteen minutes.
if [[ -f /run/hubble-iss-shutdown.pending ]]; then
    read -r stamp </run/hubble-iss-shutdown.pending
    [[ "$stamp" =~ ^[0-9]+$ ]] || exit 75
    (( $(date +%s) - stamp > 900 )) || exit 75
    rm -f /run/hubble-iss-shutdown.pending
fi
printf 'ISS_BACKUP_READY\n'
while IFS= read -r line; do :; done
LEASE
) || return 1
    LEASE_TOKEN="$SCRIPT_ID-$$-$RANDOM-$RANDOM"
    coproc ISS_LEASE { backup_ssh bash -c "$remote_script" -- "$REMOTE_BACKUP_LOCK" "$REMOTE_LEASE_WAIT_SECONDS" "$LEASE_TOKEN"; }
    LEASE_PID=${ISS_LEASE_PID:-}
    original_input=${ISS_LEASE[1]:-}; original_output=${ISS_LEASE[0]:-}
    [[ -n "$LEASE_PID" && -n "$original_input" && -n "$original_output" ]] || return 1
    exec {LEASE_INPUT}>&"$original_input"
    exec {output_fd}<&"$original_output"
    exec {original_input}>&-
    exec {original_output}<&-
    if ! IFS= read -r -t "$((REMOTE_LEASE_WAIT_SECONDS+15))" ready <&"$output_fd" || [[ "$ready" != ISS_BACKUP_READY ]]; then
        exec {output_fd}<&-
        return 1
    fi
    exec {output_fd}<&-
}
backup_lease_alive() {
    [[ -n "$LEASE_PID" && -n "$LEASE_INPUT" ]] && kill -0 "$LEASE_PID" 2>/dev/null &&
        (trap - PIPE; printf 'active\n' >&"$LEASE_INPUT") &&
        BACKUP_SSH_COMMAND_TIMEOUT=15 backup_ssh "test -f $REMOTE_BACKUP_LOCK.owner && test \"\$(cat $REMOTE_BACKUP_LOCK.owner)\" = '$LEASE_TOKEN'"
}
backup_shutdown_handoff() {
    local waiters
    if ! waiters=$(BACKUP_SSH_COMMAND_TIMEOUT=30 backup_ssh bash -s -- "$REMOTE_BACKUP_LOCK" "$REMOTE_LEASE_WAIT_SECONDS" <<'WAITERS'
set -euo pipefail
for file in "$1".waiter.*; do
    [[ -f "$file" ]] || continue
    read -r pid <"$file"
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || exit 3
    age=$(( $(date +%s)-$(stat -c %Y -- "$file") ))
    (( age >= 0 )) || exit 3
    # Dead/reused PIDs cannot leave a permanent shutdown blocker behind.
    if (( age <= $2+60 )) && kill -0 "$pid" 2>/dev/null; then printf 'waiting\n'; else rm -f -- "$file"; fi
done
WAITERS
); then
        REMOTE_SHUTDOWN_SKIPPED_REASON="Queued backup status could not be verified"
        return 1
    fi
    if [[ -n "$waiters" ]]; then
        SHUTDOWN_RESULT=deferred
        REMOTE_SHUTDOWN_SKIPPED_REASON="Another backup is waiting for ISS; leaving it running for handoff"
        return 1
    fi
}
backup_request_shutdown() {
    backup_lease_alive || return 1
    BACKUP_SSH_COMMAND_TIMEOUT=30 backup_ssh bash -s <<'SHUTDOWN'
set -euo pipefail
if [[ -x /usr/local/sbin/powerdown ]]; then command=/usr/local/sbin/powerdown
elif command -v powerdown >/dev/null; then command=$(command -v powerdown)
elif command -v poweroff >/dev/null; then command=$(command -v poweroff)
else exit 3; fi
date +%s >/run/hubble-iss-shutdown.pending
nohup "$command" >/run/hubble-iss-shutdown.log 2>&1 </dev/null &
printf 'Clean shutdown queued; pid=%s\n' "$!"
SHUTDOWN
}
backup_bound_log() {
    local file="$1" limit="$2" temp
    [[ -f "$file" ]] || return 0
    (( $(stat -c %s "$file") > limit )) || return 0
    temp=$(mktemp "${file}.bounded.XXXXXX") || return 1
    tail --bytes="$limit" -- "$file" >"$temp" && mv -f -- "$temp" "$file" || { rm -f -- "$temp"; return 1; }
}
backup_phase() {
    local now
    now=$(date +%s)
    printf '%s [PHASE] %s: %ss elapsed\n' "$(date '+%F %T')" "$BACKUP_PHASE" "$((now-BACKUP_PHASE_STARTED))" >>"$LOG_FILE"
    if [[ "$1" != shutdown || "$BACKUP_RESULT" == OK ]];then
        [[ -z "${BACKUP_PHASE:-}" ]] || sd_record_timing "phase/$BACKUP_PHASE" "$((now-BACKUP_PHASE_STARTED))" 0 || true
    fi
    BACKUP_PHASE="$1"; BACKUP_PHASE_STARTED="$now"
}
BACKUP_PHASE_STARTED=$BACKUP_STARTED
# Profiling observes existing work only: no additional hash pass or transfer.
VAULT_PROFILE_MANIFEST_MS=0
VAULT_PROFILE_TRANSFER_MS=0
VAULT_PROFILE_VERIFY_MS=0
vault_profile_record() {
    local label="$1" attempt="$2" stage="$3" started="$4" rc="$5" source_bytes="${6:-0}" output="${7:-}" elapsed changed=null sent=null mode=not_applicable
    elapsed=$(( $(usr_ops_now_ms)-started ));((elapsed>=0)) || elapsed=0
    case "$stage" in
      source_manifest) VAULT_PROFILE_MANIFEST_MS=$((VAULT_PROFILE_MANIFEST_MS+elapsed));mode=source_sha256;[[ "$label" != appdata ]] || mode=producer_manifest_validation;;
      rsync_transfer) VAULT_PROFILE_TRANSFER_MS=$((VAULT_PROFILE_TRANSFER_MS+elapsed))
        if [[ -f "$output" ]];then
          changed=$(awk -F': ' '/^Total transferred file size:/{gsub(/[^0-9]/,"",$2);v=$2}END{print (v==""?"null":v)}' "$output")
          sent=$(awk -F': ' '/^Total bytes sent:/{gsub(/[^0-9]/,"",$2);v=$2}END{print (v==""?"null":v)}' "$output")
        fi;;
      destination_sha256) VAULT_PROFILE_VERIFY_MS=$((VAULT_PROFILE_VERIFY_MS+elapsed));mode=remote_sha256_readback;;
    esac
    if ((rc==0 && elapsed>=1000));then sd_record_timing "phase/$label/$stage" "$((elapsed/1000))" 0 || true;fi
    log INFO "Profile $label attempt=$attempt stage=$stage elapsed=${elapsed}ms exit=$rc source-bytes=$source_bytes transferred-file-bytes=$changed rsync-sent-bytes=$sent"
    [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]] || return 0
    jq -nc --arg label "$label" --arg stage "$stage" --arg mode "$mode" --argjson attempt "$attempt" --argjson elapsed "$elapsed" --argjson rc "$rc" --argjson source "$source_bytes" --argjson changed "$changed" --argjson sent "$sent" \
      '{label:$label,attempt:$attempt,stage:$stage,hashMode:$mode,durationMs:$elapsed,exitCode:$rc,sourceBytes:$source,transferredFileBytes:$changed,rsyncSentBytes:$sent,
        effectiveChangedMiBPerSecond:(if $stage=="rsync_transfer" and $rc==0 and $elapsed>0 and $changed!=null then (($changed/1048576)/($elapsed/1000)) else null end)}' >>"${VAULT_PROFILE_FILE:-$TMP_DIR/vault-profile.jsonl}" || log WARNING 'Profiling record unavailable; backup verification remains independent'
}
vault_profile_json() {
    local file="${TMP_DIR:-}/vault-profile.jsonl"
    if [[ -f "$file" ]];then
      jq -sc --argjson manifest "$VAULT_PROFILE_MANIFEST_MS" --argjson transfer "$VAULT_PROFILE_TRANSFER_MS" --argjson verify "$VAULT_PROFILE_VERIFY_MS" \
        '{schema:1,totals:{sourceManifestMs:$manifest,rsyncTransferMs:$transfer,destinationSha256Ms:$verify},attemptStages:.[-128:],scope:"Wall time including retries; source manifests include inventory/stability checks. Appdata validates its producer manifest, other sources read payload SHA256. Rsync sent bytes exclude SSH overhead; changed-file rate is not LAN link speed. No extra verification pass was performed."}' "$file"
    else printf '{"schema":1,"attemptStages":[],"scope":"No transfer profiling stages recorded"}';fi
}
backup_finish() {
    local rc=$? status=OK temp summary profiling
    profiling=$(vault_profile_json) || profiling='{"schema":1,"error":"Profiling summary unavailable"}'
    trap - EXIT INT TERM PIPE
    ba_cleanup || { rc=1;RESULT_SUMMARY="$BA_SUMMARY"; }
    (( rc == 0 )) || status=FAILED
    [[ "$BACKUP_RESULT" != OK || "$status" != FAILED ]] || status=WARNING
    [[ "${DRY_RUN:-false}" != true || "$status" != OK ]] || status=WARNING
    [[ "$RETENTION_RESULT" != FAILED || "$status" != OK ]] || status=WARNING
    case "$RESTORE_DRILL_RESULT" in FAILED|WARNING) [[ "$status" != OK ]] || status=WARNING;; esac
    [[ "$SHUTDOWN_RESULT" == deferred || ( -z "${REMOTE_SHUTDOWN_SKIPPED_REASON:-}" && "${REMOTE_SHUTDOWN_FAILED:-0}" == 0 ) ]] || { [[ "$status" != OK ]] || status=WARNING; }
    [[ "$SHUTDOWN_RESULT" == deferred || -z "${REMOTE_SHUTDOWN_SKIPPED_REASON:-}" ]] || SHUTDOWN_RESULT=skipped
    if (( rc == 0 )); then BACKUP_PHASE=completed; fi
    summary="${SCRIPT_ID} v${SCRIPT_VERSION}; copy=$BACKUP_RESULT; verify=$VERIFICATION_RESULT; retention=$RETENTION_RESULT; phase=$BACKUP_PHASE; duration=$(( $(date +%s)-BACKUP_STARTED ))s; shutdown=$SHUTDOWN_RESULT ${REMOTE_SHUTDOWN_SKIPPED_REASON:-}; $BA_SUMMARY"
    if (( rc != 0 )) && [[ "$BACKUP_NOTIFIED" != true && -x "${NOTIFY_BIN:-}" ]]; then
        local last_error
        last_error=$(awk '/\[ERROR\]| \| ERROR \| / {last=$0} END {sub(/^.*(\[ERROR\] | \| phase=[^|]*\| )/,"",last); print last}' "$LOG_FILE" 2>/dev/null)
        VAULT_NOTIFICATION_REASON="$BACKUP_PHASE|$BACKUP_RESULT|$VERIFICATION_RESULT|$RETENTION_RESULT|$last_error"
        notify_unraid alert 'Backup failed' "Vault backup requires attention
Phase: $BACKUP_PHASE; copy: $BACKUP_RESULT; verification: $VERIFICATION_RESULT; retention: $RETENTION_RESULT.
Last error: ${last_error:-No structured error line was captured; phase and exit state above identify the failed step.}
ISS shutdown was not forced after this failure; any undelivered appdata request remains eligible for retry.
Log: $LOG_FILE"
    fi
    [[ "$NOTIFICATION_RESULT" != failed && "$NOTIFICATION_RESULT" != unavailable || "$status" != OK ]] || status=WARNING
    if mountpoint -q /mnt/vault && command -v jq >/dev/null; then
        mkdir -p -- "$STATUS_DIR"
        temp=$(mktemp "$STATUS_DIR/.${SCRIPT_ID}.XXXXXX") &&
            jq -n --argjson drillEpoch "$RESTORE_DRILL_EPOCH" --arg drill "$RESTORE_DRILL_RESULT" --arg drillSummary "$RESTORE_DRILL_SUMMARY" --arg name "$SCRIPT_ID" --arg status "$status" --arg summary "$summary" --arg phase "$BACKUP_PHASE" --arg copy "$BACKUP_RESULT" --arg verification "$VERIFICATION_RESULT" --arg retention "$RETENTION_RESULT" --arg notification "$NOTIFICATION_RESULT" --arg shutdown "$SHUTDOWN_RESULT" --arg shutdown_reason "${REMOTE_SHUTDOWN_SKIPPED_REASON:-}" --arg version "$SCRIPT_VERSION" --arg log "$LOG_FILE" --argjson profiling "$profiling" --argjson duration "$(( $(date +%s)-BACKUP_STARTED ))" --argjson epoch "$(date +%s)" \
            '{profiling:$profiling,restoreDrillEpoch:$drillEpoch,restoreDrill:$drill,restoreDrillSummary:$drillSummary,name:$name,status:$status,summary:$summary,phase:$phase,copy:$copy,verification:$verification,retention:$retention,notification:$notification,shutdown:$shutdown,shutdown_reason:$shutdown_reason,scriptVersion:$version,duration_seconds:$duration,log:$log,epoch:$epoch}' >"$temp" && mv -f -- "$temp" "$STATUS_DIR/$SCRIPT_ID.json"
    fi
    [[ -z "$LEASE_INPUT" ]] || exec {LEASE_INPUT}>&-
    [[ -z "$LEASE_PID" ]] || { kill "$LEASE_PID" 2>/dev/null || true; wait "$LEASE_PID" 2>/dev/null || true; }
    [[ ${#TRANSPORT_OPTIONS[@]} == 0 ]] || ssh "${TRANSPORT_OPTIONS[@]}" -O exit "$REMOTE" >/dev/null 2>&1 || true
    [[ -z "$BACKUP_TMP" ]] || rm -rf -- "$BACKUP_TMP"
    [[ -z "${TMP_DIR:-}" ]] || rm -rf -- "$TMP_DIR"
    if [[ -n "$OPERATIONS_EXPORT_TEMP" && "$OPERATIONS_EXPORT_TEMP" == "${OPERATIONS_STATE_ROOT%/*}"/.operations-state.*.partial ]]; then rm -rf -- "$OPERATIONS_EXPORT_TEMP"; fi
    [[ ! -f "${LOG_FILE:-}" ]] || backup_bound_log "$LOG_FILE" "$MAX_MAIN_LOG_BYTES" || true
    exit "$rc"
}

###############################################################################
# RUNTIME
###############################################################################

RUN_STAMP="$(date '+%Y%m%d_%H%M%S')"
GENERATION_NAME="hubble-${RUN_STAMP}"
REMOTE_PARTIAL="${REMOTE_VERSION_ROOT}/.${GENERATION_NAME}.partial"
REMOTE_FINAL="${REMOTE_VERSION_ROOT}/${GENERATION_NAME}"
LOG_FILE="$LOG_DIR/logs/current.log"

TMP_DIR=""

RESULT_SUMMARY="Script exited before completion"
FILES_VERIFIED=0
BYTES_TRANSFERRED=0
REMOTE_SHUTDOWN_FAILED=0
REMOTE_SHUTDOWN_SKIPPED_REASON=""



RSYNC_ARGS=(
    -a
    --delete-delay
    --delete-excluded
    --partial
    --partial-dir=.rsync-partial
    --protect-args
    --stats
    --exclude=*.partial
    --exclude=.rsync-partial
    --exclude=*.tmp
    --exclude=*.sock
)

PRIORITY_PREFIX=()

###############################################################################
# HELPERS
###############################################################################

log() {
    local level="$1"
    shift
    local line
    line=$(usr_ops_log_line "$level" MAIN "$*")
    printf '%s\n' "$line"
    [[ "${USR_RUN_LOG_STARTED:-false}" == true && -n "$LOG_FILE" && -d "$LOG_DIR" ]] &&
        { backup_bound_log "$LOG_FILE" "$MAX_MAIN_LOG_BYTES" && printf '%s\n' "$line" >>"$LOG_FILE"; } 2>/dev/null || true
}

# Durable across hourly invocations. The outer vault lock serializes this state;
# only accepted notifications advance its clock. No log or request-age counter is
# used as an incident identity, so an unchanged failure cannot become new hourly.
vault_notification_state_ready() {
    [[ -n "${VAULT_NOTIFICATION_STATE:-}" ]] || VAULT_NOTIFICATION_STATE="$LOG_DIR/state/notification-state.json"
    [[ "$VAULT_NOTIFICATION_STATE" != /mnt/vault/* ]] || mountpoint -q /mnt/vault || return 1
    [[ ! -L "$VAULT_NOTIFICATION_STATE" && ! -L "${VAULT_NOTIFICATION_STATE%/*}" ]] || return 1
    mkdir -p -- "${VAULT_NOTIFICATION_STATE%/*}" || return 1
    [[ ! -f "$VAULT_NOTIFICATION_STATE" ]] || jq -e '
      .schema==1 and (.activeFailure==null or
        ((.activeFailure.signature|test("^[a-f0-9]{64}$")) and
         (.activeFailure.description|type)=="string" and
         (.activeFailure.firstReportedAt|type)=="number" and
         (.activeFailure.lastSentAt|type)=="number" and
         .activeFailure.firstReportedAt>=0 and .activeFailure.lastSentAt>=0))
      ' "$VAULT_NOTIFICATION_STATE" >/dev/null 2>&1
}

backup_start_log() { log WARN "$1"; }

# BEGIN EMBEDDED BACKUP START NOTIFICATION
# shellcheck shell=bash
# Embedded in both remote producers. This is progress delivery, never the final
# outcome latch. A single run marker serializes adaptive workers and retries.
BACKUP_START_NOTIFY_ENABLED="${BACKUP_START_NOTIFY_ENABLED:-true}"
BACKUP_START_NOTIFY_REMINDER_SECONDS="${BACKUP_START_NOTIFY_REMINDER_SECONDS:-86400}"
BACKUP_START_CONTEXT_READY=false
BACKUP_WAKE_STATE='Readiness not checked'
BACKUP_WAKE_STARTED_AT=0
BACKUP_READY_AT=0

backup_start_prepare() {
    local identity="$1" work="$2" descriptor label source destination rest
    BACKUP_START_CONTEXT_READY=false
    [[ "$BACKUP_START_NOTIFY_ENABLED" == true && "${DRY_RUN:-false}" != true ]] || return 0
    [[ -d "$work" && -d "$LOG_DIR" && "$BACKUP_START_NOTIFY_REMINDER_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 0
    BACKUP_START_ID="$identity"
    BACKUP_START_MARKER="$work/start-notification.attempted"
    BACKUP_START_STATE="$LOG_DIR/state/start-notification.json"
    BACKUP_START_JOBS=''
    for descriptor in "${BACKUP_JOBS[@]}";do
        IFS='|' read -r label source destination rest <<<"$descriptor"
        BACKUP_START_JOBS+="- $label: $source"$'\n'
    done
    BACKUP_START_CONTEXT_READY=true
}

backup_start_notify() (
    [[ "${BACKUP_START_CONTEXT_READY:-false}" == true && "${DRY_RUN:-false}" != true ]] || return 0
    local label="$1" source="$2" destination="$3" fd now previous='' accepted=0 status=failed next body waited=0
    [[ ! -L "$BACKUP_START_MARKER" && ! -L "$BACKUP_START_STATE" ]] || return 0
    exec {fd}>"$BACKUP_START_MARKER.lock" || return 0
    flock -x -w 40 "$fd" || return 0
    [[ ! -e "$BACKUP_START_MARKER" ]] || return 0
    # Mark ATTEMPT before delivery. A timeout may follow accepted mail; another
    # worker must never replay it. Persistent native delivery retries retain the
    # original timestamp/context, rather than manufacturing a new start event.
    : >"$BACKUP_START_MARKER" || return 0
    now=$(date +%s)
    if [[ -f "$BACKUP_START_STATE" ]];then
        if ! jq -e '.schema==1 and (.identity|type)=="string" and (.lastAcceptedAt|type)=="number"' "$BACKUP_START_STATE" >/dev/null;then
            backup_start_log 'Startup notification evidence is invalid; preserved for review; transfer continues';return 0
        fi
        IFS=$'\t' read -r previous accepted < <(jq -r '[.identity,.lastAcceptedAt]|@tsv' "$BACKUP_START_STATE")
        if [[ "$previous" == "$BACKUP_START_ID" ]] && ((accepted>0 && now>=accepted && now-accepted<BACKUP_START_NOTIFY_REMINDER_SECONDS));then return 0;fi
    fi
    if ((BACKUP_READY_AT>0 && BACKUP_WAKE_STARTED_AT>0 && BACKUP_READY_AT>=BACKUP_WAKE_STARTED_AT));then waited=$((BACKUP_READY_AT-BACKUP_WAKE_STARTED_AT));fi
    body="BACKUP TRANSFER STARTING"$'\n\n'
    body+="READINESS"$'\n'
    body+="Destination: $DEST_NAS"$'\n'
    body+="$BACKUP_WAKE_STATE"$'\n'
    body+="SSH, array, destination space and transfer checks passed. Readiness wait: ${waited}s."$'\n\n'
    body+="TRANSFER"$'\n'
    body+="Started: $(date '+%Y-%m-%d %H:%M:%S %Z')"$'\n'
    body+="First job: $label"$'\n'
    body+="Source: $source"$'\n'
    body+="Destination path: ${destination#*:}"$'\n\n'
    body+="BACKUP SCOPE"$'\n'"${BACKUP_START_JOBS:0:6000}"
    [[ "${OPS_SCRIPT_ID:-}" != backup_vault_remote ]] || body+="SABnzbd: configuration ZIPs only; NZBs excluded."$'\n'
    body+=$'\n'"NEXT UPDATE"$'\n'"Copy, verification and shutdown results will follow when this run finishes. No action is needed for this start notice."
    if [[ -x "$NOTIFY_BIN" ]] && USR_OPS_DELIVERY_CONTEXT="startup:$OPS_SCRIPT_ID:$BACKUP_START_ID" \
       usr_ops_notify timeout --kill-after=5 30 "$NOTIFY_BIN" -i normal -s "$NOTIFY_SUBJECT" -d 'ISS ready; backup transfer starting' -m "$body";then
        status=sent;accepted="$now"
    else
        [[ "$previous" == "$BACKUP_START_ID" ]] || accepted=0
        backup_start_log 'Startup notification delivery unavailable/failed; transfer continues and final failure notification remains enabled'
    fi
    next=$(mktemp "$LOG_DIR/.start-notification.XXXXXX") || return 0
    if jq -n --arg identity "$BACKUP_START_ID" --arg delivery "$status" --arg wake "$BACKUP_WAKE_STATE" --arg job "$label" \
      --argjson at "$now" --argjson accepted "$accepted" --argjson ready "$BACKUP_READY_AT" --argjson wait "$waited" \
      '{schema:1,identity:$identity,deliveryStatus:$delivery,attemptedAt:$at,lastAcceptedAt:$accepted,readyAt:$ready,readinessWaitSeconds:$wait,wake:$wake,firstJob:$job}' >"$next";then
        chmod 600 "$next" && sync -- "$next" && mv "$next" "$BACKUP_START_STATE" && sync -- "$LOG_DIR" || rm -f "$next"
    else rm -f "$next";fi
    return 0
)
# END EMBEDDED BACKUP START NOTIFICATION

# BEGIN BACKUP NOTIFICATION PRESENTATION
# Presentation only. Never infer physical power state or change shutdown policy.
backup_shutdown_text() {
    case "$1" in
      offline_observed) printf '%s' 'Shutdown requested; ISS became unreachable. Physical power state is unverified.';;
      deferred) printf '%s' 'ISS kept online for pending backup work; shutdown will be reconsidered.';;
      requested_still_reachable) printf '%s' 'Shutdown requested, but ISS still responds; review remote shutdown.';;
      requested_observation_disabled|requested) printf '%s' 'Shutdown requested; offline state has not been verified.';;
      failed_or_unconfirmed) printf '%s' 'Shutdown failed or its outcome is unconfirmed; backup data retained.';;
      not_requested) printf '%s' 'Shutdown was not requested.';;
      skipped) printf '%s' 'ISS kept online; shutdown was skipped.';;
      *) printf 'Shutdown outcome: %s; physical power state is unverified.' "$1";;
    esac
}
# END BACKUP NOTIFICATION PRESENTATION

notify_unraid() {
    BACKUP_NOTIFIED=true
    local importance="$1" description="$2" message="$3"
    local state_ready=false incident=false signature="" identity="${ISS_REQUEST_ID:-}" old="" now first=0 last=0 tmp reason=""
    now=$(date +%s)
    vault_notification_state_ready && state_ready=true
    case "$description" in 'ISS handoff unavailable'|'Backup failed') incident=true;; esac
    if [[ "$incident" == true ]]; then
        if [[ -z "$identity" && -f "$ISS_REQUEST_FILE" ]]; then identity=$(sha256sum -- "$ISS_REQUEST_FILE" | cut -d ' ' -f1);fi
        [[ -n "$identity" ]] || identity=no-request
        reason="${VAULT_NOTIFICATION_REASON:-$BACKUP_PHASE|$BACKUP_RESULT|$VERIFICATION_RESULT|$RETENTION_RESULT}"
        signature=$(printf '%s\0' "$identity" "$importance" "$description" "$reason" | sha256sum | cut -d ' ' -f1)
        if usr_ops_vault_delivery_seen "$signature" "$((now-VAULT_FAILURE_REMINDER_SECONDS))";then
            NOTIFICATION_RESULT=suppressed
            log INFO "ISS failure already accepted by notification retry; same request/reason remains under its reminder cooldown"
            return 0
        fi
        if [[ "$state_ready" == true && -f "$VAULT_NOTIFICATION_STATE" ]]; then
            IFS=$'\t' read -r old first last < <(jq -r '[.activeFailure.signature//"",.activeFailure.firstReportedAt//0,.activeFailure.lastSentAt//0]|@tsv' "$VAULT_NOTIFICATION_STATE")
            if [[ "$old" == "$signature" ]] && (( now>=last && now-last<VAULT_FAILURE_REMINDER_SECONDS )); then
                NOTIFICATION_RESULT=suppressed
                log INFO "Repeated ISS failure notification suppressed; same request/reason, reminder interval=${VAULT_FAILURE_REMINDER_SECONDS}s. $description: $reason"
                return 0
            fi
        fi
        [[ "$old" == "$signature" ]] || first="$now"
    elif [[ "$state_ready" == true && -f "$VAULT_NOTIFICATION_STATE" && "$description" == 'Backup completed'* ]]; then
        old=$(jq -r '.activeFailure.description // ""' "$VAULT_NOTIFICATION_STATE")
        [[ -z "$old" ]] || message+=$'\n'"Recovery: previously reported $old is cleared; this generation passed transfer and SHA-256 verification."
    fi
    [[ -x "$NOTIFY_BIN" ]] || { NOTIFICATION_RESULT=unavailable; return 0; }
    if USR_OPS_DELIVERY_CONTEXT="$signature" usr_ops_notify timeout --kill-after=5 30 "$NOTIFY_BIN" -i "$importance" -s "$NOTIFY_SUBJECT" -d "$description" -m "$message" >/dev/null 2>&1; then
        NOTIFICATION_RESULT=sent
        if [[ "$state_ready" == true && ( "$incident" == true || "$description" == 'Backup completed'* ) ]]; then
            tmp=$(mktemp "${VAULT_NOTIFICATION_STATE}.XXXXXX") || { NOTIFICATION_RESULT=failed;log WARN 'Notification accepted but receipt could not be saved; retry deduplication unavailable';return 0; }
            if jq -n --arg signature "$signature" --arg request "$identity" --arg description "$description" --arg reason "$reason" \
                --argjson incident "$incident" --argjson first "$first" --argjson now "$now" \
                '{schema:1,lastAcceptedAt:$now,activeFailure:(if $incident then
                  {signature:$signature,requestId:$request,description:$description,reason:$reason,firstReportedAt:$first,lastSentAt:$now}
                  else null end)}' >"$tmp" && sync -- "$tmp" && mv -f -- "$tmp" "$VAULT_NOTIFICATION_STATE"; then :
            else rm -f -- "$tmp";NOTIFICATION_RESULT=failed;log WARN 'Notification accepted but durable receipt failed; retry deduplication unavailable';fi
        fi
    else
        NOTIFICATION_RESULT=failed
        log WARN 'Notification delivery failed; cooldown was not advanced and the next retry can notify'
    fi
}

# Report verified copy and follow-up protection separately; no payload actions.
vault_completion_message() {
    local notification_message
    notification_message="Vault backup: VERIFIED"$'\n'"Generation: $GENERATION_NAME"$'\n'"Copied and SHA-256 verified: $FILES_VERIFIED file(s), $(human_bytes "$BYTES_TRANSFERRED")."$'\n'"Retention: $RETENTION_RESULT"$'\n'"Restore check: $RESTORE_DRILL_RESULT$(if [[ "$RESTORE_DRILL_RESULT" != OK && "$RESTORE_DRILL_RESULT" != PASSED ]];then printf ': %s' "$RESTORE_DRILL_SUMMARY";fi)"
    if [[ -n "$REMOTE_SHUTDOWN_SKIPPED_REASON" ]];then
        notification_message+=$'\n'"ISS shutdown: $SHUTDOWN_RESULT — $REMOTE_SHUTDOWN_SKIPPED_REASON; ISS remains available."
    elif (( REMOTE_SHUTDOWN_FAILED != 0 ));then notification_message+=$'\n'"ISS shutdown: FAILED; verified backup retained."
    else notification_message+=$'\n'"ISS shutdown: $(backup_shutdown_text "$SHUTDOWN_RESULT")";fi
    if [[ "$RESTORE_DRILL_RESULT" == FAILED || "$RESTORE_DRILL_RESULT" == WARNING || "$RECOVERY_CAPTURE_WARNING" == true || "$RETENTION_RESULT" == FAILED || "$REMOTE_SHUTDOWN_FAILED" != 0 || ( -n "$REMOTE_SHUTDOWN_SKIPPED_REASON" && "$SHUTDOWN_RESULT" != deferred ) ]];then
        notification_message="NEEDS ATTENTION: backup copy verified; follow-up protection or shutdown needs review."$'\n'"$notification_message"$'\n'"Recommended next step: review the failed check above; the verified generation is retained."
    fi
    if [[ "$RECOVERY_CAPTURE_WARNING" == true ]];then notification_message+=$'\n'"Recovery inventory: $RECOVERY_SUMMARY";fi
    printf '%s\n' "$notification_message"
}

human_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B KiB MiB GiB TiB", u, " ")
        i=1
        while (b >= 1024 && i < 5) { b/=1024; i++ }
        printf "%.2f %s", b, u[i]
    }'
}

shell_quote() {
    printf '%q' "$1"
}

ssh_exec() {
    backup_ssh "$1"
}

prune_local_logs() {
    [[ ! -f "$LOG_FILE" ]] || backup_bound_log "$LOG_FILE" "$MAX_MAIN_LOG_BYTES" || return 1
    usr_run_log_prune "$LOG_DIR/logs"
}

build_priority_prefix() {
    PRIORITY_PREFIX=()
    [[ "$USE_LOW_PRIORITY_IO" == true ]] || return 0
    command -v nice >/dev/null 2>&1 &&
        PRIORITY_PREFIX+=(nice -n "$NICE_LEVEL")
    command -v ionice >/dev/null 2>&1 &&
        PRIORITY_PREFIX+=(ionice -c "$IONICE_CLASS" -n "$IONICE_PRIORITY")
}

validate_configuration() {
    local job label source command boolean_name boolean_value
    local -A seen_labels=()
    [[ "$REMOTE_VERSION_ROOT" == /mnt/user/* &&
       "$REMOTE_VERSION_ROOT" != "/mnt/user/" &&
       "$REMOTE_VERSION_ROOT" != *$'\n'* ]] || {
        log ERROR "Unsafe REMOTE_VERSION_ROOT: $REMOTE_VERSION_ROOT"
        return 1
    }
    [[ "$VAULT_RESERVE_BYTES" =~ ^[0-9]+$ && "$PARTIAL_RETENTION_DAYS" =~ ^[0-9]+$ && "$VAULT_MAX_ATTEMPTS" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$REMOTE_KEEP" =~ ^[1-9][0-9]*$ ]] || {
        log ERROR "REMOTE_KEEP must be at least 1"
        return 1
    }
    [[ "$MAX_SSH_WAIT" =~ ^[1-9][0-9]*$ &&
       "$SSH_WAIT_INTERVAL" =~ ^[1-9][0-9]*$ &&
       "$ARRAY_READY_WAIT" =~ ^[1-9][0-9]*$ &&
       "$ARRAY_READY_INTERVAL" =~ ^[1-9][0-9]*$ ]] || {
        log ERROR "Remote readiness timeouts and intervals must be positive integers"
        return 1
    }
    (( SSH_WAIT_INTERVAL <= MAX_SSH_WAIT &&
       ARRAY_READY_INTERVAL <= ARRAY_READY_WAIT )) || {
        log ERROR "Remote readiness intervals must not exceed their timeouts"
        return 1
    }
    (( ${#BACKUP_JOBS[@]} > 0 )) || {
        log ERROR "No BACKUP_JOBS are configured"
        return 1
    }

    for boolean_name in \
        SHUTDOWN_REMOTE_ON_SUCCESS \
        DEFER_REMOTE_SHUTDOWN_WHILE_MOVER \
        DEFER_REMOTE_SHUTDOWN_DURING_PARITY_CHECK \
        DEFER_REMOTE_SHUTDOWN_DURING_CRITICAL_ARRAY_OPERATION
    do
        boolean_value="${!boolean_name}"
        case "$boolean_value" in
            true|false)
                ;;
            *)
                log ERROR "${boolean_name} must be true or false"
                return 1
                ;;
        esac
    done

    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        [[ "$label" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$label" != manifests && "$label" != completed.txt && -z "${seen_labels[$label]:-}" ]] || {
            log ERROR "Unsafe backup label: $label"
            return 1
        }
        seen_labels[$label]=1
        backup_source_ready "$source" || {
            log ERROR "Backup source is unavailable or unsafe: $source"
            return 1
        }
    done

    for command in ssh rsync sha256sum find sort xargs flock jq; do
        command -v "$command" >/dev/null 2>&1 || {
            log ERROR "Required command not found: $command"
            return 1
        }
    done
}

send_wol() {
    BACKUP_WAKE_STARTED_AT=$(date +%s)
    BACKUP_WAKE_STATE='Wake-on-LAN disabled; normal readiness checks used'
    [[ "$ENABLE_WOL" == true ]] || return 0
    if BACKUP_SSH_COMMAND_TIMEOUT=10 ssh_exec true >/dev/null 2>&1;then
        BACKUP_WAKE_STATE='ISS was already reachable; no wake packet needed';return 0
    fi
    BACKUP_WAKE_STATE='Wake packet not confirmed; readiness checks determine availability'
    if command -v etherwake >/dev/null 2>&1; then
        if etherwake "$REMOTE_MAC" >/dev/null 2>&1;then BACKUP_WAKE_STATE='Wake packet sent using etherwake';fi
    elif command -v wakeonlan >/dev/null 2>&1; then
        if wakeonlan "$REMOTE_MAC" >/dev/null 2>&1;then BACKUP_WAKE_STATE='Wake packet sent using wakeonlan';fi
    else
        log WARN "Wake-on-LAN tool not found; continuing with SSH readiness checks"
    fi
}

wait_for_remote() {
    local ssh_waited=0 array_waited=0 root_q wait_started error_output
    local ssh_ready=0 array_ready=0
    root_q="$(shell_quote "$REMOTE_VERSION_ROOT")"
    send_wol

    wait_started=$(date +%s)
    log INFO "Waiting up to ${MAX_SSH_WAIT}s for $DEST_NAS SSH"
    while (( ssh_waited <= MAX_SSH_WAIT )); do
        if error_output=$(BACKUP_SSH_COMMAND_TIMEOUT=20 ssh_exec "true" 2>&1); then
            ssh_ready=1
            break
        fi
        if grep -qiE 'permission denied|host key verification failed|identification has changed' <<<"$error_output"; then
            log ERROR 'Permanent SSH authentication/host-key failure; readiness retries stopped'
            return 1
        fi
        ssh_waited=$(( $(date +%s)-wait_started ))
        (( ssh_waited >= MAX_SSH_WAIT )) && break
        sleep "$SSH_WAIT_INTERVAL"
        ssh_waited=$(( $(date +%s)-wait_started ))
    done

    (( ssh_ready == 1 )) || {
        log ERROR "$DEST_NAS did not become reachable within ${MAX_SSH_WAIT}s"
        return 1
    }
    log INFO "$DEST_NAS SSH is reachable after ${ssh_waited}s"

    wait_started=$(date +%s)
    log INFO "Waiting up to ${ARRAY_READY_WAIT}s for $DEST_NAS /mnt/user mount"
    while (( array_waited <= ARRAY_READY_WAIT )); do
        if BACKUP_SSH_COMMAND_TIMEOUT=20 ssh_exec 'mountpoint -q /mnt/user 2>/dev/null || grep -qsE "[[:space:]]/mnt/user[[:space:]]" /proc/mounts' \
            >/dev/null 2>&1; then
            array_ready=1
            break
        fi
        (( array_waited >= ARRAY_READY_WAIT )) && break
        sleep "$ARRAY_READY_INTERVAL"
        array_waited=$(( $(date +%s)-wait_started ))
    done

    (( array_ready == 1 )) || {
        log ERROR "$DEST_NAS /mnt/user was not mounted within ${ARRAY_READY_WAIT}s"
        return 1
    }
    log INFO "$DEST_NAS /mnt/user is mounted after ${array_waited}s"

    if ! ssh_exec "test -d $root_q && test ! -L $root_q"; then
        log ERROR "Remote version root is missing, unavailable, or a symlink: $REMOTE_VERSION_ROOT"
        return 1
    fi
}


# Resumable staging is never restore-ready until promoted with completed.txt.
PARTIAL_RETENTION_DAYS=14
VAULT_RESERVE_BYTES=$((10 * 1024 * 1024 * 1024))
VAULT_MAX_ATTEMPTS=3
PRODUCER_LOCK_FDS=()
declare -A MANIFEST_FILES=() MANIFEST_BYTES=() SOURCE_FINGERPRINT=()
vault_producer_locks() {
    local file fd
    for file in /tmp/backup_cache_appdata.lock /tmp/backup_boot_disk.lock; do
        exec {fd}>"$file" || return 1
        flock -s -n "$fd" || { log ERROR "Backup producer is active: $file; retry this vault run later"; return 1; }
        PRODUCER_LOCK_FDS+=("$fd")
    done
}
vault_select_sources() {
    local job label source latest root
    local -a selected=()
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        backup_source_ready "$source" || { log ERROR "Source mount/identity failed: $source"; return 1; }
        if [[ "$label" == appdata ]]; then
            root="$source"
            latest=$(find "$source" -mindepth 1 -maxdepth 1 -type d -name 'backup_[0-9]*_[0-9]*' ! -name '*.partial' -printf '%f\n' | sort | tail -n 1)
            [[ -n "$latest" ]] || { log ERROR "No completed appdata generation exists in $source"; return 1; }
            [[ "$latest" =~ ^backup_[0-9]{8}_[0-9]{6}$ ]] || return 1
            source="$root/$latest"
            [[ -f "$source/backup_manifest.tsv" && -f "$source/backup_manifest.tsv.sha256" ]] &&
                (cd "$source" && sha256sum -c -- backup_manifest.tsv.sha256 >/dev/null) || { log ERROR "Appdata generation manifest is missing or invalid"; return 1; }
            log INFO "Selected completed appdata generation: $source"
        fi
        selected+=("$label|$source")
    done
    BACKUP_JOBS=("${selected[@]}")
}
# Return 10 for a harmless no-op. Malformed/stale requests fail visibly.
vault_pending_request() {
    local digest completed now delivered="" root="" job label source
    VAULT_NOTIFICATION_REASON="request-schema"
    if [[ ! -e "$ISS_REQUEST_FILE" ]];then VAULT_NOTIFICATION_REASON=no-request;return 10;fi
    [[ -f "$ISS_REQUEST_FILE" && ! -L "$ISS_REQUEST_FILE" ]] || return 1
    jq -e '.schema==1 and (.generation|type=="string") and
      (.manifestSha256|test("^[a-f0-9]{64}$")) and
      (.completedAt|type=="number" and .==floor and .>0)' "$ISS_REQUEST_FILE" >/dev/null || return 1
    ISS_REQUEST_GENERATION=$(jq -r .generation "$ISS_REQUEST_FILE") || return 1
    digest=$(jq -r .manifestSha256 "$ISS_REQUEST_FILE") || return 1
    completed=$(jq -r .completedAt "$ISS_REQUEST_FILE") || return 1
    now=$(date +%s)
    VAULT_NOTIFICATION_REASON="generation-path-invalid"
    [[ "$ISS_REQUEST_GENERATION" == /* && "${ISS_REQUEST_GENERATION##*/}" =~ ^backup_[0-9]{8}_[0-9]{6}$ ]] || return 1
    ISS_REQUEST_ID="${ISS_REQUEST_GENERATION##*/}:$digest"
    VAULT_NOTIFICATION_REASON="delivery-receipt-invalid"
    if [[ -e "$ISS_DELIVERED_FILE" ]];then
        [[ -f "$ISS_DELIVERED_FILE" && ! -L "$ISS_DELIVERED_FILE" ]] || return 1
        delivered=$(jq -er --arg source "$ISS_REQUEST_GENERATION" --argjson completed "$completed" --argjson now "$now" '
          select(.schema==1 and .verification=="sha256" and (.requestId|type)=="string" and
            (.source|type)=="string" and (.verifiedAt|type)=="number" and (.remote|type)=="string") |
          if .source==$source and .verifiedAt>=$completed and .verifiedAt<=$now+300 then .requestId else "" end' "$ISS_DELIVERED_FILE") || return 1
    fi
    # Delivery identity precedes source discovery/age checks. Retaining an old
    # acknowledged request must not wake ISS or require deleted local payloads.
    if [[ "$ISS_REQUEST_ID" == "$delivered" && "${1:-}" != --force ]];then
        VAULT_NOTIFICATION_REASON=already-delivered
        return 10
    fi
    VAULT_NOTIFICATION_REASON="producer-paths-unverified"
    vault_discover_backup_jobs || return 1
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        [[ "$label" != appdata ]] || root="$source"
    done
    VAULT_NOTIFICATION_REASON="generation-path-unavailable"
    [[ -n "$root" && "$ISS_REQUEST_GENERATION" == "$root"/backup_* &&
       -d "$ISS_REQUEST_GENERATION" && ! -L "$ISS_REQUEST_GENERATION" &&
       $(realpath -e -- "$ISS_REQUEST_GENERATION") == "$ISS_REQUEST_GENERATION" ]] || return 1
    VAULT_NOTIFICATION_REASON="request-stale-or-future-dated"
    (( completed <= now && now-completed <= MAX_PRODUCER_AGE_SECONDS )) || {
        printf 'Pending ISS request is stale/future-dated; source backup must succeed again\n' >&2; return 1;
    }
    VAULT_NOTIFICATION_REASON="producer-manifest-changed"
    [[ $(sha256sum "$ISS_REQUEST_GENERATION/backup_manifest.tsv" | awk '{print $1}') == "$digest" ]] || return 1
    VAULT_NOTIFICATION_REASON=""
}
vault_record_check() {
    local status="$1" reason="$2" summary="$3" file="$STATUS_DIR/backup_vault_remote.last-check.json" tmp
    [[ -d "$STATUS_DIR" && ! -L "$file" ]] || return 1
    tmp=$(mktemp "$STATUS_DIR/.vault-check.XXXXXX") || return 1
    jq -n --arg status "$status" --arg reason "$reason" --arg summary "$summary" --arg version "$SCRIPT_VERSION" --arg request "${ISS_REQUEST_ID:-}" --argjson epoch "$(date +%s)" \
      '{schema:1,epoch:$epoch,status:$status,reason:$reason,summary:$summary,scriptVersion:$version,requestId:$request,scope:"local completion-request check; transfer freshness unchanged"}' >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$file" || { rm -f "$tmp";return 1; }
}
vault_check_failure_summary() {
    case "$VAULT_NOTIFICATION_REASON" in
      producer-paths-unverified) printf 'Pending request could not be checked because a configured backup producer path or manifest is unavailable. Repair producer discovery evidence; a new backup is required only if the current completed generation cannot be verified.';;
      delivery-receipt-invalid) printf 'Saved ISS delivery acknowledgement is invalid. Existing backup evidence was preserved; inspect the acknowledgement before retrying a transfer.';;
      request-stale-or-future-dated) printf 'Pending generation exceeds the permitted age or has a future completion time. A fresh successful local backup is required.';;
      *) printf 'Pending request failed validation (%s). Existing backups were retained; verify the exact request, source generation and manifest before retrying.' "$VAULT_NOTIFICATION_REASON";;
    esac
}
vault_acknowledge_request() {
    [[ -n "$ISS_REQUEST_ID" ]] || return 0
    local tmp
    mkdir -p -- "${ISS_DELIVERED_FILE%/*}" || return 1
    tmp=$(mktemp "${ISS_DELIVERED_FILE}.XXXXXX") || return 1
    if jq -n --arg requestId "$ISS_REQUEST_ID" --arg source "$ISS_REQUEST_GENERATION" \
      --arg remote "$REMOTE_FINAL" --argjson verifiedAt "$(date +%s)" \
      '{schema:1,requestId:$requestId,source:$source,remote:$remote,verifiedAt:$verifiedAt,verification:"sha256"}' >"$tmp" &&
      mv -f -- "$tmp" "$ISS_DELIVERED_FILE"; then return 0; fi
    rm -f -- "$tmp"; return 1
}
# Reuse the producer's expected archive digests in the transfer manifest. The
# existing remote SHA pass then proves the original backup, with no second full
# read of every local archive or repeated remote payload checksum pass.
vault_appdata_manifest() {
    local source="$1" manifest="$2" raw bytes hash name path rows=0 expected
    local -A hashes=()
    expected=$(sed -n 's/^# archive_count=//p' "$source/backup_manifest.tsv")
    [[ "$expected" =~ ^[1-9][0-9]*$ ]] || return 1
    while IFS=$'\t' read -r raw bytes hash name; do
        [[ "$raw" == \#* ]] && continue
        [[ "$raw" =~ ^[0-9]+$ && "$bytes" =~ ^[0-9]+$ && "$hash" =~ ^[a-f0-9]{64}$ &&
           "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && -z "${hashes[$name]+present}" ]] || return 1
        hashes[$name]="$hash"; rows=$((rows+1))
        [[ -f "$source/$name.tar.gz" && ! -L "$source/$name.tar.gz" &&
           $(stat -c %s "$source/$name.tar.gz") == "$bytes" ]] || return 1
    done <"$source/backup_manifest.tsv"
    (( rows == expected )) || return 1
    : >"$manifest"
    while IFS= read -r -d '' path; do
        if [[ "$path" == ./*.tar.gz && "${path#./}" != */* ]]; then
            name="${path#./}"; name="${name%.tar.gz}"
            [[ -n "${hashes[$name]:-}" ]] || return 1
            printf '%s  %s\n' "${hashes[$name]}" "$path" >>"$manifest"
        else
            (cd "$source" && sha256sum -- "$path") >>"$manifest" || return 1
        fi
    done <"$manifest.files"
}

# Default weekly drills use Singapore calendar weeks, preventing small backup
# duration changes from skipping the same weekday's next opportunity on ISS.
# Non-weekly custom intervals retain elapsed-time semantics. No wake is added.
vault_restore_drill_due() {
    local last="$1" now="$2" interval="$3" previous_week current_week
    [[ "$last" =~ ^[0-9]+$ && "$now" =~ ^[0-9]+$ && "$interval" =~ ^[1-9][0-9]*$ ]] || return 2
    ((last<=now)) || return 2
    ((last>0)) || return 0
    if ((interval==604800));then
        previous_week=$(TZ=Asia/Singapore date -d "@$last" +%G-%V) || return 2
        current_week=$(TZ=Asia/Singapore date -d "@$now" +%G-%V) || return 2
        [[ "$previous_week" != "$current_week" ]]
    else ((now-last>=interval));fi
}

# Private disposable native Plex verifier; never reads production database files.
plex_sqlite_bundle_valid() {
    local root="$1" file count
    [[ -d "$root" && ! -L "$root" && -f "$root/SHA256SUMS" && ! -L "$root/SHA256SUMS" ]] || return 1
    for file in 'Plex SQLite' 'Plex Media Server' lib/ld-musl-x86_64.so.1 lib/libc.so lib/libsqlite3.so;do
        [[ -f "$root/$file" && ! -L "$root/$file" ]] || return 1
    done
    count=$(wc -l <"$root/SHA256SUMS");((count>=5 && count<=256)) || return 1
    [[ -z $(find "$root" -type l -print -quit) ]] || return 1
    (cd "$root" && sha256sum -c --status SHA256SUMS) || return 1
    timeout 8 env LD_LIBRARY_PATH="$root/lib" LD_LOADER_PATH="$root/lib/ld-musl-x86_64.so.1" "$root/Plex SQLite" :memory: 'select sqlite_version();' >/dev/null 2>&1
}

plex_sqlite_prepare_bundle() {
    local root="$1" container base=/usr/lib/plexmediaserver file
    command -v docker >/dev/null || return 1
    mkdir -p "$root/lib" && chmod 700 "$root" "$root/lib" || return 1
    while IFS= read -r container;do
        [[ -n "$container" ]] || continue
        timeout 5 docker exec "$container" test -x "$base/Plex SQLite" >/dev/null 2>&1 || continue
        for file in 'Plex SQLite' 'Plex Media Server' lib;do
            timeout 45 docker cp -L "$container:$base/$file" "$root/" >/dev/null 2>&1 || return 1
        done
        [[ -z $(find "$root" -type l -print -quit) ]] || return 1
        find "$root" -type d -exec chmod 700 {} + || return 1
        find "$root" -type f -exec chmod 700 {} + || return 1
        (cd "$root" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum >SHA256SUMS) || return 1
        plex_sqlite_bundle_valid "$root" && return 0
    done < <(timeout 8 docker ps -q --filter name=plex)
    return 1
}

vault_pending_media_drill() {
    local script="${MEDIA_BACKUP_SCRIPT:-/boot/config/plugins/user.scripts/scripts/backup_media_remote/script}" rc=0 output
    [[ -f "$script" && ! -L "$script" ]] || return 0
    backup_lease_alive || return 1
    output="$TMP_DIR/media-drill-followup.json"
    ISS_PARENT_LEASE_TOKEN="$LEASE_TOKEN" ISS_PARENT_REMOTE="$REMOTE" timeout --signal=TERM --kill-after=5 210 /bin/bash "$script" --retry-media-drill >"$output" 2>"$TMP_DIR/media-drill-followup.err" || rc=$?
    if ((rc==75));then log INFO 'Pending media sample not admitted; no wake/copy/restart; owning mirror rechecks on schedule';return 0;fi
    if jq -e '.attempted==true' "$output" >/dev/null 2>&1;then
        VAULT_MEDIA_DRILL_SUMMARY="Media restore retry: $(jq -r .status "$output"); sample only, no transfer replay."
        log INFO "Opportunistic media restore: $(jq -r '.status+"; "+.summary' "$output")"
    else log WARN 'Opportunistic media sample could not publish fresh completion; previous copy evidence unchanged';fi
    backup_lease_alive || return 1
    return 0
}

vault_remote_restore_drill() {
    [[ "$RUN_REMOTE_RESTORE_DRILL" == true ]] || { RESTORE_DRILL_RESULT=disabled; return 0; }
    local root="$REMOTE_VERSION_ROOT/restore_drill" last digest remote_script output rc=0 receipt invocation
    [[ -f "$RESTORE_DRILL_SCRIPT" && ! -L "$RESTORE_DRILL_SCRIPT" ]] || {
        RESTORE_DRILL_SUMMARY="Restore drill script is missing on Hubble; no drill performed"; return 1;
    }
    # A completed weekly attempt with an unavailable application extension stays
    # WARNING/unverified, but rereading a huge archive daily cannot fix that engine.
    # Transient execution/time-budget failures remain eligible for the next backup.
    local cadence_filter='
      def known_extension_limit:
        .cadenceSatisfied==null and (.databases.failed // 0)==0 and (.databases.unverified // 0)>0 and
        ([.databases.checks[]? | select(.status=="UNVERIFIED")]|length)==.databases.unverified and
        all(.databases.checks[]? | select(.status=="UNVERIFIED");
          (.evidence // "" | test("unknown tokenizer|no such collation|no such function")));
      if (.databases.nativePlexVerifierUsed // false)==false and
         any(.databases.checks[]?; .status=="UNVERIFIED" and (.evidence // ""|test("unknown tokenizer|no such collation"))) then 0
      elif (.status=="OK" or .status=="WARNING") and
         (.cadenceSatisfied==true or .verificationComplete==true or known_extension_limit)
      then .epoch else 0 end'
    last=$(ssh_exec "if test -f $(shell_quote "$root/status/backup_restore_drill.json"); then jq -r $(shell_quote "$cadence_filter") $(shell_quote "$root/status/backup_restore_drill.json"); else printf 0; fi") || return 1
    [[ "$last" =~ ^[0-9]+$ ]] || return 1
    RESTORE_DRILL_EPOCH=$last
    local due_rc=0
    vault_restore_drill_due "$last" "$(date +%s)" "$RESTORE_DRILL_INTERVAL_SECONDS" || due_rc=$?
    if ((due_rc==1));then RESTORE_DRILL_SUMMARY="ISS restore drill already completed in the current Singapore week/interval; last completed epoch=$last";return 0
    elif ((due_rc!=0));then RESTORE_DRILL_SUMMARY='ISS restore-drill timestamp/cadence invalid; existing backup retained';return 1;fi
    backup_phase restore-drill
    remote_script="$REMOTE_VERSION_ROOT/.hubble-restore-drill.sh"
    digest=$(sha256sum "$RESTORE_DRILL_SCRIPT" | awk '{print $1}') || return 1
    rsync -a --protect-args "$RESTORE_DRILL_SCRIPT" "$REMOTE:$remote_script" || return 1
    local plex_bundle="$TMP_DIR/plex-sqlite-runtime" plex_remote='' bundle_hash
    if plex_sqlite_prepare_bundle "$plex_bundle";then
      bundle_hash=$(sha256sum "$plex_bundle/SHA256SUMS" | cut -d ' ' -f1)
      plex_remote="$root/runtime/$bundle_hash"
      ssh_exec "mkdir -p $(shell_quote "$plex_remote/lib") && chmod 700 $(shell_quote "$root/runtime") $(shell_quote "$plex_remote") $(shell_quote "$plex_remote/lib")" || return 1
      rsync -a --protect-args --chmod=D700,F700 "$plex_bundle/" "$REMOTE:$plex_remote/" || return 1
      # Retain only this verified runtime and the newest prior managed runtime.
      backup_ssh bash -s -- "$root/runtime" "$bundle_hash" <<'PLEX_RUNTIME_RETENTION'
set -euo pipefail
root=$1 current=$2 keep=0
while IFS=' ' read -r stamp name;do
  [[ "$name" =~ ^[a-f0-9]{64}$ && "$name" != "$current" ]] || continue
  dir="$root/$name"
  [[ ! -L "$dir" && -f "$dir/SHA256SUMS" && ! -L "$dir/SHA256SUMS" ]] || continue
  [[ $(sha256sum "$dir/SHA256SUMS"|cut -d ' ' -f1) == "$name" ]] || continue
  keep=$((keep+1));((keep<=1)) || rm -rf -- "$dir"
done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n'|sort -rn)
PLEX_RUNTIME_RETENTION

    else log WARN 'Native Plex verifier bundle unavailable; remote Plex checks remain explicitly unverified';fi
    output="$TMP_DIR/remote-drill.log"
    receipt="$TMP_DIR/remote-drill.json"
    invocation="${RUN_STAMP}-$$-$RANDOM"
    # No second email from ISS: its detailed receipt joins the vault notification.
    # A timeout is a drill failure, not permission to invalidate/delete a backup.
    BACKUP_SSH_COMMAND_TIMEOUT=7230 ssh_exec "test \"\$(sha256sum $(shell_quote "$remote_script") | awk '{print \$1}')\" = '$digest' && PLEX_SQLITE_BUNDLE=$(shell_quote "$plex_remote") DRILL_INVOCATION_ID=$(shell_quote "$invocation") VAULT_MOUNT=/mnt/user DRILL_ROOT=$(shell_quote "$root") LOG_DIR=$(shell_quote "$root") STATUS_DIR=$(shell_quote "$root/status") NOTIFY_BIN=/nonexistent timeout --signal=TERM --kill-after=15 7200 bash $(shell_quote "$remote_script") --generation-root $(shell_quote "$REMOTE_FINAL")" >"$output" 2>&1 || rc=$?
    tail -n 20 "$output" >>"$LOG_FILE"
    # Fetch even on nonzero exit: remote diagnostics must survive payload cleanup.
    # Match this invocation and generation so an old successful receipt cannot pass.
    if ! BACKUP_SSH_COMMAND_TIMEOUT=30 ssh_exec "cat $(shell_quote "$root/status/backup_restore_drill.json")" >"$receipt" ||
       ! jq -e --arg invocation "$invocation" --arg generation "$REMOTE_FINAL" \
         '.invocationId==$invocation and .sourceGeneration==$generation and (.epoch|type=="number") and (.summary|type=="string")' "$receipt" >/dev/null;then
        RESTORE_DRILL_RESULT=FAILED
        RESTORE_DRILL_SUMMARY="ISS drill receipt missing/stale (exit=$rc); verified backup retained. Evidence: $root/logs"
        return 1
    fi
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    mkdir -p -- "$LOG_DIR" || return 1
    [[ ! -f "$LOG_DIR/receipts/restore-drill-latest.json" ]] || cp -p -- "$LOG_DIR/receipts/restore-drill-latest.json" "$LOG_DIR/receipts/restore-drill-previous.json" || return 1
    cp -- "$receipt" "$LOG_DIR/.restore-drill-next.json" && mv -f -- "$LOG_DIR/.restore-drill-next.json" "$LOG_DIR/receipts/restore-drill-latest.json" || return 1
    RESTORE_DRILL_EPOCH=$(jq -r '.epoch' "$receipt")
    RESTORE_DRILL_SUMMARY=$(jq -r '.summary' "$receipt")
    RESTORE_DRILL_RESULT=$(jq -r '.status' "$receipt")
    if ((rc!=0));then RESTORE_DRILL_RESULT=FAILED;return 1;fi
    if ! jq -e '.verificationComplete==true' "$receipt" >/dev/null;then
        RESTORE_DRILL_RESULT=WARNING
        RESTORE_DRILL_SUMMARY="Verification incomplete; verified backup retained. $RESTORE_DRILL_SUMMARY"
    fi
    [[ "$RESTORE_DRILL_RESULT" == OK || "$RESTORE_DRILL_RESULT" == WARNING ]]
}

# Read-only control-plane capture. Private Docker inspect output can contain
# credentials; never print it or publish it to GitHub. No container is changed.
RECOVERY_SUMMARY="not captured"
RECOVERY_CAPTURE_WARNING=false
RECOVERY_BOOT_ROOT="${RECOVERY_BOOT_ROOT:-/boot}"
recovery_docker() { timeout 30 docker "$@"; }
vault_capture_recovery() {
    local root="$1" boot="$RECOVERY_BOOT_ROOT" file rel before after size total=0
    local status=complete spec label source container_count=0 uncovered=0
    mkdir -m 700 "$root" "$root/boot-config" || return 1
    printf '[]\n' >"$root/files.json"
    # Explicit control files only: omit plugin binaries, logs and backup ZIPs.
    if [[ -d "$boot/config" && ! -L "$boot/config" ]]; then
        while IFS= read -r -d '' file; do
            rel=${file#"$boot/"}
            case "$rel" in
                config/docker.cfg|config/network.cfg|config/network-rules.cfg|config/ident.cfg|config/shares/*.cfg|config/plugins/dockerMan/templates-user/*.xml|config/plugins/user.scripts/schedule.json|config/plugins/user.scripts/customSchedule.cron|config/plugins/user.scripts/scripts/*/script|config/plugins/user.scripts/scripts/*/name|config/plugins/user.scripts/scripts/*/description) ;;
                *) continue;;
            esac
            [[ "$rel" != *$'\n'* && "$rel" != *$'\r'* && $(realpath -e "$file") == "$file" ]] || return 1
            size=$(stat -c %s "$file") || return 1
            total=$((total+size)); ((total <= OPERATIONS_STATE_MAX_BYTES)) || return 1
            before=$(sha256sum "$file" | awk '{print $1}') || return 1
            mkdir -p -- "$root/boot-config/${rel%/*}" || return 1
            cp -p -- "$file" "$root/boot-config/$rel" || return 1
            after=$(sha256sum "$file" | awk '{print $1}') || return 1
            [[ "$before" == "$after" && "$before" == "$(sha256sum "$root/boot-config/$rel" | awk '{print $1}')" ]] || return 1
            jq --arg path "$rel" --arg hash "$before" --argjson bytes "$size" \
                --arg owner "$(stat -c '%u:%g:%a' "$file")" \
                '. + [{path:$path,sha256:$hash,bytes:$bytes,originalOwnerGroupMode:$owner}]' \
                "$root/files.json" >"$root/files.next" && mv "$root/files.next" "$root/files.json" || return 1
        done < <(find "$boot/config" -type f -print0)
    else
        status=partial
    fi
    # Snapshot-local catalogue documents exactly which scripts/schedules were
    # captured. It never removes a missing payload or rewrites archived settings.
    if ! usr_scripts_catalog "$root/boot-config/config/plugins/user.scripts/schedule.json" "$root/boot-config/config/plugins/user.scripts/scripts" snapshot >"$root/user-scripts-catalog.json";then
      status=partial
    elif jq -e 'any(.jobs[];.enabled and (.present|not))' "$root/user-scripts-catalog.json" >/dev/null;then status=partial;fi
    for file in containers images networks volumes; do printf '[]\n' >"$root/$file.json"; done
    # Lists are stored in files, not expanded into one enormous argv.
    if recovery_docker ps -aq --no-trunc >"$root/container-ids.txt" 2>/dev/null; then
        while IFS= read -r file; do
            [[ "$file" =~ ^[a-f0-9]{12,64}$ ]] || { status=partial; continue; }
            if recovery_docker inspect "$file" >"$root/inspect.tmp" 2>/dev/null && jq -e 'type=="array" and length==1' "$root/inspect.tmp" >/dev/null; then
                jq -s '.[0]+.[1]' "$root/containers.json" "$root/inspect.tmp" >"$root/merge.tmp" && mv "$root/merge.tmp" "$root/containers.json" || return 1
            else status=partial; fi
        done <"$root/container-ids.txt"
        if recovery_docker ps -aq --no-trunc >"$root/container-ids-after.txt" 2>/dev/null; then
            sort "$root/container-ids.txt" >"$root/ids-before.tmp"
            sort "$root/container-ids-after.txt" >"$root/ids-after.tmp"
            cmp -s "$root/ids-before.tmp" "$root/ids-after.tmp" || status=partial
        else status=partial; fi
        jq -r '.[].Image' "$root/containers.json" | sort -u >"$root/image-ids.txt"
        for spec in images networks volumes; do
            case "$spec" in
                images) source="$root/image-ids.txt";;
                networks) source="$root/network-ids.txt"; recovery_docker network ls -q >"$source" 2>/dev/null || status=partial;;
                volumes) source="$root/volume-names.txt"; recovery_docker volume ls -q >"$source" 2>/dev/null || status=partial;;
            esac
            while IFS= read -r file; do
                [[ -n "$file" && "$file" != -* ]] || continue
                case "$spec" in images) label=image;; networks) label=network;; volumes) label=volume;; esac
                if recovery_docker "$label" inspect "$file" >"$root/inspect.tmp" 2>/dev/null && jq -e 'type=="array" and length==1' "$root/inspect.tmp" >/dev/null; then
                    jq -s '.[0]+.[1]' "$root/$spec.json" "$root/inspect.tmp" >"$root/merge.tmp" && mv "$root/merge.tmp" "$root/$spec.json" || return 1
                else status=partial; fi
            done <"$source"
        done
    else status=unavailable; fi
    # Policies are evidence, not a claim of payload verification. Never source
    # another script or infer /mnt/user aliases or named-volume data coverage.
    printf '[]\n' >"$root/policies.json"
    for spec in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$spec"
        jq --arg label "$label" --arg source "$source" '.+[{label:$label,source:$source,evidence:"configured ISS source; transfer verification occurs later"}]' \
            "$root/policies.json" >"$root/merge.tmp" && mv "$root/merge.tmp" "$root/policies.json" || return 1
    done
    if [[ -f "${ISS_REQUEST_GENERATION:-}/backup_manifest.tsv" ]]; then
        cp -- "$ISS_REQUEST_GENERATION/backup_manifest.tsv" "$root/appdata-producer-manifest.tsv" || return 1
    fi
    jq --slurpfile policies "$root/policies.json" '
        [.[] | .Name as $name | .Mounts[]? | . as $m |
        {container:$name,type:.Type,source:.Source,destination:.Destination,readWrite:.RW,
         matchingConfiguredSources:[$policies[0][] | select(.source as $s | $m.Source==$s or ($m.Source|startswith($s+"/"))) | .label],
         payloadStatus:(if .Type=="volume" then "named-volume contents require explicit backup"
           elif (.Source|test("^/(dev|proc|sys|run|tmp)(/|$)")) then "system or transient mount; review dependency"
           else "unverified: check appdata manifest, exclusions and media mirror separately" end)}]' \
        "$root/containers.json" >"$root/coverage.json" || return 1
    if [[ -f "$root/appdata-producer-manifest.tsv" ]]; then
        source=$(sed -n 's/^# source=//p' "$root/appdata-producer-manifest.tsv")
        jq -n --arg source "$source" --rawfile manifest "$root/appdata-producer-manifest.tsv" \
            '{source:$source,archivedNames:[$manifest|split("\n")[]|select(length>0 and (startswith("#")|not))|split("\t")|.[3]],scope:"producer archive names only; per-path exclusions still apply"}' \
            >"$root/appdata-coverage.json" || return 1
    fi
    container_count=$(jq length "$root/containers.json")
    uncovered=$(jq '[.[]|select(.payloadStatus|startswith("named-volume"))]|length' "$root/coverage.json")
    jq -n --arg status "$status" --arg host "$(hostname)" --arg kernel "$(uname -r)" \
        --arg generation "${ISS_REQUEST_GENERATION:-}" --argjson epoch "$(date +%s)" \
        --argjson containers "$container_count" --argjson namedVolumes "$uncovered" \
        '{schema:1,capturedAt:$epoch,host:$host,kernel:$kernel,producerGeneration:$generation,
          runtimeStatus:$status,containerCount:$containers,namedVolumeMounts:$namedVolumes,
          scope:"read-only configuration capture; not an application startup test or proof of mount payload coverage"}' >"$root/inventory.json" || return 1
    cat >"$root/RESTORE.md" <<'RUNBOOK'
# Hubble recovery runbook

This private bundle contains credentials in Docker environment/template settings.
Keep it off public repositories. Inventory commands never modify Docker.

1. Keep the original failed disks and backups intact. Install a compatible Unraid
   release on replacement flash; restore flash configuration deliberately. Confirm
   disk serials and assignments before starting the array; never blindly apply
   super.dat to different disks. Restore network access and licensing as required.
2. Disable Docker autostart, User Scripts schedules and automatic download/import,
   metadata and cleanup jobs until paths and restored data have been checked.
3. Choose a completed SHA-verified backup generation. Restore appdata, flash
   control files, User Scripts, GitHub, photos and operational state from compatible
   times. The media/secure mirror is separate from vault generations. Check its
   exclusions and latest transfer result; deleted mirrored data is not versioned.
4. Review files.json for original owner/group/mode. boot-config contains a compact
   control-plane copy, not a complete flash backup. Docker templates and schedules
   supplement the full flash ZIP. Restore only the selected settings you need.
5. Review containers.json, images.json, networks.json and volumes.json. Recreate
   required network drivers/IPAM and mount paths first. Inspect recorded image IDs,
   RepoDigests and architecture; tags can change and digests may become unavailable.
   This bundle contains no image layers and no named-volume contents. Do not
   automatically execute captured environment values or blindly replay inspect.
6. Check coverage.json, policies.json and the producer manifest. Configured paths
   do not prove payload coverage. Appdata exclusions, external mounts, named
   volumes and the separate remote media mirror need individual review. Do not
   assume /mnt/user and pool paths are aliases without checking the restored layout.
7. Restore databases and configuration before starting one service at a time.
   Validate application access and actual media paths; the bounded restore drill
   does not start containers or certify a complete working system.
8. Restore script state with its matching application state. Let mutation journals
   reconcile exact API/file IDs; do not blindly replay actions or restore /run
   locks, PIDs, heartbeats or maintenance leases. Verify a new backup and monitor
   baseline, then deliberately re-enable schedules, imports and cleanup policies.
RUNBOOK
    rm -f -- "$root/"*.tmp "$root/container-ids-after.txt"
    # Secure copied files beneath a private parent. Original modes are recorded.
    find "$root" -type d -exec chmod 700 {} + || return 1
    find "$root" -type f -exec chmod 600 {} + || return 1
    (cd "$root" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum >SHA256SUMS) || return 1
    chmod 600 "$root/SHA256SUMS"
    [[ "$status" == complete && "$uncovered" == 0 ]] || RECOVERY_CAPTURE_WARNING=true
    RECOVERY_SUMMARY="runtime=$status; containers=$container_count; named-volume mounts needing payload review=$uncovered; mount coverage requires policy review"
    log INFO "Recovery inventory: $RECOVERY_SUMMARY"
}

vault_export_operations_state() {
    local fd spec name source file base relative destination size total=0 temp previous current_hash copied_hash optional_media_bytes=0
    local scripts="$OPERATIONS_SCRIPT_ROOT"
    local -a sources=(
        "execution|$STATUS_DIR/execution"
        "deployment|$STATUS_DIR"
        "notification-outbox|$STATUS_DIR/notification-outbox"
        "backup_boot_disk|$scripts/backup_boot_disk"
        "backup_cache_appdata|$scripts/backup_cache_appdata"
        "backup_health_audit|$scripts/backup_health_audit"
        "backup_media_remote|$scripts/backup_media_remote"
        "backup_restore_drill|$scripts/backup_restore_drill"
        "backup_vault_remote|$scripts/backup_vault_remote"
        "dns_redundancy_watchdog|$scripts/dns_redundancy_watchdog"
        "docker_service_watchdog|$scripts/docker_service_watchdog"
        "host_health_monitor|$scripts/host_health_monitor"
        "host_health_watchdog|$scripts/host_health_watchdog"
        "host_startup_audit|$scripts/host_startup_audit"
        "media_cleanup|$scripts/media_cleanup"
        "media_health_monitor|$scripts/media_health_monitor"
        "media_integrity_audit|$scripts/media_integrity_audit"
        "media_plex_dbrepair|$scripts/media_plex_dbrepair"
        "media_stack_report|$scripts/media_stack_report"
        "media_torrent_management|$scripts/media_torrent_management"
        "system_update_coordinator|$scripts/system_update_coordinator"
    )
    [[ "$OPERATIONS_STATE_ROOT" == "$OPERATIONS_STATE_MOUNT_ROOT"/backup/* && ! -L "$OPERATIONS_STATE_ROOT" &&
       $(realpath -m "$OPERATIONS_STATE_ROOT") == "$OPERATIONS_STATE_ROOT" ]] || return 1
    if [[ -e "$OPERATIONS_STATE_ROOT" ]]; then
        [[ -d "$OPERATIONS_STATE_ROOT" && -f "$OPERATIONS_STATE_ROOT/.owner" && $(cat "$OPERATIONS_STATE_ROOT/.owner") == vault_operations_state ]] || {
            log ERROR 'Existing operational-state directory is unowned; preserved without changes'; return 1;
        }
    fi
    exec {fd}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
    if ! flock -x -w 600 "$fd"; then exec {fd}>&-; log ERROR 'Operational-state writers did not quiesce; no ISS wake performed'; return 1; fi
    temp=$(mktemp -d "${OPERATIONS_STATE_ROOT%/*}/.operations-state.XXXXXX.partial") || { exec {fd}>&-; return 1; }
    OPERATIONS_EXPORT_TEMP="$temp"
    chmod 700 "$temp"
    printf 'vault_operations_state\n' >"$temp/.owner" || { exec {fd}>&-; return 1; }
    for spec in "${sources[@]}"; do
        IFS='|' read -r name source <<<"$spec"
        [[ -d "$source" && ! -L "$source" ]] || continue
        mkdir -p "$temp/$name" || { exec {fd}>&-; return 1; }
        while IFS= read -r -d '' file; do
            base="${file##*/}";relative="${file#"$source"/}";destination="$temp/$name/$relative"
            case "$relative" in archive/*|cache/*|logs/*|reports/*|state/backups/*) continue;;esac
            # Explicit current files, never dated backup snapshots or generic logs.
            if [[ "$name" == execution || "$name" == notification-outbox ]];then
                [[ "$base" == *.json ]] || continue
            else
            if [[ "$name" == host_health_monitor && "$relative" == state/* ]];then
                : # Native daily device/configuration state; no application database.
            else
            case "$base" in
                active-operation.json) [[ "$name" == media_plex_dbrepair ]] || continue;;
                restore-coverage.json) [[ "$name" == backup_restore_drill ]] || continue;;
                recovery.json|recovery.previous.json)
                    [[ "$name" == media_integrity_audit ]] || continue
                    # Recovery intents/holds are required control-plane material,
                    # unlike the optional bulk read-only verification queue.
                    jq -e '.schema==1 and (.actions|type)=="object"' "$file" >/dev/null || { log ERROR 'Media recovery journal invalid; control-plane export stopped';exec {fd}>&-;return 1; };;
                state.json.gz|notified.json|pending-notification.json)
                    [[ "$name" == media_integrity_audit ]] || continue
                    # Read-only audit progress is optional recovery material.
                    # A damaged queue must not block the actual data backup.
                    if [[ "$base" == *.gz ]]; then
                        if ! gzip -t "$file" 2>/dev/null; then log WARNING 'Optional media integrity queue invalid; excluded from state export';continue;fi
                    elif ! jq -e . "$file" >/dev/null 2>&1; then log WARNING 'Optional media integrity delivery state invalid; excluded from export';continue;fi;;
                *.jsonl|*.tsv)
                    [[ "$name/$relative" == media_cleanup/receipts/*/purge-receipts/* || "$base" == action-receipts.jsonl || "$base" == pending-notifications.jsonl || "$base" == operation-recovery.jsonl || "$base" == quarantine-index.tsv || "$base" == transfer-manifest.tsv ]] || continue;;
                notification-outbox.json|latest-run.json)
                    [[ "$name" == media_cleanup ]] || continue;;
                deployments.json|.deployment-enrolled) [[ "$name" == deployment ]] || continue;;
                incidents.json) [[ "$name" == host_health_watchdog ]] || continue;;
                host-health.json)
                    [[ "$name" == host_health_watchdog ]] || continue
                    jq -e '.schema==1 and (.conditions|type)=="object" and (.baselines.network|type)=="object"' "$file" >/dev/null || { log ERROR 'Host watchdog state invalid; control-plane export stopped';exec {fd}>&-;return 1; };;
                weekly-report-state.json) [[ "$name" == media_stack_report ]] || continue;;
                policy.json) [[ "$name" == system_update_coordinator ]] || continue;;
                path-discovery.json|source-discovery.json|producer-paths.json|ram-log-bindings.json|pack-actions.json|pack-cleanup.json|policy-cleanup.json|source-removals.json|state.json|notification-state.json|import-receipts.json|automation-actions.json|policy-actions.json|sonarr-state.json|radarr-state.json|pending-actions.json|pending-operations.json) ;;
                *) continue;;
            esac
            fi
            fi
            size=$(stat -c %s "$file") || { exec {fd}>&-; return 1; }
            if [[ "$name" == media_integrity_audit && "$base" != recovery.json && "$base" != recovery.previous.json ]] && (( total+size>OPERATIONS_STATE_MAX_BYTES )); then
                log WARNING 'Optional media integrity queue exceeds export budget; omitted without blocking data backup';continue
            fi
            total=$((total+size))
            [[ "$name" != media_integrity_audit || ( "$base" == recovery.json || "$base" == recovery.previous.json ) ]] || optional_media_bytes=$((optional_media_bytes+size))
            if [[ "$name" == media_integrity_audit && ( "$base" == recovery.json || "$base" == recovery.previous.json ) ]] && ((total>OPERATIONS_STATE_MAX_BYTES && optional_media_bytes>0)); then
                rm -f -- "$temp/media_integrity_audit/state/state.json.gz" "$temp/media_integrity_audit/state/notified.json" "$temp/media_integrity_audit/state/pending-notification.json"
                total=$((total-optional_media_bytes));optional_media_bytes=0
                log WARNING 'Optional integrity progress omitted to retain required media recovery journal'
            fi
            (( total<=OPERATIONS_STATE_MAX_BYTES )) || { exec {fd}>&-; log ERROR 'Operational state exceeds export budget; previous snapshot retained'; return 1; }
            [[ "$base" != *.json ]] || jq -e . "$file" >/dev/null || { exec {fd}>&-; return 1; }
            mkdir -p -- "${destination%/*}" || { exec {fd}>&-;return 1; }
            cp -p -- "$file" "$destination" || { exec {fd}>&-; return 1; }
            chmod 600 "$destination"
            current_hash=$(sha256sum "$file" | awk '{print $1}')
            copied_hash=$(sha256sum "$destination" | awk '{print $1}')
            [[ "$current_hash" == "$copied_hash" ]] || { exec {fd}>&-; return 1; }
        done < <(find "$source" -maxdepth 7 -type f -print0)
    done
    local required
    for required in "${OPERATIONS_REQUIRED_STATE_FILES[@]}"; do
        if [[ ! -f "$temp/$required" ]]; then
            exec {fd}>&-
            log ERROR "Required operational state is missing: $required; previous export retained"
            return 1
        fi
    done
    (( total>0 )) || { exec {fd}>&-; log ERROR 'No current operational state found; empty export refused'; return 1; }
    cat >"$temp/RESTORE.txt" <<'RESTORE'
Operational state export; bulk logs and volatile locks/leases are excluded.
Stop the corresponding User Script before restoring its matching state files.
Keep restored Sonarr/Radarr/SAB app state and script state from compatible times.
Do not replay pending mutations or clear ambiguous journals: existing scripts
must reconcile them against current exact API/file IDs. Restoring state does not
prove actions were completed. Preserve owner/mode and review paths first.
Never restore /run heartbeats, process IDs or maintenance leases across boots.
Private disk-health configuration is included; keep this snapshot access private.
RESTORE
    vault_capture_recovery "$temp/recovery" || { exec {fd}>&-; log ERROR 'Recovery capture failed; previous export retained'; return 1; }
    local recovery_bytes=0
    while IFS= read -r -d '' file; do
        size=$(stat -c %s "$file") || { exec {fd}>&-; return 1; }
        recovery_bytes=$((recovery_bytes+size))
    done < <(find "$temp/recovery" -type f -print0)
    if (( total+recovery_bytes>OPERATIONS_STATE_MAX_BYTES && optional_media_bytes>0 )); then
        rm -f -- "$temp/media_integrity_audit/state/state.json.gz" "$temp/media_integrity_audit/state/notified.json" "$temp/media_integrity_audit/state/pending-notification.json"
        rmdir -- "$temp/media_integrity_audit/state" "$temp/media_integrity_audit" 2>/dev/null || true
        total=$((total-optional_media_bytes))
        log WARNING 'Optional media integrity queue omitted to preserve recovery-bundle export capacity'
    fi
    (( total+recovery_bytes <= OPERATIONS_STATE_MAX_BYTES )) || { exec {fd}>&-; log ERROR 'State and recovery capture exceed export budget; previous export retained'; return 1; }
    jq -n --argjson createdAt "$(date +%s)" --argjson bytes "$total" --argjson recoveryBytes "$recovery_bytes" '{schema:2,createdAt:$createdAt,stateBytes:$bytes,recoveryBytes:$recoveryBytes,totalBytes:($bytes+$recoveryBytes),scope:"quiescent script state plus private recovery inventory; no application databases or logs"}' >"$temp/export.json" || { exec {fd}>&-; return 1; }
    previous="${OPERATIONS_STATE_ROOT}.previous"
    [[ ! -L "$previous" ]] || { exec {fd}>&-; return 1; }
    if [[ -e "$previous" ]]; then
        [[ -d "$previous" && -f "$previous/.owner" && $(cat "$previous/.owner") == vault_operations_state ]] || { exec {fd}>&-; return 1; }
    fi
    # Recover only our known previous rename after interruption. Never delete
    # the sole usable export merely to make room for a replacement.
    if [[ ! -e "$OPERATIONS_STATE_ROOT" && -d "$previous" ]]; then mv "$previous" "$OPERATIONS_STATE_ROOT" || { exec {fd}>&-; return 1; }; fi
    if [[ -e "$previous" ]]; then rm -rf -- "$previous" || { exec {fd}>&-; return 1; }; fi
    if [[ -d "$OPERATIONS_STATE_ROOT" ]]; then mv "$OPERATIONS_STATE_ROOT" "$previous" || { exec {fd}>&-; return 1; }; fi
    if ! mv "$temp" "$OPERATIONS_STATE_ROOT"; then
        [[ ! -d "$previous" ]] || mv "$previous" "$OPERATIONS_STATE_ROOT"
        exec {fd}>&-; return 1
    fi
    rm -rf -- "$previous"
    OPERATIONS_EXPORT_TEMP=""
    exec {fd}>&-
    log INFO "Exported $total state bytes and $recovery_bytes recovery bytes; bulk logs excluded"
}

readonly VAULT_SOURCE_POLICY="arr-sab-config-only-v1"

# Use the same selection for stability checks, checksums, space estimates and
# transfer. SAB configuration ZIPs are at its backup root; NZBs stay local.
vault_source_find() (
    local source="$1" label="$2"
    shift 2
    cd "$source" || return 1
    local -a ignored=(-name '*.partial' -o -name .rsync-partial -o -name '*.tmp' -o -name '*.sock')
    if [[ "$label" == arr_backup ]]; then
        ignored+=(-o '(' -path './sabnzbd/*' '!' -path './sabnzbd/sabnzbd_backup_*.zip' ')')
    fi
    find . '(' "${ignored[@]}" ')' -prune -o "$@"
)

vault_job_rsync_args() {
    local label="$1"
    local -n _vault_job_options="$2"
    _vault_job_options=("${RSYNC_ARGS[@]}")
    if [[ "$label" == arr_backup ]]; then
        _vault_job_options+=(--include=/sabnzbd/ '--include=/sabnzbd/sabnzbd_backup_*.zip' '--exclude=/sabnzbd/***')
    fi
}

vault_inventory() {
    vault_source_find "$1" "${2:-}" -printf '%y:%s:%T@:%l:%p\0' | sort -z | sha256sum
}
vault_space_preflight() {
    local job label source required=0 estimated output available
    local -a job_args=()
    backup_phase capacity
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        output="$TMP_DIR/$label.estimate"
        vault_job_rsync_args "$label" job_args
        rsync "${job_args[@]}" --dry-run "$source/" "$REMOTE:$REMOTE_PARTIAL/$label/" >"$output" 2>&1 || { log ERROR "Capacity estimate failed for $label"; return 1; }
        estimated=$(awk -F': ' '/^Total transferred file size:/ {gsub(/[^0-9]/,"",$2); print $2}' "$output")
        [[ "$estimated" =~ ^[0-9]+$ ]] || return 1
        required=$((required+estimated))
    done
    available=$(ssh_exec "df -P -B1 -- $(shell_quote "$REMOTE_VERSION_ROOT")" | awk 'NR==2 {print $4}') || return 1
    [[ "$available" =~ ^[0-9]+$ ]] || return 1
    log INFO "ISS capacity: estimated additional transfer=$required bytes; available=$available; reserve=$VAULT_RESERVE_BYTES"
    (( available >= required+VAULT_RESERVE_BYTES )) || { log ERROR 'Insufficient ISS capacity; completed generations were retained'; return 1; }
}

build_manifest() {
    local label="$1" source="$2" manifest="$3" row size path files=0 bytes=0 before after
    backup_phase "manifest-$label"
    backup_source_ready "$source" || return 1
    before=$(vault_inventory "$source" "$label") || return 1
    vault_source_find "$source" "$label" -type f -printf '%s\t%p\0' >"$manifest.inventory" || return 1
    : >"$manifest.files"
    while IFS= read -r -d '' row; do
        size=${row%%$'\t'*}; path=${row#*$'\t'}
        [[ "$size" =~ ^[0-9]+$ ]] || return 1
        files=$((files+1)); bytes=$((bytes+size))
        printf '%s\0' "$path" >>"$manifest.files"
    done <"$manifest.inventory"
    (( files > 0 )) || { log ERROR "Refusing an empty source for $label"; return 1; }
    if [[ "$label" == appdata ]]; then
        vault_appdata_manifest "$source" "$manifest" || return 1
    else
        (cd "$source" && sort -z "$manifest.files" | xargs -0 -r sha256sum) >"$manifest" || return 1
    fi
    after=$(vault_inventory "$source" "$label") || return 1
    [[ "$before" == "$after" ]] || { log WARN "Source changed while hashing $label; run will be retried"; return 1; }
    MANIFEST_FILES[$label]=$files; MANIFEST_BYTES[$label]=$bytes; SOURCE_FINGERPRINT[$label]=$after
    log INFO "Manifest $label: $files files, $bytes bytes"
}

remote_prepare() {
    local signature job label source
    signature=$(printf '%s\n' "$REMOTE" "$REMOTE_VERSION_ROOT" "$VAULT_SOURCE_POLICY" "${BACKUP_JOBS[@]}" | sha256sum); signature=${signature%% *}
    REMOTE_FINAL="$REMOTE_VERSION_ROOT/$GENERATION_NAME"
    REMOTE_PARTIAL="$REMOTE_VERSION_ROOT/.hubble-resume.partial"
    # All mutations are under the shared ISS lease. Unknown staging is not deleted.
    backup_ssh bash -s -- "$REMOTE_VERSION_ROOT" "$signature" "$GENERATION_NAME" <<'PREPARE'
set -euo pipefail
root=$1 signature=$2 generation=$3
[[ $(realpath -e -- "$root") == "$root" && ! -L "$root" ]]
partial="$root/.hubble-resume.partial"
if [[ -e "$partial" ]]; then
    [[ -d "$partial" && ! -L "$partial" && -f "$partial/.owner" && $(cat "$partial/.owner") == vault_backup ]] || exit 1
    if [[ ! -f "$partial/.config.sha256" || $(cat "$partial/.config.sha256") != "$signature" ]]; then
        mv -T -- "$partial" "$root/.$generation.incompatible.partial"
    fi
fi
mkdir -p -- "$partial/manifests"
printf '%s\n' vault_backup >"$partial/.owner"
printf '%s\n' "$signature" >"$partial/.config.sha256"
[[ ! -L "$partial/manifests" && $(realpath -e -- "$partial/manifests") == "$partial/manifests" ]]
PREPARE
    local rc=$?
    (( rc == 0 )) || return "$rc"
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        ssh_exec "test ! -L $(shell_quote "$REMOTE_PARTIAL/$label") && mkdir -p -- $(shell_quote "$REMOTE_PARTIAL/$label") && test \"\$(realpath -e -- $(shell_quote "$REMOTE_PARTIAL/$label"))\" = $(shell_quote "$REMOTE_PARTIAL/$label")" || return 1
    done
}

transfer_job() {
    local label="$1" source="$2" manifest="$3" attempt rc output before after elapsed started profile_started profile_rc force_checksum=false
    local destination="$REMOTE_PARTIAL/$label" manifest_remote="$REMOTE_PARTIAL/manifests/$label.sha256"
    local -a args=()
    output="$TMP_DIR/$label.rsync"
    for ((attempt=1; attempt<=VAULT_MAX_ATTEMPTS; attempt++)); do
        backup_lease_alive && backup_source_ready "$source" || return 1
        # Rebuild after an interruption/source change, never verify against a stale manifest.
        profile_started=$(usr_ops_now_ms);profile_rc=0
        build_manifest "$label" "$source" "$manifest" || profile_rc=$?
        vault_profile_record "$label" "$attempt" source_manifest "$profile_started" "$profile_rc" "${MANIFEST_BYTES[$label]:-0}"
        if ((profile_rc!=0));then (( attempt < VAULT_MAX_ATTEMPTS )) && { sleep 5;continue; };return 1;fi
        before=${SOURCE_FINGERPRINT[$label]}
        if [[ "$DRY_RUN" == true ]]; then log INFO "[DRY RUN] Would transfer ${MANIFEST_FILES[$label]} files from $source"; return 0; fi
        backup_phase "transfer-$label"
        backup_start_notify "$label" "$source" "$REMOTE:$destination"
        profile_started=$(usr_ops_now_ms);started=$(date +%s); vault_job_rsync_args "$label" args
        [[ "$force_checksum" != true ]] || args+=(--checksum)
        "${PRIORITY_PREFIX[@]}" rsync "${args[@]}" "$source/" "$REMOTE:$destination/" 2>&1 | tail --bytes="$MAX_RAW_LOG_BYTES" >"$output"
        local -a transfer_status=("${PIPESTATUS[@]}")
        rc=${transfer_status[0]};((transfer_status[1]==0)) || rc=74
        elapsed=$(( $(date +%s)-started ))
        vault_profile_record "$label" "$attempt" rsync_transfer "$profile_started" "$rc" "${MANIFEST_BYTES[$label]}" "$output"
        tail -n 30 -- "$output" >>"$LOG_FILE"
        log INFO "$label attempt=$attempt duration=${elapsed}s rsync_exit=$rc"
        if (( rc == 0 )); then
            after=$(vault_inventory "$source" "$label") || return 1
            if [[ "$before" != "$after" ]]; then
                log WARN "Source changed during $label transfer; rebuilding manifest and retrying"
            else
                ssh_exec "find $(shell_quote "$destination") -type d -name .rsync-partial -prune -exec rm -rf -- {} +" || return 1
                rsync -a --checksum --protect-args "--timeout=$RSYNC_IO_TIMEOUT" "$manifest" "$REMOTE:$manifest_remote" || return 1
                backup_phase "verify-$label"
                profile_started=$(usr_ops_now_ms);profile_rc=0
                local hash_command='sha256sum'
                [[ ${BA_ACTIVE:-false} != true ]] || hash_command="bash $BA_REMOTE/helper run sha256sum"
                ssh_exec "cd $(shell_quote "$destination") && $hash_command -c -- $(shell_quote "$manifest_remote") >/dev/null" || profile_rc=$?
                vault_profile_record "$label" "$attempt" destination_sha256 "$profile_started" "$profile_rc" "${MANIFEST_BYTES[$label]}"
                if ((profile_rc==0));then
                    FILES_VERIFIED=$((FILES_VERIFIED+MANIFEST_FILES[$label]))
                    BYTES_TRANSFERRED=$((BYTES_TRANSFERRED+MANIFEST_BYTES[$label]))
                    return 0
                fi
                force_checksum=true
                log WARN "Checksum mismatch for $label; retry will compare source and staged file contents"
            fi
        else
            case "$rc" in 10|12|23|24|30|35) ;; 255) grep -qiE 'permission denied|host key verification failed|identification has changed' "$output" && return 1;; *) return 1;; esac
        fi
        (( attempt < VAULT_MAX_ATTEMPTS )) && sleep "$((15*attempt))"
    done
    log ERROR "Transfer/source-stability/verification attempts exhausted for $label"
    return 1
}

promote_generation() {
    local job label source map="$TMP_DIR/restore-sources.tsv"
    printf 'label\tsource_path\tgeneration_path\n' >"$map"
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        printf '%s\t%s\t%s/\n' "$label" "$source" "$label" >>"$map"
    done
    rsync -a --protect-args "--timeout=$RSYNC_IO_TIMEOUT" "$map" "$REMOTE:$REMOTE_PARTIAL/manifests/restore-sources.tsv" || return 1
    backup_ssh bash -s -- "$REMOTE_PARTIAL" "$REMOTE_FINAL" "$SRC_NAS" "$DEST_NAS" "$SCRIPT_VERSION" <<'PROMOTE'
set -euo pipefail
partial=$1 final=$2
[[ -d "$partial" && ! -L "$partial" && ! -e "$final" && ! -L "$final" ]]
printf '%s\n' "source=$3" "destination=$4" "completed=$(date -Iseconds)" "script_version=$5" >"$partial/completed.txt"
mv -T -- "$partial" "$final"
PROMOTE
}

prune_remote_generations() {
    backup_phase retention
    backup_lease_alive || return 1
    backup_ssh bash -s -- "$REMOTE_VERSION_ROOT" "$REMOTE_KEEP" "$PARTIAL_RETENTION_DAYS" <<'RETENTION'
set -euo pipefail
root=$1 keep=$2 days=$3
[[ $(realpath -e -- "$root") == "$root" && ! -L "$root" ]]
list=$(mktemp /tmp/vault-retention.XXXXXX)
trap 'rm -f -- "$list" "$list.partial"' EXIT
find "$root" -mindepth 1 -maxdepth 1 -type d -name 'hubble-*' -printf '%f\n' | sort -r >"$list"
mapfile -t entries <"$list"
count=0
for entry in "${entries[@]}"; do
    [[ "$entry" =~ ^hubble-[0-9]{8}_[0-9]{6}$ ]] || continue
    [[ -f "$root/$entry/completed.txt" && ! -L "$root/$entry" ]] || continue
    count=$((count+1))
    (( count <= keep )) || rm -rf -- "$root/$entry"
done
# Only script-owned abandoned staging is eligible. Current resumable staging
# and unmarked historical partials are deliberately retained.
find "$root" -mindepth 1 -maxdepth 1 -type d -name '.hubble-*.partial' -mtime "+$days" -print0 >"$list.partial"
while IFS= read -r -d '' path; do
    [[ "$path" != "$root/.hubble-resume.partial" && ! -L "$path" ]] || continue
    [[ -f "$path/.owner" && $(cat "$path/.owner") == vault_backup ]] || continue
    printf 'Removing expired owned partial: %s\n' "$path"
    rm -rf -- "$path"
done <"$list.partial"
find "$root" -mindepth 1 -maxdepth 1 -type d -name '*.partial' -exec du -sh -- {} \;
RETENTION
}

remote_shutdown_blockers() {
    BACKUP_SSH_COMMAND_TIMEOUT=30 backup_ssh \
        bash -s -- \
        "$DEFER_REMOTE_SHUTDOWN_WHILE_MOVER" \
        "$DEFER_REMOTE_SHUTDOWN_DURING_PARITY_CHECK" \
        "$DEFER_REMOTE_SHUTDOWN_DURING_CRITICAL_ARRAY_OPERATION" \
        <<'REMOTE_ACTIVITY_PROBE'
defer_mover="$1"
defer_parity_check="$2"
defer_critical_operation="$3"

case "${defer_mover}:${defer_parity_check}:${defer_critical_operation}" in
    true:true:true|true:true:false|true:false:true|true:false:false|\
    false:true:true|false:true:false|false:false:true|false:false:false)
        ;;
    *)
        exit 3
        ;;
esac

if [ "$defer_mover" = true ]; then
    command -v pgrep >/dev/null 2>&1 || exit 3
    if pgrep -f '(^|/)(mover|mover\.old)( |$)|mover\.php' >/dev/null 2>&1; then
        printf '%s\n' 'Mover is active'
    fi
fi

if [ "$defer_parity_check" != true ] &&
   [ "$defer_critical_operation" != true ]; then
    exit 0
fi

if [ -x /usr/local/sbin/mdcmd ]; then
    mdcmd_bin=/usr/local/sbin/mdcmd
elif command -v mdcmd >/dev/null 2>&1; then
    mdcmd_bin=mdcmd
else
    exit 3
fi

md_status="$($mdcmd_bin status 2>/dev/null)" || exit 3
printf '%s\n' "$md_status" | awk -F= '
    function clean(value) {
        gsub(/^[[:space:]"\r]+|[[:space:]"\r]+$/, "", value)
        return value
    }
    tolower($1) == "mdresyncaction" { action=clean($2) }
    tolower($1) == "mdresync"       { resync=clean($2) }
    tolower($1) == "mdresyncpos"    { pos=clean($2) }
    END {
        if (!(resync ~ /^[0-9]+$/) || !(pos ~ /^[0-9]+$/)) exit 3

        action_lc=tolower(action)
        active=(resync + 0 > 0 || pos + 0 > 0)
        if (!active) exit

        state=(resync + 0 > 0 ? "active" : "paused")
        if (action_lc ~ /^check([[:space:]]|$)/) {
            if (defer_parity_check == "true")
                printf "Parity check is %s (%s)\n", state, action
        } else if (defer_critical_operation == "true") {
            if (action != "")
                printf "Critical array operation is %s (%s)\n", state, action
            else
                printf "Critical array operation is %s\n", state
        }
    }
' \
    defer_parity_check="$defer_parity_check" \
    defer_critical_operation="$defer_critical_operation"
REMOTE_ACTIVITY_PROBE
}

shutdown_remote() {
    local blockers=""
    local blocker_status=0

    [[ "$SHUTDOWN_REMOTE_ON_SUCCESS" == true ]] || return 0
    backup_lease_alive || { REMOTE_SHUTDOWN_SKIPPED_REASON="Shared ISS lease is not held"; return 0; }

    if ! backup_shutdown_handoff; then log INFO "$REMOTE_SHUTDOWN_SKIPPED_REASON"; return 0; fi
    blockers="$(remote_shutdown_blockers 2>/dev/null)"
    blocker_status=$?

    if (( blocker_status != 0 )); then
        REMOTE_SHUTDOWN_SKIPPED_REASON="Mover/parity status could not be verified"
        log WARN "Remote shutdown skipped: ${REMOTE_SHUTDOWN_SKIPPED_REASON}. $DEST_NAS will remain powered on."
        return 0
    fi

    if [[ -n "$blockers" ]]; then
        REMOTE_SHUTDOWN_SKIPPED_REASON="${blockers//$'\n'/; }"
        log WARN "Remote shutdown skipped: ${REMOTE_SHUTDOWN_SKIPPED_REASON}. $DEST_NAS will remain powered on."
        return 0
    fi

    log INFO "Requesting clean shutdown of $DEST_NAS"
    if backup_request_shutdown;then
        SHUTDOWN_RESULT=requested
        usr_ops_observe_shutdown || log WARN 'ISS still answers after the bounded shutdown allowance; no repeated shutdown was sent'
        log INFO "Remote shutdown evidence: $SHUTDOWN_RESULT (network reachability only)"
        return 0
    fi

    REMOTE_SHUTDOWN_FAILED=1
    SHUTDOWN_RESULT=failed_or_unconfirmed
    log WARN "Remote shutdown request failed"
    return 1
}

###############################################################################
# MAIN
###############################################################################

vault_usage() {
    cat <<'HELP'
Usage: bash script [--help|--version|--force]
Installed Unraid entry: backup_vault_remote; GitHub source: backup_vault_remote.sh.

Schedule: 10 * * * * (hourly at minute 10, Singapore time).
This is a scheduled completion-request check, not a continuously running daemon.
No request/already delivered: local no-op; no ISS SSH/WOL, new backup log or email.

A successful backup_cache_appdata publishes a request for its verified local generation.
A new valid request causes all configured jobs (appdata, flash, User Scripts,
GitHub, photos and operational state) to be copied into a new ISS generation.
Verify SHA-256, promote atomically, acknowledge delivery, retain three successful
remote generations, run the weekly drill when due, then request guarded shutdown.

Undelivered requests retry on later checks. Identical request/failure notifications
are limited to one per 24 hours; new reasons notify immediately. Verified success
reports recovery, and failed notification sends remain eligible for retry.
Requests older than 72 hours, changed
sources or invalid manifests fail safely. Retention/drill/shutdown warnings after
delivery acknowledgement do not automatically trigger another full copy.
Photos/GitHub/flash changes alone do not trigger delivery in completion-driven mode.

--force repeats the current request despite delivery acknowledgement, while keeping
source/freshness/integrity checks. It may wake ISS and transfer every backup job.
Help/version perform no backup work. Preserve the installed DRY_RUN setting.
HELP
}
# BEGIN BACKUP ADAPTIVE
# shellcheck shell=bash
# shellcheck disable=SC2034
# Bounded backup admission and resource priority; no persistent scheduler.
# Targets apply to independent labels, never split a directory or pause rsync.
BACKUP_ISS_RECONSTRUCT_WRITE=${BACKUP_ISS_RECONSTRUCT_WRITE:-true}
BACKUP_ADAPTIVE_ENABLED=${BACKUP_ADAPTIVE_ENABLED:-true}
BACKUP_ADAPTIVE_MAX_WORKERS=${BACKUP_ADAPTIVE_MAX_WORKERS:-2}
BACKUP_ADAPTIVE_SAMPLE_SECONDS=${BACKUP_ADAPTIVE_SAMPLE_SECONDS:-30}
BACKUP_ADAPTIVE_QUIET_SECONDS=${BACKUP_ADAPTIVE_QUIET_SECONDS:-300}
BA_ACTIVE=false
BA_REMOTE_READY=false
BA_POOL_FINISHED=false
BA_LAST_WORKER_ERROR=''
BA_SUMMARY='Adaptive controls: not started'
BA_WRITE_SUMMARY='ISS write mode: unchanged'
declare -A BA_PROGRESS=() BA_ACTIVITY_AT=() BA_STARTED=() BA_WARNED=()
declare -A BA_PIDS=() BA_STAMPS=() BA_PREV_TOTAL=() BA_PREV_IDLE=() BA_PREV_WAIT=()
declare -A BA_CPU_BUSY=() BA_IO_BUSY=() BA_CPU_QUIET=() BA_IO_QUIET=()
BA_CPU=10 BA_IO=7 BA_TARGET=1 BA_PEAK=0 BA_QUIET=0 BA_SAMPLES=0 BA_DEGRADED=0 BA_LAST_SAMPLE=0
ba_log() {
    if [[ "$SCRIPT_ID" == backup_media_remote ]];then log RESOURCE INFO "$*";else log INFO "$*";fi
}
ba_stamp() {
    local line
    IFS= read -r line <"/proc/$1/stat" || return 1
    line=${line##*) };set -- $line;printf '%s\n' "${20}"
}
ba_alive() { [[ ${1:-} =~ ^[0-9]+$ && -n ${2:-} && $(ba_stamp "$1" 2>/dev/null) == "$2" ]]; }
ba_local_sample() {
    awk '/^cpu /{for(i=2;i<=9;i++)t+=$i;print t,$5,$6}' /proc/stat
    awk '/procs_running/{r=$2}/procs_blocked/{b=$2}END{print r,b}' /proc/stat
    awk '/^MemTotal:/{t=$2}/^MemAvailable:/{a=$2}END{if(t>0&&a!="")print int(100*a/t);else print -1}' /proc/meminfo
    getconf _NPROCESSORS_ONLN
}
ba_observe() {
    local host=$1 data=$2 total idle wait running blocked memory cores dt di dw busy iow cpu_level=0 io_level=0
    read -r total idle wait running blocked memory cores <<<"${data//$'\n'/ }"
    for data in "$total" "$idle" "$wait" "$running" "$blocked" "$memory" "$cores";do [[ "$data" =~ ^[0-9]+$ ]] || return 1;done
    ((cores>0&&memory<=100)) || return 1
    if [[ -z ${BA_PREV_TOTAL[$host]:-} ]];then
        BA_PREV_TOTAL[$host]=$total BA_PREV_IDLE[$host]=$idle BA_PREV_WAIT[$host]=$wait
        return 2
    fi
    dt=$((total-BA_PREV_TOTAL[$host]));di=$((idle-BA_PREV_IDLE[$host]));dw=$((wait-BA_PREV_WAIT[$host]))
    BA_PREV_TOTAL[$host]=$total BA_PREV_IDLE[$host]=$idle BA_PREV_WAIT[$host]=$wait
    ((dt>0&&di>=0&&dw>=0&&di+dw<=dt)) || return 1
    busy=$((100*(dt-di-dw)/dt));iow=$((100*dw/dt))
    # High backup disk utilisation alone is not evidence of competing work.
    if ((memory<10||(busy>=90&&running>cores)));then cpu_level=2
    elif ((memory<20||(busy>=75&&running*5>cores*4)));then cpu_level=1;fi
    if ((memory<10||(iow>=20&&blocked>2)));then io_level=2
    elif ((memory<20||(iow>=10&&blocked>1)));then io_level=1;fi
    if ((cpu_level>0));then BA_CPU_BUSY[$host]=$(( ${BA_CPU_BUSY[$host]:-0}+1 ));BA_CPU_QUIET[$host]=0
    else BA_CPU_BUSY[$host]=0;BA_CPU_QUIET[$host]=$(( ${BA_CPU_QUIET[$host]:-0}+BACKUP_ADAPTIVE_SAMPLE_SECONDS ));fi
    if ((io_level>0));then BA_IO_BUSY[$host]=$(( ${BA_IO_BUSY[$host]:-0}+1 ));BA_IO_QUIET[$host]=0
    else BA_IO_BUSY[$host]=0;BA_IO_QUIET[$host]=$(( ${BA_IO_QUIET[$host]:-0}+BACKUP_ADAPTIVE_SAMPLE_SECONDS ));fi
    (( ${BA_CPU_BUSY[$host]:-0}<2 )) || { if ((cpu_level==2));then BA_CPU=10;else ((BA_CPU>=5)) || BA_CPU=5;fi; }
    (( ${BA_IO_BUSY[$host]:-0}<2 )) || { if ((io_level==2));then BA_IO=7;else ((BA_IO>=6)) || BA_IO=6;fi; }
    BA_CPU_PRESSURE=$((BA_CPU_PRESSURE+cpu_level));BA_IO_PRESSURE=$((BA_IO_PRESSURE+io_level))
}
ba_tree() {
    # Capture descendants from a verified live root; each mutation rechecks start time.
    local pid=$1 stamp=$2 child child_stamp
    ba_alive "$pid" "$stamp" || return 0
    printf '%s %s\n' "$pid" "$stamp"
    while read -r child;do
        [[ "$child" =~ ^[0-9]+$ ]] || continue
        child_stamp=$(ba_stamp "$child" 2>/dev/null) || continue
        ba_tree "$child" "$child_stamp"
    done < <(ps -o pid= --ppid "$pid" 2>/dev/null)
}
ba_tune_local() {
    local index pid stamp failed=0
    for index in "${!BA_PIDS[@]}";do
        while read -r pid stamp;do
            ba_alive "$pid" "$stamp" || continue
            renice -n "$BA_CPU" -p "$pid" >/dev/null 2>&1 || { ba_alive "$pid" "$stamp" && failed=1; }
            ionice -c 2 -n "$BA_IO" -p "$pid" >/dev/null 2>&1 || { ba_alive "$pid" "$stamp" && failed=1; }
            if ba_alive "$pid" "$stamp";then
                [[ $(ps -o ni= -p "$pid" 2>/dev/null | tr -d ' ') == "$BA_CPU" ]] || { ba_alive "$pid" "$stamp" && failed=1; }
                [[ $(ionice -p "$pid" 2>/dev/null) == "best-effort: prio $BA_IO" ]] || { ba_alive "$pid" "$stamp" && failed=1; }
            fi
        done < <(ba_tree "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}")
    done
    return "$failed"
}
ba_sample() {
    local local_data remote_data rc=0 old="$BA_CPU/$BA_IO/$BA_TARGET" host observe_rc
    BA_LAST_SAMPLE=$(date +%s)
    BA_CPU_PRESSURE=0 BA_IO_PRESSURE=0
    local_data=$(ba_local_sample) || rc=1
    remote_data=$(BACKUP_SSH_COMMAND_TIMEOUT=15 backup_ssh "timeout 10 bash '$BA_REMOTE/helper' sample") || rc=1
    if ((rc==0));then
        ba_observe hubble "$local_data" || rc=$?
        observe_rc=0;ba_observe iss "$remote_data" || observe_rc=$?
        if ((observe_rc==1||rc==1));then rc=1;elif ((observe_rc==2||rc==2));then rc=2;fi
    fi
    BA_SAMPLES=$((BA_SAMPLES+1))
    if ((rc!=0));then
        BA_TARGET=1 BA_QUIET=0 BA_CPU=10 BA_IO=7
        ((rc!=1)) || BA_DEGRADED=$((BA_DEGRADED+1))
    elif ((BA_CPU_PRESSURE+BA_IO_PRESSURE>0));then BA_QUIET=0 BA_TARGET=1
    else
        BA_QUIET=$((BA_QUIET+BACKUP_ADAPTIVE_SAMPLE_SECONDS))
        if ((BA_QUIET>=BACKUP_ADAPTIVE_QUIET_SECONDS));then BA_TARGET=$BACKUP_ADAPTIVE_MAX_WORKERS;fi
    fi
    # Recover CPU and I/O priority independently after five quiet minutes on BOTH hosts.
    if ((rc==0));then
      if (( ${BA_CPU_QUIET[hubble]:-0}>=BACKUP_ADAPTIVE_QUIET_SECONDS && ${BA_CPU_QUIET[iss]:-0}>=BACKUP_ADAPTIVE_QUIET_SECONDS ));then BA_CPU=0;fi
      if (( ${BA_IO_QUIET[hubble]:-0}>=BACKUP_ADAPTIVE_QUIET_SECONDS && ${BA_IO_QUIET[iss]:-0}>=BACKUP_ADAPTIVE_QUIET_SECONDS ));then BA_IO=4;fi
    fi
    ba_tune_local || { BA_DEGRADED=$((BA_DEGRADED+1));BA_TARGET=1; }
    BACKUP_SSH_COMMAND_TIMEOUT=15 backup_ssh "timeout 10 bash '$BA_REMOTE/helper' tune $BA_CPU $BA_IO" || { BA_DEGRADED=$((BA_DEGRADED+1));BA_TARGET=1; }
    if [[ "$old" != "$BA_CPU/$BA_IO/$BA_TARGET" ]];then
        ba_log "Adaptive target: workers=$BA_TARGET (running jobs drain normally); CPU nice=$BA_CPU; I/O best-effort=$BA_IO; telemetry=/proc counters on Hubble and ISS"
    fi
}
ba_init() {
    [[ "$BACKUP_ADAPTIVE_ENABLED" == true || "$BACKUP_ADAPTIVE_ENABLED" == false ]] || return 1
    [[ "$BACKUP_ISS_RECONSTRUCT_WRITE" == true || "$BACKUP_ISS_RECONSTRUCT_WRITE" == false ]] || return 1
    [[ "$BACKUP_ADAPTIVE_ENABLED" == true ]] || { BA_SUMMARY='Adaptive controls disabled; original serial priority retained';return 0; }
    [[ "$BACKUP_ADAPTIVE_MAX_WORKERS" =~ ^[12]$ && "$BACKUP_ADAPTIVE_SAMPLE_SECONDS" =~ ^[1-9][0-9]*$ && "$BACKUP_ADAPTIVE_QUIET_SECONDS" =~ ^[1-9][0-9]*$ ]] || return 1
    ((BACKUP_ADAPTIVE_SAMPLE_SECONDS>=10&&BACKUP_ADAPTIVE_SAMPLE_SECONDS<=300&&BACKUP_ADAPTIVE_QUIET_SECONDS>=60&&BACKUP_ADAPTIVE_QUIET_SECONDS<=3600)) || return 1
    [[ "$LEASE_TOKEN" =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    backup_lease_alive || return 1
    command -v renice >/dev/null && command -v ionice >/dev/null && [[ -r /proc/stat ]] || { BA_SUMMARY='Adaptive controls unavailable; original serial priority retained';return 0; }
    BA_ROOT="$BACKUP_TMP/adaptive";mkdir -m 700 -- "$BA_ROOT" || return 1
    BA_REMOTE="/run/hubble-backup-adaptive/$LEASE_TOKEN"
    local guard_seconds=$((BACKUP_ADAPTIVE_SAMPLE_SECONDS*3+30))
    ((guard_seconds>=120)) || guard_seconds=120
    ba_remote_script >"$BA_ROOT/helper"
    # Mark ownership before installation so a partial setup is cleaned on EXIT.
    BA_REMOTE_READY=true BA_ACTIVE=true
    backup_ssh "umask 077; mkdir -p /run/hubble-backup-adaptive; mkdir '$BA_REMOTE' && cat >'$BA_REMOTE/helper' && chmod 700 '$BA_REMOTE/helper' && printf '10 7\n' >'$BA_REMOTE/priority' && printf '%s\n' '$guard_seconds' >'$BA_REMOTE/guard-timeout' && command -v renice >/dev/null && command -v ionice >/dev/null" <"$BA_ROOT/helper" || return 1
    backup_ssh "for h in /run/hubble-backup-adaptive/*/helper;do test -f \"\$h\" || continue;test \"\$h\" = '$BA_REMOTE/helper' || timeout 20 bash \"\$h\" reconcile || exit 75;done" || return 1
    if [[ "$BACKUP_ISS_RECONSTRUCT_WRITE" == true ]];then
        BA_WRITE_SUMMARY=$(backup_ssh "timeout 20 bash '$BA_REMOTE/helper' write-begin") || { ba_log 'ISS temporary write-mode initialisation failed; backup stopped for safe restoration';return 1; }
        ba_log "$BA_WRITE_SUMMARY"
    fi
    BA_RSYNC_PATH="bash $BA_REMOTE/helper run rsync"
    BA_SUMMARY="$BA_WRITE_SUMMARY. Adaptive controls active; worker results pending."
    ba_sample
    ba_log 'Adaptive backup admission active: start=1, maximum=2 independent jobs; missing telemetry restricts new work to one job'
}
ba_worker() {
    local index=$1 descriptor=$2 label source dest excludes bw rc=0 started=$(date +%s)
    # Workers must not run the parent EXIT trap or publish parent completion.
    trap - EXIT INT TERM PIPE
    trap 'exit 143' TERM INT
    IFS='|' read -r label source dest excludes bw <<<"$descriptor"
    renice -n "$BA_CPU" -p "$BASHPID" >/dev/null 2>&1 || exit 74
    ionice -c 2 -n "$BA_IO" -p "$BASHPID" >/dev/null 2>&1 || exit 74
    PRIORITY_PREFIX=()
    if [[ "$SCRIPT_ID" == backup_media_remote ]];then
        rsync_label "$label" "$source" "$dest" "$excludes" "${bw:-0}" || rc=$?
        jq -n --arg label "$label" --argjson index "$index" --argjson rc "$rc" --arg reason "${RESULT_REASON[$label]:-Worker interrupted}" --arg error "${BACKUP_LAST_ERROR:-}" --arg raw "${RAW_LOG_BY_LABEL[$label]:-}" \
          --argjson code "${RESULT_CODE[$label]:-1}" --argjson total "${TOTAL_BYTES[$label]:-0}" --argjson transferred "${TRANSFERRED_BYTES[$label]:-0}" --argjson files "${FILES_TRANSFERRED[$label]:-0}" --argjson deleted "${DELETED_FILES[$label]:-0}" --argjson sent "${BYTES_SENT[$label]:-0}" \
          '{label:$label,index:$index,rc:$rc,reason:$reason,error:$error,raw:$raw,code:$code,total:$total,transferred:$transferred,files:$files,deleted:$deleted,sent:$sent}' >"$BA_ROOT/$index.new" || exit 74
    else
        FILES_VERIFIED=0 BYTES_TRANSFERRED=0 VAULT_PROFILE_MANIFEST_MS=0 VAULT_PROFILE_TRANSFER_MS=0 VAULT_PROFILE_VERIFY_MS=0
        VAULT_PROFILE_FILE="$BA_ROOT/$index.profile"
        transfer_job "$label" "$source" "$TMP_DIR/$label.sha256" || rc=$?
        jq -n --arg label "$label" --argjson index "$index" --argjson rc "$rc" --arg fingerprint "${SOURCE_FINGERPRINT[$label]:-}" \
          --argjson files "${MANIFEST_FILES[$label]:-0}" --argjson bytes "${MANIFEST_BYTES[$label]:-0}" --argjson verified "$FILES_VERIFIED" --argjson transferred "$BYTES_TRANSFERRED" \
          --argjson manifestMs "$VAULT_PROFILE_MANIFEST_MS" --argjson transferMs "$VAULT_PROFILE_TRANSFER_MS" --argjson verifyMs "$VAULT_PROFILE_VERIFY_MS" \
          '{label:$label,index:$index,rc:$rc,fingerprint:$fingerprint,files:$files,bytes:$bytes,verified:$verified,transferred:$transferred,manifestMs:$manifestMs,transferMs:$transferMs,verifyMs:$verifyMs}' >"$BA_ROOT/$index.new" || exit 74
    fi
    jq --argjson seconds "$(( $(date +%s)-started ))" '.durationSeconds=$seconds' "$BA_ROOT/$index.new" >"$BA_ROOT/$index.timed" && mv "$BA_ROOT/$index.timed" "$BA_ROOT/$index.new" || exit 74
    mv -f -- "$BA_ROOT/$index.new" "$BA_ROOT/$index.json" || exit 74
    return "$rc"
}
ba_accept() {
    local index=$1 descriptor=$2 exit_code=$3 label file value
    label=${descriptor%%|*};file="$BA_ROOT/$index.json"
    if ! jq -e --arg label "$label" --argjson index "$index" --argjson rc "$exit_code" '
      type=="object" and .label==$label and .index==$index and .rc==$rc and
      ([.rc,.files,.transferred]|all(type=="number" and .>=0 and floor==.))' "$file" >/dev/null 2>&1;then
        ba_log "[$label] Worker completion evidence missing or invalid; backup remains incomplete"
        [[ "$SCRIPT_ID" != backup_media_remote ]] || { RESULT_CODE[$label]=74;RESULT_REASON[$label]='Worker evidence unavailable';FAILED_LABELS+=("$label"); }
        return 1
    fi
    if [[ "$SCRIPT_ID" == backup_media_remote ]];then
        for value in code total transferred files deleted sent;do jq -e --arg key "$value" '.[$key]|type=="number" and .>=0 and floor==.' "$file" >/dev/null || return 1;done
        jq -e '(.rc!=0 or .code==0)' "$file" >/dev/null || return 1
        RESULT_CODE[$label]=$(jq -r .code "$file");RESULT_REASON[$label]=$(jq -r .reason "$file")
        TOTAL_BYTES[$label]=$(jq -r .total "$file");TRANSFERRED_BYTES[$label]=$(jq -r .transferred "$file")
        FILES_TRANSFERRED[$label]=$(jq -r .files "$file");DELETED_FILES[$label]=$(jq -r .deleted "$file");BYTES_SENT[$label]=$(jq -r .sent "$file")
        RAW_LOG_BY_LABEL[$label]=$(jq -r .raw "$file")
        ((exit_code==0)) || { BACKUP_LAST_ERROR=$(jq -r .error "$file");FAILED_LABELS+=("$label"); }
    else
        for value in bytes verified manifestMs transferMs verifyMs;do jq -e --arg key "$value" '.[$key]|type=="number" and .>=0 and floor==.' "$file" >/dev/null || return 1;done
        jq -e '(.fingerprint|type=="string" and length>0) and (.rc!=0 or (.verified==.files and .transferred==.bytes))' "$file" >/dev/null || return 1
        MANIFEST_FILES[$label]=$(jq -r .files "$file");MANIFEST_BYTES[$label]=$(jq -r .bytes "$file");SOURCE_FINGERPRINT[$label]=$(jq -r .fingerprint "$file")
        FILES_VERIFIED=$((FILES_VERIFIED+$(jq -r .verified "$file")));BYTES_TRANSFERRED=$((BYTES_TRANSFERRED+$(jq -r .transferred "$file")))
        VAULT_PROFILE_MANIFEST_MS=$((VAULT_PROFILE_MANIFEST_MS+$(jq -r .manifestMs "$file")))
        VAULT_PROFILE_TRANSFER_MS=$((VAULT_PROFILE_TRANSFER_MS+$(jq -r .transferMs "$file")))
        VAULT_PROFILE_VERIFY_MS=$((VAULT_PROFILE_VERIFY_MS+$(jq -r .verifyMs "$file")))
        [[ ! -f "$BA_ROOT/$index.profile" ]] || cat "$BA_ROOT/$index.profile" >>"$TMP_DIR/vault-profile.jsonl" || return 1
    fi
    if ((exit_code==0)) && jq -e '.durationSeconds>0' "$file" >/dev/null;then
        local elapsed transferred estimate
        elapsed=$(jq -r .durationSeconds "$file");transferred=$(jq -r .transferred "$file")
        estimate=$(sd_allowance "job/$label" "$elapsed" 1 172800) || estimate=$elapsed
        sd_record_timing "job/$label" "$elapsed" 0 "$SCRIPT_ID" "$transferred" || true
        ba_log "[$label] Completed in ${elapsed}s; transferred=$transferred bytes; prior bounded estimate=${estimate}s. Native timeout remains the stall guard; elapsed time alone never aborts work."
    fi
    if ((exit_code!=0));then
        BA_LAST_WORKER_ERROR="[$label] worker exit=$exit_code; completed labels retained; incomplete work remains pending"
        ba_log "$BA_LAST_WORKER_ERROR"
    fi
    ((exit_code==0))
}
ba_disjoint() {
    local descriptor label source dest old seen_labels="|"
    local -a seen=()
    for descriptor in "${BACKUP_JOBS[@]}";do
        IFS='|' read -r label source dest _ <<<"$descriptor"
        [[ "$SCRIPT_ID" == backup_media_remote ]] || dest="$REMOTE_PARTIAL/$label"
        [[ "$label" =~ ^[a-zA-Z0-9_-]+$ && "$source" == /* && "$source" != *'/../'* && "$dest" == /mnt/* && "$dest" != *'/../'* && "$dest" != *'//'* ]] || return 1
        [[ "$seen_labels" != *"|$label|"* ]] || return 1
        seen_labels+="$label|"
        dest=${dest%/}
        for old in "${seen[@]}";do [[ "$dest/" != "$old/"* && "$old/" != "$dest/"* ]] || return 1;done
        seen+=("$dest")
    done
}
ba_progress() {
    # Local process I/O is activity evidence only, never destination verification.
    local index=$1 now=$2 pid stamp signature label elapsed estimate
    label=${BACKUP_JOBS[$index]%%|*}
    signature=$(while read -r pid stamp;do
        ba_alive "$pid" "$stamp" || continue
        awk -v p="$pid" '/^(rchar|wchar|read_bytes|write_bytes):/{print p,$1,$2}' "/proc/$pid/io" 2>/dev/null
    done < <(ba_tree "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}") | sort | sha256sum | cut -d ' ' -f1)
    if [[ "${BA_PROGRESS[$index]:-}" != "$signature" ]];then BA_PROGRESS[$index]=$signature;BA_ACTIVITY_AT[$index]=$now;fi
    elapsed=$((now-${BA_STARTED[$index]:-$now}))
    estimate=$(sd_allowance "job/$label" 21600 900 172800) || estimate=21600
    if ((elapsed>estimate && now-${BA_ACTIVITY_AT[$index]:-$now}>=900)) && [[ ${BA_WARNED[$index]:-false} != true ]];then
        ba_log "[$label] Longer than prior estimate (${elapsed}s/${estimate}s); no local worker I/O change observed for 15 minutes. Remote completion remains unverified; native transfer timeout still applies. No elapsed-time cancellation."
        BA_WARNED[$index]=true
    fi
}
ba_pool() {
    local next=0 index count=0 failed=0 rc now last=${BA_LAST_SAMPLE:-0}
    ba_disjoint || { ba_log 'Overlapping or ambiguous destination jobs rejected before transfer';return 1; }
    while ((next<${#BACKUP_JOBS[@]}||count>0));do
        now=$(date +%s)
        if ((now-last>=BACKUP_ADAPTIVE_SAMPLE_SECONDS));then
            ba_sample;last=$now
            for index in "${!BA_PIDS[@]}";do ba_progress "$index" "$now";done
        fi
        for index in "${!BA_PIDS[@]}";do
            if ! ba_alive "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}";then
                rc=0;wait "${BA_PIDS[$index]}" || rc=$?
                ba_accept "$index" "${BACKUP_JOBS[$index]}" "$rc" || failed=1
                unset 'BA_PIDS[$index]' 'BA_STAMPS[$index]' 'BA_PROGRESS[$index]' 'BA_ACTIVITY_AT[$index]' 'BA_STARTED[$index]' 'BA_WARNED[$index]';count=$((count-1))
            fi
        done
        while ((next<${#BACKUP_JOBS[@]}&&count<BA_TARGET));do
            ba_worker "$next" "${BACKUP_JOBS[$next]}" &
            BA_STARTED[$next]=$now;BA_ACTIVITY_AT[$next]=$now;BA_WARNED[$next]=false
            BA_PIDS[$next]=$!;BA_STAMPS[$next]=$(ba_stamp "$!" 2>/dev/null) || BA_STAMPS[$next]='exited'
            count=$((count+1));next=$((next+1));((count<=BA_PEAK)) || BA_PEAK=$count
        done
        ((next>=${#BACKUP_JOBS[@]}&&count==0)) || sleep 1
    done
    BA_POOL_FINISHED=true
    BA_SUMMARY="$BA_WRITE_SUMMARY. Adaptive controls: peak=$BA_PEAK/$BACKUP_ADAPTIVE_MAX_WORKERS jobs; samples=$BA_SAMPLES; unavailable/control events=$BA_DEGRADED; final CPU nice=$BA_CPU, I/O best-effort=$BA_IO. Concurrency reductions drain active work."
    ba_log "$BA_SUMMARY"
    return "$failed"
}
ba_cleanup() {
    local index pid stamp failed=0
    [[ "$BA_ACTIVE" == true || "$BA_REMOTE_READY" == true ]] || return 0
    if [[ "$BA_POOL_FINISHED" != true ]];then
        BA_SUMMARY+=" Unfinished run: peak=$BA_PEAK/$BACKUP_ADAPTIVE_MAX_WORKERS jobs; samples=$BA_SAMPLES; unavailable/control events=$BA_DEGRADED; pending results are not reported as verified."
    fi
    # On interruption, terminate only verified descendants of this run, then reap.
    for index in "${!BA_PIDS[@]}";do
        while read -r pid stamp;do
            ba_alive "$pid" "$stamp" && kill -TERM "$pid" 2>/dev/null || true
        done < <(ba_tree "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}" | tac)
        local attempt
        for ((attempt=0;attempt<10;attempt++));do
            ba_alive "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}" || break;sleep 1
        done
        if ba_alive "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}";then
            while read -r pid stamp;do ba_alive "$pid" "$stamp" && kill -KILL "$pid" 2>/dev/null || true;done < <(ba_tree "${BA_PIDS[$index]}" "${BA_STAMPS[$index]}" | tac)
        fi
        wait "${BA_PIDS[$index]}" 2>/dev/null || true
    done
    BA_PIDS=() BA_STAMPS=()
    if [[ "$BA_REMOTE_READY" == true ]];then
        if [[ "$BACKUP_ISS_RECONSTRUCT_WRITE" == true ]];then
            local write_end
            write_end=$(BACKUP_SSH_COMMAND_TIMEOUT=25 backup_ssh "timeout 20 bash '$BA_REMOTE/helper' write-end") || failed=1
            if [[ -n "$write_end" ]];then BA_WRITE_SUMMARY=$write_end;BA_SUMMARY+=" $write_end";ba_log "$write_end";fi
        fi
        BACKUP_SSH_COMMAND_TIMEOUT=25 backup_ssh "timeout 20 bash '$BA_REMOTE/helper' cleanup" || failed=1
        ((failed!=0)) || BA_REMOTE_READY=false
    fi
    BA_ACTIVE=false
    if ((failed!=0));then BA_SUMMARY+=' ISS cleanup unverified; automatic shutdown prohibited.';return 1;fi
}

ba_remote_script() {
cat <<'BACKUP_ADAPTIVE_REMOTE'
#!/bin/bash
# Ephemeral ISS helper, installed only while the shared backup lease is held.
# No flash configuration, scheduler, package or application changes.
set -u
export LC_ALL=C
root=${BASH_SOURCE[0]%/*}
token=${root##*/}
owner=/run/hubble-iss-backup.lock.owner
same_pid() {
    local line rest expected=$2
    [[ "$1" =~ ^[0-9]+$ && "$2" =~ ^[0-9]+$ && -r /proc/$1/stat ]] || return 1
    IFS= read -r line <"/proc/$1/stat" || return 1
    rest=${line##*) };set -- $rest
    # The final supplied value follows the 20th field (kernel field 22).
    [[ ${20} == "$expected" ]]
}
start_time() { local line; IFS= read -r line <"/proc/$1/stat" || return 1; line=${line##*) };set -- $line;printf '%s\n' "${20}"; }
lease_ok() { [[ -f "$owner" && $(cat "$owner") == "$token" ]]; }
sample() {
    # One snapshot; deltas and sustained-pressure decisions belong to Hubble.
    awk '/^cpu /{for(i=2;i<=9;i++)t+=$i; print t, $5, $6}' /proc/stat
    awk '/procs_running/{r=$2}/procs_blocked/{b=$2}END{print r,b}' /proc/stat
    awk '/^MemTotal:/{t=$2}/^MemAvailable:/{a=$2}END{if(t>0&&a!="")print int(100*a/t);else print -1}' /proc/meminfo
    getconf _NPROCESSORS_ONLN
}
tree() {
    local pid=$1 stamp=$2 child child_stamp
    same_pid "$pid" "$stamp" || return 0
    printf '%s %s\n' "$pid" "$stamp"
    while read -r child;do
        child_stamp=$(start_time "$child" 2>/dev/null) || continue
        tree "$child" "$child_stamp"
    done < <(ps -o pid= --ppid "$pid" 2>/dev/null)
}
apply() {
    local file pid stamp cpu io child child_stamp failed=0
    read -r cpu io <"$root/priority" || return 1
    [[ "$cpu" =~ ^(0|5|10)$ && "$io" =~ ^[467]$ ]] || return 1
    for file in "$root"/pid.*;do
        [[ -f "$file" ]] || continue
        read -r pid stamp <"$file" || continue
        if same_pid "$pid" "$stamp";then
            while read -r child child_stamp;do
                same_pid "$child" "$child_stamp" || continue
                renice -n "$cpu" -p "$child" >/dev/null 2>&1 || { same_pid "$child" "$child_stamp" && failed=1; }
                ionice -c 2 -n "$io" -p "$child" >/dev/null 2>&1 || { same_pid "$child" "$child_stamp" && failed=1; }
                if same_pid "$child" "$child_stamp";then
                    [[ $(ps -o ni= -p "$child" 2>/dev/null | tr -d ' ') == "$cpu" ]] || { same_pid "$child" "$child_stamp" && failed=1; }
                    [[ $(ionice -p "$child" 2>/dev/null) == "best-effort: prio $io" ]] || { same_pid "$child" "$child_stamp" && failed=1; }
                fi
            done < <(tree "$pid" "$stamp")
        else rm -f -- "$file";fi
    done
    return "$failed"
}
# Kernel command evidence is authoritative for runtime overrides; var.ini alone
# can still show Auto after an mdcmd override. Unknown evidence disables tuning.
guard_timeout() {
    local value
    value=$(cat "$root/guard-timeout" 2>/dev/null) || value=120
    if [[ "$value" =~ ^[1-9][0-9]{2}$ ]] && ((value>=120&&value<=930));then printf '%s\n' "$value";else printf '120\n';fi
}
write_record() {
    dmesg --notime 2>/dev/null | awk '/mdcmd \([0-9]+\): set md_write_method( |$)/{v=$0}END{if(v!="")print v;else exit 1}'
}
write_safe() {
    local parity
    local capability
    for capability in dmesg setsid nohup flock stat pgrep;do command -v "$capability" >/dev/null || return 1;done
    [[ -x /usr/local/sbin/mdcmd && -r /proc/mdstat && -r /var/local/emhttp/disks.ini ]] || return 1
    grep -q '^mdState=STARTED$' /proc/mdstat || return 1
    grep -q '^mdResync=0$' /proc/mdstat && grep -q '^mdResyncPos=0$' /proc/mdstat || return 1
    # Slots 0 and 29 are parity. No parity means no parity-write bottleneck.
    parity=$(awk -F= '/^diskSize\.(0|29)=/{s+=$2}END{print s+0}' /proc/mdstat)
    ((parity>0)) || return 2
    awk -F= '/^diskSize\./{split($1,a,".");size[a[2]]=$2}/^diskState\./{split($1,a,".");state[a[2]]=$2}END{for(i in size)if(size[i]>0&&state[i]!=7)exit 1}' /proc/mdstat || return 1
    [[ ! -e /var/run/mover.pid && ! -d /usr/local/emhttp/plugins/ca.turbo ]] || return 1
    ! pgrep -f '^/bin/bash /usr/local/sbin/mover|^/usr/local/sbin/mover' >/dev/null
}
write_set() { /usr/local/sbin/mdcmd set md_write_method "$1"; }
write_restore() {
    local current applied original
    [[ -f "$root/write.original" ]] || return 0
    exec 8>"$root/write.lock";flock -x 8 || return 1
    original=$(cat "$root/write.original")
    if ! applied=$(cat "$root/write.applied" 2>/dev/null);then
        current=$(write_record) || return 1
        if [[ -f "$root/write.before" && "$current" == "$(cat "$root/write.before")" ]];then
            printf 'Reconstruct Write override was not applied; original mode unchanged\n' >"$root/write.status"
            rm -f "$root/write.original";return 0
        fi
        printf 'restoration unverified: apply receipt unavailable\n' >"$root/write.status";return 1
    fi
    current=$(write_record) || { printf 'restoration unverified: kernel evidence unavailable\n' >"$root/write.status";return 1; }
    if [[ "$current" != "$applied" ]];then
        printf 'administrator/other writer changed runtime mode; later setting preserved\n' >"$root/write.status"
        rm -f "$root/write.original";return 0
    fi
    write_set "$original" || return 1
    current=$(write_record) || return 1
    [[ "$current" == *": set md_write_method $original" ]] || return 1
    printf 'Reconstruct Write restored to previous runtime mode=%s; flash configuration unchanged\n' "$original" >"$root/write.status"
    rm -f "$root/write.original"
}
write_begin() {
    local safe=0 before original after
    write_safe || safe=$?
    if ((safe==2));then printf 'Reconstruct Write skipped: ISS has no parity disks; no write-mode benefit\n' >"$root/write.status";return 0;fi
    if ((safe!=0));then printf 'Reconstruct Write skipped: array/maintenance/competing controller safety guard\n' >"$root/write.status";return 0;fi
    before=$(write_record) || { printf 'Reconstruct Write skipped: current kernel mode unverified\n' >"$root/write.status";return 0; }
    original=${before##*md_write_method};original=${original# }
    [[ -n "$original" ]] || original=auto
    case "$original" in auto|0|1) ;; *) return 1;; esac
    if [[ "$original" == 1 ]];then printf 'Reconstruct Write already enabled; existing mode retained\n' >"$root/write.status";return 0;fi
    touch "$root/heartbeat"
    printf '%s\n' "$before" >"$root/write.before"
    printf '%s\n' "$original" >"$root/write.original"
    # This guardian outlives a lost SSH/client process, but has no cron/startup hook.
    nohup setsid bash "$root/helper" guard </dev/null >"$root/guard.log" 2>&1 &
    local guardian=$! guardian_start attempt
    guardian_start=$(start_time "$guardian") || { rm -f "$root/write.original";return 1; }
    printf '%s %s\n' "$guardian" "$guardian_start" >"$root/guard.pid"
    for ((attempt=0;attempt<50;attempt++));do [[ ! -f "$root/guard.ready" ]] || break;sleep 0.1;done
    if [[ ! -f "$root/guard.ready" ]] || ! same_pid "$guardian" "$guardian_start";then rm -f "$root/write.original";return 1;fi
    write_set 1 || return 1
    after=$(write_record) || return 1
    [[ "$after" != "$before" && "$after" == *': set md_write_method 1' ]] || return 1
    printf '%s\n' "$after" >"$root/write.applied"
    printf 'Reconstruct Write temporarily enabled on ISS; previous mode=%s; heartbeat guardian active\n' "$original" >"$root/write.status"
}
cleanup_run() {
      local failed=0 file pid stamp i
      for file in "$root"/pid.*;do
          [[ -f "$file" ]] || continue;read -r pid stamp <"$file" || continue
          if same_pid "$pid" "$stamp";then
              kill -TERM "$pid" 2>/dev/null || true
              for ((i=0;i<10;i++));do same_pid "$pid" "$stamp" || break;sleep 1;done
              same_pid "$pid" "$stamp" && failed=1
          fi
      done
      ((failed==0)) || return 75
      write_restore || return 75
      if [[ -f "$root/guard.pid" ]];then read -r pid stamp <"$root/guard.pid";same_pid "$pid" "$stamp" && kill -TERM "$pid" 2>/dev/null || true;fi
      rm -rf -- "$root"
}
case ${1:-} in
 guard) # No inherited transport, lock or producer descriptors may keep a lease alive.
        for fd in /proc/$$/fd/*;do n=${fd##*/};[[ "$n" =~ ^[0-9]+$ ]] || continue;((n<3||n==255)) || eval "exec $n>&-";done
        guard_seconds=$(guard_timeout)
        touch "$root/guard.ready"
        while [[ -d "$root" && -f "$root/write.original" ]];do
            age=$(( $(date +%s)-$(stat -c %Y "$root/heartbeat" 2>/dev/null || echo 0) ))
            if ! lease_ok || ((age>guard_seconds)) || ! write_safe;then write_restore;exit $?;fi
            sleep 10
        done;;
 reconcile) # A new exclusive lease may finish an orphaned prior override.
        lease_ok && exit 75
        cleanup_run;;
 write-begin) lease_ok || exit 75;write_begin;rc=$?;cat "$root/write.status" 2>/dev/null;exit "$rc";;
 write-end) lease_ok || exit 75;write_restore || exit 1;cat "$root/write.status";;
 sample) lease_ok || exit 75;touch "$root/heartbeat"; sample;;
 tune) lease_ok || exit 75;[[ ${2:-} =~ ^(0|5|10)$ && ${3:-} =~ ^[467]$ ]] || exit 64
       printf '%s %s\n' "$2" "$3" >"$root/priority.new";mv -f "$root/priority.new" "$root/priority";apply;;
 run) shift;lease_ok || exit 75
      case ${1:-} in rsync|sha256sum) ;; *) exit 64;; esac
      stamp=$(start_time "$$") || exit 1
      printf '%s %s\n' "$$" "$stamp" >"$root/pid.$$"
      read -r cpu io <"$root/priority" || exit 1
      # exec retains PID/start identity; children inherit these initial priorities.
      exec nice -n "$cpu" ionice -c 2 -n "$io" "$@";;
 cleanup) lease_ok || exit 75;cleanup_run;;
 *) exit 64;;
esac
BACKUP_ADAPTIVE_REMOTE
}
# END BACKUP ADAPTIVE

# SECTION: Run orchestration
# Validate pending work, transfer a verified generation and finish the ISS lifecycle.
main() {
    local job label source manifest notification_message
    case "${1:-}" in
        --help|-h) vault_usage; return 0;;
        --version) printf 'backup_vault_remote.sh %s (Unraid entry: backup_vault_remote)\n' "$SCRIPT_VERSION"; return 0;;
        ""|--force) ;;
        *) vault_usage >&2; return 2;;
    esac
    exec 9>"$LOCK_FILE" || return 1
    flock -n 9 || { printf 'Another vault backup is active\n' >&2; return 1; }
    local pending_rc=0
    if [[ "$COMPLETION_DRIVEN" == true ]]; then
        vault_pending_request "${1:-}" || pending_rc=$?
        if (( pending_rc == 10 )); then vault_record_check OK "${VAULT_NOTIFICATION_REASON:-no-new-request}" "No new undelivered generation; ISS remains undisturbed" || return 1; printf 'No new completed appdata generation; ISS remains undisturbed\n'; return 0; fi
        if (( pending_rc != 0 )); then
            local check_summary;check_summary=$(vault_check_failure_summary)
            vault_record_check FAILED "$VAULT_NOTIFICATION_REASON" "$check_summary" || true
            notify_unraid warning "ISS handoff unavailable" "$check_summary
Reason: $VAULT_NOTIFICATION_REASON. No ISS wake or transfer was attempted; previous successful transfer evidence is unchanged."
            return 1
        fi
    fi
    vault_record_check READY pending-transfer "Valid undelivered generation accepted for transfer" || return 1
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    usr_run_log_start "$LOG_DIR" || return 1
    trap backup_finish EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 141' PIPE
    backup_transport_init || return 1

    if ! mountpoint -q /mnt/vault || ! mountpoint -q /boot; then
        printf 'Required local mounts are unavailable: /mnt/vault and/or /boot\n' >&2
        return 1
    fi
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    mkdir -p -- "$LOG_DIR" || return 1
    prune_local_logs


    log INFO "Starting $SRC_NAS -> $DEST_NAS versioned backup (dry_run=$DRY_RUN)"
    vault_discover_backup_jobs || return 1
    validate_configuration || return 1
    build_priority_prefix
    TMP_DIR="$(mktemp -d /tmp/backup_vault_remote.XXXXXX)" || return 1
    vault_producer_locks || return 1
    for job in "${BACKUP_JOBS[@]}"; do
        if [[ "$job" == "operations_state|$OPERATIONS_STATE_ROOT" ]]; then
            # Dry run also captures local state consistently; remote remains read-only.
            vault_export_operations_state || return 1
        fi
    done
    vault_select_sources || return 1
    if [[ -n "$ISS_REQUEST_ID" ]]; then
        local matched=false
        for job in "${BACKUP_JOBS[@]}"; do
            [[ "$job" != "appdata|$ISS_REQUEST_GENERATION" ]] || matched=true
        done
        [[ "$matched" == true ]] || { log ERROR "Producer advanced; pending request will be retried on the next check"; return 1; }
    fi
    wait_for_remote || return 1
    BACKUP_READY_AT=$(date +%s)
    backup_phase capabilities
    backup_capabilities || { log ERROR "Local/ISS capability validation failed; no backup was published. ISS is left available for retry."; return 1; }
    backup_acquire_lease || { log ERROR "ISS is already in use by another backup, or lease acquisition failed"; return 1; }
    [[ "$PRESERVE_HARD_LINKS" != true ]] || RSYNC_ARGS+=(-H)
    RSYNC_ARGS+=("--timeout=$RSYNC_IO_TIMEOUT")
    RSYNC_ARGS+=("--rsync-path=LC_ALL=C rsync")
    backup_phase prepare
    if [[ "$DRY_RUN" != true ]]; then
        remote_prepare || {
            log ERROR "Unable to create remote partial generation"
            return 1
        }
    fi

    if [[ "$DRY_RUN" != true ]]; then vault_space_preflight || return 1; fi
    backup_start_prepare "${ISS_REQUEST_ID:-$GENERATION_NAME}" "$TMP_DIR"
    if [[ "$DRY_RUN" != true ]];then ba_init || { log ERROR 'Adaptive controller could not initialise safely';return 1; };fi
    if [[ "$BA_ACTIVE" == true ]];then
        RSYNC_ARGS+=("--rsync-path=$BA_RSYNC_PATH")
        backup_phase adaptive-transfer-and-verification
        ba_pool || { log ERROR "Transfer or verification failed; partial generation retained. ${BA_LAST_WORKER_ERROR:-Worker evidence unavailable}";return 1; }
        ba_cleanup || { log ERROR "$BA_SUMMARY";return 1; }
    else
    for job in "${BACKUP_JOBS[@]}"; do
        IFS='|' read -r label source <<<"$job"
        manifest="${TMP_DIR}/${label}.sha256"
        transfer_job "$label" "$source" "$manifest" || {
            log ERROR "Transfer or verification failed for $label"
            return 1
        }
    done
    fi

    if [[ "$DRY_RUN" == true ]]; then
        BACKUP_RESULT=DRY_RUN; VERIFICATION_RESULT=not_performed

        RESULT_SUMMARY="Dry run completed; no remote generation was created"
        log INFO "$RESULT_SUMMARY"
        notify_unraid normal "Dry run completed" "$RESULT_SUMMARY"$'\n'"Log: $LOG_FILE"

        return 0
    fi

    backup_phase promotion
    backup_lease_alive || return 1
    promote_generation || {
        log ERROR "Remote generation promotion failed; partial data was retained"
        return 1
    }

    BACKUP_RESULT=OK; VERIFICATION_RESULT=sha256_verified
    vault_acknowledge_request || { log ERROR "Remote generation verified but local handoff acknowledgement failed; retry remains pending"; return 1; }
    if ! prune_remote_generations; then
        RETENTION_RESULT=FAILED

        RESULT_SUMMARY="Generation verified, but retention pruning failed"
        notify_unraid warning "Backup completed with warning" \
            "NEEDS ATTENTION: retention cleanup failed; copied generation passed SHA-256 verification."$'\n'"Generation: $REMOTE_FINAL"$'\n'"Recommended next step: review retention cleanup; the verified generation is retained."

        return 1
    fi

    RETENTION_RESULT=OK
    if ! vault_remote_restore_drill; then
        [[ "$RESTORE_DRILL_RESULT" == WARNING ]] || RESTORE_DRILL_RESULT=FAILED
        [[ -n "$RESTORE_DRILL_SUMMARY" ]] || RESTORE_DRILL_SUMMARY="ISS restore drill unavailable; verified backup retained. Review remote drill prerequisites/logs."
    fi

    vault_pending_media_drill || { log WARN "ISS lease lost during optional media sample";return 1; }
    RESULT_SUMMARY="Verified ${GENERATION_NAME}: ${FILES_VERIFIED} files, $(human_bytes "$BYTES_TRANSFERRED"). Profiling: source manifests=${VAULT_PROFILE_MANIFEST_MS}ms; rsync=${VAULT_PROFILE_TRANSFER_MS}ms; ISS SHA256=${VAULT_PROFILE_VERIFY_MS}ms (including attempts)."
    log INFO "$RESULT_SUMMARY"
    backup_phase shutdown
    shutdown_remote || true
    notification_message=$(vault_completion_message) || return 1
    [[ -z "${VAULT_MEDIA_DRILL_SUMMARY:-}" ]] || notification_message+=$'\n'"$VAULT_MEDIA_DRILL_SUMMARY"
    local importance=normal
    [[ "$RECOVERY_CAPTURE_WARNING" != true ]] || importance=warning
    case "$RESTORE_DRILL_RESULT" in FAILED|WARNING) importance=warning;; esac
    if [[ -n "$REMOTE_SHUTDOWN_SKIPPED_REASON" && "$SHUTDOWN_RESULT" != deferred ]] || (( REMOTE_SHUTDOWN_FAILED != 0 )); then importance=warning; fi
    sd_record_timing total "$(( $(date +%s)-BACKUP_STARTED ))" 0 || true
    notify_unraid "$importance" "Backup completed" "$notification_message"
    return 0

}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
