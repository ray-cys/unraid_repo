#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$repo/user_script/backup_cache_appdata.sh"
APP_ARCHIVE_BYTES=([plex]=125000000000 [kometa]=7000000000 [small]=65000000 [growth]=3221225472)
PREVIOUS_ARCHIVE_BYTES=([plex]=124900000000 [kometa]=6990000000 [small]=64000000 [growth]=2147483648)
APP_COMPRESSION_SECONDS=([plex]=2947 [kometa]=197 [growth]=10)
APP_VERIFICATION_SECONDS=([plex]=367 [kometa]=23 [growth]=2)
body=$(build_backup_timing_highlight)
[[ "$body" == *'Backup timing: plex — archive 0h:49m:07s; verify 0h:06m:07s.'* ]]
[[ "$body" == *'Notable archive growth: growth'* && "$body" != *'Stream profile:'* && "$body" != *'Largest archives'* && "$body" != *'Notable archive growth: small'* ]]
full=$(build_largest_archives_report)
[[ "$full" == *'Stream profile:'* && "$full" == *'Largest archives'* ]]
printf 'One timing highlight, significant growth only, routine duplicate removal and full saved diagnostic profile retained\n'
