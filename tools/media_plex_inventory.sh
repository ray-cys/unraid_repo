# Read-only complete Docker inventory. Private Docker environment is never saved.
# Explicit exclusions are policy; removal/rename of a Plex instance needs no edit.
media_plex_inventory() {
    local root="${TMP_DIR:-${RUNTIME_DIR:-/tmp}}" before after inspect tmp id
    local -a ids=()
    MEDIA_PLEX_NAMES=()
    tmp=$(mktemp -d "$root/.plex-inventory.XXXXXX") || return 1
    before=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    if [[ -n "$before" ]];then
        mapfile -t ids <<<"$before"
        ((${#ids[@]}<=256)) || { rm -rf "$tmp";return 1; }
        timeout 15 docker inspect "${ids[@]}" | jq -ce '[.[]|{Id,Name,Image:.Config.Image,labels:(.Config.Labels // {}),mounts:[.Mounts[]?|{Destination,Type}]}]' >"$tmp/inventory" || { rm -rf "$tmp";return 1; }
        printf '%s\n' "$before" >"$tmp/ids"
        jq -e --rawfile ids "$tmp/ids" --argjson expected "${#ids[@]}" 'length==$expected and ([.[].Id]|unique|length)==$expected and all(.[];(.Id as $id|$ids|split("\n")|index($id)!=null) and (.Id|type)=="string" and (.Name|type)=="string" and (.Image|type)=="string")' "$tmp/inventory" >/dev/null || { rm -rf "$tmp";return 1; }
    else printf '[]' >"$tmp/inventory";fi
    after=$(timeout 10 docker ps -aq --no-trunc) || { rm -rf "$tmp";return 1; }
    [[ $(printf '%s\n' "$before"|sort) == "$(printf '%s\n' "$after"|sort)" ]] || { rm -rf "$tmp";return 1; }
    jq -r '.[]|select((.Image|test("(^|/)(plex|plexmediaserver|pms-docker)(:|@|$)";"i")) or .labels["unraid.media.plex"]=="true")|select(any(.mounts[];.Destination=="/config" and .Type=="bind"))|.Name|ltrimstr("/")' "$tmp/inventory" >"$tmp/names" || { rm -rf "$tmp";return 1; }
    while IFS= read -r id;do
        [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { rm -rf "$tmp";return 1; }
        local skip=false excluded
        for excluded in "${PLEX_EXCLUDED_CONTAINERS[@]}";do [[ "$id" != "$excluded" ]] || skip=true;done
        [[ "$skip" == true ]] || MEDIA_PLEX_NAMES+=("$id")
    done <"$tmp/names"
    rm -rf "$tmp"
}
