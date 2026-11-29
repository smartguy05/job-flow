#!/usr/bin/env bash
# Upgrade an existing JobFlow install from the old PostgreSQL 17 data volume to the
# PostgreSQL 19 service defined in docker-compose.yml.
#
#   scripts/db/upgrade-postgres.sh [--yes]
#
# Before: compose used postgres:17-alpine with volume `jobflow-pgdata` mounted at
#         /var/lib/postgresql/data.
# After:  compose uses postgres:19-alpine with volume `jobflow-postgres` mounted at
#         /var/lib/postgresql (the 18+ layout, data in <major>/docker).
#
# Steps: stop the app → start a temporary server of the OLD major on the old volume → dump it
# (backups/pre-upgrade-<timestamp>.dump) and record row counts → start the new postgres
# service on the new volume → restore → compare row counts → start the app (its startup
# migrations are no-ops on restored data). The old volume is never modified or deleted, so
# rollback is just reverting docker-compose.yml. Safe to re-run: it refuses to restore over
# a new database that already holds tables.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
require_cmd docker; require_cmd jq

assume_yes="${1:-}"
project="$(compose_project)"
old_volume="${OLD_VOLUME:-${project}_jobflow-pgdata}"
new_volume="${project}_jobflow-postgres"
temp_container="jobflow-db-upgrade-source"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
dump="$BACKUP_DIR/pre-upgrade-$stamp.dump"

docker volume inspect "$old_volume" >/dev/null 2>&1 \
  || die "old data volume '$old_volume' not found — nothing to upgrade (set OLD_VOLUME to override)"

# Already upgraded (or the new service was started first)? Bail out before stopping anything.
if docker volume inspect "$new_volume" >/dev/null 2>&1 && [[ -z "${FORCE:-}" ]]; then
  die "new volume '$new_volume' already exists — already upgraded? If it holds no data you need, remove it (docker compose stop postgres && docker compose rm -f postgres && docker volume rm $new_volume) or re-run with FORCE=1"
fi

# The data directory records its own major version; use the matching image to read it.
old_major="$(docker run --rm -v "$old_volume:/data:ro" --entrypoint cat postgres:17-alpine /data/PG_VERSION 2>/dev/null || true)"
[[ "$old_major" =~ ^[0-9]+$ ]] || die "volume '$old_volume' has no PG_VERSION — is it a postgres data directory?"
new_image="$(compose config --format json | jq -r '.services.postgres.image')"
log "Old volume: $old_volume (PostgreSQL $old_major) → new service image: $new_image"

if [[ "$assume_yes" != "--yes" ]]; then
  read -r -p "This stops JobFlow during the upgrade. Continue? [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || die "aborted"
fi

cleanup() { docker rm -f "$temp_container" >/dev/null 2>&1 || true; }
trap cleanup EXIT

log "Stopping JobFlow services"
compose stop jobflow reminders postgres >/dev/null 2>&1 || true
# A container still running the old compose definition holds the old volume; remove it so
# the temporary server can start and the new service can take the container name.
compose rm -f postgres >/dev/null 2>&1 || true
docker rm -f jobflow-db >/dev/null 2>&1 || true

log "Starting temporary PostgreSQL $old_major on the old volume (no network)"
cleanup
docker run -d --name "$temp_container" --network none \
  -e POSTGRES_USER="$PG_USER" -e POSTGRES_PASSWORD=unused -e POSTGRES_DB="$PG_DB" \
  -v "$old_volume:/var/lib/postgresql/data" "postgres:${old_major}-alpine" >/dev/null
wait_ready "$temp_container"

log "Dumping old database to $dump"
dump_db "$temp_container" "$dump"
row_counts "$temp_container" >"$dump.rowcounts"
docker stop "$temp_container" >/dev/null
cleanup

log "Starting the new postgres service"
compose up -d postgres
new_container="$(service_container)"
wait_ready "$new_container"

if [[ "$(table_count "$new_container")" != "0" ]]; then
  die "the new database already has tables — refusing to overwrite. Old data is intact in '$old_volume'; dump saved at $dump"
fi

log "Restoring into PostgreSQL $(docker exec "$new_container" psql -U "$PG_USER" -d "$PG_DB" -XAtc 'SHOW server_version')"
restore_db "$new_container" "$dump"

log "Verifying row counts"
if ! diff -u "$dump.rowcounts" <(row_counts "$new_container"); then
  die "row counts differ after restore (see diff above). JobFlow left stopped; old data intact in '$old_volume'"
fi
log "Row counts match ($(wc -l <"$dump.rowcounts") tables)"

log "Starting JobFlow"
if ! compose up -d; then
  die "the database upgrade succeeded, but starting the app failed (see above). Fix that and run: docker compose up -d"
fi

cat <<MSG

Upgrade complete.
  Backup:      $dump
  Old volume:  $old_volume (untouched)

Rollback: stop the stack, revert docker-compose.yml to postgres:17-alpine with
  $old_volume mounted at /var/lib/postgresql/data, then docker compose up -d.
Once you are satisfied, reclaim the space with:
  docker volume rm $old_volume
MSG
