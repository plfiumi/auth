#!/usr/bin/env bash
# Verified PostgreSQL backup with tiered retention for ewapp-identity.
# Usage: ./scripts/backup.sh [--tag <label>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

TAG="daily"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      TAG="${2:?--tag requires a value}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--tag daily|pre-update|manual]"
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

require_docker_access
acquire_lock
rotate_ops_logs

mkdir -p "${BACKUP_DIR}" 2>/dev/null || die "Cannot create or write backup directory '${BACKUP_DIR}'. Re-run with sudo if needed (e.g. sudo $0)."
chmod 700 "${BACKUP_DIR}" 2>/dev/null || true

TIMESTAMP="$(date -u +%Y%m%d_%H%M%SZ)"
BACKUP_FILE="${BACKUP_DIR}/zitadel_${TAG}_${TIMESTAMP}.dump"
TMP_FILE="${BACKUP_FILE}.tmp"

cleanup_tmp() {
  rm -f "${TMP_FILE}"
}
trap cleanup_tmp EXIT

wait_for_service_healthy postgres 60 || die "Postgres is not healthy; cannot take backup."

log "INFO" "Starting ZITADEL PostgreSQL backup (tag=${TAG}, version=${ZITADEL_VERSION})..."
dc exec -T postgres pg_dump -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -F c > "${TMP_FILE}"

if [[ ! -s "${TMP_FILE}" ]]; then
  die "Backup file is empty: ${TMP_FILE}"
fi

# Verify custom-format archive readability before finalizing.
dc exec -T postgres pg_restore --list < "${TMP_FILE}" >/dev/null || die "Backup verification (pg_restore --list) failed."

chmod 600 "${TMP_FILE}"
mv -f "${TMP_FILE}" "${BACKUP_FILE}"
chmod 600 "${BACKUP_FILE}"
printf 'timestamp=%s\ntag=%s\nzitadel_version=%s\npostgres_image=%s\ndatabase=%s\n' \
  "${TIMESTAMP}" "${TAG}" "${ZITADEL_VERSION}" "${POSTGRES_IMAGE}" "${POSTGRES_DB}" > "${BACKUP_FILE}.meta"
chmod 600 "${BACKUP_FILE}.meta"

log "INFO" "Backup created and verified: ${BACKUP_FILE} ($(du -h "${BACKUP_FILE}" | cut -f1))"

# Prune old regular backups while always preserving at least BACKUP_MIN_KEEP dumps.
prune_group() {
  local pattern="$1"
  local retention_days="$2"
  local min_keep="$3"

  mapfile -t all_files < <(find "${BACKUP_DIR}" -maxdepth 1 -type f -name "${pattern}" | sort -r)
  local total="${#all_files[@]}"
  if (( total <= min_keep )); then
    return 0
  fi

  local cutoff_epoch
  cutoff_epoch=$(( $(date -u +%s) - retention_days * 86400 ))

  local idx file mtime
  for (( idx = min_keep; idx < total; idx++ )); do
    file="${all_files[$idx]}"
    mtime="$(stat -c %Y "${file}" 2>/dev/null || echo 0)"
    if (( mtime < cutoff_epoch )); then
      rm -f "${file}" "${file}.meta"
      log "INFO" "Pruned expired backup: ${file}"
    fi
  done
}

prune_group "zitadel_daily_*.dump" "${BACKUP_RETENTION_DAYS}" "${BACKUP_MIN_KEEP}"
prune_group "zitadel_manual_*.dump" "${BACKUP_RETENTION_DAYS}" "${BACKUP_MIN_KEEP}"
prune_group "zitadel_pre-update_*.dump" "${PRE_UPDATE_BACKUP_RETENTION_DAYS}" 3

if [[ -n "${BACKUP_RCLONE_REMOTE}" ]]; then
  if command -v rclone >/dev/null 2>&1; then
    log "INFO" "Syncing backup to offsite rclone remote: ${BACKUP_RCLONE_REMOTE}..."
    if rclone copy "${BACKUP_FILE}" "${BACKUP_RCLONE_REMOTE}" >/dev/null 2>&1 \
      && rclone copy "${BACKUP_FILE}.meta" "${BACKUP_RCLONE_REMOTE}" >/dev/null 2>&1; then
      log "INFO" "Offsite rclone sync complete."
    else
      warn_msg="Offsite rclone sync failed for ${BACKUP_FILE} -> ${BACKUP_RCLONE_REMOTE} (local backup preserved)."
      log "WARN" "${warn_msg}"
      send_alert "WARN" "${warn_msg}"
    fi
  else
    log "WARN" "BACKUP_RCLONE_REMOTE is set (${BACKUP_RCLONE_REMOTE}), but 'rclone' is not installed. Skipping offsite sync."
  fi
fi

# Print the final backup path on stdout last line when invoked by scripts.
printf '%s\n' "${BACKUP_FILE}"
