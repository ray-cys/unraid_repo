# Private disposable native Plex verifier; never reads production database files.
plex_sqlite_run() {
    local root="$1";shift
    env LD_LIBRARY_PATH="$root/lib" LD_LOADER_PATH="$root/lib/ld-musl-x86_64.so.1" "$root/Plex SQLite" "$@"
}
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
