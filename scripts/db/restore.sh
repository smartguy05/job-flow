#!/usr/bin/env bash
# Restore a backup made by scripts/db/backup.sh into the running compose `postgres` service.
#
#   scripts/db/restore.sh <dump-file> [--clean]
#
# Refuses to restore over a database that already has tables unless --clean is given, which
# drops the existing objects first. Stop the app while restoring: docker compose stop jobflow
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
require_cmd docker; require_cmd jq

file="${1:-}"; [[ -n "$file" ]] || die "usage: $0 <dump-file> [--clean]"
clean="${2:-}"
container="$(service_container)"
[[ -n "$container" ]] || die "the postgres service is not running (docker compose up -d postgres)"

args=()
if [[ "$(table_count "$container")" != "0" ]]; then
  [[ "$clean" == "--clean" ]] || die "database '$PG_DB' is not empty; pass --clean to replace it"
  args+=(--clean --if-exists)
fi

log "Restoring $file into '$PG_DB'"
restore_db "$container" "$file" ${args[@]+"${args[@]}"}
log "Restore complete"
row_counts "$container"
