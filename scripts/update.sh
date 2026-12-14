#!/usr/bin/env bash
# Safe, automated ZITADEL updater with pre-update backup, major-version guard,
# dry-run mode, dependency version check, post-upgrade smoke test, and rollback.
# Usage: ./scripts/update.sh [--check] [--dry-run] [--auto] [--allow-major] [--skip-backup] [--version vX.Y.Z]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

CHECK_ONLY=false
DRY_RUN=false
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
    --dry-run)
      DRY_RUN=true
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
  --check           Check whether newer ZITADEL/Traefik versions are available and exit.
  --dry-run         Preview the planned upgrade steps without modifying .env or containers.
  --auto, -y        Run non-interactively (for systemd timers/cron).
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

github_latest_release_tag() {
  local repo="$1"
  local -a headers=(-H "Accept: application/vnd.github+json")
  if [[ -n "${GITHUB_TOKEN}" ]]; then
    headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi

  local json tag
  json="$(curl -fsSL -m 15 "${headers[@]}" "https://api.github.com/repos/${repo}/releases/latest")" || return 1

  if command -v python3 >/dev/null 2>&1; then
    tag="$(python3 -c 'import json,sys; d=json.load(sys.stdin); print("" if d.get("prerelease") or d.get("draft") else d.get("tag_name",""))' <<< "${json}")"
  else
    tag="$(printf '%s' "${json}" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"
  fi

  normalize_tag "${tag}" || return 1
}

check_auxiliary_images() {
  # Advisory check for Traefik updates (never auto-mutates TRAEFIK_IMAGE).
  local current_traefik latest_traefik
  current_traefik="${TRAEFIK_IMAGE##*:}"
  if current_traefik="$(normalize_tag "${current_traefik}" 2>/dev/null)"; then
    if latest_traefik="$(github_latest_release_tag "traefik/traefik" 2>/dev/null)"; then
      if version_gt "${latest_traefik}" "${current_traefik}"; then
        log "WARN" "Newer Traefik release available: ${current_traefik} -> ${latest_traefik} (update TRAEFIK_IMAGE in .env manually after reviewing release notes)."
      else
        log "INFO" "Traefik is up to date (${current_traefik})."
      fi
    fi
  fi
}

acquire_lock
rotate_ops_logs

CURRENT_VERSION="$(normalize_tag "${ZITADEL_VERSION}")" || die "Invalid current ZITADEL_VERSION in .env: '${ZITADEL_VERSION}'"

if [[ -n "${TARGET_VERSION}" ]]; then
  TARGET_VERSION="$(normalize_tag "${TARGET_VERSION}")" || die "Invalid --version '${TARGET_VERSION}'. Expected stable vX.Y.Z."
else
  TARGET_VERSION="$(github_latest_release_tag "zitadel/zitadel")" \
    || die "Failed to query GitHub Releases API for ZITADEL (set GITHUB_TOKEN if rate-limited)."
fi

log "INFO" "Current ZITADEL version: ${CURRENT_VERSION}; Target version: ${TARGET_VERSION}"

if [[ "${CHECK_ONLY}" == "true" ]]; then
  check_auxiliary_images
fi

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
  send_alert "INFO" "ZITADEL update available: ${CURRENT_VERSION} -> ${TARGET_VERSION}. Validate in staging and run 'sudo ./scripts/update.sh --version ${TARGET_VERSION}'."
  exit 0
fi

if [[ "${DRY_RUN}" == "true" ]]; then
  cat <<EOF
[DRY-RUN] Planned ZITADEL update: ${CURRENT_VERSION} -> ${TARGET_VERSION}
  1. Pre-update backup: $([[ "${SKIP_PRE_UPDATE_BACKUP}" == "1" || "${SKIP_PRE_UPDATE_BACKUP}" == "true" ]] && echo "SKIPPED" || echo "backup.sh --tag pre-update")
  2. Set ZITADEL_VERSION=${TARGET_VERSION} in ${ENV_FILE}
  3. Pull ghcr.io/zitadel/zitadel:${TARGET_VERSION} and ghcr.io/zitadel/zitadel-login:${TARGET_VERSION}
  4. Stop zitadel-login and zitadel-api
  5. Run zitadel-api setup migrations
  6. Start stack (docker compose up -d --wait) and verify container health + internal smoke test
  7. Auto-rollback on failure: ${AUTO_ROLLBACK_ON_FAILURE}
EOF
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

ACTIVE_PROF="$(active_profile)"
PULL_SERVICES=(zitadel-api)
STOP_SERVICES=(zitadel-api)
if profile_has_service "${ACTIVE_PROF}" "zitadel-login"; then
  PULL_SERVICES+=(zitadel-login)
  STOP_SERVICES=(zitadel-login zitadel-api)
fi

if ! dc pull "${PULL_SERVICES[@]}"; then
  log "ERROR" "Failed to pull images for ${TARGET_VERSION}; reverting .env to ${CURRENT_VERSION}."
  set_env_var "ZITADEL_VERSION" "${CURRENT_VERSION}"
  die "Image pull failed for ZITADEL ${TARGET_VERSION}."
fi

rollback_update() {
  log "ERROR" "Update to ${TARGET_VERSION} failed. Initiating rollback to ${CURRENT_VERSION}..."
  set_env_var "ZITADEL_VERSION" "${CURRENT_VERSION}"
  export ZITADEL_VERSION="${CURRENT_VERSION}"

  if [[ "${AUTO_ROLLBACK_ON_FAILURE}" == "true" && -n "${PRE_UPDATE_BACKUP}" && -f "${PRE_UPDATE_BACKUP}" ]]; then
    if [[ "${PRE_UPDATE_BACKUP}" == *.age ]] && [[ -z "${BACKUP_AGE_IDENTITY_FILE}" || ! -f "${BACKUP_AGE_IDENTITY_FILE}" ]]; then
      die "CRITICAL: Update failed and .env was reverted to ${CURRENT_VERSION}, but pre-update backup ${PRE_UPDATE_BACKUP} is age-encrypted and BACKUP_AGE_IDENTITY_FILE is not on this host. Restore manually with: sudo ./scripts/restore.sh --yes --identity <age-key> '${PRE_UPDATE_BACKUP}'"
    fi
    "${SCRIPT_DIR}/restore.sh" --yes "${PRE_UPDATE_BACKUP}" \
      || die "CRITICAL: Automatic rollback failed! Manual intervention required (backup: ${PRE_UPDATE_BACKUP})."
    send_alert "WARN" "ZITADEL update ${CURRENT_VERSION} -> ${TARGET_VERSION} failed; rolled back automatically to ${CURRENT_VERSION}."
  elif [[ "${AUTO_ROLLBACK_ON_FAILURE}" == "true" ]]; then
    die "ZITADEL update failed and no pre-update backup is available to restore (.env reverted to ${CURRENT_VERSION})."
  else
    die "ZITADEL update failed (AUTO_ROLLBACK_ON_FAILURE=false). Pre-update backup: ${PRE_UPDATE_BACKUP:-none}"
  fi
}

# 3. Stop app containers, run schema/data setup migrations, then bring stack up
log "INFO" "Stopping ${STOP_SERVICES[*]} for database migration (profile=${ACTIVE_PROF})..."
dc stop "${STOP_SERVICES[@]}"

log "INFO" "Running ZITADEL setup migrations for ${TARGET_VERSION}..."
SETUP_ARGS=(setup --masterkeyFromEnv)
MASTERKEY_RESOLVED_FILE="$(resolve_project_path "${ZITADEL_MASTERKEY_HOST_FILE:-}")"
if [[ -n "${MASTERKEY_RESOLVED_FILE}" && -f "${MASTERKEY_RESOLVED_FILE}" ]]; then
  SETUP_ARGS=(setup --masterkeyFile /run/secrets/zitadel_masterkey)
fi
if ! dc run --rm zitadel-api "${SETUP_ARGS[@]}"; then
  rollback_update
  exit 1
fi

log "INFO" "Starting updated ZITADEL services (profile=${ACTIVE_PROF})..."
if ! dc up -d --remove-orphans --wait; then
  rollback_update
  exit 1
fi

EXPECTED_SVCS=()
read -r -a EXPECTED_SVCS <<< "$(profile_expected_services "${ACTIVE_PROF}")"
for svc in "${EXPECTED_SVCS[@]}"; do
  if ! wait_for_service_healthy "${svc}" 180; then
    rollback_update
    exit 1
  fi
done

if [[ -x "${SCRIPT_DIR}/smoke-test.sh" ]]; then
  if ! "${SCRIPT_DIR}/smoke-test.sh" --internal-only; then
    log "ERROR" "Post-update internal smoke test failed."
    rollback_update
    exit 1
  fi
fi

dc ps --format "table {{.Service}}\t{{.Status}}"

log "INFO" "ZITADEL successfully updated from ${CURRENT_VERSION} to ${TARGET_VERSION}."
send_alert "INFO" "ZITADEL updated successfully: ${CURRENT_VERSION} -> ${TARGET_VERSION}."
