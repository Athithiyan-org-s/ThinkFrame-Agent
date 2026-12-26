#!/usr/bin/env bash
# Copy cataloged encrypted sets, read back their bytes, then record completion.
# This never performs remote sync, deletion or mutable-object replacement.
set -euo pipefail
umask 077
[[ $# == 0 ]]
: "${RCLONE_CONFIG:?Supply a restricted archive credential file}"
: "${THINKFRAME_ARCHIVE_PREFIX:?Set the dedicated destination within the archive remote}"
exec /usr/bin/python3 -I "$(dirname -- "$0")/backup_catalog.py" replicate /var/lib/thinkframe-backups
