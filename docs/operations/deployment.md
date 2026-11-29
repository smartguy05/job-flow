# Deployment

Target: Docker on a Proxmox CT behind a Cloudflare Tunnel. Env vars are covered in
[configuration](configuration.md); auth setup in [Authentik setup](../auth/authentik-setup.md).

## Docker Compose

`docker-compose.yml` defines three services:

- **`postgres`** — `postgres:19-alpine`, named volume `jobflow-postgres` mounted at
  `/var/lib/postgresql` (18+ images keep data in `/var/lib/postgresql/<major>/docker`),
  `pg_isready` healthcheck.
- **`jobflow`** — built from the `Dockerfile`; `depends_on postgres: service_healthy`;
  publishes `3000:3000`; receives `DATABASE_URL`, the OIDC/`SESSION_SECRET` vars,
  `APP_BASE_URL`, provider keys, and `CRON_SECRET`.
- **`reminders`** — a `curl` sidecar that POSTs `/api/cron/reminders` hourly with
  `x-cron-secret`. See [reminders](../features/reminders-and-analytics.md).

```bash
cp .env.example .env    # fill DB creds, OIDC_*, SESSION_SECRET, APP_BASE_URL, a provider key
docker compose up -d --build
```

Migrations run automatically at app startup (`src/instrumentation.ts`); no separate step.
See [database layer](../architecture/database.md).

## Dockerfile

Multi-stage `node:22-bookworm-slim`, `output: "standalone"` (`node server.js`):

- **deps** → `npm install -g npm@11.6.2 && npm ci` (pure-JS deps; no native toolchain —
  `postgres.js`/`pglite` need no compiler). npm is pinned to 11.x because the base image
  ships npm 10, which resolves the optional dependency tree (`esbuild`/`@emnapi`) differently
  from the npm-11 `package-lock.json` and would reject it at `npm ci` with spurious
  "Missing … from lock file" errors. Keep the pin in step with whatever npm regenerated the
  lockfile.
- **builder** → `npm run build`.
- **runner** → installs `libreoffice-writer` + `poppler-utils` + fonts (needed for resume
  rendering), copies the standalone output plus `drizzle/` (migrations) and `spec/` (the
  default resume skill). Exposes `3000`.

A `.dockerignore` keeps the `COPY . .` build context small and, importantly, keeps `.env`
(secrets), `node_modules`, `.git`, and tests out of the image layers — runtime env is
injected by Compose, never baked in.

## Cloudflare Tunnel

Point the tunnel's public hostname (e.g. `jobs.example.com`) at the CT's
`http://<host>:3000`. TLS terminates at Cloudflare; the app listens on plain `:3000`
internally.

- Because all redirects derive from `APP_BASE_URL`, **no `X-Forwarded-*` trust is needed**.
- Register `${APP_BASE_URL}/api/auth/callback` and `${APP_BASE_URL}/login` in Authentik.
- Cloudflare Access is optional/complementary — OIDC is the real gate.

## Local run against a real Postgres

For a production-like local run (Docker image, not `npm run dev`):

```bash
docker compose up -d postgres      # or any reachable Postgres
docker compose up -d --build jobflow
```

For pure local dev with hot reload, run a Postgres container and:

```bash
DATABASE_URL=postgres://jobflow:jobflow@localhost:5432/jobflow \
APP_BASE_URL=http://localhost:3000 npm run dev
```

(`npm run dev` sets `NODE_ENV=development`, so the session cookie is non-Secure and plain
`http://localhost` works.) See [Authentik setup](../auth/authentik-setup.md) for the
localhost redirect URIs.

## Backup and restore

Everything (applications, resumes + their file bytes, career data, settings) is in
Postgres. Scripts in `scripts/db/` (need `docker` and `jq`; they read `POSTGRES_USER` /
`POSTGRES_DB` from the environment or `.env`, default `jobflow`):

```bash
scripts/db/backup.sh                              # → backups/jobflow-<timestamp>.dump (pg_dump custom format)
scripts/db/restore.sh backups/jobflow-….dump      # into an empty database
scripts/db/restore.sh backups/jobflow-….dump --clean   # replace an existing one
```

Stop the app (`docker compose stop jobflow`) while restoring. `backups/` is git-ignored.
Manual equivalent: `docker exec jobflow-db pg_dump -U jobflow -Fc jobflow > jobflow.dump`.

## Upgrading PostgreSQL 17 → 19

Installs created before the upgrade ran `postgres:17-alpine` with volume `jobflow-pgdata`
mounted at `/var/lib/postgresql/data`. A Postgres major cannot read another major's data
directory, so the data must be dumped and restored. Compose now defines a **new** volume
(`jobflow-postgres`) and never touches the old one.

After pulling the new code:

```bash
scripts/db/upgrade-postgres.sh        # asks for confirmation; --yes to skip
```

What it does (`scripts/db/upgrade-postgres.sh`):

1. Refuses if the new volume already exists (already upgraded); `FORCE=1` overrides.
2. Reads the old major from the volume's `PG_VERSION`, stops `jobflow`, `reminders` and
   `postgres`.
3. Starts a temporary `postgres:<old-major>-alpine` on the old volume with no network,
   dumps the app database to `backups/pre-upgrade-<timestamp>.dump` and records per-table
   row counts.
4. Starts the new `postgres` service (PG 19, empty volume), restores the dump, and diffs the
   row counts — it stops with the app down if they differ.
5. `docker compose up -d`. The app's startup migrations are no-ops on the restored data.

Override the old volume name with `OLD_VOLUME=<name>` if your Compose project name differs.

**Manual equivalent** (same steps, by hand):

```bash
docker compose stop jobflow reminders postgres && docker compose rm -f postgres
docker run -d --name pg17 --network none -e POSTGRES_PASSWORD=unused \
  -v <project>_jobflow-pgdata:/var/lib/postgresql/data postgres:17-alpine
docker exec pg17 pg_dump -U jobflow -Fc jobflow > jobflow-pre-upgrade.dump
docker rm -f pg17
docker compose up -d postgres
docker exec -i jobflow-db pg_restore -U jobflow -d jobflow --no-owner --exit-on-error < jobflow-pre-upgrade.dump
docker compose up -d
```

**Rollback:** stop the stack and revert `docker-compose.yml` to `postgres:17-alpine` with
`jobflow-pgdata:/var/lib/postgresql/data`; the old volume is intact. **Cleanup** once you
are satisfied: `docker volume rm <project>_jobflow-pgdata`.

Future majors: because the new volume is mounted at `/var/lib/postgresql`, an upgrade can
also use `pg_upgrade --link` in place (e.g. the `pgautoupgrade` image) instead of a dump.

## Related

- [Configuration](configuration.md) · [Database layer](../architecture/database.md) ·
  [Authentik setup](../auth/authentik-setup.md) · [Testing](testing.md)
