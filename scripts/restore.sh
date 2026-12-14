#!/usr/bin/env bash
# Verified PostgreSQL restore (plaintext .dump or age-encrypted .dump.age)
# with SHA-256 checksum and ZITADEL version compatibility verification.
# Usage: ./scripts/restore.sh [--yes] [--allow-version-mismatch] [--identity <key.txt>] <backup.dump[.age]>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

AUTO_CONFIRM=false
if [[ "${RESTORE_CONFIRM:-}" == "yes" ]]; then
  AUTO_CONFIRM=true
fi
ALLOW_VERSION_MISMATCH=false
AGE_IDENTITY="${BACKUP_AGE_IDENTITY_FILE}"
BACKUP_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes)
      AUTO_CONFIRM=true
      shift
      ;;
    --allow-version-mismatch)
      ALLOW_VERSION_MISMATCH=true
      shift
      ;;
    --identity)
      AGE_IDENTITY="${2:?--identity requires a path to an age private key file}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [OPTIONS] <path_to_backup_file.dump[.age]>
  -y, --yes                  Skip interactive confirmation prompt (or set RESTORE_CONFIRM=yes).
  --allow-version-mismatch   Allow restoring even if backup .meta zitadel_version != .env ZITADEL_VERSION.
  --identity FILE            Path to age identity (private key) file for .dump.age backups
                             (defaults to BACKUP_AGE_IDENTITY_FILE from .env).
EOF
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

[[ -n "${BACKUP_FILE}" ]] || die "Usage: $0 [--yes] [--allow-version-mismatch] [--identity <key>] <backup.dump[.age]>"
[[ -f "${BACKUP_FILE}" ]] || die "Backup file not found: ${BACKUP_FILE}"
[[ -s "${BACKUP_FILE}" ]] || die "Backup file is empty: ${BACKUP_FILE}"

validate_pg_identifier "${POSTGRES_DB}" "POSTGRES_DB"
validate_pg_identifier "${POSTGRES_ADMIN_USER}" "POSTGRES_ADMIN_USER"

require_docker_access
acquire_lock

META_FILE="${BACKUP_FILE}.meta"
EXPECTED_SHA256=""
EXPECTED_DUMP_SHA256=""
BACKUP_ZITADEL_VERSION=""

if [[ -f "${META_FILE}" ]]; then
  EXPECTED_SHA256="$(meta_get "${META_FILE}" "sha256")"
  EXPECTED_DUMP_SHA256="$(meta_get "${META_FILE}" "dump_sha256")"
  BACKUP_ZITADEL_VERSION="$(meta_get "${META_FILE}" "zitadel_version")"

  if [[ -n "${EXPECTED_SHA256}" ]]; then
    ACTUAL_SHA256="$(sha256_file "${BACKUP_FILE}")"
    if [[ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]]; then
      die "Checksum mismatch for ${BACKUP_FILE}! Expected ${EXPECTED_SHA256}, got ${ACTUAL_SHA256}."
    fi
    log "INFO" "Archive SHA-256 verified (${ACTUAL_SHA256:0:12}...)."
  fi

  if [[ -n "${BACKUP_ZITADEL_VERSION}" && "${BACKUP_ZITADEL_VERSION}" != "${ZITADEL_VERSION}" ]]; then
    if [[ "${ALLOW_VERSION_MISMATCH}" != "true" ]]; then
      die "Version mismatch: backup was created with ZITADEL ${BACKUP_ZITADEL_VERSION}, but .env is set to ${ZITADEL_VERSION}. Align ZITADEL_VERSION first or pass --allow-version-mismatch."
    fi
    log "WARN" "Proceeding despite version mismatch (backup=${BACKUP_ZITADEL_VERSION}, current=${ZITADEL_VERSION})."
  fi
else
  log "WARN" "Metadata file ${META_FILE} not found; skipping checksum and version compatibility checks."
fi

DECRYPTED_TMP=""
cleanup_tmp() {
  if [[ -n "${DECRYPTED_TMP}" && -f "${DECRYPTED_TMP}" ]]; then
    rm -f "${DECRYPTED_TMP}"
  fi
}
trap cleanup_tmp EXIT

RESTORE_SOURCE="${BACKUP_FILE}"
if [[ "${BACKUP_FILE}" == *.age ]]; then
  command -v age >/dev/null 2>&1 || die "Backup is age-encrypted (${BACKUP_FILE}), but 'age' is not installed."
  [[ -n "${AGE_IDENTITY}" ]] || die "Backup is encrypted; pass --identity <age-key-file> or set BACKUP_AGE_IDENTITY_FILE in .env."
  [[ -f "${AGE_IDENTITY}" ]] || die "Age identity file not found: ${AGE_IDENTITY}"

  umask 077
  DECRYPTED_TMP="$(mktemp "${TMPDIR:-/tmp}/ewapp-restore.XXXXXX.dump")"
  chmod 600 "${DECRYPTED_TMP}"
  log "INFO" "Decrypting ${BACKUP_FILE}..."
  age -d -i "${AGE_IDENTITY}" -o "${DECRYPTED_TMP}" "${BACKUP_FILE}" \
    || die "Failed to decrypt ${BACKUP_FILE} with identity ${AGE_IDENTITY}."

  if [[ -n "${EXPECTED_DUMP_SHA256}" ]]; then
    ACTUAL_DUMP_SHA256="$(sha256_file "${DECRYPTED_TMP}")"
    if [[ "${ACTUAL_DUMP_SHA256}" != "${EXPECTED_DUMP_SHA256}" ]]; then
      die "Decrypted dump SHA-256 mismatch! Expected ${EXPECTED_DUMP_SHA256}, got ${ACTUAL_DUMP_SHA256}."
    fi
    log "INFO" "Decrypted dump SHA-256 verified (${ACTUAL_DUMP_SHA256:0:12}...)."
  fi
  RESTORE_SOURCE="${DECRYPTED_TMP}"
fi

wait_for_service_healthy postgres 60 || die "Postgres must be healthy before restoring."

log "INFO" "Validating backup archive ${BACKUP_FILE}..."
dc exec -T postgres pg_restore --list < "${RESTORE_SOURCE}" >/dev/null || die "Invalid or corrupted backup file: ${BACKUP_FILE}"

if [[ "${AUTO_CONFIRM}" != "true" ]]; then
  reply=""
  read -r -p "This will DROP and overwrite database '${POSTGRES_DB}' from '${BACKUP_FILE}'. Type 'yes' to continue: " reply || true
  if [[ "${reply}" != "yes" ]]; then
    log "INFO" "Restore cancelled by user (explicit 'yes' confirmation not provided)."
    exit 0
  fi
fi

ACTIVE_PROF="$(active_profile)"
if profile_has_service "${ACTIVE_PROF}" "zitadel-login"; then
  log "INFO" "Stopping zitadel-login and zitadel-api..."
  dc stop zitadel-login zitadel-api
else
  log "INFO" "Stopping zitadel-api (profile=${ACTIVE_PROF})..."
  dc stop zitadel-api
fi

log "INFO" "Terminating active connections and recreating database '${POSTGRES_DB}'..."
dc exec -T postgres psql -U "${POSTGRES_ADMIN_USER}" -d postgres -v ON_ERROR_STOP=1 -v dbname="${POSTGRES_DB}" -c \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = :'dbname' AND pid <> pg_backend_pid();" >/dev/null

dc exec -T postgres dropdb --if-exists -U "${POSTGRES_ADMIN_USER}" "${POSTGRES_DB}"
dc exec -T postgres createdb -U "${POSTGRES_ADMIN_USER}" "${POSTGRES_DB}"

log "INFO" "Restoring data from ${BACKUP_FILE}..."
dc exec -T postgres pg_restore -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" --no-owner --no-privileges --exit-on-error < "${RESTORE_SOURCE}"

log "INFO" "Starting stack (profile=${ACTIVE_PROF})..."
dc up -d --remove-orphans --wait
EXPECTED_SVCS=()
read -r -a EXPECTED_SVCS <<< "$(profile_expected_services "${ACTIVE_PROF}")"
for svc in "${EXPECTED_SVCS[@]}"; do
  wait_for_service_healthy "${svc}" 180
done
dc ps --format "table {{.Service}}\t{{.Status}}"

if [[ -x "${SCRIPT_DIR}/smoke-test.sh" ]]; then
  "${SCRIPT_DIR}/smoke-test.sh" --internal-only || die "Post-restore internal smoke test failed!"
fi

log "INFO" "Restore complete!"
