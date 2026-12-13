#!/bin/bash
# Release version: bump for every deployed code change; descriptions stay user-owned.
readonly SCRIPT_VERSION="1.15.1"
# Version lookup exits before logging, locks, state, Docker or network activity.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${1:-}" == --version ]]; then
    printf 'backup_restore_drill.sh %s\n' "$SCRIPT_VERSION"
    exit 0
fi
# BEGIN CURRENT OPERATIONAL PURPOSE
# PURPOSE: Test selected backups without restoring over live data.
# WORKFLOW: Choose least covered eligible archives; admit independent samples within measured
#   time and load budgets; verify hashes, extraction and databases.
# SAFETY LIMITS: Bound extraction and staging use; sample coverage is not a complete production
#   restore or boot test.
# COORDINATION: Read producer-discovered backups and media-mirror receipts; expose coverage to
#   backup_health_audit and weekly reporting.
# LOGGING: logs/current.log plus compressed logs/archive/; latest five runs total.
# REFERENCE: docs/script-reference-map.md links CLI commands, settings and workflows.
# END CURRENT OPERATIONAL PURPOSE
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

sd_pressure_workers() {
    local maximum="$1" load cores available total
    cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1);read -r load _ </proc/loadavg || load=0
    read -r available total < <(awk '/^MemAvailable:/{a=$2}/^MemTotal:/{t=$2}END{print a+0,t+0}' /proc/meminfo)
    if awk -v l="$load" -v c="$cores" -v a="$available" -v t="$total" 'BEGIN{exit !(l>c*.85 || (t>0&&a/t<.15))}';then printf '%s\n' "$((maximum>1?maximum/2:1))";else printf '%s\n' "$maximum";fi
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
clearLog=true

###############################################################################
# Backup Restore Drill
#
# Checks that selected Hubble appdata and boot-device backups can be read and
# restored into an isolated staging directory. It never writes to live appdata
# or the boot device. This is a bounded extraction/database drill, not proof
# of application startup or boot-device recovery.
#
# CLI: bash script [--generation-root /mnt/user/backup/vault_versions/hubble-STAMP]
# With no arguments use the newest local backups. --generation-root uses the
# completed ISS generation itself (appdata/ and flash/); it is run ON ISS.
# Optional environment: VAULT_MOUNT, DRILL_ROOT, LOG_DIR, STATUS_DIR,
# MAX_APPDATA_ARCHIVES (0=all), MAX_EXTRACT_BYTES, EXTRA_FREE_MARGIN_BYTES.
# Default: select up to three archives by saved successful coverage, prioritising
# critical/changed or least-recently verified apps; release extracted payloads after
# checking each archive and retain compact evidence. Larger archives exceeding the
# space budget are reported as untested, never silently counted as verified.
# An OK result covers the named selection, not every application or a full restore.
# The internal media-mirror mode is called only by backup_media_remote while ISS
# is awake; it samples movies/series into isolated staging under the same lease.
###############################################################################

# BEGIN EMBEDDED OPERATIONS CONTRACT
OPS_SCRIPT_ID="backup_restore_drill"
# shellcheck shell=bash
# Shared operational logs, notifications and execution receipts.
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

usr_ops_execution_record() (
    local phase="$1" started="$2" pid="$3" rc="${4:-0}" process_start root="${USR_OPS_EXECUTION_ROOT:-/run/user-script-execution}" file tmp now boot old='{}' status
    local release="${SCRIPT_VERSION:-${VERSION:-unknown}}"
    [[ "${OPS_SCRIPT_ID:-}" != media_cleanup ]] || release="${MC_VERSION:-unknown}"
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
    jq -n --argjson old "$old" --arg processStart "$process_start" --arg name "$OPS_SCRIPT_ID" --arg version "$release" --arg boot "$boot" --arg status "$status" --argjson started "$started" --argjson at "$now" --argjson pid "$pid" --argjson rc "$rc" \
      '$old+{schema:1,name:$name,scriptVersion:$version,boot:$boot,executionStatus:$status,startedAt:$started,observedAt:$at,pid:$pid,processStart:$processStart,lastExitCode:$rc} |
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
umask 077


###############################################################################
# CONFIGURATION
###############################################################################

VAULT_MOUNT="${VAULT_MOUNT:-/mnt/vault}"
APPDATA_BACKUP_ROOT="${APPDATA_BACKUP_ROOT:-}"
FLASH_BACKUP_ROOT="${FLASH_BACKUP_ROOT:-}"
# Local restore workspace stays within the backup share; ISS callers set their own root.
DRILL_ROOT="${DRILL_ROOT:-/mnt/vault/backup/restore_staging}"

# Empty means extract every appdata archive in the newest successful backup.
# Otherwise use archive base names without .tar.gz.
APPDATA_ARCHIVE_ALLOWLIST=()

MAX_APPDATA_ARCHIVES="${MAX_APPDATA_ARCHIVES:-3}"
MAX_EXTRACT_BYTES="${MAX_EXTRACT_BYTES:-$((64 * 1024 * 1024 * 1024))}"
CHECK_SQLITE_DATABASES="${CHECK_SQLITE_DATABASES:-true}"
SQLITE_MAX_FILES="${SQLITE_MAX_FILES:-200}"
# Read-only checks of extracted copies only. Allow larger databases more time,
# bounded per database and across the entire drill. Timeout is not corruption.
SQLITE_MIN_SECONDS="${SQLITE_MIN_SECONDS:-120}"
SQLITE_SECONDS_PER_GIB="${SQLITE_SECONDS_PER_GIB:-480}"
SQLITE_MAX_SECONDS="${SQLITE_MAX_SECONDS:-1200}"
SQLITE_TOTAL_SECONDS="${SQLITE_TOTAL_SECONDS:-1800}"

REQUIRE_FLASH_CHECKSUM="${REQUIRE_FLASH_CHECKSUM:-true}"
MIN_FLASH_ARCHIVE_FILES="${MIN_FLASH_ARCHIVE_FILES:-10}"

# Compressed input size multiplied by this factor for extraction-space checks.
EXTRACT_SPACE_MULTIPLIER="${EXTRACT_SPACE_MULTIPLIER:-4}"
EXTRA_FREE_MARGIN_BYTES="${EXTRA_FREE_MARGIN_BYTES:-$((5 * 1024 * 1024 * 1024))}"

MAX_SUCCESSFUL_DRILLS="${MAX_SUCCESSFUL_DRILLS:-2}"
KEEP_FAILED_DRILL="${KEEP_FAILED_DRILL:-false}"

LOG_DIR="${LOG_DIR:-/mnt/vault/cloud/logs/script/backup_restore_drill}"
STATUS_DIR="${STATUS_DIR:-/mnt/vault/cloud/logs/script/user_scripts_status}"
NOTIFY_BIN="${NOTIFY_BIN:-/usr/local/emhttp/webGui/scripts/notify}"
LOCK_FILE="${LOCK_FILE:-/run/backup_restore_drill.lock}"

###############################################################################
# RUNTIME
###############################################################################

RUN_STAMP="$(date '+%Y%m%d_%H%M%S')"
WORK_DIR="${DRILL_ROOT}/drill_${RUN_STAMP}.partial"
FINAL_DIR="${DRILL_ROOT}/drill_${RUN_STAMP}"
LOG_FILE="$LOG_DIR/logs/current.log"

START_EPOCH="$(date +%s)"
RESULT_STATUS="FAILED"
RESULT_SUMMARY="Restore drill exited before completion"
RECEIPT_WRITTEN=0
WORK_PROMOTED=0
WORK_CREATED=0
DRILL_LOCK_CONFLICT=0

APPDATA_BACKUP=""
FLASH_BACKUP=""
FLASH_CHECKSUM_STATUS="NOT_CHECKED"
FLASH_ARCHIVE_FILES=0
FLASH_DRILL_COMPLETED=0
DRILL_RETENTION_FAILED=0
ARCHIVES_CHECKED=0
ARCHIVES_EXTRACTED=0
DATABASES_CHECKED=0
DATABASES_FAILED=0
DATABASES_PASSED=0
DATABASES_UNVERIFIED=0
SQLITE_ELAPSED_SECONDS=0
SQLITE_COVERAGE_COMPLETE=true
SQLITE_RETRY_REQUIRED=false
SQLITE_LAST_REASON=""
SQLITE_ATTENTION_SUMMARY=""
SQLITE_DETAILS_FILE=""
SQLITE_NATIVE_PLEX_USED=false
DRILL_WARNINGS=0
ARCHIVES_SKIPPED=0
GENERATION_ROOT=""
EXTRACT_PID=""
declare -A PLEX_SELECTIVE=()
SELECTIVE_CHECKED=()
SELECTED_NAMES=()
SELECTED_BYTES=()
SELECTED_HASHES=()
SELECTED_RAW=()
EXTRACTED_BASE=""
CHECKED_NAMES=()
SKIPPED_NAMES=()
DRILL_NOTICE_DETAILS=()

###############################################################################
# HELPERS
###############################################################################

log() {
    local level="$1"
    shift
    if [[ "$level" == WARN || "$level" == WARNING ]] && ((${#DRILL_NOTICE_DETAILS[@]}<12));then DRILL_NOTICE_DETAILS+=("$*");fi
    local line
    line=$(usr_ops_log_line "$level" MAIN "$*")
    printf '%s\n' "$line"
    [[ "${USR_RUN_LOG_STARTED:-false}" == true && -d "$LOG_DIR" ]] && printf '%s\n' "$line" >>"$LOG_FILE" 2>/dev/null || true
}

# Presentation consumes only committed check counters; it performs no restore I/O.
drill_notification_body() {
    local status="${RESULT_STATUS:-FAILED}" notice shown=0
    printf 'BACKUP RESTORE DRILL — %s\n\n' "$status"
    if [[ "$status" != OK ]];then
        printf 'NEEDS ATTENTION\n'
        if ((DRILL_RETENTION_FAILED==1));then printf 'Finding: Restore checks passed, but old drill evidence could not be pruned.\n'
        elif [[ "$status" == WARNING && "$WORK_PROMOTED" == 1 ]];then printf 'Finding: %s warning/unverified check(s); inspect the coverage gaps below.\n' "$DRILL_WARNINGS"
        else printf 'Finding: %s\n' "$RESULT_SUMMARY";fi
        [[ -z "$SQLITE_ATTENTION_SUMMARY" ]] || printf 'Database findings: %s\n' "${SQLITE_ATTENTION_SUMMARY:0:700}"
        for notice in "${DRILL_NOTICE_DETAILS[@]}";do
            [[ -z "$SQLITE_ATTENTION_SUMMARY" || "$notice" != SQLite* ]] || continue
            shown=$((shown+1));((shown<=6)) || continue
            printf -- '- %s\n' "${notice:0:350}"
        done
    fi
    printf '\nCHECK RESULTS\nAppdata archives: extracted=%s; checks completed=%s.\n' "$ARCHIVES_EXTRACTED" "${#CHECKED_NAMES[@]}"
    if ((${#CHECKED_NAMES[@]}>0));then printf 'Applications checked: %s\n' "${CHECKED_NAMES[*]}";fi
    printf 'Databases: passed=%s; failed=%s; unverified=%s.\n' "$DATABASES_PASSED" "$DATABASES_FAILED" "$DATABASES_UNVERIFIED"
    if ((FLASH_DRILL_COMPLETED==1));then printf 'Boot archive: %s file(s) restored/checked; checksum=%s.\n' "$FLASH_ARCHIVE_FILES" "$FLASH_CHECKSUM_STATUS"
    else printf 'Boot archive: Restore not confirmed; checksum=%s.\n' "$FLASH_CHECKSUM_STATUS";fi
    printf 'Recovery configuration: templates checked=%s; script syntax checked=%s; %s.\n' "$CONTROL_TEMPLATES_CHECKED" "$CONTROL_SCRIPTS_CHECKED" "$RECOVERY_CHECK_RESULT"
    if ((ARCHIVES_SKIPPED>0));then printf 'Outside extraction budget: %s.\n' "${SKIPPED_NAMES[*]}";fi
    if ((${#SELECTIVE_CHECKED[@]}>0));then printf 'Selective Plex scope: %s — database/preferences only.\n' "${SELECTIVE_CHECKED[*]}";fi
    if ((WORK_PROMOTED==1));then
        printf '\nAction taken: Selected backup payloads extracted and checked; successful temporary appdata/boot payloads removed; result evidence retained.\n'
    else printf '\nAction taken: Checks stopped at the reported stage; completed results retained. Incomplete extraction is not a successful restore.\n';fi
    if [[ "$status" != OK ]];then
        if ((DRILL_RETENTION_FAILED==1));then printf 'Next step: Check drill-evidence retention permissions/free space; passed restore checks remain valid.\n'
        elif ((DATABASES_FAILED>0));then printf 'Next step: Investigate the named database/backup generation before restoring that application.\n'
        elif ((DATABASES_UNVERIFIED>0));then printf 'Next step: Retry verification when its runtime/budget is available; an unverified check is not confirmed corruption.\n'
        else printf 'Next step: Review the stated stage or configuration warning before relying on that restore scope.\n';fi
    fi
    printf '\nCoverage: Rotating bounded selection; no application startup or boot test.\n'
    printf 'Backup generation: %s; run %s.\n' "${APPDATA_BACKUP##*/}" "$RUN_STAMP"
}

notify_unraid() {
    local importance="$1" description="$2" message
    message=$(drill_notification_body) || return 1
    [[ "$NOTIFY_BIN" != /nonexistent ]] || { DRILL_NOTIFICATION=suppressed;return 0; }
    [[ -x "$NOTIFY_BIN" ]] || { DRILL_NOTIFICATION=failed;return 1; }
    if usr_ops_notify "$NOTIFY_BIN" -i "$importance" -s "Backup Restore Drill" \
        -d "$description" -m "$message" >/dev/null 2>&1;then DRILL_NOTIFICATION=sent;else DRILL_NOTIFICATION=failed;return 1;fi
}

human_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B KiB MiB GiB TiB", u, " ")
        i=1
        while (b >= 1024 && i < 5) { b/=1024; i++ }
        printf "%.2f %s", b, u[i]
    }'
}

write_receipt() {
    local status="$1" summary="$2" now tmp details_file="$SQLITE_DETAILS_FILE"
    if ((${#SELECTIVE_CHECKED[@]}>0)) && [[ "$summary" != *"Selective Plex"* ]];then summary+=" Selective Plex database/preferences extraction: ${SELECTIVE_CHECKED[*]}; Media payload was not extracted.";fi
    [[ -f "$details_file" ]] || details_file="$FINAL_DIR/sqlite-checks.jsonl"
    [[ -f "$details_file" ]] || details_file=/dev/null
    now="$(date +%s)"
    mkdir -p -- "$STATUS_DIR" 2>/dev/null || return 0
    command -v jq >/dev/null 2>&1 || return 0
    tmp="$(mktemp "${STATUS_DIR}/.backup_restore_drill.XXXXXX")" || return 0
    if jq -n \
        --arg name "backup_restore_drill" \
        --arg status "$status" \
        --arg summary "$summary" \
        --arg log "$LOG_FILE" \
        --argjson epoch "$now" \
        --arg notification "${DRILL_NOTIFICATION:-not_attempted}" \
        --argjson duration "$((now - START_EPOCH))" \
        --arg invocation "${DRILL_INVOCATION_ID:-}" --arg generation "$GENERATION_ROOT" \
        --argjson applications "$(printf '%s\n' "${CHECKED_NAMES[@]}" | jq -Rsc 'split("\n")|map(select(length>0))')"         --argjson bootFiles "$FLASH_ARCHIVE_FILES" --arg bootChecksum "$FLASH_CHECKSUM_STATUS"         --arg version "$SCRIPT_VERSION" --argjson nativePlex "$SQLITE_NATIVE_PLEX_USED" --argjson complete "$SQLITE_COVERAGE_COMPLETE" --argjson retry "$SQLITE_RETRY_REQUIRED" \
        --argjson passed "$DATABASES_PASSED" --argjson failed "$DATABASES_FAILED" \
        --argjson unverified "$DATABASES_UNVERIFIED" --slurpfile checks "$details_file" \
        '{name:$name,status:$status,summary:$summary,log:$log,epoch:$epoch,duration_seconds:$duration,notification:$notification,
          invocationId:$invocation,sourceGeneration:$generation,scriptVersion:$version,
          restoreCoverage:{applications:$applications,bootFiles:$bootFiles,bootChecksum:$bootChecksum,scope:"Selected archives and databases only; not a complete host restore"},
          verificationComplete:($complete and $failed==0 and ($status=="OK" or $status=="WARNING")),
          cadenceSatisfied:($failed==0 and ($retry|not) and ($status=="OK" or $status=="WARNING")),retryRecommended:$retry,
          databases:{nativePlexVerifierUsed:$nativePlex,passed:$passed,failed:$failed,unverified:$unverified,checks:$checks}}' \
        >"$tmp"
    then
        mv -f -- "$tmp" "${STATUS_DIR}/backup_restore_drill.json"
        RECEIPT_WRITTEN=1
    else
        rm -f -- "$tmp"
    fi
}

cleanup() {
    local rc=$?
    # A competing invocation owns its workspace, log and completion receipt.
    if (( DRILL_LOCK_CONFLICT == 1 ));then trap - EXIT;exit "$rc";fi
    if [[ -n "$EXTRACT_PID" ]]; then
        kill -TERM -- "-$EXTRACT_PID" 2>/dev/null || true
        wait "$EXTRACT_PID" 2>/dev/null || true
    fi
    if (( rc != 0 )); then
        if [[ "$RESULT_STATUS" == WARNING && "$WORK_PROMOTED" == 1 ]];then
            notify_unraid warning "Restore drill passed; evidence cleanup needs attention" || true
        else
            RESULT_STATUS=FAILED
            RESULT_SUMMARY="Restore checks stopped: ${RESULT_SUMMARY}; archives extracted=$ARCHIVES_EXTRACTED, database failures=$DATABASES_FAILED."
            notify_unraid alert "Restore drill failed" || true
        fi
        write_receipt "$RESULT_STATUS" "$RESULT_SUMMARY"
    fi
    if (( RECEIPT_WRITTEN == 0 )); then
        write_receipt "$RESULT_STATUS" "$RESULT_SUMMARY"
    fi
    if (( WORK_CREATED == 1 && WORK_PROMOTED == 0 )) && [[ -d "$WORK_DIR" ]]; then
        if [[ "$KEEP_FAILED_DRILL" == true ]]; then
            mv -- "$WORK_DIR" "${WORK_DIR%.partial}.failed" 2>/dev/null || true
        else
            rm -rf -- "$WORK_DIR"
        fi
    fi
    trap - EXIT
    exit "$rc"
}

latest_entry() {
    local root="$1" type="$2" pattern="$3"
    find "$root" -mindepth 1 -maxdepth 1 -type "$type" -name "$pattern" \
        ! -name '*.partial' ! -name '*.failed' \
        -printf '%T@|%p\n' 2>/dev/null |
        sort -rn |
        head -n 1 |
        cut -d'|' -f2-
}

latest_backup_boot_disk() {
    find "$FLASH_BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type f \
        \( -name '*-boot-backup-*.zip' -o -name '*-flash-backup-*.zip' \) \
        ! -name '*.partial' ! -name '*.failed' \
        -printf '%T@|%p\n' 2>/dev/null |
        sort -rn |
        head -n 1 |
        cut -d'|' -f2-
}

selected_archive() {
    local base="$1" wanted
    (( ${#APPDATA_ARCHIVE_ALLOWLIST[@]} == 0 )) && return 0
    for wanted in "${APPDATA_ARCHIVE_ALLOWLIST[@]}"; do
        [[ "$base" == "$wanted" ]] && return 0
    done
    return 1
}

validate_archive_paths() {
    local archive="$1" members="${2:-/dev/null}"
    : >"$members" || return 1
    # Validate all names and select Plex recovery members in the same read.
    # Do not inflate a large archive twice just to obtain the member list.
    tar -tzf "$archive" 2>/dev/null |
        awk -v members="$members" '
            /^\// { bad=1 }
            /(^|\/)\.\.(\/|$)/ { bad=1 }
            members!="/dev/null" && /(^|\/)Library\/Application Support\/Plex Media Server\/(Preferences.xml|Plug-in Support\/Databases\/[^\/]+\.db(-wal|-shm)?)$/ {print > members}
            END { exit bad }
        '
}

validate_zip_paths() {
    local list_file="$1"
    awk '
        {
            path=$0
            gsub(/\\/, "/", path)
            if (path ~ /^\// || path ~ /^[A-Za-z]:\// ||
                path ~ /(^|\/)\.\.(\/|$)/) bad=1
        }
        END { exit(bad ? 1 : 0) }
    ' "$list_file"
}

file_bytes() {
    stat -c '%s' "$1" 2>/dev/null || printf 0
}


prune_logs() {
    [[ ! -f "$LOG_FILE" ]] || usr_run_log_bound "$LOG_FILE" "$RUN_LOG_MAX_BYTES" || return 1
    usr_run_log_prune "$LOG_DIR/logs"
}

prune_drills() {
    local -a entries=()
    mapfile -t entries < <(
        find "$DRILL_ROOT" -mindepth 1 -maxdepth 1 -type d \
            -name 'drill_[0-9]*_[0-9]*' -printf '%f\n' 2>/dev/null |
            sort -r |
            grep -E '^drill_[0-9]{8}_[0-9]{6}$'
    )
    for ((i=MAX_SUCCESSFUL_DRILLS; i<${#entries[@]}; i++)); do
        [[ "${entries[$i]}" =~ ^drill_[0-9]{8}_[0-9]{6}$ ]] || continue
        log INFO "Pruning old restore drill: ${entries[$i]}"
        rm -rf -- "${DRILL_ROOT:?}/${entries[$i]}" || return 1
    done
}

###############################################################################
# VALIDATION AND DRILL PHASES
###############################################################################

validate_environment() {
    local command numeric
    for command in find sort tar unzip sha256sum flock awk stat grep jq realpath setsid timeout; do
        command -v "$command" >/dev/null 2>&1 || {
            log ERROR "Required command not found: $command"
            return 1
        }
    done

    [[ "$REQUIRE_FLASH_CHECKSUM" == true ||
       "$REQUIRE_FLASH_CHECKSUM" == false ]] || {
        log ERROR "REQUIRE_FLASH_CHECKSUM must be true or false"
        return 1
    }
    [[ "$CHECK_SQLITE_DATABASES" == true ||
       "$CHECK_SQLITE_DATABASES" == false ]] || {
        log ERROR "CHECK_SQLITE_DATABASES must be true or false"
        return 1
    }
    [[ "$KEEP_FAILED_DRILL" == true ||
       "$KEEP_FAILED_DRILL" == false ]] || {
        log ERROR "KEEP_FAILED_DRILL must be true or false"
        return 1
    }

    for numeric in \
        "$MAX_EXTRACT_BYTES" \
        "$MAX_APPDATA_ARCHIVES" \
        "$SQLITE_MAX_FILES" \
        "$SQLITE_MIN_SECONDS" "$SQLITE_SECONDS_PER_GIB" "$SQLITE_MAX_SECONDS" "$SQLITE_TOTAL_SECONDS" \
        "$EXTRA_FREE_MARGIN_BYTES" \
        "$MAX_SUCCESSFUL_DRILLS" \
        "$RUN_LOG_KEEP"
    do
        [[ "$numeric" =~ ^[0-9]+$ ]] || {
            log ERROR "Numeric restore-drill configuration is invalid: $numeric"
            return 1
        }
    done
    if ! [[ "$SQLITE_MIN_SECONDS" =~ ^[1-9][0-9]{0,3}$ && "$SQLITE_SECONDS_PER_GIB" =~ ^[1-9][0-9]{0,3}$ && "$SQLITE_MAX_SECONDS" =~ ^[1-9][0-9]{0,3}$ && "$SQLITE_TOTAL_SECONDS" =~ ^[1-9][0-9]{0,3}$ ]] ||
       (( SQLITE_MIN_SECONDS > SQLITE_MAX_SECONDS || SQLITE_MAX_SECONDS > 1800 || SQLITE_TOTAL_SECONDS > 3600 ));then
        log ERROR 'SQLite time limits invalid; per-database maximum must be <=1800s and total <=3600s'
        return 1
    fi
    [[ "$EXTRACT_SPACE_MULTIPLIER" =~ ^[0-9]+([.][0-9]+)?$ ]] || {
        log ERROR "EXTRACT_SPACE_MULTIPLIER must be a positive number"
        return 1
    }
    if ! [[ "$MIN_FLASH_ARCHIVE_FILES" =~ ^[0-9]+$ ]] ||
       (( MIN_FLASH_ARCHIVE_FILES < 1 )); then
        log ERROR "MIN_FLASH_ARCHIVE_FILES must be a positive integer"
        return 1
    fi

    if [[ -n "$GENERATION_ROOT" ]]; then
        APPDATA_BACKUP_ROOT="$GENERATION_ROOT/appdata"
        FLASH_BACKUP_ROOT="$GENERATION_ROOT/flash"
    fi
    [[ -d "$APPDATA_BACKUP_ROOT" ]] || {
        log ERROR "Appdata backup root unavailable: $APPDATA_BACKUP_ROOT"
        return 1
    }
    [[ -d "$FLASH_BACKUP_ROOT" ]] || {
        log ERROR "Flash backup root unavailable: $FLASH_BACKUP_ROOT"
        return 1
    }
    mountpoint -q "$VAULT_MOUNT" || return 1
    [[ ! -L "$DRILL_ROOT" && $(realpath -m -- "$DRILL_ROOT") == "$DRILL_ROOT" ]] || return 1
    [[ "$DRILL_ROOT" == "$VAULT_MOUNT"/* &&
       "$DRILL_ROOT" != "$VAULT_MOUNT/" ]] || {
        log ERROR "Unsafe DRILL_ROOT: $DRILL_ROOT"
        return 1
    }

    if [[ -n "$GENERATION_ROOT" ]]; then
        [[ "$GENERATION_ROOT" == /mnt/*/* && "${GENERATION_ROOT##*/}" =~ ^hubble-[0-9]{8}_[0-9]{6}$ &&
           -f "$GENERATION_ROOT/completed.txt" && ! -L "$GENERATION_ROOT" &&
           $(realpath -e "$GENERATION_ROOT") == "$GENERATION_ROOT" ]] || {
            log ERROR "Expected a completed canonical ISS generation"; return 1;
        }
        APPDATA_BACKUP="$GENERATION_ROOT/appdata"
        FLASH_BACKUP_ROOT="$GENERATION_ROOT/flash"
    else
        APPDATA_BACKUP="$(latest_entry "$APPDATA_BACKUP_ROOT" d 'backup_[0-9]*_[0-9]*')"
    fi
    FLASH_BACKUP="$(latest_backup_boot_disk)"
    [[ -n "$APPDATA_BACKUP" ]] || {
        log ERROR "No successful appdata backup generation found"
        return 1
    }
    [[ -n "$FLASH_BACKUP" ]] || {
        log ERROR "No boot-device ZIP backup found"
        return 1
    }
}

# A selected archive is checked against the original producer manifest. Hashes
# are not re-created as a new baseline. Manifest checksum must name only itself.
select_appdata_archives() {
    local effective_count=$MAX_APPDATA_ARCHIVES
    ((effective_count==0)) || effective_count=$(sd_pressure_workers "$effective_count")
    local raw bytes hash name count expected i start j
    local -a names=() sizes=() hashes=() raws=()
    [[ -f "$APPDATA_BACKUP/backup_manifest.tsv" && ! -L "$APPDATA_BACKUP/backup_manifest.tsv" &&
       -f "$APPDATA_BACKUP/backup_manifest.tsv.sha256" ]] || return 1
    [[ $(wc -l <"$APPDATA_BACKUP/backup_manifest.tsv.sha256") == 1 ]] || return 1
    hash=$(awk '{print $1}' "$APPDATA_BACKUP/backup_manifest.tsv.sha256")
    [[ "$hash" =~ ^[a-f0-9]{64}$ &&
       $(sha256sum "$APPDATA_BACKUP/backup_manifest.tsv" | awk '{print $1}') == "$hash" ]] || return 1
    expected=$(sed -n 's/^# archive_count=//p' "$APPDATA_BACKUP/backup_manifest.tsv")
    [[ "$expected" =~ ^[1-9][0-9]*$ ]] || return 1
    while IFS=$'\t' read -r raw bytes hash name; do
        [[ "$raw" == \#* ]] && continue
        [[ "$raw" =~ ^[0-9]+$ && "$bytes" =~ ^[0-9]+$ && "$hash" =~ ^[a-f0-9]{64}$ &&
           "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ &&
           -f "$APPDATA_BACKUP/$name.tar.gz" && ! -L "$APPDATA_BACKUP/$name.tar.gz" ]] || return 1
        # Reject duplicates, which could hide a missing archive behind the count.
        for i in "${names[@]}"; do [[ "$i" != "$name" ]] || return 1; done
        names+=("$name"); sizes+=("$bytes"); hashes+=("$hash"); raws+=("$raw")
    done <"$APPDATA_BACKUP/backup_manifest.tsv"
    count=${#names[@]}
    (( count == expected )) || return 1
    # Evidence-based ordering survives missed weeks and changing app inventories.
    local ordering="$LOG_DIR/.archive-order.$$" coverage="$LOG_DIR/receipts/restore-coverage.json" rows="$LOG_DIR/.archive-rows.$$" rank
    [[ -f "$coverage" ]] || printf '{"schema":1,"archives":{}}' >"$coverage"
    : >"$rows"
    for ((i=0;i<count;i++));do jq -nc --arg name "${names[$i]}" --arg hash "${hashes[$i]}" --argjson index "$i" '{name:$name,hash:$hash,index:$index}' >>"$rows";done
    jq -sr --slurpfile coverage "$coverage" --argjson now "$(date +%s)" '
      sort_by(. as $r|($coverage[0].archives[$r.name] // {}) as $old |
        (if (["sonarr","radarr","pihole","plex-media","plex-media-server"]|index($r.name))!=null then 21 else 90 end) as $days |
        [if ($old.verifiedAt // 0)==0 or $old.databaseVerificationComplete==false then 0 else 1 end, -(($now-($old.verifiedAt // 0))/($days*86400)), if $old.sha256!=$r.hash then 0 else 1 end,.name])|.[].index' "$rows" >"$ordering" || return 1
    local -a priority=();mapfile -t priority <"$ordering";rm -f "$rows" "$ordering"
    start=0
    for ((j=0; j<count; j++)); do
        i=${priority[$j]}
        selected_archive "${names[$i]}" || continue
        if (( ${raws[$i]} > MAX_EXTRACT_BYTES || ${sizes[$i]} > MAX_EXTRACT_BYTES )) || { (( ${raws[$i]}==0 )) && [[ "${names[$i]}" == plex-media-server || "${names[$i]}" == plex-media ]]; }; then
            if [[ "${names[$i]}" == plex-media-server || "${names[$i]}" == plex-media ]];then
                PLEX_SELECTIVE["${names[$i]}"]=true
                log INFO "Plex archive exceeds full-extraction budget; checking databases/preferences selectively: ${names[$i]}"
            else
            ARCHIVES_SKIPPED=$((ARCHIVES_SKIPPED+1))
            SKIPPED_NAMES+=("${names[$i]} (estimated expanded size exceeds budget)")
            log INFO "Outside bounded drill scope: ${names[$i]}; recorded raw size exceeds $(human_bytes "$MAX_EXTRACT_BYTES") budget"
            continue
            fi
        fi
        if (( effective_count > 0 && ${#SELECTED_NAMES[@]} >= effective_count )); then continue; fi
        SELECTED_NAMES+=("${names[$i]}"); SELECTED_BYTES+=("${sizes[$i]}")
        SELECTED_HASHES+=("${hashes[$i]}"); SELECTED_RAW+=("${raws[$i]}")
    done
    (( ${#SELECTED_NAMES[@]} > 0 ))
}

check_free_space() {
    local available required=0 raw
    for raw in "${SELECTED_RAW[@]}"; do (( raw <= required )) || required=$raw; done
    # One appdata archive is extracted at a time. The larger compressed-size
    # estimate is a fallback; recorded raw sizes can be stale, so runtime checks
    # remain mandatory during extraction.
    local compressed
    for compressed in "${SELECTED_BYTES[@]}"; do
        raw=$(awk -v b="$compressed" -v m="$EXTRACT_SPACE_MULTIPLIER" 'BEGIN {printf "%.0f",b*m}')
        (( raw <= required )) || required=$raw
    done
    (( required <= MAX_EXTRACT_BYTES )) || required=$MAX_EXTRACT_BYTES
    required=$((required + EXTRA_FREE_MARGIN_BYTES + $(file_bytes "$FLASH_BACKUP")))
    available=$(df -B1 --output=avail "$DRILL_ROOT" | awk 'NR==2 {print $1}')
    [[ "$available" =~ ^[0-9]+$ ]] || return 1
    log INFO "Selected ${#SELECTED_NAMES[@]} appdata archives; available=$(human_bytes "$available"), required=$(human_bytes "$required")"
    (( available >= required ))
}

bounded_extract() {
    local archive="$1" destination="$2" available used rc=0
    mkdir -p -- "$destination" || return 1
    # GNU tar rejects traversal and extraction through symlink parents. Keep-old
    # also refuses duplicate/overlapping entries. Each archive gets a fresh root.
    local -a extract_command
    if [[ "$archive" == *.zip ]]; then
        extract_command=(unzip -q "$archive" -d "$destination")
    else
        extract_command=(tar -xzf "$archive" -C "$destination" --no-same-owner
            --no-same-permissions --keep-old-files --delay-directory-restore)
    fi
    if [[ -n "${PLEX_EXTRACT_MEMBERS:-}" && "$archive" != *.zip ]];then
        extract_command+=(--verbatim-files-from -T "$PLEX_EXTRACT_MEMBERS")
    fi
    setsid timeout --signal=TERM --kill-after=10 3600 "${extract_command[@]}" \
        >"$WORK_DIR/extraction.stdout" 2>"$WORK_DIR/extraction.stderr" &
    EXTRACT_PID=$!
    while kill -0 "$EXTRACT_PID" 2>/dev/null; do
        available=$(df -B1 --output=avail "$DRILL_ROOT" | awk 'NR==2 {print $1}')
        used=$(du -sb "$destination" | awk '{print $1}')
        if ! [[ "$available" =~ ^[0-9]+$ && "$used" =~ ^[0-9]+$ ]] ||
           (( available < EXTRA_FREE_MARGIN_BYTES || used > MAX_EXTRACT_BYTES )); then
            log ERROR "Extraction stopped: free-space reserve or expanded-size budget exceeded"
            kill -TERM -- "-$EXTRACT_PID" 2>/dev/null || true
            wait "$EXTRACT_PID" 2>/dev/null || true
            EXTRACT_PID=""; return 1
        fi
        sleep 1
    done
    wait "$EXTRACT_PID" || rc=$?
    EXTRACT_PID=""
    if (( rc != 0 )); then tail -n 12 "$WORK_DIR/extraction.stderr"; return "$rc"; fi
    used=$(du -sb "$destination" | awk '{print $1}')
    available=$(df -B1 --output=avail "$DRILL_ROOT" | awk 'NR==2 {print $1}')
    (( used <= MAX_EXTRACT_BYTES && available >= EXTRA_FREE_MARGIN_BYTES ))
}

# SECTION: Appdata restore sample
# Extract selected archives into isolated staging and check contents.
drill_appdata() {
    local i name archive hash unit_started estimate deadline=$(( $(date +%s)+${DRILL_ADMISSION_SECONDS:-5400} ))
    mkdir -p -- "$WORK_DIR/appdata" || return 1
    for ((i=0; i<${#SELECTED_NAMES[@]}; i++)); do
        name="${SELECTED_NAMES[$i]}"
        estimate=$(sd_allowance "restore/$name" 300 30 3600)
        if (( $(date +%s)+estimate>deadline ));then
            ARCHIVES_SKIPPED=$((ARCHIVES_SKIPPED+1));DRILL_WARNINGS=$((DRILL_WARNINGS+1));SKIPPED_NAMES+=("$name (work-admission budget)")
            log INFO "Restore sample deferred before starting $name; current payload and all validation rules preserved";continue
        fi
        unit_started=$(date +%s)
        archive="$APPDATA_BACKUP/$name.tar.gz"
        RESULT_SUMMARY="Checking appdata archive $name"
        [[ $(file_bytes "$archive") == "${SELECTED_BYTES[$i]}" ]] || return 1
        hash=$(sha256sum "$archive" | awk '{print $1}') || return 1
        [[ "$hash" == "${SELECTED_HASHES[$i]}" ]] || { log ERROR "Producer checksum mismatch: $name"; return 1; }
        local members=/dev/null
        if [[ "${PLEX_SELECTIVE[$name]:-false}" == true ]];then members="$WORK_DIR/plex-members.list";fi
        validate_archive_paths "$archive" "$members" || { log ERROR "Unsafe/unreadable tar: $name"; return 1; }
        if [[ "${PLEX_SELECTIVE[$name]:-false}" == true ]];then
            [[ -s "$members" ]] && grep -q '/Preferences.xml$' "$members" && grep -Eq '/Plug-in Support/Databases/[^/]+\.db$' "$members" || { log ERROR "Plex database/preferences restore members missing: $name";return 1; }
            PLEX_EXTRACT_MEMBERS="$members" bounded_extract "$archive" "$WORK_DIR/appdata/$name" || return 1
            SELECTIVE_CHECKED+=("$name")
        else bounded_extract "$archive" "$WORK_DIR/appdata/$name" || return 1;fi
        ARCHIVES_CHECKED=$((ARCHIVES_CHECKED+1)); ARCHIVES_EXTRACTED=$((ARCHIVES_EXTRACTED+1))
        EXTRACTED_BASE="$WORK_DIR/appdata/$name"
        local before_unverified=$DATABASES_UNVERIFIED before_warnings=$DRILL_WARNINGS
        check_sqlite_databases || return 1
        CHECKED_NAMES+=("$name")
        local coverage="$LOG_DIR/receipts/restore-coverage.json" coverage_tmp="$WORK_DIR/restore-coverage.tmp"
        [[ -f "$coverage" ]] || printf '{"schema":1,"archives":{}}' >"$coverage"
        jq --arg name "$name" --arg hash "$hash" --arg scope "$( [[ "${PLEX_SELECTIVE[$name]:-false}" == true ]] && printf databases_and_preferences || printf full_archive )" --argjson dbComplete "$( [[ "$CHECK_SQLITE_DATABASES" == true && $DATABASES_UNVERIFIED == "$before_unverified" && $DRILL_WARNINGS == "$before_warnings" ]] && printf true || printf false )" --argjson at "$(date +%s)" '.archives[$name]=((.archives[$name] // {})+{extractedAt:$at,sha256:$hash,scope:$scope,databaseVerificationComplete:$dbComplete}|if $dbComplete then .verifiedAt=$at | if $scope=="full_archive" then .lastFullRestoreAt=$at else .lastCriticalFilesRestoreAt=$at end else . end)' "$coverage" >"$coverage_tmp" && mv "$coverage_tmp" "$coverage" || return 1
        printf '%s  %s.tar.gz\n' "$hash" "$name" >>"$WORK_DIR/archive-sha256.txt"
        rm -rf -- "$WORK_DIR/appdata/$name" || return 1
        sd_record_timing "restore/$name" "$(( $(date +%s)-unit_started ))" 0 || true
        log INFO "Restored and checked $name; temporary payload removed"
    done
}

# Syntax/schema checks only: never execute restored scripts/templates.
CONTROL_SCRIPTS_CHECKED=0
CONTROL_TEMPLATES_CHECKED=0
RECOVERY_CHECK_RESULT="not checked"
drill_control_plane() {
    local config="$1" file schedule entry frequency script normalized
    if [[ ! -f "$config/docker.cfg" ]]; then
        log WARN 'Docker configuration absent from control-plane copy'; DRILL_WARNINGS=$((DRILL_WARNINGS+1))
    fi
    if [[ -d "$config/plugins/dockerMan/templates-user" ]]; then
        while IFS= read -r -d '' file; do
            if command -v php >/dev/null 2>&1; then
                php -r '
                  $s=file_get_contents($argv[1]);
                  if (preg_match("/<!DOCTYPE|<!ENTITY/i",$s)) exit(1);
                  libxml_use_internal_errors(true);
                  $x=simplexml_load_string($s,"SimpleXMLElement",LIBXML_NONET);
                  exit($x!==false && $x->getName()==="Container" && trim((string)$x->Name)!=="" && trim((string)$x->Repository)!=="" ? 0:1);
                ' "$file" >/dev/null 2>&1 || { log ERROR "Invalid Docker template: ${file##*/}"; return 1; }
                CONTROL_TEMPLATES_CHECKED=$((CONTROL_TEMPLATES_CHECKED+1))
            else
                log WARN 'PHP unavailable; Docker XML syntax not verified'; DRILL_WARNINGS=$((DRILL_WARNINGS+1)); break
            fi
        done < <(find "$config/plugins/dockerMan/templates-user" -type f -name '*.xml' -print0)
    else
        log WARN 'Docker templates absent from control-plane copy'; DRILL_WARNINGS=$((DRILL_WARNINGS+1))
    fi
    if [[ -d "$config/plugins/user.scripts/scripts" ]]; then
        while IFS= read -r -d '' file; do
            normalized="$WORK_DIR/control-script.tmp"
            tr -d '\r' <"$file" >"$normalized" || return 1
            IFS= read -r script <"$normalized" || true
            case "$script" in
                '#!'*bash*|'#!'*'/sh'|'') bash -n "$normalized" >/dev/null 2>&1 || { log ERROR "User Script syntax failed: ${file%/script}"; return 1; }; CONTROL_SCRIPTS_CHECKED=$((CONTROL_SCRIPTS_CHECKED+1));;
                '#!'*) log WARN "Non-shell User Script not syntax-tested: ${file%/script}"; DRILL_WARNINGS=$((DRILL_WARNINGS+1));;
                *) bash -n "$normalized" >/dev/null 2>&1 || return 1; CONTROL_SCRIPTS_CHECKED=$((CONTROL_SCRIPTS_CHECKED+1));;
            esac
            rm -f "$normalized"
        done < <(find "$config/plugins/user.scripts/scripts" -type f -name script -print0)
    else
        log WARN 'User Scripts absent from control-plane copy'; DRILL_WARNINGS=$((DRILL_WARNINGS+1))
    fi
    schedule="$config/plugins/user.scripts/schedule.json"
    if [[ -f "$schedule" ]]; then
        local catalog="$WORK_DIR/restored-script-catalog.json"
        usr_scripts_catalog "$schedule" "$config/plugins/user.scripts/scripts" snapshot >"$catalog" || { log ERROR 'Saved User Scripts schedule/inventory invalid';return 1; }
        while IFS= read -r entry;do
          script=$(jq -r .path <<<"$entry");frequency=$(jq -r .frequency <<<"$entry")
          [[ $(jq -r .enabled <<<"$entry") == true ]] || continue
          [[ $(jq -r .present <<<"$entry") == true ]] || { log ERROR "Saved active schedule has no matching payload: $script; snapshot consistency failed";return 1; }
          if [[ "$frequency" == custom && ! -s "$config/plugins/user.scripts/customSchedule.cron" ]];then log WARN 'Custom schedule present without customSchedule.cron';DRILL_WARNINGS=$((DRILL_WARNINGS+1));fi
        done < <(jq -c '.jobs[]' "$catalog")
    else
        log WARN 'User Scripts schedule absent from control-plane copy'; DRILL_WARNINGS=$((DRILL_WARNINGS+1))
    fi
}

drill_recovery_bundle() {
    local root="${RECOVERY_BUNDLE_ROOT:-/mnt/vault/backup/operations_state/recovery}" file line hash rel count=0 expected
    [[ -z "$GENERATION_ROOT" ]] || root="$GENERATION_ROOT/operations_state/recovery"
    if [[ ! -d "$root" ]]; then
        RECOVERY_CHECK_RESULT="absent; older backup has no recovery bundle"
        log WARN "$RECOVERY_CHECK_RESULT"; DRILL_WARNINGS=$((DRILL_WARNINGS+1)); return 0
    fi
    [[ ! -L "$root" && $(realpath -e "$root") == "$root" && -f "$root/SHA256SUMS" ]] || return 1
    [[ -z $(find "$root" -type l -print -quit) ]] || return 1
    : >"$WORK_DIR/recovery-checked-paths.txt" || return 1
    # Check each path before hashing. Do not trust checksum-file path arguments.
    while IFS= read -r line; do
        hash=${line%% *}; rel=${line#*  }
        [[ "$hash" =~ ^[a-f0-9]{64}$ && "$rel" == ./* && "$rel" != *'/../'* && "$rel" != */.. && "$rel" != *'/./'* && "$rel" != ./SHA256SUMS ]] || return 1
        [[ -f "$root/$rel" && $(realpath -e "$root/$rel") == "$root/${rel#./}" ]] || return 1
        [[ $(sha256sum "$root/$rel" | awk '{print $1}') == "$hash" ]] || { log ERROR 'Recovery bundle checksum mismatch'; return 1; }
        printf '%s\n' "$rel" >>"$WORK_DIR/recovery-checked-paths.txt"
        count=$((count+1))
    done <"$root/SHA256SUMS"
    expected=$(find "$root" -type f ! -path "$root/SHA256SUMS" | wc -l)
    [[ "$count" -eq "$expected" && $(sort -u "$WORK_DIR/recovery-checked-paths.txt" | wc -l) -eq "$count" ]] || return 1
    jq -e '.schema==1 and (.containerCount|type=="number") and (.runtimeStatus=="complete" or .runtimeStatus=="partial" or .runtimeStatus=="unavailable")' "$root/inventory.json" >/dev/null || return 1
    for file in containers images networks volumes files policies coverage; do
        jq -e 'type=="array"' "$root/$file.json" >/dev/null || return 1
    done
    [[ $(jq length "$root/containers.json") -eq $(jq .containerCount "$root/inventory.json") ]] || return 1
    RECOVERY_CHECK_RESULT="SHA-256 verified $count recovery files; runtime=$(jq -r .runtimeStatus "$root/inventory.json"); named-volume mounts=$(jq .namedVolumeMounts "$root/inventory.json")"
    if [[ $(jq -r .runtimeStatus "$root/inventory.json") != complete ]] || (( $(jq .namedVolumeMounts "$root/inventory.json") > 0 )); then
        log WARN "$RECOVERY_CHECK_RESULT"; DRILL_WARNINGS=$((DRILL_WARNINGS+1))
    fi
    drill_control_plane "$root/boot-config/config" || return 1
    log INFO "$RECOVERY_CHECK_RESULT"
}

drill_flash() {
    FLASH_DRILL_COMPLETED=0
    local required found checksum_file checksum_name expected_hash actual_hash list_file
    log INFO "Testing boot-device backup: $FLASH_BACKUP"

    checksum_file="${FLASH_BACKUP}.sha256"
    if [[ -f "$checksum_file" ]]; then
        expected_hash=$(awk 'NR==1 {print $1}' "$checksum_file")
        checksum_name=$(sed -n '1s/^[^ ]*  //p' "$checksum_file")
        actual_hash=$(sha256sum "$FLASH_BACKUP" | awk '{print $1}') || return 1
        if [[ $(wc -l <"$checksum_file") != 1 ||
              "$checksum_name" != "${FLASH_BACKUP##*/}" ||
              ! "$expected_hash" =~ ^[a-f0-9]{64}$ || "$actual_hash" != "$expected_hash" ]]; then
            FLASH_CHECKSUM_STATUS="FAILED"
            log ERROR "Boot-device SHA-256 verification failed: $checksum_file"
            return 1
        fi
        FLASH_CHECKSUM_STATUS="VERIFIED"
        log INFO "Boot-device SHA-256 verification passed"
    elif [[ "$REQUIRE_FLASH_CHECKSUM" == true ]]; then
        FLASH_CHECKSUM_STATUS="MISSING"
        log ERROR "Boot-device checksum sidecar is missing: $checksum_file"
        return 1
    else
        FLASH_CHECKSUM_STATUS="MISSING_ALLOWED"
        log WARN "Boot-device checksum sidecar is missing; continuing by configuration"
    fi

    mkdir -p -- "$WORK_DIR/flash" || return 1

    list_file="$WORK_DIR/flash-archive-list.txt"
    unzip -Z1 "$FLASH_BACKUP" >"$list_file" || {
        log ERROR "Boot-device ZIP listing failed"
        return 1
    }
    validate_zip_paths "$list_file" || {
        log ERROR "Boot-device ZIP contains an unsafe path"
        return 1
    }

    FLASH_ARCHIVE_FILES=$(
        awk 'substr($0, length($0), 1) != "/" {count++}
             END {print count+0}' "$list_file"
    )
    [[ "$FLASH_ARCHIVE_FILES" =~ ^[0-9]+$ ]] || FLASH_ARCHIVE_FILES=0
    if (( FLASH_ARCHIVE_FILES < MIN_FLASH_ARCHIVE_FILES )); then
        log ERROR "Boot-device ZIP contains only $FLASH_ARCHIVE_FILES files; minimum is $MIN_FLASH_ARCHIVE_FILES"
        return 1
    fi

    bounded_extract "$FLASH_BACKUP" "$WORK_DIR/flash" || return 1
    # Extraction validated ZIP CRC; the sidecar was already hashed above.
    printf '%s\n' "$FLASH_CHECKSUM_STATUS $FLASH_BACKUP" >>"$WORK_DIR/archive-sha256.txt" || return 1

    found=$(find "$WORK_DIR/flash" -type d -name config -print -quit)
    [[ -n "$found" ]] || { log ERROR "Boot backup has no config directory"; return 1; }
    for required in super.dat ident.cfg; do
        found="$(
            find "$WORK_DIR/flash" -type f -path "*/config/$required" \
                -print -quit 2>/dev/null
        )"
        [[ -n "$found" ]] || {
            log WARN "Boot backup lacks recommended legacy path: $required; review this OS/storage layout"
            DRILL_WARNINGS=$((DRILL_WARNINGS+1))
        }
    done

    drill_control_plane "$(find "$WORK_DIR/flash" -type d -name config -print -quit)" || return 1
    log INFO "Boot-device restore verified $FLASH_ARCHIVE_FILES files"
    rm -rf -- "$WORK_DIR/flash" || return 1
    FLASH_DRILL_COMPLETED=1
}

sqlite_record_check() {
    local path="$1" status="$2" reason="$3" bytes="$4" elapsed="$5" allowance="$6" rc="$7" evidence="$8"
    SQLITE_LAST_REASON="$path: $reason (exit=$rc, ${elapsed}s/${allowance}s)"
    SQLITE_DETAILS_FILE="$WORK_DIR/sqlite-checks.jsonl"
    jq -nc --arg path "$path" --arg status "$status" --arg reason "$reason" --arg evidence "${evidence:0:1000}" \
      --argjson bytes "$bytes" --argjson elapsed "$elapsed" --argjson allowance "$allowance" --argjson rc "$rc" \
      '{path:$path,status:$status,reason:$reason,bytes:$bytes,elapsedSeconds:$elapsed,timeoutSeconds:$allowance,exitCode:$rc,evidence:$evidence}' \
      >>"$SQLITE_DETAILS_FILE" || return 1
    if [[ "$status" != PASSED && ${#SQLITE_ATTENTION_SUMMARY} -lt 2000 ]];then
        SQLITE_ATTENTION_SUMMARY+=" $SQLITE_LAST_REASON."
    fi
    case "$status" in
      PASSED) DATABASES_PASSED=$((DATABASES_PASSED+1)); log INFO "SQLite check passed: $SQLITE_LAST_REASON";;
      FAILED) DATABASES_FAILED=$((DATABASES_FAILED+1)); log ERROR "SQLite check failed: $SQLITE_LAST_REASON; ${evidence:0:1000}";;
      *) DATABASES_UNVERIFIED=$((DATABASES_UNVERIFIED+1)); SQLITE_COVERAGE_COMPLETE=false
         [[ "$reason" == 'SQLite build lacks application tokenizer/extension' ]] || SQLITE_RETRY_REQUIRED=true
         DRILL_WARNINGS=$((DRILL_WARNINGS+1)); log WARN "SQLite check unverified: $SQLITE_LAST_REASON; ${evidence:0:1000}";;
    esac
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

# SECTION: Database verification
# Use compatible SQLite/Plex tooling; unsupported checks remain unverified.
check_sqlite_databases() {
    local database result diagnostic checked=0 bytes allowance remaining started elapsed rc status reason path
    local plex_bundle="${PLEX_SQLITE_BUNDLE:-$WORK_DIR/plex-sqlite-runtime}" plex_ready=false
    local -a checker
    if [[ -n "${PLEX_SQLITE_BUNDLE:-}" ]];then
        plex_sqlite_bundle_valid "$plex_bundle" && plex_ready=true
    elif command -v docker >/dev/null 2>&1;then
        plex_sqlite_prepare_bundle "$plex_bundle" && plex_ready=true
    fi
    if [[ "$CHECK_SQLITE_DATABASES" != true ]];then SQLITE_COVERAGE_COMPLETE=false;return 0;fi
    if ! command -v sqlite3 >/dev/null 2>&1; then
        SQLITE_COVERAGE_COMPLETE=false;SQLITE_RETRY_REQUIRED=true
        log WARN "sqlite3 is unavailable; database checks NOT verified"
        DRILL_WARNINGS=$((DRILL_WARNINGS+1)); return 0
    fi
    while IFS= read -r -d '' database; do
        if (( checked >= SQLITE_MAX_FILES )); then
            SQLITE_COVERAGE_COMPLETE=false;SQLITE_RETRY_REQUIRED=true
            log WARN "SQLite check limit reached: $SQLITE_MAX_FILES; remaining databases NOT verified"
            DRILL_WARNINGS=$((DRILL_WARNINGS+1)); break
        fi
        path=${database#"$WORK_DIR/appdata/"}
        bytes=$(file_bytes "$database")
        if ! dd if="$database" bs=15 count=1 status=none 2>/dev/null | grep -q '^SQLite format 3';then
            if [[ "$database" == */Plug-in\ Support/Databases/com.plexapp.plugins.library*.db ]];then
                sqlite_record_check "$path" FAILED 'Required Plex SQLite header invalid' "$bytes" 0 0 0 '' || return 1
            fi
            continue
        fi
        checked=$((checked+1)); DATABASES_CHECKED=$((DATABASES_CHECKED+1))
        remaining=$((SQLITE_TOTAL_SECONDS-SQLITE_ELAPSED_SECONDS))
        if ((remaining<=0));then
            sqlite_record_check "$path" UNVERIFIED 'Total SQLite time budget exhausted; no integrity conclusion' "$bytes" 0 0 124 '' || return 1
            continue
        fi
        allowance=$((SQLITE_MIN_SECONDS+(bytes*SQLITE_SECONDS_PER_GIB+1073741823)/1073741824))
        ((allowance<=SQLITE_MAX_SECONDS)) || allowance=$SQLITE_MAX_SECONDS
        ((allowance<=remaining)) || allowance=$remaining
        log INFO "Checking extracted SQLite database: $path; bytes=$bytes; allowance=${allowance}s"
        checker=(sqlite3)
        if [[ "$database" == */Plug-in\ Support/Databases/com.plexapp.plugins.library*.db ]];then
          if [[ "$plex_ready" == true ]];then
            SQLITE_NATIVE_PLEX_USED=true
            checker=(env LD_LIBRARY_PATH="$plex_bundle/lib" LD_LOADER_PATH="$plex_bundle/lib/ld-musl-x86_64.so.1" "$plex_bundle/Plex SQLite")
            log INFO "Plex database verifier: checksum-verified native Plex SQLite runtime; isolated restored copy"
          else
            sqlite_record_check "$path" UNVERIFIED 'Native Plex SQLite runtime unavailable/incompatible; no generic-engine verification claim' "$bytes" 0 0 0 '' || return 1
            continue
          fi
        fi
        started=$(date +%s);rc=0
        timeout --signal=TERM --kill-after=5 "$allowance" "${checker[@]}" -batch -noheader -list -init /dev/null -readonly "$database" 'PRAGMA quick_check;' \
          >"$WORK_DIR/sqlite.stdout" 2>"$WORK_DIR/sqlite.stderr" || rc=$?
        elapsed=$(( $(date +%s)-started ));SQLITE_ELAPSED_SECONDS=$((SQLITE_ELAPSED_SECONDS+elapsed))
        result=$(head -c 4096 "$WORK_DIR/sqlite.stdout");diagnostic=$(head -c 4096 "$WORK_DIR/sqlite.stderr")
        status=UNVERIFIED;reason='SQLite execution incomplete; no integrity conclusion'
        if ((rc==124 || rc==137 || rc==143));then reason='SQLite time limit/interruption; no integrity conclusion'
        elif [[ "$result $diagnostic" == *'no such collation'* || "$result $diagnostic" == *'no such function'* || "$result $diagnostic" == *'unknown tokenizer'* ]];then reason='SQLite build lacks application tokenizer/extension'
        elif ((rc==0)) && [[ "$result" == ok && ! -s "$WORK_DIR/sqlite.stderr" ]];then status=PASSED;reason='quick_check returned ok'
        elif [[ "$result $diagnostic" == *'database disk image is malformed'* || "$result $diagnostic" == *'file is not a database'* ]] || { ((rc==0)) && [[ -n "$result" && "$result" != ok ]]; };then
            status=FAILED;reason='SQLite reported integrity errors'
        fi
        sqlite_record_check "$path" "$status" "$reason" "$bytes" "$elapsed" "$allowance" "$rc" "$result $diagnostic" || return 1
        if [[ "$status" == FAILED ]];then RESULT_SUMMARY="SQLite integrity error: $SQLITE_LAST_REASON";fi
    done < <(find "${EXTRACTED_BASE:-$WORK_DIR/appdata}" -type f \
        \( -iname '*.db' -o -iname '*.sqlite' -o -iname '*.sqlite3' \) -print0 2>/dev/null)
    (( DATABASES_FAILED == 0 ))
}

promote_drill() {
    {
        printf 'script_version=%s\n' "$SCRIPT_VERSION"
        printf 'completed=%s\n' "$(date -Iseconds)"
        printf 'backup_cache_appdata=%s\n' "$APPDATA_BACKUP"
        printf 'backup_boot_disk=%s\n' "$FLASH_BACKUP"
        printf 'flash_checksum_status=%s\n' "$FLASH_CHECKSUM_STATUS"
        printf 'flash_archive_files=%s\n' "$FLASH_ARCHIVE_FILES"
        printf 'archives_extracted=%s\n' "$ARCHIVES_EXTRACTED"
        printf 'databases_checked=%s\n' "$DATABASES_CHECKED"
        printf 'scope=rotating bounded selection; no service startup or boot test\n'
        printf 'checked_archive=%s\n' "${CHECKED_NAMES[@]}"
        printf 'not_extracted=%s\n' "${SKIPPED_NAMES[@]}"
    } >"$WORK_DIR/result.txt" || return 1

    mv -- "$WORK_DIR" "$FINAL_DIR" || return 1
    WORK_PROMOTED=1
}

###############################################################################
# MAIN
###############################################################################

# BEGIN MEDIA MIRROR DRILL
# shellcheck shell=bash
# Media mirror drill mode. Parent backup owns waking, ISS lease and notifications.
# No writes to either library. Only the unique local staging tree is removed.
md_validate_plan() {
    [[ -f "$1" && ! -L "$1" && $(stat -c %s "$1") -le 65536 ]] || return 1
    jq -e '
      .schema==1 and (.run|test("^[a-zA-Z0-9_-]{1,80}$")) and
      (.remote|test("^[a-zA-Z0-9_.-]+@[a-zA-Z0-9_.-]+$")) and
      (.lease|test("^[a-zA-Z0-9_-]+$")) and
      ([.maxBytes,.maxFiles,.seconds]|all(type=="number" and floor==.)) and
      .maxBytes>0 and .maxBytes<=34359738368 and .maxFiles>0 and .maxFiles<=4 and
      .seconds>=30 and .seconds<=1800 and
      (.sshOptions|type=="array" and length<=40 and all(.[];type=="string" and length<1024 and (contains("\u0000")|not))) and
      (.jobs|type=="array" and length<=4 and all(.[];
        [.source,.destination]|all(type=="string" and startswith("/mnt/") and
          (test("[\u0000-\u001f]")|not) and (split("/")|all(.!=".." and .!=".")))))' "$1" >/dev/null
}

md_add_detail() {
    detail=$(jq -c --arg path "$1" --arg status "$2" --argjson bytes "${3:-0}" \
      '.+[{source:$path,status:$status,bytes:$bytes}]' <<<"$detail")
}

md_sample_worker() {
    local plan=$1 work=$2 result=$3 remote lease rsh lease_q root dest library path rel before after digest restored size key seen available
    local bytes=0 attempted_bytes=0 attempted_files=0 space_limited=0 verified=0 failures=0 raced=0 candidates=0 source_json candidate_json='[]' detail='[]' row dest_file remote_real sum_file coverage='{}' status reason
    local -a options=() search_roots=()
    md_validate_plan "$plan" || return 1
    remote=$(jq -r .remote "$plan");lease=$(jq -r .lease "$plan")
    mapfile -d '' -t options < <(jq -j '.sshOptions[]+"\u0000"' "$plan")
    printf -v rsh '%q ' ssh "${options[@]}"
    printf -v lease_q '%q' "$lease"
    if [[ -f "$LOG_DIR/receipts/media-coverage.json" ]];then
        coverage=$(jq -ce 'select(type=="object")' "$LOG_DIR/receipts/media-coverage.json") || return 1
    fi
    while IFS= read -r row;do
        root=$(jq -r .source <<<"$row");dest=$(jq -r .destination <<<"$row")
        [[ -d "$root" && ! -L "$root" && $(realpath -e "$root") == "$root" ]] || return 1
        for library in movies series;do
            [[ -d "$root/$library" && ! -L "$root/$library" ]] || continue
            # Randomly choose up to eight title directories without walking the
            # full library. Include flat files; rotate least-recent coverage within
            # this bounded window, balancing movies and series below.
            search_roots=()
            timeout --kill-after=2 15 find "$root/$library" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null |
              sort -z -R | head -z -n 8 >"$work/title-roots" || true
            mapfile -d '' -t search_roots <"$work/title-roots"
            timeout --kill-after=2 15 find "$root/$library" -maxdepth 1 -type f \
              \( -iname '*.mkv' -o -iname '*.mp4' -o -iname '*.avi' -o -iname '*.m4v' -o -iname '*.ts' \) -size +0c -size -"$(jq -r '.maxBytes+1' "$plan")"c -print0 >"$work/flat" 2>/dev/null || true
            if ((${#search_roots[@]}>0));then
                timeout --kill-after=2 15 find "${search_roots[@]}" -type f \
              \( -iname '*.mkv' -o -iname '*.mp4' -o -iname '*.avi' -o -iname '*.m4v' -o -iname '*.ts' \) \
              -size +0c -size -"$(jq -r '.maxBytes+1' "$plan")"c -print0 2>"$work/discovery.err" |
              head -z -n 256 >"$work/nested" || true
            else : >"$work/nested";fi
            cat "$work/flat" "$work/nested" | head -z -n 256 >"$work/candidates" || true
            # A bounded traversal may stop early: sample coverage is never a catalogue claim.
            while IFS= read -r -d '' path;do
                [[ $(realpath -e "$path") == "$path" ]] || continue
                rel=${path#"$root/"};key=$(printf '%s\0%s' "$root" "$rel" | sha256sum);key=${key%% *}
                seen=$(jq -r --arg k "$key" '.[$k] // 0' <<<"$coverage")
                candidate_json=$(jq -c --arg path "$path" --arg dest "$dest/$rel" --arg key "$key" --arg library "$library" --argjson seen "$seen" \
                  '.+[{path:$path,dest:$dest,key:$key,seen:$seen,library:$library}]' <<<"$candidate_json") || return 1
            done <"$work/candidates"
        done
    done < <(jq -c '.jobs[]' "$plan")
    candidates=$(jq length <<<"$candidate_json")
    while IFS= read -r row;do
        ((attempted_files<$(jq -r .maxFiles "$plan"))) || break
        path=$(jq -r .path <<<"$row");dest_file=$(jq -r .dest <<<"$row");key=$(jq -r .key <<<"$row")
        before=$(stat -c '%d:%i:%s:%y:%z' -- "$path") || { raced=$((raced+1));md_add_detail "$path" SOURCE_CHANGED;continue; }
        size=$(stat -c %s -- "$path") || continue
        ((attempted_bytes+size<=$(jq -r .maxBytes "$plan"))) || continue
        available=$(df -B1 --output=avail "$work" | awk 'NR==2 {print $1}')
        ((available>=size+1073741824)) || { space_limited=1;reason='Insufficient isolated staging space (1 GiB reserve)';break; }
        attempted_bytes=$((attempted_bytes+size));attempted_files=$((attempted_files+1))
        # Exact destination identity and shared backup owner checked before reading.
        printf -v dest_file '%q' "$dest_file"
        remote_real=$(timeout --kill-after=3 20 ssh "${options[@]}" "$remote" \
          "test \"\$(cat /run/hubble-iss-backup.lock.owner)\" = $lease_q && test ! -L $dest_file && realpath -e -- $dest_file") || { failures=$((failures+1));md_add_detail "$path" DESTINATION_READ_UNVERIFIED "$size";continue; }
        [[ "$remote_real" == "$(jq -r .dest <<<"$row")" ]] || { failures=$((failures+1));md_add_detail "$path" DESTINATION_IDENTITY_UNVERIFIED "$size";continue; }
        sum_file="$work/source.sha256"
        timeout --kill-after=3 180 sha256sum <"$path" >"$sum_file" || { failures=$((failures+1));md_add_detail "$path" SOURCE_READ_UNVERIFIED "$size";continue; }
        digest=$(cut -d ' ' -f1 "$sum_file")
        source_json=$(jq -r .dest <<<"$row")
        # --protect-args preserves spaces/unicode; there is no deletion option.
        if timeout --kill-after=3 180 rsync -t --protect-args --timeout=45 \
          --rsync-path="test \"\$(cat /run/hubble-iss-backup.lock.owner)\" = $lease_q && rsync" \
          -e "$rsh" -- "$remote:$source_json" "$work/restored.payload" >"$work/rsync.log" 2>&1;then
            bytes=$((bytes+size))
            restored=$(timeout --kill-after=3 180 sha256sum -- "$work/restored.payload") || restored=''
            restored=${restored%% *}
            after=$(stat -c '%d:%i:%s:%y:%z' -- "$path") || after=''
            if [[ "$before" != "$after" ]];then status=SOURCE_CHANGED;raced=$((raced+1))
            elif [[ "$digest" =~ ^[a-f0-9]{64}$ && "$digest" == "$restored" ]];then
                status=VERIFIED;verified=$((verified+1))
                coverage=$(jq -c --arg k "$key" --argjson at "$(date +%s)" '.[$k]=$at|to_entries|sort_by(.value)|reverse|.[0:2048]|from_entries' <<<"$coverage") || return 1
            else status=CHECKSUM_MISMATCH;failures=$((failures+1));fi
        else status=RESTORE_FAILED;failures=$((failures+1));fi
        md_add_detail "$path" "$status" "$size" || return 1
        rm -f -- "$work/restored.payload" || return 1
    done < <(jq -c 'group_by(.library)|map(sort_by(.seen,.path)) as $g | [range(0;([$g[]|length]|max//0)) as $i | $g[] | .[$i]//empty][]' <<<"$candidate_json")
    status=OK;reason=${reason:-'Whole-file restore and SHA-256 comparison passed; bounded sample only'}
    if ((failures>0));then status=FAILED;reason='Restore/read/checksum failure; neither source nor mirror was modified'
    elif ((space_limited>0));then status=UNVERIFIED
    elif ((verified==0||raced>0));then status=UNVERIFIED;reason='No complete stable selection, or source changed during checking; not proof of corruption';fi
    printf '%s\n' "$coverage" >"$work/coverage.json" || return 1
    jq -n --arg run "$(jq -r .run "$plan")" --arg status "$status" --arg reason "$reason" --argjson detail "$detail" \
      --argjson verified "$verified" --argjson bytes "$bytes" --argjson attemptedBytes "$attempted_bytes" --argjson attemptedFiles "$attempted_files" --argjson candidates "$candidates" --argjson raced "$raced" --argjson at "$(date +%s)" \
      '{schema:1,run:$run,status:$status,reason:$reason,verified:$verified,bytes:$bytes,attemptedBytes:$attemptedBytes,attemptedFiles:$attemptedFiles,candidatesObserved:$candidates,sourceChanges:$raced,epoch:$at,files:$detail,scope:"Sampled movies/series only; no full mirror or playback certification"}' >"$result"
}

md_sample_main() (
    local plan=$1 result=$2 work='' pid='' rc=0 tmp run fd stale
    md_validate_plan "$plan" || { printf 'Invalid media drill plan\n' >&2;return 2; }
    mountpoint -q "$VAULT_MOUNT" || { printf 'Media restore sample: vault mount unavailable\n' >&2;return 1; }
    [[ "$DRILL_ROOT" == "$VAULT_MOUNT/"* && $(realpath -m "$DRILL_ROOT") == "$DRILL_ROOT" && ! -L "$DRILL_ROOT" && ! -L "$LOG_DIR" ]] || { printf 'Media restore sample: staging/log path safety validation failed\n' >&2;return 1; }
    [[ "$result" == /* && ! -L "$result" && $(realpath -m "$result") == "$result" ]] || { printf 'Media restore sample: receipt path is not canonical or is a symlink: %s\n' "$result" >&2;return 1; }
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    mkdir -p "$DRILL_ROOT" "$LOG_DIR" "${result%/*}" || return 1
    exec {fd}>"$LOCK_FILE";flock -n "$fd" || { printf 'Restore drill already active\n';return 75; }
    usr_run_log_start "$LOG_DIR" || return 1
    log INFO "Media mirror restore sample started"
    while IFS= read -r -d '' stale;do
        [[ ! -L "$stale" && $(realpath -e "$stale") == "$stale" && -f "$stale/.media-drill-owned" && ! -L "$stale/.media-drill-owned" ]] || continue
        [[ $(cat "$stale/.media-drill-owned") == media-mirror-sample-v1 ]] || continue
        rm -rf -- "$stale" || return 1
    done < <(find "$DRILL_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'media-sample.*' -print0)
    work=$(mktemp -d "$DRILL_ROOT/media-sample.XXXXXX") || return 1
    chmod 700 "$work"
    printf 'media-mirror-sample-v1\n' >"$work/.media-drill-owned" || return 1
    md_cleanup() {
        if [[ -n "$pid" ]];then kill -TERM "$pid" 2>/dev/null || true;wait "$pid" 2>/dev/null || true;fi
        [[ -z "$work" ]] || rm -rf -- "$work"
    }
    trap md_cleanup EXIT
    trap 'exit 143' TERM HUP
    trap 'exit 130' INT
    # Worker reuses this installed script; outer timeout bounds discovery, hashes and copy together.
    timeout --signal=TERM --kill-after=5 "$(jq -r .seconds "$plan")" \
      /bin/bash "${BASH_SOURCE[0]}" --media-mirror-worker "$plan" "$work" "$work/result.json" &
    pid=$!;wait "$pid" || rc=$?;pid=''
    run=$(jq -r .run "$plan")
    tmp=$(mktemp "${result%/*}/.media-drill.XXXXXX") || return 1
    if ((rc==0)) && jq -e --arg run "$run" '.schema==1 and .run==$run' "$work/result.json" >/dev/null 2>&1;then
        cp "$work/result.json" "$tmp" || return 1
        [[ ! -L "$LOG_DIR/receipts/media-coverage.json" ]] || return 1
        mv "$work/coverage.json" "$LOG_DIR/receipts/media-coverage.json" || return 1
    else
        jq -n --arg run "$run" --argjson rc "$rc" --argjson at "$(date +%s)" \
          '{schema:1,run:$run,status:"UNVERIFIED",verified:0,bytes:0,epoch:$at,reason:("Bounded worker did not complete; exit="+($rc|tostring)+"; no corruption claim"),files:[]}' >"$tmp" || return 1
    fi
    chmod 600 "$tmp"
    [[ ! -f "$result" ]] || cp -p "$result" "$result.previous"
    mv "$tmp" "$result" || return 1
    jq -e '.status=="OK"' "$result" >/dev/null
)
# END MEDIA MIRROR DRILL

# SECTION: Run orchestration
# Select coverage, perform bounded drills and publish restore evidence.
main() {
    case "${1:-}" in
        --media-mirror-plan) [[ $# == 3 ]] || return 2;md_sample_main "$2" "$3";return $?;;
        --media-mirror-worker)
            [[ $# == 4 && "$3" == "$DRILL_ROOT"/media-sample.* && -d "$3" && ! -L "$3" && $(realpath -e "$3") == "$3" && "$4" == "$3/result.json" ]] || return 2
            md_sample_worker "$2" "$3" "$4";return $?;;
        --help) printf 'Usage: bash script [--generation-root /mnt/user/backup/vault_versions/hubble-STAMP]\nRun on the host holding the backup. Default checks three oldest/changed archives within the extraction budget; MAX_APPDATA_ARCHIVES=0 selects all within MAX_EXTRACT_BYTES. Restored payload is removed; only evidence retained.\nInternal --media-mirror-plan PLAN_JSON RESULT_JSON: bounded movies/series restore sample from already-awake ISS under the calling backup lease; no wake or standalone email. --media-mirror-worker is an internal bounded worker.\n'; return 0;;
        --generation-root) [[ $# == 2 ]] || return 2; GENERATION_ROOT="$2";;
        "") ;;
        *) return 2;;
    esac
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if ! mountpoint -q "$VAULT_MOUNT"; then
        printf 'Vault pool is not mounted: %s\n' "$VAULT_MOUNT" >&2
        return 1
    fi
    [[ "$DRILL_ROOT" == "$VAULT_MOUNT"/* && "$DRILL_ROOT" != "$VAULT_MOUNT/" &&
       ! -L "$DRILL_ROOT" && $(realpath -m -- "$DRILL_ROOT") == "$DRILL_ROOT" ]] || {
        printf 'Unsafe drill workspace: %s\n' "$DRILL_ROOT" >&2; return 1;
    }
    usr_ops_storage_prepare "$LOG_DIR" || return 1
    mkdir -p -- "$LOG_DIR" "$DRILL_ROOT" || return 1
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        DRILL_LOCK_CONFLICT=1
        printf 'Another restore drill is already active; its evidence is unchanged\n' >&2
        return 1
    fi
    usr_run_log_start "$LOG_DIR" || return 1
    prune_logs

    if [[ -n "$GENERATION_ROOT" ]];then
        APPDATA_BACKUP_ROOT="$GENERATION_ROOT/appdata";FLASH_BACKUP_ROOT="$GENERATION_ROOT/flash"
    elif ! APPDATA_BACKUP_ROOT=$(pd_backup_root backup_cache_appdata "$APPDATA_BACKUP_ROOT") || ! FLASH_BACKUP_ROOT=$(pd_backup_root backup_boot_disk "$FLASH_BACKUP_ROOT"); then
        RESULT_SUMMARY="Backup producer paths unavailable or unverified; no guessed archives extracted"
        log ERROR "$RESULT_SUMMARY";return 1
    fi
    log INFO "Starting isolated backup restore drill"
    # Shared locks match producers; select only while retention is excluded.
    exec {APPDATA_LOCK_FD}>"${APPDATA_LOCK_FILE:-/tmp/backup_cache_appdata.lock}" || return 1
    flock -s -n "$APPDATA_LOCK_FD" || { RESULT_SUMMARY="Appdata producer active; retry the drill later"; return 1; }
    exec {FLASH_LOCK_FD}>"${FLASH_LOCK_FILE:-/tmp/backup_boot_disk.lock}" || return 1
    flock -s -n "$FLASH_LOCK_FD" || { RESULT_SUMMARY="Flash producer active; retry the drill later"; return 1; }
    # Export replacement takes this lock exclusively. Keep the local bundle
    # stable while hashing; immutable ISS generations need no Hubble lock.
    if [[ -z "$GENERATION_ROOT" ]]; then
        exec {RECOVERY_LOCK_FD}>"${STATE_EXPORT_LOCK:-/run/user-script-state-export.lock}" || return 1
        flock -s -n "$RECOVERY_LOCK_FD" || { RESULT_SUMMARY="Recovery export active; retry later"; return 1; }
    fi
    validate_environment || return 1
    RESULT_SUMMARY="Producer manifest missing or invalid"
    select_appdata_archives || return 1
    RESULT_SUMMARY="Insufficient extraction space"
    check_free_space || return 1
    [[ ! -e "$WORK_DIR" && ! -e "$FINAL_DIR" ]] || {
        log ERROR "Drill destination already exists"
        return 1
    }
    mkdir -- "$WORK_DIR" || return 1
    WORK_CREATED=1

    drill_appdata || return 1
    RESULT_SUMMARY="Boot-device archive validation failed"
    drill_flash || return 1
    RESULT_SUMMARY="Recovery inventory/control-plane validation failed"
    drill_recovery_bundle || return 1
    promote_drill || return 1
    prune_drills || {
        DRILL_RETENTION_FAILED=1
        RESULT_STATUS="WARNING"
        RESULT_SUMMARY="Restore drill passed, but old drill pruning failed"
        write_receipt "$RESULT_STATUS" "$RESULT_SUMMARY"
        return 1
    }

    RESULT_STATUS="OK"
    local importance=normal
    if (( DRILL_WARNINGS > 0 )); then RESULT_STATUS="WARNING"; importance=warning; fi
    RESULT_SUMMARY="Restored and removed temporary payload: ${CHECKED_NAMES[*]}. SQLite databases: checked=${DATABASES_CHECKED}, passed=${DATABASES_PASSED}, failed=${DATABASES_FAILED}, unverified=${DATABASES_UNVERIFIED}. Boot ZIP restored: ${FLASH_ARCHIVE_FILES} files; checksum ${FLASH_CHECKSUM_STATUS}. Scope: rotating selection, not a full application/boot recovery test."
    RESULT_SUMMARY+=" Templates syntax-checked: $CONTROL_TEMPLATES_CHECKED; shell scripts syntax-checked: $CONTROL_SCRIPTS_CHECKED. Recovery: $RECOVERY_CHECK_RESULT."
    if (( ARCHIVES_SKIPPED > 0 )); then RESULT_SUMMARY+=" Outside extraction budget: ${SKIPPED_NAMES[*]}."; fi
    if (( DRILL_WARNINGS > 0 )); then RESULT_SUMMARY+=" Warnings/unverified checks: $DRILL_WARNINGS. SQLite attention:$SQLITE_ATTENTION_SUMMARY Detailed database outcomes retained in the receipt."; fi
    log INFO "$RESULT_SUMMARY"
    write_receipt "$RESULT_STATUS" "$RESULT_SUMMARY"
    if ((${#SELECTIVE_CHECKED[@]}>0));then RESULT_SUMMARY+=" Selective Plex database/preferences restore: ${SELECTIVE_CHECKED[*]}; Plex Media payload not extracted.";fi
    if ! notify_unraid "$importance" "Restore drill $RESULT_STATUS";then
        RESULT_STATUS=WARNING;RESULT_SUMMARY+=" Notification delivery failed; exact report queued for bounded retry."
    fi
    write_receipt "$RESULT_STATUS" "$RESULT_SUMMARY"
    return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
