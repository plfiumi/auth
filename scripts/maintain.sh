#!/usr/bin/env bash
# Periodic maintenance for ewapp-identity:
#   - Rotates and compresses operational logs
#   - Verifies service health
#   - Runs online PostgreSQL VACUUM (ANALYZE)
#   - Prunes dangling/old unused Docker images (never touches volumes)
#   - Checks filesystem disk usage
# Usage: ./scripts/maintain.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

require_docker_access
acquire_lock
rotate_ops_logs

log "INFO" "Starting periodic maintenance..."

# 1. Verify all services are healthy
for svc in postgres zitadel-api zitadel-login proxy; do
  wait_for_service_healthy "${svc}" 30 || die "Health check failed for service '${svc}' during maintenance."
done

# 2. Online PostgreSQL maintenance (non-blocking)
log "INFO" "Running PostgreSQL VACUUM (ANALYZE) on '${POSTGRES_DB}'..."
dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 -c "VACUUM (ANALYZE);" >/dev/null

db_size="$(dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -tAc "SELECT pg_size_pretty(pg_database_size('${POSTGRES_DB}'));" | tr -d '[:space:]')"
log "INFO" "PostgreSQL maintenance complete (database size: ${db_size})."

# 3. Prune old unused Docker images & build cache (never prune volumes!)
log "INFO" "Pruning unused Docker images older than ${DOCKER_PRUNE_UNTIL}..."
docker image prune -a -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true
docker builder prune -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true

# 4. Check disk usage on project and backup mount points
check_disk() {
  local target="$1"
  [[ -e "${target}" ]] || return 0
  local pct
  pct="$(df -P "${target}" | awk 'NR==2 {gsub(/%/, "", $5); print $5}')"
  if [[ -n "${pct}" ]] && (( pct >= DISK_WARN_PERCENT )); then
    local msg="High disk usage on ${target}: ${pct}% (threshold: ${DISK_WARN_PERCENT}%)"
    log "WARN" "${msg}"
    send_alert "WARN" "${msg}"
  else
    log "INFO" "Disk usage on ${target}: ${pct:-unknown}%"
  fi
}

check_disk "${PROJECT_DIR}"
check_disk "${BACKUP_DIR}"

log "INFO" "Maintenance complete."
