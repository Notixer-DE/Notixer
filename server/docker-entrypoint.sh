#!/bin/sh
set -eu

# Accept DATABASE_URL from external deployments. Compose supplies the password
# separately so URL syntax never changes the PostgreSQL credentials.
if [ -z "${DATABASE_URL:-}" ] && [ -n "${NOTER_POSTGRES_PASSWORD:-}" ]; then
  encoded_password=$(printf '%s' "$NOTER_POSTGRES_PASSWORD" |
    od -An -v -tx1 | tr -d ' \n' | sed 's/../%&/g')
  export DATABASE_URL="postgres://notixer:$encoded_password@postgres:5432/notixer"
  unset NOTER_POSTGRES_PASSWORD
fi
exec "$(dirname "$0")/../libexec/noter-server" "$@"
