#!/usr/bin/env bash
# Preflight and configuration diagnostics for eWapp Identity Platform.
# Safe, read-only checks covering secrets, permissions, compose config, SMTP, and backups.
# Usage: ./scripts/doctor.sh [--skip-smtp] [--skip-docker]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

SKIP_SMTP=false
SKIP_DOCKER=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-smtp)
      SKIP_SMTP=true
      shift
      ;;
    --skip-docker)
      SKIP_DOCKER=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--skip-smtp] [--skip-docker]"
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

pass() { printf '[PASS] %s\n' "$*"; PASS_COUNT=$((PASS_COUNT + 1)); }
warn() { printf '[WARN] %s\n' "$*"; WARN_COUNT=$((WARN_COUNT + 1)); }
fail() { printf '[FAIL] %s\n' "$*"; FAIL_COUNT=$((FAIL_COUNT + 1)); }

echo "=== eWapp Identity Doctor (${PROJECT_DIR}) ==="

# 1. .env file permissions
env_perm="$(stat -c '%a' "${ENV_FILE}" 2>/dev/null || echo "")"
if [[ "${env_perm}" == "600" || "${env_perm}" == "400" ]]; then
  pass ".env permissions are restrictive (${env_perm})"
elif [[ -n "${env_perm}" ]]; then
  warn ".env permissions are ${env_perm}; recommended: chmod 600 .env"
fi

# 2. Domain consistency
if [[ -z "${ZITADEL_DOMAIN:-}" || -z "${ZITADEL_BASE_URL:-}" ]]; then
  fail "ZITADEL_DOMAIN and ZITADEL_BASE_URL must both be set"
elif [[ "${ZITADEL_BASE_URL}" != *"${ZITADEL_DOMAIN}"* ]]; then
  fail "ZITADEL_BASE_URL (${ZITADEL_BASE_URL}) does not match ZITADEL_DOMAIN (${ZITADEL_DOMAIN})"
else
  pass "Domain configuration consistent (${ZITADEL_BASE_URL})"
fi

# 3. Masterkey validation (either env var or secret file, resolving relative paths against PROJECT_DIR)
MASTERKEY_VALUE=""
MASTERKEY_RESOLVED_FILE="$(resolve_project_path "${ZITADEL_MASTERKEY_HOST_FILE:-}")"
if [[ -n "${MASTERKEY_RESOLVED_FILE}" && -f "${MASTERKEY_RESOLVED_FILE}" ]]; then
  MASTERKEY_VALUE="$(tr -d '\r\n' < "${MASTERKEY_RESOLVED_FILE}")"
  mk_perm="$(stat -c '%a' "${MASTERKEY_RESOLVED_FILE}" 2>/dev/null || echo "")"
  mk_uid="$(stat -c '%u' "${MASTERKEY_RESOLVED_FILE}" 2>/dev/null || echo "")"
  if [[ "${mk_perm}" != "400" && "${mk_perm}" != "600" && "${mk_perm}" != "440" ]]; then
    warn "Masterkey file ${MASTERKEY_RESOLVED_FILE} permissions are ${mk_perm}; recommended: chmod 400 (owned by UID ${ZITADEL_UID:-1000})"
  fi
  if [[ -n "${mk_uid}" && "${mk_uid}" != "${ZITADEL_UID:-1000}" && "${mk_perm}" == "400" ]]; then
    fail "Masterkey file ${MASTERKEY_RESOLVED_FILE} is chmod 400 owned by UID ${mk_uid}, but zitadel-api runs as UID ${ZITADEL_UID:-1000} (run: chown ${ZITADEL_UID:-1000}:${ZITADEL_GID:-1000} '${MASTERKEY_RESOLVED_FILE}')"
  fi
else
  MASTERKEY_VALUE="${ZITADEL_MASTERKEY:-}"
fi

if [[ -z "${MASTERKEY_VALUE}" || "${MASTERKEY_VALUE}" == REPLACE_WITH_* ]]; then
  fail "ZITADEL_MASTERKEY is missing or still uses the example placeholder"
elif [[ "${#MASTERKEY_VALUE}" -ne 32 ]]; then
  fail "ZITADEL_MASTERKEY length is ${#MASTERKEY_VALUE} (must be EXACTLY 32 characters)"
else
  pass "ZITADEL_MASTERKEY is set with exact length 32"
fi

# 3b. First-instance bootstrap admin password change policy & PAT expiration hygiene (AUD-001 / AUD-003)
if [[ "${ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED:-true}" != "true" ]]; then
  warn "ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED is disabled; set true to enforce password rotation on fresh boot"
else
  pass "First-instance bootstrap admin password rotation enforced"
fi

if [[ -n "${LOGIN_CLIENT_PAT_EXPIRATION:-}" ]]; then
  pat_year="${LOGIN_CLIENT_PAT_EXPIRATION%%-*}"
  if [[ "${pat_year}" =~ ^[0-9]{4}$ ]] && (( pat_year >= 2040 )); then
    warn "LOGIN_CLIENT_PAT_EXPIRATION (${LOGIN_CLIENT_PAT_EXPIRATION}) exceeds recommended annual rotation horizon"
  else
    pat_epoch="$(date -u -d "${LOGIN_CLIENT_PAT_EXPIRATION}" +%s 2>/dev/null || echo 0)"
    now_epoch="$(date -u +%s)"
    if (( pat_epoch > 0 )); then
      pat_days=$(( (pat_epoch - now_epoch) / 86400 ))
      if (( pat_days < 0 )); then
        fail "LOGIN_CLIENT_PAT_EXPIRATION (${LOGIN_CLIENT_PAT_EXPIRATION}) is already expired!"
      elif (( pat_days < 30 )); then
        warn "LOGIN_CLIENT_PAT_EXPIRATION expires in ${pat_days} days (${LOGIN_CLIENT_PAT_EXPIRATION})"
      else
        pass "LOGIN_CLIENT_PAT_EXPIRATION valid (${pat_days} days remaining)"
      fi
    fi
  fi
fi

# 4. Database credentials
if [[ -z "${POSTGRES_ADMIN_PASSWORD:-}" || "${POSTGRES_ADMIN_PASSWORD}" == REPLACE_WITH_* ]]; then
  fail "POSTGRES_ADMIN_PASSWORD is missing or uses the example placeholder"
else
  pass "POSTGRES_ADMIN_PASSWORD is configured"
fi

if [[ -z "${ZITADEL_DB_USER:-}" || -z "${ZITADEL_DB_PASSWORD:-}" ]]; then
  warn "ZITADEL_DB_USER/ZITADEL_DB_PASSWORD not set; falling back to PostgreSQL superuser (${POSTGRES_ADMIN_USER:-postgres})"
elif [[ "${ZITADEL_DB_PASSWORD}" == REPLACE_WITH_* ]]; then
  fail "ZITADEL_DB_PASSWORD still uses the example placeholder"
else
  pass "Dedicated PostgreSQL runtime user configured (${ZITADEL_DB_USER})"
fi

if [[ -z "${POSTGRES_EXPORTER_USER:-}" || -z "${POSTGRES_EXPORTER_PASSWORD:-}" ]]; then
  warn "POSTGRES_EXPORTER_USER/PASSWORD not set; observability overlay will fall back to admin user (run setup-db-exporter-role.sh)"
elif [[ "${POSTGRES_EXPORTER_USER}" == pg_* ]]; then
  fail "POSTGRES_EXPORTER_USER ('${POSTGRES_EXPORTER_USER}') starts with 'pg_' which is reserved by PostgreSQL; rename to e.g. 'zitadel_exporter'"
elif [[ "${POSTGRES_EXPORTER_PASSWORD}" == REPLACE_WITH_* ]]; then
  warn "POSTGRES_EXPORTER_PASSWORD still uses the example placeholder (update before enabling observability overlay)"
else
  pass "Dedicated PostgreSQL exporter user configured (${POSTGRES_EXPORTER_USER})"
fi

# 5. SMTP configuration & optional TCP probe
if [[ -z "${SMTP_USER:-}" || "${SMTP_USER}" == your_* || -z "${SMTP_PASSWORD:-}" || "${SMTP_PASSWORD}" == your_* ]]; then
  warn "SMTP credentials appear unconfigured or placeholder (${SMTP_HOST:-unset})"
else
  pass "SMTP credentials are configured (${SMTP_HOST:-unset})"
  if [[ "${SKIP_SMTP}" != "true" && -n "${SMTP_HOST:-}" ]]; then
    smtp_h="${SMTP_HOST%:*}"
    smtp_p="${SMTP_HOST##*:}"
    if [[ -n "${smtp_h}" && "${smtp_p}" =~ ^[0-9]+$ ]]; then
      if timeout 5 bash -c "exec 3<>/dev/tcp/${smtp_h}/${smtp_p}" 2>/dev/null; then
        pass "SMTP TCP reachability verified (${smtp_h}:${smtp_p})"
      else
        warn "Could not open TCP connection to SMTP endpoint ${smtp_h}:${smtp_p}"
      fi
    fi
  fi
fi

# 6. Traefik dynamic configuration
if [[ -f "${PROJECT_DIR}/traefik/dynamic.yml" ]]; then
  pass "Traefik dynamic config present (traefik/dynamic.yml; no Docker socket needed)"
else
  fail "Missing ${PROJECT_DIR}/traefik/dynamic.yml"
fi

# 7. Backup & encryption hygiene (AUD-004)
if [[ -n "${BACKUP_AGE_RECIPIENT}" ]]; then
  if command -v age >/dev/null 2>&1; then
    pass "Backup encryption enabled via age (${BACKUP_AGE_RECIPIENT:0:12}...)"
  else
    fail "BACKUP_AGE_RECIPIENT is set, but 'age' binary is not installed"
  fi
  if [[ "${BACKUP_ENCRYPTION_REQUIRED}" != "true" ]]; then
    warn "BACKUP_ENCRYPTION_REQUIRED is false; set true in production to fail closed if encryption key is cleared"
  fi
elif [[ -n "${BACKUP_RCLONE_REMOTE}" ]]; then
  fail "BACKUP_RCLONE_REMOTE is set without BACKUP_AGE_RECIPIENT (offsite backups must be encrypted)"
else
  warn "Backup encryption (BACKUP_AGE_RECIPIENT) is not configured"
fi

if [[ -d "${BACKUP_DIR}" && -w "${BACKUP_DIR}" ]]; then
  pass "Backup directory is writable (${BACKUP_DIR})"
else
  warn "Backup directory ${BACKUP_DIR} does not exist or is not writable by current user"
fi

# 8. Docker & Compose validation
if [[ "${SKIP_DOCKER}" != "true" ]]; then
  if command -v docker >/dev/null 2>&1; then
    if dc config -q >/dev/null 2>&1; then
      pass "docker compose config is valid"
    else
      fail "docker compose config failed validation"
    fi
    if docker info >/dev/null 2>&1; then
      pass "Docker daemon is reachable"
    else
      warn "Docker daemon is not reachable by current user (may require sudo)"
    fi
  else
    fail "Docker CLI is not installed"
  fi
fi

# 9. Operational tooling availability
for tool in curl flock gzip python3 openssl; do
  if command -v "${tool}" >/dev/null 2>&1; then
    pass "Tool available: ${tool}"
  else
    warn "Optional tool missing: ${tool}"
  fi
done

echo "----------------------------------------------"
printf 'Summary: %d passed, %d warnings, %d failed\n' "${PASS_COUNT}" "${WARN_COUNT}" "${FAIL_COUNT}"

if (( FAIL_COUNT > 0 )); then
  exit 1
fi
