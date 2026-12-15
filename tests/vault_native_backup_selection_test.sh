#!/usr/bin/env bash
# Real local rsync and hashing; no SSH, Docker, production paths or application actions.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export PATH="/opt/homebrew/opt/findutils/libexec/gnubin:/opt/homebrew/opt/coreutils/libexec/gnubin:/opt/homebrew/bin:$PATH"
TEST_ROOT=$(mktemp -d /tmp/vault-native-selection.XXXXXX)
trap 'rm -rf -- "${TEST_ROOT:?}"' EXIT
source "$ROOT/user_script/backup_vault_remote.sh"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
labels=()
for job in "${BACKUP_JOBS[@]}"; do labels+=("${job%%|*}"); done
[[ "${labels[*]}" == 'appdata flash arr_backup user_scripts photos operations_state' ]] || fail 'unexpected vault sources'
backup_phase() { :; }
backup_source_ready() { [[ -d "$1" && ! -L "$1" ]]; }
log() { :; }
TMP_DIR="$TEST_ROOT/work"; mkdir "$TMP_DIR"
arr="$TEST_ROOT/arr"; selected="$TEST_ROOT/selected"
mkdir -p "$arr/sonarr" "$arr/radarr" "$arr/sabnzbd/nzb" "$selected"
printf sonarr >"$arr/sonarr/native.zip"
printf radarr >"$arr/radarr/native.zip"
printf config >"$arr/sabnzbd/sabnzbd_backup_5.2_2026.zip"
printf nzb >"$arr/sabnzbd/nzb/job.nzb.gz"
printf stray >"$arr/sabnzbd/stray.nzb"
printf other >"$arr/sabnzbd/other.zip"
printf incomplete >"$arr/sabnzbd/sabnzbd_backup_incomplete.zip.tmp"
build_manifest arr_backup "$arr" "$TMP_DIR/arr.sha256" || fail 'manifest creation'
[[ ${MANIFEST_FILES[arr_backup]} == 3 ]] || fail 'SAB non-configuration file selected'
before=$(vault_inventory "$arr" arr_backup)
printf changed >>"$arr/sabnzbd/nzb/job.nzb.gz"
[[ "$before" == "$(vault_inventory "$arr" arr_backup)" ]] || fail 'excluded NZB changed fingerprint'
options=(); vault_job_rsync_args arr_backup options
rsync "${options[@]}" "$arr/" "$selected/" >/dev/null
(cd "$selected" && sha256sum -c "$TMP_DIR/arr.sha256" >/dev/null)
(cd "$selected" && find . -type f -print0 | sort -z) >"$TMP_DIR/copied"
sort -z "$TMP_DIR/arr.sha256.files" >"$TMP_DIR/expected"
cmp "$TMP_DIR/copied" "$TMP_DIR/expected" || fail 'transfer and manifest selections differ'
[[ -f "$arr/sabnzbd/nzb/job.nzb.gz" ]] || fail 'local NZB removed'
printf changed >>"$arr/sabnzbd/sabnzbd_backup_5.2_2026.zip"
[[ "$before" != "$(vault_inventory "$arr" arr_backup)" ]] || fail 'configuration change missed'
# Non-Arr jobs must retain their original selection, even with similar filenames.
vault_job_rsync_args photos options
[[ " ${options[*]} " != *'sabnzbd'* ]] || fail 'filter leaked to other jobs'
build_manifest photos "$arr" "$TMP_DIR/photos.sha256"
[[ ${MANIFEST_FILES[photos]} == 6 ]] || fail 'non-Arr inventory changed'
# Exercise the actual transfer and remote-checksum path through a local SSH
# substitute. No command can reach ISS or another host.
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/remote/manifests" "$TEST_ROOT/remote/arr_backup/sabnzbd/nzb"
cat >"$TEST_ROOT/bin/local-ssh" <<'SSH'
#!/usr/bin/env bash
set -e
while [[ $# -gt 0 && "$1" != fixture ]]; do shift; done
[[ $# -gt 0 ]] || exit 1
shift
exec bash -c "$*"
SSH
chmod 755 "$TEST_ROOT/bin/local-ssh"
export RSYNC_RSH="$TEST_ROOT/bin/local-ssh"
REMOTE=fixture; REMOTE_PARTIAL="$TEST_ROOT/remote"; LOG_FILE="$TEST_ROOT/transfer.log"
: >"$LOG_FILE"
printf old >"$REMOTE_PARTIAL/arr_backup/sabnzbd/nzb/old.nzb"
backup_lease_alive() { return 0; }
backup_start_notify() { :; }
vault_profile_record() { :; }
ssh_exec() { bash -c "$1"; }
DRY_RUN=false; PRIORITY_PREFIX=(); BA_ACTIVE=false
transfer_job arr_backup "$arr" "$TMP_DIR/transfer.sha256" || fail 'verified configuration-only transfer'
[[ "$FILES_VERIFIED" == 3 && ! -e "$REMOTE_PARTIAL/arr_backup/sabnzbd/nzb" ]] || fail 'verified counts/excluded staged payload wrong'
[[ -f "$arr/sabnzbd/nzb/job.nzb.gz" ]] || fail 'source NZB changed by transfer'
# Capacity uses the same filtered rsync options as transfer.
BACKUP_JOBS=("arr_backup|$arr")
TMP_DIR="$TEST_ROOT/work"; REMOTE=fixture; REMOTE_PARTIAL=/fixture
VAULT_RESERVE_BYTES=0
rsync() {
 [[ " $* " == *' --dry-run '* && " $* " == *' --exclude=/sabnzbd/*** '* ]] || return 1
 printf 'Total transferred file size: 42 bytes\n'
}
ssh_exec() { printf 'Filesystem 1B-blocks Used Available Use%% Mounted\nfixture 1000 0 1000 0%% /fixture\n'; }
vault_space_preflight || fail 'filtered capacity estimation'
printf 'Native Arr/SAB selection passed: exact manifest/transfer agreement, NZB exclusion, source preservation, change detection and capacity parity\n'
