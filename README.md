# pivocloud-pg-backup

[![tests](https://github.com/PivoCloud/pivocloud-pg-backup/actions/workflows/test.yml/badge.svg)](https://github.com/PivoCloud/pivocloud-pg-backup/actions/workflows/test.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> **Encrypted, rotated, alertable PostgreSQL backups for any VPS — Docker or native — in one bash script.**

A small, dependency-light backup tool for self-hosted PostgreSQL on a VPS (Hetzner, DigitalOcean, OVH, AWS Lightsail, Octenium, Algérie Télécom, IONOS, Contabo, any provider). Works whether your Postgres runs **inside a Docker container** or **directly on the host**. Encrypts each dump with GPG/AES-256, rotates daily and monthly snapshots, and pings a healthcheck endpoint so you know the day a backup silently fails.

Built and maintained by [PivoCloud](https://pivocloud.com) — managed Docker hosting in Algeria.

**Keywords:** postgres backup script, pg_dump cron automation, docker postgres backup, encrypted postgresql backup, vps database backup bash, gpg backup script, postgresql backup retention rotation, self-hosted postgres backup, postgres backup linux, restore test postgres, healthchecks.io postgres, backup PostgreSQL Algérie, sauvegarde base de données VPS, conformité ANPDP loi 25-11, hébergement Algérie PostgreSQL.

---

## Why this exists

Most VPS deployments end up with one of:

- A `pg_dump` cron line written six months ago, stored on the **same disk** as the database itself (so a disk failure takes both with it).
- An untested `.sql` dump that nobody has ever restored — *if you've never restored it, you don't have a backup, you have a file called backup.*
- A daily dump with no retention, eating disk space until it crashes the server.
- No alert when the cron silently breaks for three weeks.
- A plaintext dump containing user data sitting on a foreign VPS — hello GDPR / loi 25-11 / ANPDP exposure.

This script fixes all five in one config file.

---

## What you get

- **Single bash script**, no runtime, no daemon, no compiler. Just `bash`, `pg_dump`, `gpg`, `find`, `curl`.
- **Two modes** in one script: `MODE=docker` (uses `docker exec <container> pg_dump`) or `MODE=native` (calls `pg_dump` directly against `localhost` or any reachable Postgres).
- **Encryption at rest**: every dump is `gpg --symmetric --cipher-algo AES256` with a passphrase you control. A leaked dump file is useless without it.
- **Dual retention policy**: 30 daily snapshots + 12 monthly snapshots = roughly one year of point-in-day coverage with bounded disk use.
- **Multiple databases per server**: list them in a `databases.txt`, the loop is automatic.
- **Healthcheck pings**: optional integration with [healthchecks.io](https://healthchecks.io) (free tier) — get an email/SMS/Slack alert the day a cron breaks. The script pings `.../start`, the success URL, or `.../fail` on error, all wrapped in a `trap`.
- **Restoration helper** (`pg-restore.sh`) — decrypt + restore in one command, into the original DB or into a test DB for verification drills.
- **MIT license**, fork it, vendor it, ship it.

---

## Quick start

### 1. Install on the server (where Postgres lives, or where you have network access to it)

```bash
git clone https://github.com/PivoCloud/pivocloud-pg-backup.git /opt/pivocloud-pg-backup
cd /opt/pivocloud-pg-backup
cp backup.env.example backup.env
chmod 600 backup.env       # keep secrets readable only to root
chmod +x pg-backup.sh pg-restore.sh
```

### 2. Generate a passphrase

```bash
openssl rand -base64 48
```

Paste it into `backup.env` as `GPG_PASSPHRASE`. **Save a copy in your password manager.** Without it, the dumps cannot be decrypted.

### 3. Configure the rest of `backup.env`

#### Mode: Docker

```ini
MODE=docker
BACKUP_DIR=/var/backups/pg
DOCKER_CONTAINER=postgres        # name of your running Postgres container
PG_USER=postgres
PG_PASSWORD=your-pg-password
PG_DATABASE=myapp
```

The user running the cron must be in the `docker` group, OR the cron line must use `sudo` — see step 5.

#### Mode: Native

```ini
MODE=native
BACKUP_DIR=/var/backups/pg
PG_HOST=localhost
PG_PORT=5432
PG_USER=postgres
PG_PASSWORD=your-pg-password
PG_DATABASE=myapp
```

For passwordless local connections, omit `PG_PASSWORD` and configure `~/.pgpass` (chmod 600) instead — `pg_dump` reads it automatically.

### 4. Test it once, manually

```bash
./pg-backup.sh
ls -lh /var/backups/pg/daily/
```

You should see one file: `myapp-daily-YYYYMMDD.sql.gpg`.

### 5. Add to crontab

```bash
sudo crontab -e
```

Append:

```cron
# pivocloud-pg-backup — daily at 03:00
0 3 * * * /opt/pivocloud-pg-backup/pg-backup.sh >> /var/log/pg-backup.log 2>&1
```

For Docker mode without a docker-group user:

```cron
0 3 * * * cd /opt/pivocloud-pg-backup && /usr/bin/sudo /usr/bin/bash pg-backup.sh >> /var/log/pg-backup.log 2>&1
```

### 6. Test the restore (do this NOW, not the day you need it)

Restore the latest dump into a throwaway test database:

```bash
# Docker mode
docker exec -u postgres postgres createdb myapp_restore_test

# Native mode
sudo -u postgres createdb myapp_restore_test
```

```bash
./pg-restore.sh /var/backups/pg/daily/myapp-daily-YYYYMMDD.sql.gpg myapp_restore_test
```

Then run a sanity check on a known table:

```bash
psql -U postgres -d myapp_restore_test -c "SELECT count(*) FROM users;"
```

Drop the test DB when done. **Schedule a calendar reminder to repeat this drill quarterly.**

### 7. Wire up the healthcheck (recommended)

1. Sign up free at [healthchecks.io](https://healthchecks.io).
2. Create a check, period = 1 day, grace = 1 hour.
3. Copy the ping URL into `HEALTHCHECK_URL` in `backup.env`.
4. Add an email or Slack/Discord/SMS notifier on that check.

You'll get pinged the day the backup silently fails.

---

## Multiple databases on one server

In `backup.env`:

```ini
DATABASES_FILE=/etc/pg-backup/databases.txt
```

Then create `/etc/pg-backup/databases.txt`:

```
myapp
analytics
billing
```

Comment lines (`#`) and blank lines are ignored. The script loops the dump per database.

---

## How retention works

- `daily/` keeps everything for `RETENTION_DAILY_DAYS` days (default: 30).
- `monthly/` is populated **on the 1st of each month** by copying that day's daily dump, and pruned after `RETENTION_MONTHLY_MONTHS` × 30 days (default: 12 months).
- Pruning uses `find -mtime`, so it's filesystem-mtime based — don't `touch` the files.

You'll have at most 30 + 12 ≈ 42 files per database. For a 1 GB DB, that's ~12-25 GB of disk depending on compression in your data.

---

## What this does NOT do

- **Off-site replication.** Backups stay on the server they were created on. Combine with `rclone`, `aws s3 cp`, `restic`, or `borg` to push the encrypted `.gpg` files to S3, B2, MinIO, or another VPS. Because they're already encrypted, it's safe to send them to any object store.
- **Point-in-time recovery (PITR).** This is `pg_dump`-based, granularity = 1 day. For minute-granularity PITR you want WAL archiving + `pg_basebackup` — different tool.
- **Schema-level filtering.** Always full database. If you need partial dumps, fork and add `pg_dump --table=...` to `dump_database()`.

---

## File layout

```
pivocloud-pg-backup/
├── pg-backup.sh              # cron this
├── pg-restore.sh              # restore helper
├── backup.env.example         # config template (commit)
├── backup.env                 # your real config (NEVER commit, chmod 600)
├── databases.txt.example      # multi-DB template
├── .gitignore
├── LICENSE                     # MIT
├── README.md                   # you are here
└── CLAUDE.md                   # project instructions for Claude Code
```

---

## Troubleshooting

**`docker: command not found` in cron.** Cron runs with a minimal `PATH`. Use absolute paths in the crontab entry: `/usr/bin/docker`, `/usr/bin/bash`, etc.

**`gpg: cannot open '/dev/tty'`.** The script uses `--batch --passphrase-fd 3` which avoids this. If you forked the script, keep these flags.

**`pg_dump: error: server version mismatch`.** Use the same major-version `pg_dump` as your server. In Docker mode that's automatic (the dump runs inside the container). In native mode, install the matching `postgresql-client` package.

**Backups stop running silently.** That's why `HEALTHCHECK_URL` exists. Configure it.

**Disk fills up.** Check `RETENTION_DAILY_DAYS` and `RETENTION_MONTHLY_MONTHS`. Run `du -sh /var/backups/pg/*` to see the actual cost.

---

## Testing

```bash
./tests/mock-smoke.sh        # 23 checks against mocked binaries — runs in ~1s, no infrastructure
```

Covers docker mode, native mode, encrypt → decrypt round-trip, multi-DB iteration, retention pruning (daily >30d, monthly >360d), the day-of-month=01 monthly snapshot path, the failed-`pg_dump`-must-not-clobber-prior-backup invariant, and required-variable validation.

For a real-binary smoke test against a live PostgreSQL container (also ~1 minute), see [`tests/SMOKE.md`](tests/SMOKE.md).

CI runs the mock suite on every push and pull request.

---

## Contributing

Issues and PRs welcome. The script aims to stay **under 200 lines, zero non-standard dependencies**. New features land only if they don't bloat that.

---

## About PivoCloud

If running this script on your VPS already feels like one too many things to maintain, [PivoCloud](https://pivocloud.com) is a managed Docker hosting platform built for Algerian developers and agencies. Backups, encryption, retention, monitoring, and ANPDP-compliant Algerian hosting are baked in — no bash file to maintain, no cron to babysit, no passphrase to lose.

- **Made for Algeria** — DZD pricing, Algerian datacenter, ANPDP / loi 18-07 / loi 25-11 alignment.
- **Docker Compose-native** — push your `docker-compose.yml`, we deploy.
- **Managed PostgreSQL DBaaS** — daily 30j + monthly 12 months baseline, encrypted, restoration tested.

Reach out: [pivocloud.com](https://pivocloud.com)

---

## License

[MIT](LICENSE) — use it, fork it, ship it.
