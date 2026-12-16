# Completed archives are root-controlled and readable by the Unraid users group.
# Private state and recovery-inventory subtrees are outside this shallow policy.
backup_artifact_directory_permissions() {
    local root="$1"
    [[ -d "$root" && ! -L "$root" && "$(realpath -m -- "$root")" == "${root%/}" ]] || return 1
    chown 0:100 -- "$root" && chmod 0750 -- "$root"
}
backup_artifact_permissions() {
    local root="$1" file
    backup_artifact_directory_permissions "$root" || return 1
    while IFS= read -r -d '' file;do
        [[ -f "$file" && ! -L "$file" && $(stat -c %h -- "$file") == 1 ]] || return 1
        chown 0:100 -- "$file" && chmod 0640 -- "$file" || return 1
    done < <(find "$root" -mindepth 1 -maxdepth 1 -type f \( -name '*.tar.gz' -o -name '*.zip' -o -name '*.sha256' -o -name backup_manifest.tsv \) -print0)
}
