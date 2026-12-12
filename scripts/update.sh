#!/usr/bin/env bash
# Safe, automated ZITADEL updater with pre-update backup, major-version guard, and rollback.
# Usage: ./scripts/update.sh [--check] [--auto] [--allow-major] [--skip-backup] [--version vX.Y.Z]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

CHECK_ONLY=false
AUTO_MODE=false
ALLOW_MAJOR="${AUTO_UPDATE_ALLOW_MAJOR}"
SKIP_PRE_UPDATE_BACKUP="${SKIP_PRE_UPDATE_BACKUP:-0}"
TARGET_VERSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=true
      shift
      ;;
    --auto|-y|--yes)
      AUTO_MODE=true
      shift
      ;;
    --allow-major)
      ALLOW_MAJOR=true
      shift
      ;;
    --skip-backup)
      SKIP_PRE_UPDATE_BACKUP=1
      shift
      ;;
    --version)
      TARGET_VERSION="${2:?--version requires a tag like v4.14.0}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [OPTIONS]
  --check           Check whether a newer ZITADEL version is available and exit.
  --auto, -y        Run non-interactively (for cron/systemd).
  --allow-major     Allow upgrading across major versions (e.g. v4 -> v5).
  --skip-backup     Skip automatic pre-update backup (or set SKIP_PRE_UPDATE_BACKUP=1).
  --version TAG     Update to a specific ZITADEL tag (e.g. v4.14.0) instead of latest.
EOF
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

normalize_tag() {
  local v="${1#v}"
  if [[ ! "${v}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    return 1
  fi
  printf 'v%s' "${v}"
}

version_gt() {
  # Returns 0 if $1 > $2 (both vX.Y.Z)
  local a="${1#v}" b="${2#v}"
  [[ "${a}" == "${b}" ]] && return 1
  local first
  first="$(printf '%s\n%s\n' "${a}" "${b}" | sort -V | tail -n1)"
  [[ "${first}" == "${a}" ]]
}

fetch_latest_stable_tag() {
  local json tag
  json="$(curl -fsSL -m 15 -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/zitadel/zitadel/releases/latest")" \
    || die "Failed to query GitHub Releases API for ZITADEL."

  if command -v python3 >/dev/null 2>&1; then
    tag="$(python3 -c 'import json,sys; d=json.load(sys.stdin); print("" if d.get("prerelease") or d.get("draft") else d.get("tag_name",""))' <<< "${json}")"
  else
    tag="$(printf '%s' "${json}" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"
  fi

  normalize_tag "${tag}" || die "Latest GitHub release tag '${tag}' is not a stable vX.Y.Z release."
}

acquire_lock
rotate_ops_logs

CURRENT_VERSION="$(normalize_tag "${ZITADEL_VERSION}")" || die "Invalid current ZITADEL_VERSION in .env: '${ZITADEL_VERSION}'"

if [[ -n "${TARGET_VERSION}" ]]; then
  TARGET_VERSION="$(normalize_tag "${TARGET_VERSION}")" || die "Invalid --version '${TARGET_VERSION}'. Expected stable vX.Y.Z."
else
  TARGET_VERSION="$(fetch_latest_stable_tag)"
fi

log "INFO" "Current ZITADEL version: ${CURRENT_VERSION}; Target version: ${TARGET_VERSION}"

if [[ "${CURRENT_VERSION}" == "${TARGET_VERSION}" ]]; then
  log "INFO" "ZITADEL is already up to date (${CURRENT_VERSION})."
  exit 0
fi

if ! version_gt "${TARGET_VERSION}" "${CURRENT_VERSION}"; then
  log "WARN" "Target version ${TARGET_VERSION} is not newer than current ${CURRENT_VERSION}. Skipping."
  exit 0
fi

CURR_MAJOR="${CURRENT_VERSION#v}"
CURR_MAJOR="${CURR_MAJOR%%.*}"
TARG_MAJOR="${TARGET_VERSION#v}"
TARG_MAJOR="${TARG_MAJOR%%.*}"

if [[ "${CURR_MAJOR}" != "${TARG_MAJOR}" && "${ALLOW_MAJOR}" != "true" ]]; then
  msg="Major ZITADEL update available (${CURRENT_VERSION} -> ${TARGET_VERSION}), but AUTO_UPDATE_ALLOW_MAJOR is false. Review release notes and run with --allow-major."
  log "WARN" "${msg}"
  send_alert "WARN" "${msg}"
  exit 0
fi

if [[ "${CHECK_ONLY}" == "true" ]]; then
  log "INFO" "Update available: ${CURRENT_VERSION} -> ${TARGET_VERSION}"
  exit 0
fi

require_docker_access

if [[ "${AUTO_MODE}" != "true" ]]; then
  read -r -p "Update ZITADEL from ${CURRENT_VERSION} to ${TARGET_VERSION}? [y/N] " reply
  if [[ ! "${reply}" =~ ^[Yy]$ ]]; then
    log "INFO" "Update cancelled by user."
    exit 0
  fi
fi

# 1. Verified pre-update backup (unless explicitly skipped)
PRE_UPDATE_BACKUP=""
if [[ "${SKIP_PRE_UPDATE_BACKUP}" == "1" || "${SKIP_PRE_UPDATE_BACKUP}" == "true" ]]; then
  log "WARN" "Skipping pre-update backup (SKIP_PRE_UPDATE_BACKUP=${SKIP_PRE_UPDATE_BACKUP})."
else
  log "INFO" "Creating verified pre-update backup before upgrading..."
  PRE_UPDATE_BACKUP="$("${SCRIPT_DIR}/backup.sh" --tag pre-update | tail -n1)"
  [[ -f "${PRE_UPDATE_BACKUP}" ]] || die "Pre-update backup failed; aborting update."
fi

# 2. Update ZITADEL_VERSION in .env and pull images before stopping services
set_env_var "ZITADEL_VERSION" "${TARGET_VERSION}"
export ZITADEL_VERSION="${TARGET_VERSION}"

if ! dc pull zitadel-api zitadel-login; then
  log "ERROR" "Failed to pull images for ${TARGET_VERSION}; reverting .env to ${CURRENT_VERSION}."
  set_env_var "ZITADEL_VERSION" "${CURRENT_VERSION}"
  die "Image pull failed for ZITADEL ${TARGET_VERSION}."
fi

rollback_update() {
  log "ERROR" "Update to ${TARGET_VERSION} failed. Initiating rollback to ${CURRENT_VERSION}..."
  set_env_var "ZITADEL_VERSION" "${CURRENT_VERSION}"
  export ZITADEL_VERSION="${CURRENT_VERSION}"
  if [[ "${AUTO_ROLLBACK_ON_FAILURE}" == "true" && -n "${PRE_UPDATE_BACKUP}" && -f "${PRE_UPDATE_BACKUP}" ]]; then
    "${SCRIPT_DIR}/restore.sh" --yes "${PRE_UPDATE_BACKUP}" || die "CRITICAL: Automatic rollback failed! Manual intervention required (backup: ${PRE_UPDATE_BACKUP})."
    send_alert "WARN" "ZITADEL update ${CURRENT_VERSION} -> ${TARGET_VERSION} failed; rolled back automatically to ${CURRENT_VERSION}."
  elif [[ "${AUTO_ROLLBACK_ON_FAILURE}" == "true" ]]; then
    die "ZITADEL update failed and no pre-update backup is available to restore (.env reverted to ${CURRENT_VERSION})."
  else
    die "ZITADEL update failed (AUTO_ROLLBACK_ON_FAILURE=false). Pre-update backup: ${PRE_UPDATE_BACKUP:-none}"
  fi
}

# 3. Stop app containers, run schema/data setup migrations, then bring stack up
log "INFO" "Stopping zitadel-login and zitadel-api for database migration..."
dc stop zitadel-login zitadel-api

log "INFO" "Running ZITADEL setup migrations for ${TARGET_VERSION}..."
if ! dc run --rm zitadel-api setup --masterkey "${ZITADEL_MASTERKEY}"; then
  rollback_update
  exit 1
fi

log "INFO" "Starting updated ZITADEL services..."
if ! dc up -d --wait; then
  rollback_update
  exit 1
fi

if ! wait_for_service_healthy zitadel-api 180 || ! wait_for_service_healthy zitadel-login 180 || ! wait_for_service_healthy proxy 60; then
  rollback_update
  exit 1
fi

dc ps --format "table {{.Service}}\t{{.Status}}"

log "INFO" "ZITADEL successfully updated from ${CURRENT_VERSION} to ${TARGET_VERSION}."
send_alert "INFO" "ZITADEL updated successfully: ${CURRENT_VERSION} -> ${TARGET_VERSION}."
