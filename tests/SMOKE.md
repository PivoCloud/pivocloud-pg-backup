# Smoke test (real binaries, ~3 min)

For a real end-to-end test against a live PostgreSQL, run this on any
machine that has Docker installed (Linux, macOS, WSL2). Captures
demonstrate every claim made in the companion Facebook post.

## Recipe

```bash
set -e

# 1. Spin up a throwaway Postgres
docker run -d --rm --name pg-test \
  -e POSTGRES_PASSWORD=test \
  -e POSTGRES_DB=demo \
  -p 5432:5432 \
  postgres:16

until docker exec pg-test pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done

# 2. Seed a few rows
docker exec -i pg-test psql -U postgres -d demo <<'SQL'
CREATE TABLE users (id serial primary key, email text, signed_up_at timestamptz default now());
INSERT INTO users (email) VALUES ('alice@example.com'), ('bob@example.com'), ('carol@example.com');
SELECT count(*) AS row_count FROM users;
SQL

# 3. Configure backup.env (docker mode)
cd /path/to/pivocloud-pg-backup
cp backup.env.example backup.env
sed -i.bak \
  -e 's|^MODE=.*|MODE=docker|' \
  -e "s|^BACKUP_DIR=.*|BACKUP_DIR=/tmp/pg-backup-test|" \
  -e 's|^GPG_PASSPHRASE=.*|GPG_PASSPHRASE=test-passphrase-do-not-use-in-prod|' \
  -e 's|^DOCKER_CONTAINER=.*|DOCKER_CONTAINER=pg-test|' \
  -e 's|^PG_USER=.*|PG_USER=postgres|' \
  -e 's|^PG_PASSWORD=.*|PG_PASSWORD=test|' \
  -e 's|^PG_DATABASE=.*|PG_DATABASE=demo|' \
  backup.env
rm -f backup.env.bak

# 4. Run backup
./pg-backup.sh
ls -lh /tmp/pg-backup-test/daily/

# Expect: one file like demo-daily-YYYYMMDD.sql.gpg, ~few hundred bytes

# 5. Restore into a fresh DB and verify row count survived round-trip
docker exec pg-test psql -U postgres -c "CREATE DATABASE demo_restored;"
DUMP=$(ls /tmp/pg-backup-test/daily/*.sql.gpg | head -1)
./pg-restore.sh "$DUMP" demo_restored

# 6. Sanity check — should print 3
docker exec pg-test psql -U postgres -d demo_restored -c "SELECT count(*) FROM users;"

# 7. Cleanup
docker stop pg-test
rm -rf /tmp/pg-backup-test backup.env
```

## Native mode

Same recipe, but install `postgresql-16` natively (or use the host's
existing Postgres), set `MODE=native`, `PG_HOST=localhost`,
`PG_PORT=5432`, and skip the `docker` parts. The `pg-backup.sh` /
`pg-restore.sh` calls are identical.

## What "passing" looks like

- `./pg-backup.sh` exits 0 and prints a `Backup complete: 1 database(s)` line.
- The output `.sql.gpg` file is non-empty and starts with the bytes `\x85` (PGP packet header), not `--` (would mean unencrypted SQL).
- `./pg-restore.sh ... demo_restored` exits 0.
- The final `SELECT count(*)` returns `3`.

If any of those four fail, do NOT publish the companion Facebook post —
the implicit promise of "fix all 7 points" is broken.

## What this test does NOT cover

- Long-running cron behaviour over weeks (rotation pruning kicks in only
  after `RETENTION_DAILY_DAYS` days have actually elapsed in mtime).
  Manually verify rotation by `touch -d '60 days ago' /tmp/pg-backup-test/daily/old-fake.sql.gpg`
  and re-running `./pg-backup.sh` — the file should be deleted.
- Healthcheck integration — sign up at healthchecks.io and verify
  pings arrive on `/start`, base URL, and `/fail`.
- Docker-without-sudo crontab edge cases — covered in README troubleshooting.
