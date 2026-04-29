# Changelog

All notable changes to this project are documented here. Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versioning follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0-rc1] — 2026-04-29

First public release candidate. Pre-1.0 — API and config keys may shift before `v0.1.0` based on real-world deployment feedback.

### Added

- `pg-backup.sh` — encrypted (AES-256 via GPG), rotated (30 daily + 12 monthly) PostgreSQL backup driver supporting both Docker (`MODE=docker` via `docker exec`) and native (`MODE=native` via host `pg_dump`) deployments from a single config file.
- `pg-restore.sh` — companion decrypt + restore helper, target DB chosen at the command line for safe drill-into-throwaway-DB workflows.
- `backup.env.example` — single config surface; no CLI flag soup.
- `databases.txt.example` — multi-database driver via newline-separated DB list.
- Healthcheck integration — pings `<HEALTHCHECK_URL>/start` at start, the base URL on success, and `<HEALTHCHECK_URL>/fail` on error. Compatible with [healthchecks.io](https://healthchecks.io) free tier.
- `tests/mock-smoke.sh` — 23 assertions against mocked `pg_dump`/`gpg`/`docker`/`psql`/`curl`. Covers both modes, encrypt → decrypt round-trip, multi-DB, retention pruning, day-of-month=01 monthly snapshot, atomic-write regression, and required-variable validation. Runs in ~1 second.
- `tests/SMOKE.md` — real-binary smoke test recipe (PostgreSQL 16 in Docker, ~1 minute end-to-end).
- GitHub Actions CI — runs `bash -n` and the mock smoke suite on every push and pull request.

### Engineering

- Atomic encrypted-write: `pg_dump` output is staged to `${daily_file}.tmp.$$` and `mv`-renamed only on pipeline success, so a failed `pg_dump` cannot overwrite an existing same-day backup with an empty encrypted blob. Regression covered in `tests/mock-smoke.sh` (TEST 7).
- `set -euo pipefail` + `trap on_error ERR` ensures any failure exits non-zero and pings the healthcheck `/fail` path — silent failures are not possible by design.

[Unreleased]: https://github.com/PivoCloud/pivocloud-pg-backup/compare/v0.1.0-rc1...HEAD
[0.1.0-rc1]: https://github.com/PivoCloud/pivocloud-pg-backup/releases/tag/v0.1.0-rc1
