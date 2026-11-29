#!/usr/bin/env bash
# Back up the JobFlow database from the running compose `postgres` service.
#
#   scripts/db/backup.sh [output-file]
#
# Writes a pg_dump custom-format archive (default: backups/jobflow-<timestamp>.dump) and
# verifies it is non-empty and readable. Restore it with scripts/db/restore.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
require_cmd docker; require_cmd jq

out="${1:-$BACKUP_DIR/jobflow-$(date -u +%Y%m%dT%H%M%SZ).dump}"
container="$(service_container)"
[[ -n "$container" ]] || die "the postgres service is not running (docker compose up -d postgres)"

log "Dumping database '$PG_DB' to $out"
dump_db "$container" "$out"
log "Backup complete ($(du -h "$out" | cut -f1)): $out"
