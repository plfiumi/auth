#!/usr/bin/env bash
# Periodic maintenance for ewapp-identity:
#   - Rotates and compresses operational logs
#   - Verifies service health & internal smoke test
#   - Runs online PostgreSQL VACUUM (ANALYZE)
#   - Prunes old unused images scoped safely (never touches volumes)
#   - Checks filesystem disk usage
# Usage: ./scripts/maintain.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

validate_pg_identifier "${POSTGRES_DB}" "POSTGRES_DB"
validate_pg_identifier "${POSTGRES_ADMIN_USER}" "POSTGRES_ADMIN_USER"

require_docker_access
acquire_lock
rotate_ops_logs

ACTIVE_PROF="$(active_profile)"
log "INFO" "Starting periodic maintenance (profile=${ACTIVE_PROF})..."

# 1. Verify all expected services for the active profile are healthy
EXPECTED_SVCS=()
read -r -a EXPECTED_SVCS <<< "$(profile_expected_services "${ACTIVE_PROF}")"
for svc in "${EXPECTED_SVCS[@]}"; do
  wait_for_service_healthy "${svc}" 60 || die "Health check failed for service '${svc}' (profile=${ACTIVE_PROF}) during maintenance."
done

# 2. Internal end-to-end smoke test
if [[ -x "${SCRIPT_DIR}/smoke-test.sh" ]]; then
  "${SCRIPT_DIR}/smoke-test.sh" --internal-only || die "Internal smoke test failed during maintenance."
fi

# 3. Online PostgreSQL maintenance (non-blocking)
log "INFO" "Running PostgreSQL VACUUM (ANALYZE) on '${POSTGRES_DB}'..."
dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 -c "VACUUM (ANALYZE);" >/dev/null

db_size="$(dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -v dbname="${POSTGRES_DB}" -tAc "SELECT pg_size_pretty(pg_database_size(:'dbname'));" | tr -d '[:space:]')"
log "INFO" "PostgreSQL maintenance complete (database size: ${db_size})."

# 4. Scoped Docker image cleanup (never prune volumes!)
prune_project_images() {
  local repo keep_tag
  local -a tags=()
  for repo in "ghcr.io/zitadel/zitadel" "ghcr.io/zitadel/zitadel-login"; do
    # Keep active version + 1 most recent prior version for fast rollback; remove older tags
    tags=()
    mapfile -t tags < <(
      docker images --format '{{.Repository}}:{{.Tag}}' "${repo}" 2>/dev/null \
        | grep -v ':<none>$' \
        | grep -v ":${ZITADEL_VERSION}$" \
        | sort -rV
    )
    local total="${#tags[@]}"
    local idx
    for (( idx = 1; idx < total; idx++ )); do
      keep_tag="${tags[$idx]}"
      if docker rmi "${keep_tag}" >/dev/null 2>&1; then
        log "INFO" "Removed old project image: ${keep_tag}"
      fi
    done
  done
  docker image prune -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true
}

case "${DOCKER_PRUNE_SCOPE}" in
  project)
    log "INFO" "Pruning old ZITADEL images (keeping active + 1 rollback tag) and dangling layers..."
    prune_project_images
    ;;
  dangling)
    log "INFO" "Pruning dangling Docker images older than ${DOCKER_PRUNE_UNTIL}..."
    docker image prune -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true
    ;;
  all)
    log "INFO" "Pruning ALL unused Docker images and build cache older than ${DOCKER_PRUNE_UNTIL}..."
    docker image prune -a -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true
    docker builder prune -f --filter "until=${DOCKER_PRUNE_UNTIL}" >/dev/null 2>&1 || true
    ;;
  *)
    log "WARN" "Unknown DOCKER_PRUNE_SCOPE='${DOCKER_PRUNE_SCOPE}'; skipping image prune."
    ;;
esac

# 5. Check disk usage on project and backup mount points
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
