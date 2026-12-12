#!/usr/bin/env bash
# Idempotently provisions the dedicated least-privilege PostgreSQL monitoring role
# (pg_monitor) used by postgres-exporter in docker-compose.observability.yml (AUD-002).
# Usage: sudo ./scripts/setup-db-exporter-role.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "Usage: $0"
  echo "Creates or updates POSTGRES_EXPORTER_USER with pg_monitor privilege only."
  exit 0
fi

EXPORTER_USER="${POSTGRES_EXPORTER_USER:-}"
EXPORTER_PASS="${POSTGRES_EXPORTER_PASSWORD:-}"

[[ -n "${EXPORTER_USER}" ]] || die "POSTGRES_EXPORTER_USER is not set in ${ENV_FILE}."
[[ -n "${EXPORTER_PASS}" && "${EXPORTER_PASS}" != REPLACE_WITH_* ]] \
  || die "POSTGRES_EXPORTER_PASSWORD is missing or still uses the example placeholder."

validate_pg_identifier "${EXPORTER_USER}" "POSTGRES_EXPORTER_USER"
validate_pg_identifier "${POSTGRES_DB}" "POSTGRES_DB"
validate_pg_identifier "${POSTGRES_ADMIN_USER}" "POSTGRES_ADMIN_USER"

if [[ "${EXPORTER_USER}" == "${POSTGRES_ADMIN_USER}" ]]; then
  die "POSTGRES_EXPORTER_USER must not equal POSTGRES_ADMIN_USER (${POSTGRES_ADMIN_USER})."
fi

require_docker_access
acquire_lock

wait_for_service_healthy postgres 60 || die "Postgres must be healthy before provisioning exporter role."

log "INFO" "Provisioning least-privilege PostgreSQL monitoring role '${EXPORTER_USER}' (pg_monitor)..."

dc exec -T \
  -e EXP_USER="${EXPORTER_USER}" \
  -e EXP_PASS="${EXPORTER_PASS}" \
  -e EXP_DB="${POSTGRES_DB}" \
  postgres psql -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 <<'SQL'
\getenv exp_user EXP_USER
\getenv exp_pass EXP_PASS
\getenv exp_db EXP_DB

SELECT set_config('ewapp.exp_user', :'exp_user', false);
SELECT set_config('ewapp.exp_pass', :'exp_pass', false);
SELECT set_config('ewapp.exp_db', :'exp_db', false);

DO $$
DECLARE
  v_user text := current_setting('ewapp.exp_user');
  v_pass text := current_setting('ewapp.exp_pass');
  v_db   text := current_setting('ewapp.exp_db');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_user) THEN
    EXECUTE format(
      'CREATE ROLE %I WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE INHERIT CONNECTION LIMIT 5',
      v_user, v_pass
    );
  ELSE
    EXECUTE format(
      'ALTER ROLE %I WITH LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE INHERIT CONNECTION LIMIT 5',
      v_user, v_pass
    );
  END IF;

  EXECUTE format('GRANT pg_monitor TO %I', v_user);
  EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', v_db, v_user);
END
$$;
SQL

log "INFO" "Monitoring role '${EXPORTER_USER}' provisioned cleanly with pg_monitor privilege."
