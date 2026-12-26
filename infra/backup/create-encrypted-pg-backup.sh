#!/usr/bin/env bash
# Operator-invoked only. Encrypt a logical dump and publish its catalog last.
set -euo pipefail
umask 077
if [[ $# != 3 ]]; then
  printf '%s\n' "Usage: $0 <approved-pg-service-name> <existing-private-output-dir> <age-public-recipient>" >&2
  exit 2
fi
: "${PGSERVICEFILE:?Use a private libpq service configuration}"
: "${PGPASSFILE:?Use a private libpq password file}"
: "${THINKFRAME_BACKUP_CONTEXT_FILE:?Supply reviewed environment, schema, image and recovery-point metadata}"
exec /usr/bin/python3 -I "$(dirname -- "$0")/backup_catalog.py" create "$1" "$2" "$3"
