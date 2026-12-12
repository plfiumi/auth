#!/usr/bin/env bash
# Verified PostgreSQL backup with optional age encryption, SHA-256 checksums,
# and tiered retention for ewapp-identity.
# Usage: ./scripts/backup.sh [--tag daily|pre-update|manual]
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

if [[ ! "${TAG}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  die "Invalid --tag '${TAG}'. Allowed characters: letters, numbers, '.', '_', '-'."
fi

validate_pg_identifier "${POSTGRES_DB}" "POSTGRES_DB"
validate_pg_identifier "${POSTGRES_ADMIN_USER}" "POSTGRES_ADMIN_USER"

require_docker_access
acquire_lock
rotate_ops_logs

mkdir -p "${BACKUP_DIR}" 2>/dev/null || die "Cannot create or write backup directory '${BACKUP_DIR}'. Re-run with sudo if needed (e.g. sudo $0)."
chmod 700 "${BACKUP_DIR}" 2>/dev/null || true

ENCRYPTION_MODE="none"
if [[ -n "${BACKUP_AGE_RECIPIENT}" ]]; then
  command -v age >/dev/null 2>&1 || die "BACKUP_AGE_RECIPIENT is configured, but 'age' is not installed."
  ENCRYPTION_MODE="age"
elif [[ "${BACKUP_ENCRYPTION_REQUIRED}" == "true" ]]; then
  die "BACKUP_ENCRYPTION_REQUIRED=true, but BACKUP_AGE_RECIPIENT is not set."
fi

TIMESTAMP="$(date -u +%Y%m%d_%H%M%SZ)"
BASE_FILE="${BACKUP_DIR}/zitadel_${TAG}_${TIMESTAMP}.dump"
TMP_DUMP="${BASE_FILE}.tmp"
TMP_ENC="${BASE_FILE}.age.tmp"

cleanup_tmp() {
  rm -f "${TMP_DUMP}" "${TMP_ENC}"
}
trap cleanup_tmp EXIT

wait_for_service_healthy postgres 60 || die "Postgres is not healthy; cannot take backup."

log "INFO" "Starting ZITADEL PostgreSQL backup (tag=${TAG}, version=${ZITADEL_VERSION}, encryption=${ENCRYPTION_MODE})..."
umask 077
dc exec -T postgres pg_dump -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" --lock-wait-timeout=30000 -F c > "${TMP_DUMP}"

if [[ ! -s "${TMP_DUMP}" ]]; then
  die "Backup file is empty: ${TMP_DUMP}"
fi

# Verify custom-format archive readability before finalizing or encrypting.
dc exec -T postgres pg_restore --list < "${TMP_DUMP}" >/dev/null || die "Backup verification (pg_restore --list) failed."

DUMP_SHA256="$(sha256_file "${TMP_DUMP}")"

if [[ "${ENCRYPTION_MODE}" == "age" ]]; then
  BACKUP_FILE="${BASE_FILE}.age"
  log "INFO" "Encrypting backup archive with age recipient..."
  age -r "${BACKUP_AGE_RECIPIENT}" -o "${TMP_ENC}" "${TMP_DUMP}" \
    || die "Failed to encrypt backup with age."
  rm -f "${TMP_DUMP}"
  chmod 600 "${TMP_ENC}"
  mv -f "${TMP_ENC}" "${BACKUP_FILE}"
else
  BACKUP_FILE="${BASE_FILE}"
  chmod 600 "${TMP_DUMP}"
  mv -f "${TMP_DUMP}" "${BACKUP_FILE}"
fi

chmod 600 "${BACKUP_FILE}"
ARCHIVE_SHA256="$(sha256_file "${BACKUP_FILE}")"

printf 'timestamp=%s\ntag=%s\nzitadel_version=%s\npostgres_image=%s\ndatabase=%s\nencrypted=%s\nsha256=%s\ndump_sha256=%s\n' \
  "${TIMESTAMP}" "${TAG}" "${ZITADEL_VERSION}" "${POSTGRES_IMAGE}" "${POSTGRES_DB}" "${ENCRYPTION_MODE}" "${ARCHIVE_SHA256}" "${DUMP_SHA256}" \
  > "${BACKUP_FILE}.meta"
chmod 600 "${BACKUP_FILE}.meta"

log "INFO" "Backup created and verified: ${BACKUP_FILE} ($(du -h "${BACKUP_FILE}" | cut -f1), sha256=${ARCHIVE_SHA256:0:12}...)"

# Prune old backups per tag group (handles both .dump and .dump.age) while preserving at least min_keep dumps.
prune_group() {
  local prefix="$1"
  local retention_days="$2"
  local min_keep="$3"

  local -a all_files=()
  mapfile -t all_files < <(
    find "${BACKUP_DIR}" -maxdepth 1 -type f \
      \( -name "${prefix}_*.dump" -o -name "${prefix}_*.dump.age" \) \
      | sort -r
  )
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

prune_group "zitadel_daily" "${BACKUP_RETENTION_DAYS}" "${BACKUP_MIN_KEEP}"
prune_group "zitadel_manual" "${BACKUP_RETENTION_DAYS}" "${BACKUP_MIN_KEEP}"
prune_group "zitadel_pre-update" "${PRE_UPDATE_BACKUP_RETENTION_DAYS}" 3

if [[ -n "${BACKUP_RCLONE_REMOTE}" ]]; then
  if [[ "${ENCRYPTION_MODE}" == "none" ]]; then
    log "WARN" "Uploading UNENCRYPTED backup to offsite remote (${BACKUP_RCLONE_REMOTE}). Configure BACKUP_AGE_RECIPIENT to encrypt offsite copies."
  fi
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
