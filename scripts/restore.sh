#!/usr/bin/env bash
# Verified PostgreSQL restore for ewapp-identity.
# Usage: ./scripts/restore.sh [--yes] <path_to_backup_file.dump>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

AUTO_CONFIRM=false
if [[ "${RESTORE_CONFIRM:-}" == "yes" ]]; then
  AUTO_CONFIRM=true
fi
BACKUP_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      AUTO_CONFIRM=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--yes] <path_to_backup_file.dump>"
      exit 0
      ;;
    *)
      if [[ -z "${BACKUP_FILE}" ]]; then
        BACKUP_FILE="$1"
        shift
      else
        die "Unexpected argument: $1"
      fi
      ;;
  esac
done

[[ -n "${BACKUP_FILE}" ]] || die "Usage: $0 [--yes] <path_to_backup_file.dump>"
[[ -f "${BACKUP_FILE}" ]] || die "Backup file not found: ${BACKUP_FILE}"
[[ -s "${BACKUP_FILE}" ]] || die "Backup file is empty: ${BACKUP_FILE}"

require_docker_access
acquire_lock

wait_for_service_healthy postgres 60 || die "Postgres must be healthy before restoring."

log "INFO" "Validating backup archive ${BACKUP_FILE}..."
dc exec -T postgres pg_restore --list < "${BACKUP_FILE}" >/dev/null || die "Invalid or corrupted backup file: ${BACKUP_FILE}"

if [[ "${AUTO_CONFIRM}" != "true" ]]; then
  reply=""
  read -r -p "This will DROP and overwrite database '${POSTGRES_DB}' from '${BACKUP_FILE}'. Type 'yes' to continue: " reply || true
  if [[ "${reply}" != "yes" ]]; then
    log "INFO" "Restore cancelled by user (explicit 'yes' confirmation not provided)."
    exit 0
  fi
fi

log "INFO" "Stopping zitadel-login and zitadel-api..."
dc stop zitadel-login zitadel-api

log "INFO" "Terminating active connections and recreating database '${POSTGRES_DB}'..."
dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d postgres -v ON_ERROR_STOP=1 -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${POSTGRES_DB}' AND pid <> pg_backend_pid();" >/dev/null

dc exec -T postgres dropdb --if-exists -U "${POSTGRES_ADMIN_USER}" "${POSTGRES_DB}"
dc exec -T postgres createdb -U "${POSTGRES_ADMIN_USER}" "${POSTGRES_DB}"

log "INFO" "Restoring data from ${BACKUP_FILE}..."
dc exec -T postgres pg_restore -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" --no-owner --no-privileges < "${BACKUP_FILE}"

log "INFO" "Starting stack..."
dc up -d --wait
wait_for_service_healthy postgres 60
wait_for_service_healthy zitadel-api 180
wait_for_service_healthy zitadel-login 180
wait_for_service_healthy proxy 60
dc ps --format "table {{.Service}}\t{{.Status}}"

log "INFO" "Restore complete!"
