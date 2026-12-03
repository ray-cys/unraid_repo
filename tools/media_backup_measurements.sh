# shellcheck shell=bash
# Bounded, read-only telemetry for the media mirror. No tuning decisions here.
MEDIA_PERFORMANCE_ENABLED=${MEDIA_PERFORMANCE_ENABLED:-true}
MEDIA_PERFORMANCE_INTERVAL=${MEDIA_PERFORMANCE_INTERVAL:-60}
MEDIA_RESTORE_DRILL_ENABLED=${MEDIA_RESTORE_DRILL_ENABLED:-true}
MEDIA_RESTORE_DRILL_SECONDS=${MEDIA_RESTORE_DRILL_SECONDS:-600}
MEDIA_RESTORE_DRILL_MAX_BYTES=${MEDIA_RESTORE_DRILL_MAX_BYTES:-8589934592}
MEDIA_RESTORE_DRILL_FILES=${MEDIA_RESTORE_DRILL_FILES:-2}
MEDIA_DRILL_SCRIPT=${MEDIA_DRILL_SCRIPT:-/boot/config/plugins/user.scripts/scripts/backup_restore_drill/script}
MP_PID=''
MP_SUMMARY='Performance measurements: not started'
MD_SUMMARY='Media restore drill: not started'
MD_STATUS=not_started

mp_process_stamp() {
    local line
    IFS= read -r line <"/proc/$1/stat" || return 1
    line=${line##*) };set -- $line
    printf '%s\n' "${20}"
}

mp_snapshot() {
    local path dev speed duplex carrier
    printf 'at\t%s\n' "$(date +%s)"
    awk '/^cpu /{for(i=2;i<=9;i++)t+=$i;printf "cpu\t%.0f\t%s\t%s\n",t,$5,$6}' /proc/stat
    for path in /sys/class/net/*;do
        dev=${path##*/}
        # Report interfaces separately: never sum bridges/bonds and their members.
        case "$dev" in lo|veth*|docker*|tailscale*|tun*|wg*) continue;;esac
        speed=$(cat "$path/speed" 2>/dev/null) || speed=-1
        duplex=$(cat "$path/duplex" 2>/dev/null) || duplex=unknown
        carrier=$(cat "$path/carrier" 2>/dev/null) || carrier=-1
        awk -v d="$dev" -v s="$speed" -v u="$duplex" -v c="$carrier" '
          $1==d":"{printf "net\t%s\t%s\t%s\t%s\t%s\t%s\n",d,$2,$10,s,u,c}' /proc/net/dev
    done
    awk '{print $3,$6,$10,$13}' /proc/diskstats | while read -r dev read_sectors write_sectors io_ms;do
        [[ -e /sys/block/$dev/device ]] || continue
        printf 'disk\t%s\t%s\t%s\t%s\n' "$dev" "$read_sectors" "$write_sectors" "$io_ms"
    done
}

mp_record() {
    local host=$1 raw=$2
    jq -Rsen --arg host "$host" --arg raw "$raw" '
      ($raw|split("\n")|map(select(length>0)|split("\t"))) as $r |
      {host:$host,at:($r|map(select(.[0]=="at")|.[1]|tonumber)|first),
       cpu:($r|map(select(.[0]=="cpu")|{total:(.[1]|tonumber),idle:(.[2]|tonumber),wait:(.[3]|tonumber)})|first),
       network:($r|map(select(.[0]=="net")|{name:.[1],rx:(.[2]|tonumber),tx:(.[3]|tonumber),speedMbps:(.[4]|tonumber),duplex:.[5],carrier:(.[6]|tonumber)})),
       disks:($r|map(select(.[0]=="disk")|{name:.[1],read:(.[2]|tonumber),write:(.[3]|tonumber),ioMs:(.[4]|tonumber)}))} |
      select(.at>0 and .cpu.total>0)' | jq -ce .
}

mp_start() {
    [[ "$MEDIA_PERFORMANCE_ENABLED" == true ]] || { MP_SUMMARY='Performance measurements: disabled';return 0; }
    [[ "$MEDIA_PERFORMANCE_INTERVAL" =~ ^[1-9][0-9]*$ ]] && ((MEDIA_PERFORMANCE_INTERVAL>=30&&MEDIA_PERFORMANCE_INTERVAL<=300)) || return 1
    local owner_pid=$BASHPID owner_start
    owner_start=$(mp_process_stamp "$owner_pid") || return 1
    : >"$BACKUP_TMP/performance.jsonl"
    (
        trap - EXIT PIPE
        trap 'exit 0' TERM INT
        local n=0 raw host i fd number
        # Telemetry must never keep producer locks or the ISS lease alive.
        for fd in /proc/$BASHPID/fd/*;do
            number=${fd##*/}
            [[ "$number" =~ ^[0-9]+$ ]] || continue
            ((number<3||number==255)) || eval "exec $number>&-"
        done
        # At most 1440 observations per host. Raw counters live only in RAM.
        while ((n<1440)) && [[ ! -e "$BACKUP_TMP/performance.stop" ]];do
            [[ $(mp_process_stamp "$owner_pid" 2>/dev/null) == "$owner_start" ]] || exit 0
            for host in Hubble ISS;do
                if [[ "$host" == Hubble ]];then raw=$(mp_snapshot)
                else raw=$(declare -f mp_snapshot | { cat;printf '\nmp_snapshot\n'; } | BACKUP_SSH_COMMAND_TIMEOUT=12 backup_ssh 'timeout 10 bash -s' 2>/dev/null);fi
                if [[ -n "$raw" ]] && mp_record "$host" "$raw" >>"$BACKUP_TMP/performance.jsonl" 2>/dev/null;then :
                else printf '%s\n' "$host" >>"$BACKUP_TMP/performance.missing";fi
            done
            n=$((n+1))
            # Short waits make normal shutdown responsive without killing SSH.
            for ((i=0;i<MEDIA_PERFORMANCE_INTERVAL;i++));do
                [[ ! -e "$BACKUP_TMP/performance.stop" ]] || exit 0
                [[ $(mp_process_stamp "$owner_pid" 2>/dev/null) == "$owner_start" ]] || exit 0
                sleep 1
            done
        done
        ((n<1440)) || touch "$BACKUP_TMP/performance.capped"
    ) &
    MP_PID=$!
    MP_SUMMARY='Performance measurements: collecting read-only counters'
}

mp_report() {
    local input=$1 output=$2 missing=$3 capped=$4
    jq -s --argjson missing "$missing" --argjson capped "$capped" '
      def avg: if length>0 then add/length else null end;
      def peak: if length>0 then max else null end;
      sort_by(.host,.at)|group_by(.host)|map(. as $s |
        [range(1;length) as $i | $s[$i-1] as $a | $s[$i] as $b |
          ($b.at-$a.at) as $dt | select($dt>0) |
          {seconds:$dt,
           cpu:(($b.cpu.total-$a.cpu.total) as $t |
             ($b.cpu.idle-$a.cpu.idle) as $idle | ($b.cpu.wait-$a.cpu.wait) as $w |
             if $t>0 and $idle>=0 and $w>=0 and $idle+$w<=$t
             then {busy:(100*($t-$idle-$w)/$t),iowait:(100*$w/$t)} else null end),
           network:[$b.network[] as $n | $a.network[] | select(.name==$n.name) |
             select($n.rx>=.rx and $n.tx>=.tx) |
             {name:.name,rx:(($n.rx-.rx)/$dt),tx:(($n.tx-.tx)/$dt)}],
           disks:[$b.disks[] as $d | $a.disks[] | select(.name==$d.name) |
             select($d.read>=.read and $d.write>=.write and $d.ioMs>=.ioMs) |
             {name:.name,read:(512*($d.read-.read)/$dt),write:(512*($d.write-.write)/$dt),util:([100,($d.ioMs-.ioMs)/($dt*10)]|min)}]}
        ] as $d |
        {host:$s[0].host,samples:($s|length),sampledFrom:$s[0].at,sampledThrough:$s[-1].at,observedSeconds:([$d[].seconds]|add//0),
         meanCpuBusyPct:([$d[]|select(.cpu!=null)|.cpu.busy]|avg),
         peakCpuBusyPct:([$d[]|select(.cpu!=null)|.cpu.busy]|peak),
         meanIowaitPct:([$d[]|select(.cpu!=null)|.cpu.iowait]|avg),
         network:([$d[].network[]]|group_by(.name)|map({name:.[0].name,intervals:length,meanRxBytesPerSecond:([.[].rx]|avg),peakRxBytesPerSecond:([.[].rx]|peak),meanTxBytesPerSecond:([.[].tx]|avg),peakTxBytesPerSecond:([.[].tx]|peak)})),
         links:($s[-1].network|map({name,speedMbps,duplex,carrier})),
         disks:([$d[].disks[]]|group_by(.name)|map({name:.[0].name,intervals:length,meanReadBytesPerSecond:([.[].read]|avg),meanWriteBytesPerSecond:([.[].write]|avg),meanUtilizationPct:([.[].util]|avg),peakUtilizationPct:([.[].util]|peak)}))}) |
      {schema:1,scope:"Whole-host counters during transfer; competing work is included. Interfaces reported separately; averages use observed intervals. No tuning applied.",missingSamples:$missing,sampleLimitReached:$capped,hosts:.}' "$input" >"$output"
}

mp_finish() {
    [[ -n "$MP_PID" ]] || return 0
    touch "$BACKUP_TMP/performance.stop"
    wait "$MP_PID" 2>/dev/null || true
    MP_PID=''
    local missing=0 capped=false temp jobs raw host
    # Include an ending snapshot, so even a short transfer has useful deltas.
    for host in Hubble ISS;do
        if [[ "$host" == Hubble ]];then raw=$(mp_snapshot)
        else raw=$(declare -f mp_snapshot | { cat;printf '\nmp_snapshot\n'; } | BACKUP_SSH_COMMAND_TIMEOUT=12 backup_ssh 'timeout 10 bash -s' 2>/dev/null);fi
        if [[ -n "$raw" ]] && mp_record "$host" "$raw" >>"$BACKUP_TMP/performance.jsonl" 2>/dev/null;then :
        else printf '%s\n' "$host" >>"$BACKUP_TMP/performance.missing";fi
    done
    [[ ! -f "$BACKUP_TMP/performance.missing" ]] || missing=$(wc -l <"$BACKUP_TMP/performance.missing")
    [[ ! -f "$BACKUP_TMP/performance.capped" ]] || capped=true
    temp=$(mktemp "$LOG_DIR/.performance.XXXXXX") || return 1
    if mp_report "$BACKUP_TMP/performance.jsonl" "$temp" "$missing" "$capped";then
        jobs='[]'
        [[ ! -f "$BACKUP_TMP/job-timings.jsonl" ]] || jobs=$(jq -sc '.' "$BACKUP_TMP/job-timings.jsonl") || return 1
        jq --arg run "$RUN_STAMP" --arg version "$SCRIPT_VERSION" --argjson at "$(date +%s)" --argjson jobs "$jobs" \
          '.+{run:$run,epoch:$at,scriptVersion:$version,jobAttempts:$jobs}' "$temp" >"$temp.jobs" && mv "$temp.jobs" "$temp" || return 1
        [[ ! -L "$LOG_DIR/receipts/performance-latest.json" && ! -L "$LOG_DIR/receipts/performance-latest.json.previous" ]] || return 1
        [[ ! -f "$LOG_DIR/receipts/performance-latest.json" ]] || cp -p "$LOG_DIR/receipts/performance-latest.json" "$LOG_DIR/receipts/performance-latest.json.previous" || return 1
        mv "$temp" "$LOG_DIR/receipts/performance-latest.json" || return 1
        MP_SUMMARY=$(jq -r '"Performance measurements: "+([.hosts[]|.host+" samples="+(.samples|tostring)+", mean CPU="+((.meanCpuBusyPct|if .==null then "unavailable" else (floor|tostring)+"%" end))+", I/O wait="+((.meanIowaitPct|if .==null then "unavailable" else (floor|tostring)+"%" end))]|join("; "))+"; missing="+(.missingSamples|tostring)+"; sample cap="+(.sampleLimitReached|tostring)+". Whole-host activity; no tuning applied. "+([.jobAttempts[]|.label+" attempt "+(.attempt|tostring)+": "+(.seconds|tostring)+"s, "+((.bytesSent/([1,.seconds]|max)/1048576*10|floor)/10|tostring)+" MiB/s sent"]|join("; "))' "$LOG_DIR/receipts/performance-latest.json")
    else rm -f "$temp";MP_SUMMARY='Performance measurements: unavailable; transfer evidence is separate';return 1;fi
    log PERFORMANCE INFO "$MP_SUMMARY"
}

media_mirror_drill() {
    local descriptor label source dest excludes bw jobs='[]' options plan result rc=0
    [[ "$MEDIA_RESTORE_DRILL_ENABLED" == true ]] || { MD_STATUS=disabled;MD_SUMMARY='Media restore drill: disabled';return 0; }
    MD_STATUS=UNVERIFIED;MD_SUMMARY='Media restore drill: plan/configuration could not be validated; no verification claimed'
    [[ -f "$MEDIA_DRILL_SCRIPT" && ! -L "$MEDIA_DRILL_SCRIPT" ]] || { MD_STATUS=UNVERIFIED;MD_SUMMARY='Media restore drill: installed restore script unavailable';return 1; }
    for descriptor in "${BACKUP_JOBS[@]}";do
        IFS='|' read -r label source dest excludes bw <<<"$descriptor"
        # Only ordinary media libraries; Secure and download/bin folders are excluded.
        [[ "$label" == Media ]] || continue
        jobs=$(jq -c --arg source "$source" --arg dest "$dest" '.+[{source:$source,destination:$dest}]' <<<"$jobs") || return 1
    done
    options=$(printf '%s\0' "${TRANSPORT_OPTIONS[@]}" | jq -Rsc 'split("\u0000")[:-1]') || return 1
    plan="$BACKUP_TMP/media-drill-plan.json";result="$LOG_DIR/receipts/media-restore-latest.json"
    jq -n --argjson jobs "$jobs" --argjson sshOptions "$options" --arg remote "$REMOTE" --arg lease "$LEASE_TOKEN" --arg run "$RUN_STAMP" \
      --argjson maxBytes "$MEDIA_RESTORE_DRILL_MAX_BYTES" --argjson maxFiles "$MEDIA_RESTORE_DRILL_FILES" --argjson seconds "$MEDIA_RESTORE_DRILL_SECONDS" \
      '{schema:1,jobs:$jobs,sshOptions:$sshOptions,remote:$remote,lease:$lease,run:$run,maxBytes:$maxBytes,maxFiles:$maxFiles,seconds:$seconds}' >"$plan" || return 1
    backup_lease_alive || { MD_SUMMARY='Media restore drill: ISS lease unavailable before checking';return 1; }
    backup_phase restore_drill
    /bin/bash "$MEDIA_DRILL_SCRIPT" --media-mirror-plan "$plan" "$result" >>"$LOG_FILE" 2>&1 || rc=$?
    backup_lease_alive || { MD_STATUS=UNVERIFIED;MD_SUMMARY='Media restore drill: ISS lease lost during checking; sample outcome not accepted';return 1; }
    if [[ -f "$result" ]] && jq -e --arg run "$RUN_STAMP" '.schema==1 and .run==$run' "$result" >/dev/null;then
        MD_STATUS=$(jq -r .status "$result")
        MD_SUMMARY=$(jq -r '"Media restore drill: "+.status+"; files verified="+(.verified|tostring)+"; restored bytes="+(.bytes|tostring)+"; "+.reason+". Sample only; library media unchanged. "+([.files[]|.status+": "+.source]|join("; "))' "$result")
    else MD_STATUS=UNVERIFIED;MD_SUMMARY='Media restore drill: completion evidence unavailable; library media unchanged';rc=1;fi
    if ((rc!=0)) && [[ "$MD_STATUS" == OK ]];then MD_STATUS=UNVERIFIED;MD_SUMMARY="Media restore drill: worker exit=$rc conflicts with its completion receipt; no pass accepted";fi
    ((rc!=0)) || [[ "$MD_STATUS" == OK ]] || rc=1
    log RESTORE INFO "$MD_SUMMARY"
    return "$rc"
}
