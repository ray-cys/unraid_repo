# Read-only, best-effort version metadata. Installation proof remains the digest,
# retained settings and readiness checks. No candidate container is started.
update_version_exec(){ bounded 5 docker exec "$@"; }
update_native_version() {
    local name="$1" raw config port base key scheme url
    case "$name" in
      sonarr|radarr)
        raw=$(update_version_exec "$name" cat /config/config.xml 2>/dev/null) || return 1
        ((${#raw}<=65536)) || return 1
        config=$(printf '%s' "$raw" | php -r '$x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);if(!$x)exit(1);$ssl=strtolower((string)$x->EnableSsl)==="true";echo json_encode(["port"=>(string)($ssl?$x->SslPort:$x->Port),"base"=>(string)$x->UrlBase,"key"=>(string)$x->ApiKey,"scheme"=>$ssl?"https":"http"]);' 2>/dev/null) || return 1
        port=$(jq -r .port <<<"$config");base=$(jq -r .base <<<"$config");key=$(jq -r .key <<<"$config");scheme=$(jq -r .scheme <<<"$config")
        [[ "$port" =~ ^[0-9]{1,5}$ && "$base" =~ ^/[A-Za-z0-9/_-]*$|^$ && "$key" =~ ^[A-Fa-f0-9]{32}$ ]] && ((10#$port>0&&10#$port<=65535)) || return 1
        url="$scheme://127.0.0.1:$port${base%/}/api/v3/system/status"
        raw=$(printf 'url="%s"\nheader="X-Api-Key: %s"\n' "$url" "$key" | update_version_exec -i "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 --config - 2>/dev/null) || return 1
        jq -er '.version|select(type=="string")' <<<"$raw" 2>/dev/null;;
      plex-media|plex-media-server)
        raw=$(update_version_exec "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 http://127.0.0.1:32400/identity 2>/dev/null) || return 1
        printf '%s' "$raw" | php -r '$x=@simplexml_load_string(stream_get_contents(STDIN),"SimpleXMLElement",LIBXML_NONET);if(!$x||$x->getName()!=="MediaContainer"||!isset($x["version"]))exit(1);echo (string)$x["version"];' 2>/dev/null;;
      qbittorrent)
        raw=$(update_version_exec "$name" cat /config/qBittorrent/qBittorrent.conf 2>/dev/null) || return 1
        ((${#raw}<=65536)) || return 1
        port=$(printf '%s\n' "$raw"|awk -F= '$1=="WebUI\\Port" {gsub(/\r/,"",$2);print $2;exit}')
        [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port>0&&10#$port<=65535)) || return 1
        update_version_exec "$name" curl --noproxy '*' --silent --fail --connect-timeout 1 --max-time 3 --max-filesize 65536 "http://127.0.0.1:$port/api/v2/app/version" 2>/dev/null;;
      *) return 1;;
    esac
}
update_capture_version() {
    local name="$1" container="$2" image="$3" inspected labels='{}' native=''
    # Bind labels to the immutable image captured by the installation journal.
    if inspected=$(docker_cmd image inspect "$image" 2>/dev/null) && jq -e --arg image "$image" 'length==1 and .[0].Id==$image' <<<"$inspected" >/dev/null 2>&1;then
        labels=$(jq -c '.[0].Config.Labels | if type=="object" then . else {} end' <<<"$inspected") || labels='{}'
    fi
    # Do not query a superseding container for an earlier update's version.
    if inspected=$(docker_cmd inspect "$name" 2>/dev/null) && jq -e --arg container "$container" --arg image "$image" 'length==1 and .[0].Id==$container and .[0].Image==$image and .[0].State.Running==true' <<<"$inspected" >/dev/null 2>&1;then
        native=$(update_native_version "$name" 2>/dev/null) || native=''
    fi
    [[ "$native" =~ ^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$ ]] || native=''
    jq -nc --argjson labels "$labels" --arg native "$native" --arg container "$container" --arg image "$image" --argjson at "$(date +%s)" '
      def version: if type=="string" and test("^[A-Za-z0-9][A-Za-z0-9._+~-]{0,127}$") then . else null end;
      ($labels["org.opencontainers.image.version"]|version) as $label |
      ($labels["org.opencontainers.image.revision"] // "" | if type=="string" and test("^[a-fA-F0-9]{7,64}$") then . else null end) as $revision |
      # Provider-specific build suffixes are evidence only when the image identifies
      # LinuxServer. Never strip arbitrary suffixes from other publishers.
      (($labels.build_version // "" | if type=="string" then . else "" end | test("linuxserver\\.io";"i")) or
       ($labels["org.opencontainers.image.vendor"] // "" | if type=="string" then . else "" end | test("^linuxserver(?:\\.io)?$";"i"))) as $ls |
      (if $ls and $label!=null then ([try ($label|capture("^v?(?<app>[0-9]+(?:\\.[0-9]+){1,3}[A-Za-z0-9._+~-]*)-ls[0-9]+$").app) catch null]|.[0] // null) else null end) as $upstream |
      {schema:2,applicationVersion:(if $native!="" then ($native|sub("^v(?=[0-9])";"")) else $upstream end),
       applicationVersionSource:(if $native!="" then "native-api" elif $upstream!=null then "linuxserver-image-label" else "unavailable" end),containerId:$container,imageId:$image,capturedAt:$at,
       version:(if $native!="" then $native else $label end),
       versionSource:(if $native!="" then "native-api" elif $label!=null then "image-label" else "unavailable" end),
       imageVersion:$label,revision:$revision}'
}
# Version reporting is optional. Empty, multi-document or malformed metadata
# cannot prevent durable update intent or post-install verification publication.
update_capture_version_safe() {
    local evidence
    if evidence=$(update_capture_version "$@" 2>/dev/null) &&
       evidence=$(jq -ces 'if length==1 and (.[0]|type)=="object" and .[0].schema==2 then .[0] else error("Invalid version evidence") end' <<<"$evidence" 2>/dev/null);then
        printf '%s\n' "$evidence"
    else
        log WARNING "$1: optional version metadata unavailable; digest, retained settings and readiness verification remain required" >&2
        printf 'null\n'
    fi
}
update_version_format_jq(){ cat <<'VERSION_FORMAT_JQ'
def application_version($e):
  $e.applicationVersion // (if $e.versionSource=="native-api" then ($e.version|sub("^v(?=[0-9])";"")) else null end);
def update_classification($j):
  application_version($j.versionBefore) as $a | application_version($j.versionAfter) as $b |
  if $j.kind=="plugin" then "plugin_update"
  elif $a!=null and $b!=null and $a!=$b then "application_version_changed"
  elif $a!=null and $b!=null and $j.previous!=$j.candidate then "image_rebuild"
  else "image_update_version_unavailable" end;
def version_transition($j):
  application_version($j.versionBefore) as $a | application_version($j.versionAfter) as $b |
  if $j.kind=="plugin" then "Version: "+($j.previous // "unknown")+" -> "+($j.candidate // "unknown")
  else (update_classification($j) as $kind |
    if $kind=="application_version_changed" then "Application version: "+$a+" -> "+$b
    elif $kind=="image_rebuild" then "Image rebuild; application version unchanged: "+$b
    else "Image updated; application version comparison unavailable." end)+
    (if ($j.versionBefore.imageVersion // $j.versionAfter.imageVersion // null)!=null then
      "\nImage build: "+($j.versionBefore.imageVersion // "unavailable")+" -> "+($j.versionAfter.imageVersion // "unavailable") else "" end)+
    (if $j.versionBefore.applicationVersionSource=="linuxserver-image-label" or $j.versionAfter.applicationVersionSource=="linuxserver-image-label" then
      "\nApplication version source includes publisher image labels." else "" end)
  end;

VERSION_FORMAT_JQ
}
