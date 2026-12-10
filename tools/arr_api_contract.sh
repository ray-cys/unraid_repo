# shellcheck shell=bash
# Embedded at release time: no runtime dependency or shared mutable state.
# Discovery chooses only implemented contracts, never an arbitrary advertised API.
# Each producer owns its cache/evidence under its existing lock. Requests already
# journalled retain their API root; discovery never translates an uncertain write.
arr_contract_get() {
    local url="$1" key="$2" output="$3" http
    http=$(curl --silent --show-error --connect-timeout 4 --max-time 15 --max-filesize 16777216 \
      --retry 0 --header "X-Api-Key: $key" --header 'Accept: application/json' \
      --output "$output" --write-out '%{http_code}' "$url" 2>/dev/null) || return 1
    [[ "$http" == 200 ]] && jq -e . "$output" >/dev/null
}

# Optional native identity: absence keeps per-run API discovery, never a guessed capability.
arr_contract_identity() {
    local app="$1" container
    case "$app" in Sonarr) container=${SONARR_CONTAINER:-sonarr};;Radarr) container=${RADARR_CONTAINER:-radarr};;*) return 1;;esac
    timeout 4 docker inspect --format '{{json .}}' "$container" 2>/dev/null | jq -ce '
      select((.Id|type)=="string" and (.Image|type)=="string")|{id:.Id,image:.Image}'
}

arr_contract_discover() {
    local app="$1" base="${2%/}" key="$3" work="$4" output="$5" current='' candidate selected='' version='' info status known identity='null'
    case "$app" in Sonarr) known='v5 v3';;Radarr) known=v3;;*) return 1;;esac
    [[ "$base" =~ ^https?://[^[:space:]]+$ && -n "$key" && -d "$work" ]] || return 1
    info="$work/arr-$app-api-info.json";status="$work/arr-$app-api-status.json"
    if arr_contract_get "$base/api" "$key" "$info" &&
       jq -e 'type=="object" and (.current|type)=="string" and (.current|test("^v[0-9]+$"))' "$info" >/dev/null;then
        current=$(jq -r .current "$info")
    else printf '{"current":null,"deprecated":[]}' >"$info";fi
    # Prefer the advertised contract only if implemented; then bounded known
    # compatibility contracts. A successful generic status is not write proof.
    for candidate in "$current" $known;do
        [[ " $known " == *" $candidate "* && -n "$candidate" ]] || continue
        if arr_contract_get "$base/api/$candidate/system/status" "$key" "$status" &&
           jq -e 'type=="object" and (.version|type)=="string" and (.version|test("^[0-9]+\\."))' "$status" >/dev/null;then
            selected="$candidate";version=$(jq -r .version "$status");break
        fi
    done
    identity=$(arr_contract_identity "$app") || identity=null
    jq -n --argjson identity "$identity" --slurpfile info "$info" --arg app "$app" --arg base "$base" --arg selected "$selected" \
      --arg version "$version" --argjson now "$(date +%s)" \
      '{schema:1,adapterRevision:2,containerIdentity:$identity,application:$app,applicationVersion:$version,advertised:($info[0].current // "unknown"),
        deprecated:($info[0].deprecated // []),selected:$selected,root:(if $selected=="" then null else $base+"/api/"+$selected end),
        ready:($selected!=""),checkedAt:$now}' >"$output" || return 1
    [[ -n "$selected" ]]
}

arr_contract_cached() {
    local app="$1" base="${2%/}" key="$3" work="$4" output="$5" cache scope
    scope=$(printf '%s' "$app|$base|$key" | sha256sum | cut -d ' ' -f1) || return 1
    cache="$work/arr-contract-$scope.json"
    # Read-only routing may reuse a 15-second private-run observation. Every
    # mutation still takes immediate build/version proof in assert_current.
    if [[ -s "$cache" ]] && jq -e --argjson now "$(date +%s)" '.adapterRevision==2 and .ready==true and .checkedAt<=$now and .checkedAt>=$now-15' "$cache" >/dev/null;then cp "$cache" "$output";return;fi
    # Cache only the implemented adapter, bound to fresh native build/version proof.
    # Unknown identity is rediscovered; authentication failures are never cached.
    local identity='null' status="$work/arr-$app-cache-status.json"
    identity=$(arr_contract_identity "$app") || identity=null
    if [[ -s "$cache" ]] && ! { jq -e --argjson identity "$identity" 'select(.adapterRevision==2 and .ready==true and $identity!=null and .containerIdentity==$identity)' "$cache" >/dev/null &&
      arr_contract_get "$(jq -r .root "$cache")/system/status" "$key" "$status" &&
      jq -e --slurpfile cached "$cache" '.version==$cached[0].applicationVersion' "$status" >/dev/null; };then rm -f -- "$cache";fi
    if [[ ! -s "$cache" ]];then
        arr_contract_discover "$app" "$base" "$key" "$work" "$cache.next" || { rm -f -- "$cache.next";return 1; }
        mv "$cache.next" "$cache" || return 1
    fi
    local refreshed="$cache.refreshed"
    jq --argjson now "$(date +%s)" '.checkedAt=$now' "$cache" >"$refreshed" && mv "$refreshed" "$cache" || return 1
    cp "$cache" "$output"
}

arr_contract_record() {
    local record="$1" destination="$2" app old='' signature next
    [[ -f "$record" && -d "${destination%/*}" && ! -L "$destination" ]] || return 1
    app=$(jq -er .application "$record") || return 1
    signature=$(jq -c 'del(.checkedAt)' "$record") || return 1
    if [[ -f "$destination" ]];then
        jq -e 'type=="object"' "$destination" >/dev/null || return 1
        old=$(jq -c --arg app "$app" '.[$app] // {}|del(.checkedAt)' "$destination") || return 1
    fi
    if [[ -f "$destination" ]] && jq -e --arg app "$app" --slurpfile record "$record" '.[$app]==$record[0]' "$destination" >/dev/null;then return 0;fi
    next=$(mktemp "${destination%/*}/.arr-capability.XXXXXX") || return 1
    if [[ -f "$destination" ]];then cp "$destination" "$next";else printf '{}' >"$next";fi
    jq --arg app "$app" --slurpfile record "$record" '.[$app]=$record[0]' "$next" >"$next.new" &&
      mv "$next.new" "$next" && mv "$next" "$destination" || { rm -f -- "$next" "$next.new";return 1; }
    if [[ "$old" != "$signature" ]] && declare -F arr_contract_changed >/dev/null;then arr_contract_changed "$record";fi
}

arr_contract_assert_current() {
    local app="$1" root="$2" key="$3" work="$4" status="$4/arr-$1-before-write.json" record version
    # Fresh version proof before issuing a write. No attempt is made to retry
    # against another root after any request could have reached the application.
    record="$work/$app-contract.json"
    [[ -s "$record" ]] || return 1
    version=$(jq -er --arg root "$root" 'select(.root==$root and .ready==true)|.applicationVersion' "$record") || return 1
    local expected actual
    expected=$(jq -c '.containerIdentity // null' "$record") || return 1
    if [[ "$expected" != null ]];then actual=$(arr_contract_identity "$app") && [[ "$actual" == "$expected" ]] || return 1;fi
    arr_contract_get "$root/system/status" "$key" "$status" &&
      jq -e --arg version "$version" '.version==$version' "$status" >/dev/null
}

arr_contract_url() {
    local app="$1" root="${2%/}" endpoint="$3" path
    case "$app:$root" in Sonarr:*/api/v3|Sonarr:*/api/v5|Radarr:*/api/v3) ;;*) return 1;;esac
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    [[ "$endpoint" == /* && "$endpoint" != //* && "$endpoint" != *'#'* ]] || return 1
    path="${endpoint%%\?*}"
    if [[ "$app:$root" == Sonarr:*/api/v5 ]];then
        # These flags changed names in v5. Keep repeated query parameters;
        # native episodeIds arrays and queue IDs are never remapped across APIs.
        endpoint="${endpoint//includeEpisodeFile=true/includeSubresources=EpisodeFile}"
        endpoint="${endpoint//includeSeries=true/includeSubresources=Series}"
        if [[ "$path" == /queue ]];then
            endpoint="${endpoint//includeEpisode=true/includeSubresources=Episodes}"
        else endpoint="${endpoint//includeEpisode=true/includeSubresources=Episode}";fi
    fi
    printf '%s%s\n' "$root" "$endpoint"
}

arr_contract_validate() {
    local app="$1" endpoint="${2%%\?*}" file="$3"
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    case "$endpoint" in
      /queue) jq -e 'type=="object" and (.totalRecords|type)=="number" and .totalRecords>=0 and (.records|type)=="array" and all(.records[];(.id|type)=="number" and .id>0)' "$file" >/dev/null;;
      /history) jq -e 'type=="object" and (.records|type)=="array" and (.totalRecords|type)=="number"' "$file" >/dev/null;;
      /tag) jq -e 'type=="array" and all(.[];(.id|type)=="number" and .id>0 and .id==(.id|floor) and (.label|type)=="string" and (.label|length)>0) and ([.[].id]|unique|length)==length' "$file" >/dev/null;;
      /series|/movie|/episode|/episodefile|/moviefile|/qualityprofile|/customformat|/history/series|/history/movie|/command|/importlistexclusion|/exclusions|/autotagging)
        jq -e 'type=="array" and all(.[];type=="object" and (.id|type)=="number" and .id>0)' "$file" >/dev/null;;
      /health) jq -e 'type=="array" and all(.[];type=="object" and (.source|type)=="string" and (.type|type)=="string")' "$file" >/dev/null;;
      *) jq -e 'type=="object" or type=="array"' "$file" >/dev/null;;
    esac
}

arr_contract_normalize_read() {
    local app="$1" root="$2" key="$3" endpoint="${4%%\?*}" file="$5" work="$6" page=1 loaded=0 total count pages part
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    # Sonarr v5 changed import-list exclusions from a flat list to pagination.
    # A first page can never prove an exclusion absent after title retirement.
    [[ "$app:$root:$endpoint" == Sonarr:*/api/v5:/importlistexclusion ]] || return 0
    jq -e 'type=="object" and (.records|type)=="array" and (.totalRecords|type)=="number"' "$file" >/dev/null || return 1
    total=$(jq -r .totalRecords "$file")
    [[ "$total" =~ ^[0-9]+$ ]] && ((total<=500000)) || return 1
    pages=$(mktemp "$work/.arr-exclusion-pages.XXXXXX") || return 1
    part="$pages.part"
    while ((page<=1000));do
        arr_contract_get "$root/importlistexclusion?page=$page&pageSize=500" "$key" "$part" &&
          jq -e --argjson total "$total" '.totalRecords==$total and (.records|type)=="array"' "$part" >/dev/null || { rm -f "$pages" "$part";return 1; }
        count=$(jq '.records|length' "$part");loaded=$((loaded+count))
        ((loaded<=total)) || { rm -f "$pages" "$part";return 1; }
        jq -c '.records[]' "$part" >>"$pages" || return 1
        ((loaded==total)) && break
        ((count>0)) || { rm -f "$pages" "$part";return 1; }
        page=$((page+1))
    done
    if ((loaded!=total)) || ! jq -se --argjson total "$total" 'if length==$total and ([.[].id]|unique|length)==$total then . else error("Incomplete exclusion inventory") end' "$pages" >"$part";then rm -f "$pages" "$part";return 1;fi
    mv "$part" "$file";rm -f "$pages"
}

arr_contract_write_allowed() {
    local app="$1" root="$2" method="$3" endpoint="${4%%\?*}"
    arr_contract_url "$app" "$root" "$endpoint" >/dev/null || return 1
    endpoint="${endpoint#/api/v3}";endpoint="${endpoint#/api/v5}"
    case "$app:$method" in
      Sonarr:PUT|Sonarr:DELETE) [[ "$endpoint" != /series/* || "$endpoint" =~ ^/series/[1-9][0-9]*$ ]] || return 1;;
      Radarr:PUT|Radarr:DELETE) [[ "$endpoint" != /movie/* || "$endpoint" == /movie/editor || "$endpoint" =~ ^/movie/[1-9][0-9]*$ ]] || return 1;;
    esac
    case "$app:$method:$endpoint" in
      Sonarr:PUT:/series/[0-9]*|Sonarr:PUT:/episode/monitor|Radarr:PUT:/movie/[0-9]*|Radarr:PUT:/movie/editor|Sonarr:DELETE:/series/[0-9]*|Radarr:DELETE:/movie/[0-9]*|Sonarr:POST:/tag|Radarr:POST:/tag|Sonarr:POST:/command|Radarr:POST:/command|Sonarr:POST:/release|Radarr:POST:/release) return 0;;
      *) return 1;;
    esac
}

# Unknown ordinary labels are allowed dynamically; unknown IDs / malformed
# catalogues fail closed. No tag is added, removed, renamed or deleted here.
arr_contract_tags_allow() {
    local object="$1" catalog="$2" denied="$3"
    jq -e --slurpfile catalog "$catalog" --argjson denied "$denied" '
      def ids: type=="array" and all(.[];type=="number" and .>0 and floor==.);
      (.tags|ids) and ($catalog[0]|type)=="array" and
      ($catalog[0]|all(.[];(.id|type)=="number" and .id>0 and .id==(.id|floor) and (.label|type)=="string" and (.label|length)>0)) and
      ($catalog[0]|([.[].id]|unique|length)==length) and
      ($denied|type)=="array" and ($denied|all(.[];type=="string" and length>0)) and
      (.tags as $ids|all($ids[];. as $id|any($catalog[0][];.id==$id))) and
      (.tags as $ids|all($catalog[0][]|select(.id as $id|$ids|index($id)!=null); .label|ascii_downcase as $label|($denied|map(ascii_downcase)|index($label))==null))' "$object" >/dev/null
}

arr_contract_protected_labels() {
    printf '%s\n' "${AUTOMATION_PROTECTED_TAG_LABELS:-[\"retirement-pending\",\"plex-deleted\",\"plex-deleted-series\",\"plex-deleted-season\",\"keep-in-arr\",\"automation-hold\",\"automation-protected\",\"protected\",\"do-not-automate\",\"manual-only\"]}"
}
