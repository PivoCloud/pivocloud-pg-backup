#!/usr/bin/env bash
# tests/mock-smoke.sh — exercises pg-backup.sh and pg-restore.sh end-to-end
# against MOCKED pg_dump / gpg / docker / psql / curl binaries.
#
# Use this when you don't have Docker + Postgres handy and just want to
# verify the script logic (argument dispatching, file layout, multi-DB
# loop, error paths). For a real-binary smoke test against a live
# Postgres, see tests/SMOKE.md.
#
# Run from repo root:    bash tests/mock-smoke.sh

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d -t pg-backup-mock-XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/bin" "$TEST_DIR/backups"

# ---------- mock binaries ----------

cat > "$TEST_DIR/bin/pg_dump" <<'EOF'
#!/usr/bin/env bash
echo "-- mock pg_dump invoked: $*"
echo "CREATE TABLE t (id int, v text);"
echo "INSERT INTO t VALUES (1, 'alpha'), (2, 'beta');"
EOF

cat > "$TEST_DIR/bin/gpg" <<'EOF'
#!/usr/bin/env bash
op=""
output=""
input=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) output="$2"; shift 2;;
    --symmetric) op="encrypt"; shift;;
    --decrypt) op="decrypt"; shift;;
    --passphrase-fd) shift 2;;
    --batch|--yes|--quiet) shift;;
    --cipher-algo) shift 2;;
    -*) shift;;
    *) input="$1"; shift;;
  esac
done

if [[ "$op" == "encrypt" ]]; then
  { echo "GPG-MOCK-ENCRYPTED-V1"; cat; } > "$output"
elif [[ "$op" == "decrypt" ]]; then
  tail -n +2 "$input" > "$output"
fi
EOF

cat > "$TEST_DIR/bin/docker" <<'EOF'
#!/usr/bin/env bash
shift
while [[ "$1" == "-i" || "$1" == "-e" ]]; do
  if [[ "$1" == "-e" ]]; then shift 2; else shift; fi
done
shift
exec "$@"
EOF

cat > "$TEST_DIR/bin/psql" <<'EOF'
#!/usr/bin/env bash
echo "-- mock psql args: $*" >&2
cat > "$TEST_DIR_FOR_PSQL/last-restore.sql" 2>/dev/null || cat >/dev/null
EOF
# Bind the test dir into psql so it can write the captured input
sed -i "s|\$TEST_DIR_FOR_PSQL|$TEST_DIR|" "$TEST_DIR/bin/psql"

cat > "$TEST_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
:
EOF

chmod +x "$TEST_DIR"/bin/*

# Force PATH so mocks are picked up before any real binaries.
export PATH="$TEST_DIR/bin:$PATH"

cd "$REPO_DIR"

pass=0
fail=0
failures=()

assert() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then
    printf '  \033[32m✓\033[0m %s\n' "$name"
    pass=$((pass + 1))
  else
    printf '  \033[31m✗\033[0m %s\n' "$name"
    fail=$((fail + 1))
    failures+=("$name")
  fi
}

# ---------- TEST 1: docker mode, single DB ----------

echo
echo "TEST 1: MODE=docker, single DB"
cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$TEST_DIR/backups
GPG_PASSPHRASE=test-pass
PG_DATABASE=demo
PG_USER=postgres
PG_PASSWORD=test
DOCKER_CONTAINER=pg-test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null

DUMP="$TEST_DIR/backups/daily/demo-daily-$(date +%Y%m%d).sql.gpg"
assert "daily file created"            test -f "$DUMP"
assert "file has encryption marker"     grep -q "GPG-MOCK-ENCRYPTED-V1" "$DUMP"
assert "no monthly snapshot today"      test ! -f "$TEST_DIR/backups/monthly/demo-monthly-$(date +%Y%m).sql.gpg"
# Monthly is only created on day-of-month=01; we don't fake the date here.

# ---------- TEST 2: native mode ----------

echo
echo "TEST 2: MODE=native"
cat > "$TEST_DIR/backup.env" <<EOF
MODE=native
BACKUP_DIR=$TEST_DIR/backups-native
GPG_PASSPHRASE=test-pass
PG_HOST=localhost
PG_PORT=5432
PG_DATABASE=demo
PG_USER=postgres
PG_PASSWORD=test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null
assert "native daily file created"      test -f "$TEST_DIR/backups-native/daily/demo-daily-$(date +%Y%m%d).sql.gpg"

# ---------- TEST 3: encrypt → decrypt → restore round-trip ----------

echo
echo "TEST 3: round-trip restore"
DUMP_NATIVE="$TEST_DIR/backups-native/daily/demo-daily-$(date +%Y%m%d).sql.gpg"
BACKUP_ENV="$TEST_DIR/backup.env" ./pg-restore.sh "$DUMP_NATIVE" demo_test >/dev/null

assert "restore captured psql input"    test -f "$TEST_DIR/last-restore.sql"
assert "restored SQL contains CREATE"   grep -q "CREATE TABLE t" "$TEST_DIR/last-restore.sql"
assert "restored SQL contains INSERT"   grep -q "INSERT INTO t" "$TEST_DIR/last-restore.sql"

# ---------- TEST 4: multi-DB via DATABASES_FILE ----------

echo
echo "TEST 4: multi-DB"
cat > "$TEST_DIR/databases.txt" <<EOF
# comment ignored
app1
app2

analytics
EOF

cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$TEST_DIR/backups-multi
GPG_PASSPHRASE=test-pass
DATABASES_FILE=$TEST_DIR/databases.txt
PG_USER=postgres
PG_PASSWORD=test
DOCKER_CONTAINER=pg-test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null

assert "app1 dump created"             test -f "$TEST_DIR/backups-multi/daily/app1-daily-$(date +%Y%m%d).sql.gpg"
assert "app2 dump created"             test -f "$TEST_DIR/backups-multi/daily/app2-daily-$(date +%Y%m%d).sql.gpg"
assert "analytics dump created"        test -f "$TEST_DIR/backups-multi/daily/analytics-daily-$(date +%Y%m%d).sql.gpg"
assert "no comment-line dump"          bash -c "! ls $TEST_DIR/backups-multi/daily/comment* 2>/dev/null"

# ---------- TEST 5: missing required var → non-zero exit ----------

echo
echo "TEST 5: error handling"
cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$TEST_DIR/should-not-be-used
GPG_PASSPHRASE=x
PG_USER=postgres
DOCKER_CONTAINER=pg
EOF

# No PG_DATABASE and no DATABASES_FILE
if BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null 2>&1; then
  printf '  \033[31m✗\033[0m exits non-zero on missing PG_DATABASE\n'
  fail=$((fail + 1))
  failures+=("exits non-zero on missing PG_DATABASE")
else
  printf '  \033[32m✓\033[0m exits non-zero on missing PG_DATABASE\n'
  pass=$((pass + 1))
fi

# ---------- TEST 6: pg-restore.sh --help ----------

echo
echo "TEST 6: --help"
assert "restore --help mentions Usage"  bash -c "./pg-restore.sh --help | grep -q Usage"

# ---------- TEST 7: failed pg_dump must not clobber existing same-day backup ----------

echo
echo "TEST 7: failed dump preserves prior same-day backup"
cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$TEST_DIR/backups-preserve
GPG_PASSPHRASE=test-pass
PG_DATABASE=demo
PG_USER=postgres
PG_PASSWORD=test
DOCKER_CONTAINER=pg-test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null
PRESERVE_DUMP="$TEST_DIR/backups-preserve/daily/demo-daily-$(date +%Y%m%d).sql.gpg"
ORIGINAL_HASH="$(md5sum "$PRESERVE_DUMP" | awk '{print $1}')"

# Swap pg_dump for a failing variant.
cat > "$TEST_DIR/bin/pg_dump" <<'EOF'
#!/usr/bin/env bash
echo "mock pg_dump: simulated failure" >&2
exit 1
EOF
chmod +x "$TEST_DIR/bin/pg_dump"

if BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null 2>&1; then
  printf '  \033[31m✗\033[0m failing pg_dump exits non-zero\n'
  fail=$((fail + 1)); failures+=("failing pg_dump exits non-zero")
else
  printf '  \033[32m✓\033[0m failing pg_dump exits non-zero\n'
  pass=$((pass + 1))
fi

NEW_HASH="$(md5sum "$PRESERVE_DUMP" 2>/dev/null | awk '{print $1}')"
assert "prior same-day backup preserved"  test "$ORIGINAL_HASH" = "$NEW_HASH"
assert "no .tmp.<pid> fragment left behind" \
  bash -c "! ls $TEST_DIR/backups-preserve/daily/*.tmp.* 2>/dev/null"

# Restore the working pg_dump mock so any later tests still work.
cat > "$TEST_DIR/bin/pg_dump" <<'EOF'
#!/usr/bin/env bash
echo "-- mock pg_dump invoked: $*"
echo "CREATE TABLE t (id int, v text);"
echo "INSERT INTO t VALUES (1, 'alpha'), (2, 'beta');"
EOF
chmod +x "$TEST_DIR/bin/pg_dump"

# ---------- TEST 8: retention pruning ----------
# `find -mtime +N -delete` is the script's only data-destruction path; a bug
# here either (a) deletes recent backups or (b) keeps old ones forever.

echo
echo "TEST 8: retention pruning (daily >30d, monthly >360d)"
RETENTION_DIR="$TEST_DIR/backups-retention"
mkdir -p "$RETENTION_DIR/daily" "$RETENTION_DIR/monthly"

touch -d "60 days ago"  "$RETENTION_DIR/daily/demo-daily-20260201.sql.gpg"
touch -d "10 days ago"  "$RETENTION_DIR/daily/demo-daily-20260420.sql.gpg"
touch -d "400 days ago" "$RETENTION_DIR/monthly/demo-monthly-202503.sql.gpg"
touch -d "60 days ago"  "$RETENTION_DIR/monthly/demo-monthly-202602.sql.gpg"

cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$RETENTION_DIR
GPG_PASSPHRASE=test-pass
PG_DATABASE=demo
PG_USER=postgres
PG_PASSWORD=test
DOCKER_CONTAINER=pg-test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null

assert "old daily (>30d) was pruned" \
  bash -c "! test -e '$RETENTION_DIR/daily/demo-daily-20260201.sql.gpg'"
assert "recent daily (<30d) was preserved" \
  test -e "$RETENTION_DIR/daily/demo-daily-20260420.sql.gpg"
assert "today's daily was created" \
  test -e "$RETENTION_DIR/daily/demo-daily-$(date +%Y%m%d).sql.gpg"
assert "old monthly (>360d) was pruned" \
  bash -c "! test -e '$RETENTION_DIR/monthly/demo-monthly-202503.sql.gpg'"
assert "recent monthly (<360d) was preserved" \
  test -e "$RETENTION_DIR/monthly/demo-monthly-202602.sql.gpg"

# ---------- TEST 9: monthly snapshot on day-of-month=01 ----------
# Shadow `date +%d` to return "01"; pass everything else through to /usr/bin/date.

echo
echo "TEST 9: monthly snapshot on day-of-month=01"
cat > "$TEST_DIR/bin/date" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "+%d" ]]; then
  echo "01"
else
  exec /usr/bin/date "$@"
fi
EOF
chmod +x "$TEST_DIR/bin/date"

MONTHLY_DIR="$TEST_DIR/backups-monthly"
cat > "$TEST_DIR/backup.env" <<EOF
MODE=docker
BACKUP_DIR=$MONTHLY_DIR
GPG_PASSPHRASE=test-pass
PG_DATABASE=demo
PG_USER=postgres
PG_PASSWORD=test
DOCKER_CONTAINER=pg-test
EOF

BACKUP_ENV="$TEST_DIR/backup.env" ./pg-backup.sh >/dev/null

EXPECTED_DAILY="$MONTHLY_DIR/daily/demo-daily-$(/usr/bin/date +%Y%m%d).sql.gpg"
EXPECTED_MONTHLY="$MONTHLY_DIR/monthly/demo-monthly-$(/usr/bin/date +%Y%m).sql.gpg"

assert "monthly snapshot created on day-01" test -e "$EXPECTED_MONTHLY"
assert "monthly is byte-identical to today's daily" \
  bash -c "cmp -s '$EXPECTED_DAILY' '$EXPECTED_MONTHLY'"

rm -f "$TEST_DIR/bin/date"

# ---------- summary ----------

echo
total=$((pass + fail))
if [[ "$fail" -eq 0 ]]; then
  printf '\033[32mAll %d checks passed.\033[0m\n' "$total"
  exit 0
else
  printf '\033[31m%d/%d checks failed:\033[0m\n' "$fail" "$total"
  for f in "${failures[@]}"; do printf '  - %s\n' "$f"; done
  exit 1
fi
