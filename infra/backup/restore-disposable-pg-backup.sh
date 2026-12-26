#!/usr/bin/env bash
# Explicit local recovery only. Never creates, cleans or activates a database.
set -euo pipefail
umask 077
if [[ $# != 8 ]]; then
  printf '%s\n' "Usage: $0 <encrypted-dump> <approved-sha256> <age-identity-file> <private-temp-root> <local-port> <restore-user> <disposable-database> <exact-confirmation>" >&2
  exit 2
fi
: "${PGPASSFILE:?Use an operator-owned local libpq password file}"
exec /usr/bin/python3 -I "$(dirname -- "$0")/backup_catalog.py" restore-disposable "$@"
