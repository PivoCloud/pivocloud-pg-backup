#!/usr/bin/env bash
# pg-backup.sh — encrypted PostgreSQL backups for VPS, Docker or native.
# Project: https://github.com/PivoCloud/pivocloud-pg-backup
# License: MIT

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${BACKUP_ENV:-$SCRIPT_DIR/backup.env}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing config: $ENV_FILE" >&2
  echo "Copy backup.env.example to backup.env and edit it." >&2
  exit 2
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

: "${MODE:?MODE must be set to 'docker' or 'native' in $ENV_FILE}"
: "${BACKUP_DIR:?BACKUP_DIR must be set in $ENV_FILE}"
: "${GPG_PASSPHRASE:?GPG_PASSPHRASE must be set in $ENV_FILE}"
: "${PG_USER:?PG_USER must be set in $ENV_FILE}"

RETENTION_DAILY_DAYS="${RETENTION_DAILY_DAYS:-30}"
RETENTION_MONTHLY_MONTHS="${RETENTION_MONTHLY_MONTHS:-12}"

DATE="$(date +%Y%m%d)"
MONTH="$(date +%Y%m)"
DAY_OF_MONTH="$(date +%d)"

mkdir -p "$BACKUP_DIR/daily" "$BACKUP_DIR/monthly"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

ping_healthcheck() {
  local suffix="$1"
  local message="$2"
  if [[ -n "${HEALTHCHECK_URL:-}" ]]; then
    curl -fsS --retry 3 --max-time 10 \
      "${HEALTHCHECK_URL}${suffix}" \
      --data-raw "$message" >/dev/null 2>&1 || true
  fi
}

on_error() {
  local exit_code=$?
  log "FAILED with exit code $exit_code"
  ping_healthcheck "/fail" "pg-backup failed at $(hostname) ($(date))"
  exit "$exit_code"
}
trap on_error ERR

ping_healthcheck "/start" "pg-backup started at $(hostname)"

dump_database() {
  local db="$1"
  case "$MODE" in
    docker)
      : "${DOCKER_CONTAINER:?DOCKER_CONTAINER must be set when MODE=docker}"
      docker exec \
        -e PGPASSWORD="${PG_PASSWORD:-}" \
        "$DOCKER_CONTAINER" \
        pg_dump \
          -U "$PG_USER" \
          -d "$db" \
          --no-owner \
          --no-privileges \
          --format=plain
      ;;
    native)
      PGPASSWORD="${PG_PASSWORD:-}" pg_dump \
        --host="${PG_HOST:-localhost}" \
        --port="${PG_PORT:-5432}" \
        --username="$PG_USER" \
        --dbname="$db" \
        --no-owner \
        --no-privileges \
        --format=plain
      ;;
    *)
      echo "Unknown MODE: '$MODE' (must be 'docker' or 'native')" >&2
      exit 2
      ;;
  esac
}

read_database_list() {
  if [[ -n "${DATABASES_FILE:-}" ]]; then
    if [[ ! -f "$DATABASES_FILE" ]]; then
      echo "DATABASES_FILE not found: $DATABASES_FILE" >&2
      exit 2
    fi
    grep -Ev '^[[:space:]]*(#|$)' "$DATABASES_FILE"
  elif [[ -n "${PG_DATABASE:-}" ]]; then
    printf '%s\n' "$PG_DATABASE"
  else
    echo "Set either PG_DATABASE or DATABASES_FILE in $ENV_FILE" >&2
    exit 2
  fi
}

backed_up=0
while IFS= read -r db; do
  [[ -z "$db" ]] && continue

  daily_file="$BACKUP_DIR/daily/${db}-daily-${DATE}.sql.gpg"
  log "Backing up '$db' (mode=$MODE) -> $daily_file"

  # Atomic write: a failed pg_dump must not clobber an existing same-day backup.
  tmp_file="${daily_file}.tmp.$$"
  trap 'rm -f "$tmp_file"' EXIT
  dump_database "$db" \
    | gpg --batch --yes --quiet \
          --symmetric --cipher-algo AES256 \
          --passphrase-fd 3 \
          --output "$tmp_file" 3<<<"$GPG_PASSPHRASE"
  mv "$tmp_file" "$daily_file"
  trap - EXIT

  size=$(stat -c%s "$daily_file" 2>/dev/null || stat -f%z "$daily_file")
  log "  -> wrote $size bytes (encrypted)"

  if [[ "$DAY_OF_MONTH" == "01" ]]; then
    monthly_file="$BACKUP_DIR/monthly/${db}-monthly-${MONTH}.sql.gpg"
    cp "$daily_file" "$monthly_file"
    log "  -> snapshotted to monthly: $monthly_file"
  fi

  backed_up=$((backed_up + 1))
done < <(read_database_list)

if [[ "$backed_up" -eq 0 ]]; then
  echo "No databases were backed up. Check PG_DATABASE / DATABASES_FILE." >&2
  exit 1
fi

log "Pruning daily backups older than $RETENTION_DAILY_DAYS days"
find "$BACKUP_DIR/daily" -type f -name '*.sql.gpg' \
  -mtime +"$RETENTION_DAILY_DAYS" -print -delete || true

monthly_age_days=$(( 30 * RETENTION_MONTHLY_MONTHS ))
log "Pruning monthly backups older than $monthly_age_days days"
find "$BACKUP_DIR/monthly" -type f -name '*.sql.gpg' \
  -mtime +"$monthly_age_days" -print -delete || true

log "Backup complete: $backed_up database(s)"
ping_healthcheck "" "pg-backup OK at $(hostname) — $backed_up db(s)"
