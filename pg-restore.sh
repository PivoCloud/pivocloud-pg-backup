#!/usr/bin/env bash
# pg-restore.sh — decrypt and restore an encrypted PostgreSQL dump.
# Project: https://github.com/PivoCloud/pivocloud-pg-backup
# License: MIT

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: pg-restore.sh <encrypted-dump.sql.gpg> [target-database]

Examples:
  pg-restore.sh /var/backups/pg/daily/myapp-daily-20260429.sql.gpg
  pg-restore.sh /var/backups/pg/daily/myapp-daily-20260429.sql.gpg myapp_test

If target-database is omitted, the dump is fed to psql with no -d (the dump
itself contains \connect statements). Specify a target-database to redirect
the restore to a different DB (recommended for restoration testing).
EOF
}

if [[ $# -lt 1 || "$1" == "-h" || "$1" == "--help" ]]; then
  usage
  exit 0
fi

INPUT="$1"
TARGET_DB="${2:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${BACKUP_ENV:-$SCRIPT_DIR/backup.env}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing config: $ENV_FILE" >&2
  exit 2
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

: "${MODE:?MODE must be set in $ENV_FILE}"
: "${GPG_PASSPHRASE:?GPG_PASSPHRASE must be set in $ENV_FILE}"
: "${PG_USER:?PG_USER must be set in $ENV_FILE}"

if [[ ! -f "$INPUT" ]]; then
  echo "File not found: $INPUT" >&2
  exit 2
fi

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

TMP="$(mktemp -t pg-restore-XXXXXX.sql)"
trap 'rm -f "$TMP"' EXIT

log "Decrypting $INPUT"
gpg --batch --yes --quiet \
    --decrypt \
    --passphrase-fd 3 \
    --output "$TMP" \
    "$INPUT" 3<<<"$GPG_PASSPHRASE"

lines=$(wc -l <"$TMP")
log "Decrypted: $lines lines"

run_psql() {
  case "$MODE" in
    docker)
      : "${DOCKER_CONTAINER:?DOCKER_CONTAINER must be set when MODE=docker}"
      if [[ -n "$TARGET_DB" ]]; then
        docker exec -i \
          -e PGPASSWORD="${PG_PASSWORD:-}" \
          "$DOCKER_CONTAINER" \
          psql -v ON_ERROR_STOP=1 -U "$PG_USER" -d "$TARGET_DB"
      else
        docker exec -i \
          -e PGPASSWORD="${PG_PASSWORD:-}" \
          "$DOCKER_CONTAINER" \
          psql -v ON_ERROR_STOP=1 -U "$PG_USER"
      fi
      ;;
    native)
      if [[ -n "$TARGET_DB" ]]; then
        PGPASSWORD="${PG_PASSWORD:-}" psql \
          -v ON_ERROR_STOP=1 \
          --host="${PG_HOST:-localhost}" \
          --port="${PG_PORT:-5432}" \
          --username="$PG_USER" \
          --dbname="$TARGET_DB"
      else
        PGPASSWORD="${PG_PASSWORD:-}" psql \
          -v ON_ERROR_STOP=1 \
          --host="${PG_HOST:-localhost}" \
          --port="${PG_PORT:-5432}" \
          --username="$PG_USER"
      fi
      ;;
    *)
      echo "Unknown MODE: '$MODE'" >&2
      exit 2
      ;;
  esac
}

log "Restoring (mode=$MODE${TARGET_DB:+, target=$TARGET_DB})"
run_psql <"$TMP"

log "Restore complete"
