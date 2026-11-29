#!/usr/bin/env bash
# Shared helpers for the database scripts in scripts/db/. Sourced, not executed.
# Run the scripts from anywhere; they cd to the repository root (where docker-compose.yml is).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

# Read KEY from .env (simple KEY=value lines only), falling back to a default. An
# already-exported environment variable wins, mirroring docker compose's precedence.
env_or_default() {
  local key="$1" default="$2" val="${!1:-}"
  if [[ -z "$val" && -f .env ]]; then
    val="$(grep -E "^${key}=" .env | tail -n1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")"
  fi
  printf '%s' "${val:-$default}"
}

PG_USER="$(env_or_default POSTGRES_USER jobflow)"
PG_DB="$(env_or_default POSTGRES_DB jobflow)"
BACKUP_DIR="${BACKUP_DIR:-$REPO_ROOT/backups}"

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

require_cmd() { command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed"; }

compose() { docker compose "$@"; }

# Compose project name (prefixes named volumes, e.g. <project>_jobflow-postgres).
compose_project() {
  compose config --format json | jq -r '.name'
}

# Block until the server in container $1 accepts connections (max ~60s).
wait_ready() {
  local container="$1" i
  for i in $(seq 1 60); do
    if docker exec "$container" pg_isready -U "$PG_USER" -d "$PG_DB" -q 2>/dev/null; then return 0; fi
    sleep 1
  done
  die "postgres in container '$container' did not become ready"
}

# Container id of the compose `postgres` service (empty if not running).
service_container() { compose ps -q postgres 2>/dev/null || true; }

# Print "schema.table<TAB>rowcount" for every app table in container $1, sorted. Used to
# compare the old and new databases after an upgrade.
row_counts() {
  local container="$1"
  docker exec "$container" psql -U "$PG_USER" -d "$PG_DB" -XAtF $'\t' -v ON_ERROR_STOP=1 -c "
    SELECT table_schema || '.' || table_name,
           (xpath('/row/c/text()', query_to_xml(
              format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text
      FROM information_schema.tables
     WHERE table_type = 'BASE TABLE' AND table_schema IN ('public', 'drizzle')
     ORDER BY 1"
}

# Custom-format dump of the app database from container $1 to file $2.
dump_db() {
  local container="$1" out="$2"
  mkdir -p "$(dirname "$out")"
  docker exec "$container" pg_dump -U "$PG_USER" -d "$PG_DB" --format=custom --no-owner >"$out"
  [[ -s "$out" ]] || die "dump '$out' is empty"
  # A readable table of contents proves the archive is complete and well-formed.
  docker exec -i "$container" pg_restore --list >/dev/null <"$out" || die "dump '$out' is not a valid archive"
}

# Restore custom-format dump $2 into container $1's app database. Extra args go to pg_restore.
restore_db() {
  local container="$1" in="$2"; shift 2
  [[ -s "$in" ]] || die "dump '$in' not found or empty"
  docker exec -i "$container" pg_restore -U "$PG_USER" -d "$PG_DB" --no-owner --role="$PG_USER" \
    --exit-on-error "$@" <"$in"
}

# Number of tables in the app schemas of container $1 (0 = fresh database).
table_count() {
  docker exec "$1" psql -U "$PG_USER" -d "$PG_DB" -XAt -c \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema IN ('public','drizzle')"
}
