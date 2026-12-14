#!/usr/bin/env bash
# Idempotently wires an ALREADY-INITIALIZED ZITADEL instance to the internal
# mail-relay sidecar (mail-relay:2525) via ZITADEL Admin API v1.
#
# Note: Fresh deployments already bootstrap ZITADEL to mail-relay automatically via
# ZITADEL_DEFAULTINSTANCE_SMTPCONFIGURATION_* in docker-compose.yml. Run this script
# once on existing databases (or use Terraform `manage_email_provider = true`).
#
# Usage:
#   ZITADEL_PAT="<iam-owner-pat>" ./scripts/configure-zitadel-mail.sh [--test recipient@example.com]
#   ./scripts/configure-zitadel-mail.sh --token-file secrets/iam-owner.pat [--test recipient@example.com]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

TOKEN_FILE=""
TEST_RECIPIENT=""
USE_EXTERNAL=false
PROVIDER_DESC="eWapp Internal Mail Relay"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --token-file)
      TOKEN_FILE="${2:?--token-file requires a path}"
      shift 2
      ;;
    --test)
      TEST_RECIPIENT="${2:?--test requires a destination email address}"
      shift 2
      ;;
    --external)
      USE_EXTERNAL=true
      shift
      ;;
    -h|--help)
      cat <<EOF
Usage: ZITADEL_PAT=<token> $0 [OPTIONS]
  --token-file PATH     Read IAM_OWNER Bearer token / PAT from file instead of ZITADEL_PAT env var.
  --test EMAIL          Trigger ZITADEL's own TestEmailProviderSMTPById to EMAIL after activating.
  --external            Call ZITADEL_BASE_URL externally instead of local Traefik loopback.
EOF
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

command -v curl >/dev/null 2>&1 || die "'curl' is required."
command -v python3 >/dev/null 2>&1 || die "'python3' is required."

TOKEN="${ZITADEL_PAT:-}"
if [[ -n "${TOKEN_FILE}" ]]; then
  RESOLVED_TOKEN_FILE="$(resolve_project_path "${TOKEN_FILE}")"
  [[ -f "${RESOLVED_TOKEN_FILE}" ]] || die "Token file not found: ${RESOLVED_TOKEN_FILE}"
  TOKEN="$(tr -d '\r\n' < "${RESOLVED_TOKEN_FILE}")"
fi
[[ -n "${TOKEN}" ]] || die "Provide an IAM_OWNER token via ZITADEL_PAT env var or --token-file <path>."

SENDER_ADDRESS="${MAIL_SENDER_ADDRESS:-${SMTP_SENDER_ADDRESS:-}}"
SENDER_NAME="${MAIL_SENDER_NAME:-${SMTP_SENDER_NAME:-eWapp Auth}}"
REPLY_TO="${MAIL_REPLY_TO:-}"
RELAY_HOST="mail-relay:${MAIL_RELAY_SMTP_PORT:-2525}"
RELAY_USER="${MAIL_RELAY_AUTH_USER:-}"
RELAY_PASS="${MAIL_RELAY_AUTH_PASSWORD:-}"

[[ -n "${SENDER_ADDRESS}" ]] || die "MAIL_SENDER_ADDRESS must be set in .env."

BIND_HOST="${PROXY_HTTP_BIND_IP:-${PROXY_BIND_IP:-127.0.0.1}}"
[[ "${BIND_HOST}" == "0.0.0.0" ]] && BIND_HOST="127.0.0.1"
if [[ "${USE_EXTERNAL}" == "true" ]]; then
  API_BASE="${ZITADEL_BASE_URL}"
  CURL_HOST_ARGS=()
else
  API_BASE="http://${BIND_HOST}:${PROXY_HTTP_PUBLISHED_PORT:-8080}"
  CURL_HOST_ARGS=(
    -H "Host: ${ZITADEL_DOMAIN}"
    -H "X-Forwarded-Proto: ${ZITADEL_PUBLIC_SCHEME:-https}"
    -H "X-Forwarded-Host: ${ZITADEL_DOMAIN}"
  )
fi

api_call() {
  local method="$1"
  local path="$2"
  local body="${3:-}"
  local -a args=(
    -sS -m 20
    -X "${method}"
    "${CURL_HOST_ARGS[@]}"
    -H "Authorization: Bearer ${TOKEN}"
    -H "Content-Type: application/json"
    -w $'\n%{http_code}'
  )
  if [[ -n "${body}" ]]; then
    args+=(-d "${body}")
  fi
  curl "${args[@]}" "${API_BASE}${path}"
}

extract_http_code() {
  printf '%s' "$1" | tail -n1
}

extract_http_body() {
  printf '%s' "$1" | sed '$d'
}

# 1. Search existing email providers to avoid duplicates
SEARCH_RESP="$(api_call POST "/admin/v1/email/_search" '{}')"
SEARCH_CODE="$(extract_http_code "${SEARCH_RESP}")"
SEARCH_BODY="$(extract_http_body "${SEARCH_RESP}")"
if [[ "${SEARCH_CODE}" != "200" ]]; then
  die "Failed to list ZITADEL email providers (HTTP ${SEARCH_CODE}): ${SEARCH_BODY}"
fi

EXISTING_ID="$(python3 -c '
import json, sys
target_desc = sys.argv[1]
target_host = sys.argv[2]
data = json.load(sys.stdin)
for item in data.get("result", []) or []:
    smtp = item.get("smtp") or {}
    if item.get("description") == target_desc or smtp.get("host") == target_host:
        print(item.get("id", ""))
        break
' "${PROVIDER_DESC}" "${RELAY_HOST}" <<< "${SEARCH_BODY}")"

# 2. Create or update SMTP provider pointing to internal mail-relay:2525
if [[ -n "${EXISTING_ID}" ]]; then
  log "INFO" "Updating existing ZITADEL email provider (id=${EXISTING_ID}) -> ${RELAY_HOST}..."
  UPDATE_PAYLOAD="$(SENDER_ADDRESS="${SENDER_ADDRESS}" SENDER_NAME="${SENDER_NAME}" REPLY_TO="${REPLY_TO}" RELAY_HOST="${RELAY_HOST}" RELAY_USER="${RELAY_USER}" PROVIDER_DESC="${PROVIDER_DESC}" python3 -c '
import json, os
print(json.dumps({
    "senderAddress": os.environ["SENDER_ADDRESS"],
    "senderName": os.environ["SENDER_NAME"],
    "tls": False,
    "host": os.environ["RELAY_HOST"],
    "user": os.environ["RELAY_USER"],
    "replyToAddress": os.environ["REPLY_TO"],
    "description": os.environ["PROVIDER_DESC"],
}))
')"
  UPD_RESP="$(api_call PUT "/admin/v1/email/smtp/${EXISTING_ID}" "${UPDATE_PAYLOAD}")"
  UPD_CODE="$(extract_http_code "${UPD_RESP}")"
  UPD_BODY="$(extract_http_body "${UPD_RESP}")"
  [[ "${UPD_CODE}" == "200" ]] || die "Failed to update email provider ${EXISTING_ID} (HTTP ${UPD_CODE}): ${UPD_BODY}"

  if [[ -n "${RELAY_PASS}" ]]; then
    PWD_PAYLOAD="$(RELAY_PASS="${RELAY_PASS}" python3 -c 'import json, os; print(json.dumps({"password": os.environ["RELAY_PASS"]}))')"
    PWD_RESP="$(api_call PUT "/admin/v1/email/smtp/${EXISTING_ID}/password" "${PWD_PAYLOAD}")"
    PWD_CODE="$(extract_http_code "${PWD_RESP}")"
    [[ "${PWD_CODE}" == "200" ]] || die "Failed to update email provider password (HTTP ${PWD_CODE})."
  fi
  PROVIDER_ID="${EXISTING_ID}"
else
  log "INFO" "Creating ZITADEL SMTP email provider pointing to ${RELAY_HOST}..."
  ADD_PAYLOAD="$(SENDER_ADDRESS="${SENDER_ADDRESS}" SENDER_NAME="${SENDER_NAME}" REPLY_TO="${REPLY_TO}" RELAY_HOST="${RELAY_HOST}" RELAY_USER="${RELAY_USER}" RELAY_PASS="${RELAY_PASS}" PROVIDER_DESC="${PROVIDER_DESC}" python3 -c '
import json, os
payload = {
    "senderAddress": os.environ["SENDER_ADDRESS"],
    "senderName": os.environ["SENDER_NAME"],
    "tls": False,
    "host": os.environ["RELAY_HOST"],
    "replyToAddress": os.environ["REPLY_TO"],
    "description": os.environ["PROVIDER_DESC"],
}
if os.environ["RELAY_USER"] and os.environ["RELAY_PASS"]:
    payload["user"] = os.environ["RELAY_USER"]
    payload["plain"] = {"password": os.environ["RELAY_PASS"]}
else:
    payload["none"] = {}
print(json.dumps(payload))
')"
  ADD_RESP="$(api_call POST "/admin/v1/email/smtp" "${ADD_PAYLOAD}")"
  ADD_CODE="$(extract_http_code "${ADD_RESP}")"
  ADD_BODY="$(extract_http_body "${ADD_RESP}")"
  [[ "${ADD_CODE}" == "200" ]] || die "Failed to create ZITADEL email provider (HTTP ${ADD_CODE}): ${ADD_BODY}"

  PROVIDER_ID="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("id", ""))' <<< "${ADD_BODY}")"
  [[ -n "${PROVIDER_ID}" ]] || die "ZITADEL did not return an email provider ID: ${ADD_BODY}"
fi

# 3. Activate provider
log "INFO" "Activating ZITADEL email provider (id=${PROVIDER_ID})..."
ACT_RESP="$(api_call POST "/admin/v1/email/${PROVIDER_ID}/_activate" '{}')"
ACT_CODE="$(extract_http_code "${ACT_RESP}")"
ACT_BODY="$(extract_http_body "${ACT_RESP}")"
if [[ "${ACT_CODE}" != "200" && "${ACT_CODE}" != "400" ]]; then
  die "Failed to activate email provider ${PROVIDER_ID} (HTTP ${ACT_CODE}): ${ACT_BODY}"
fi
if [[ "${ACT_CODE}" == "400" && "${ACT_BODY}" != *"already"* && "${ACT_BODY}" != *"Already"* ]]; then
  die "Failed to activate email provider ${PROVIDER_ID} (HTTP ${ACT_CODE}): ${ACT_BODY}"
fi

log "INFO" "ZITADEL email provider active (id=${PROVIDER_ID}, host=${RELAY_HOST}, MAIL_PROVIDER=${MAIL_PROVIDER:-brevo})."

# 4. Optional ZITADEL-originated test email
if [[ -n "${TEST_RECIPIENT}" ]]; then
  log "INFO" "Triggering ZITADEL test email to '${TEST_RECIPIENT}'..."
  TEST_PAYLOAD="$(TEST_RECIPIENT="${TEST_RECIPIENT}" python3 -c 'import json, os; print(json.dumps({"receiverAddress": os.environ["TEST_RECIPIENT"]}))')"
  TEST_RESP="$(api_call POST "/admin/v1/email/smtp/${PROVIDER_ID}/_test" "${TEST_PAYLOAD}")"
  TEST_CODE="$(extract_http_code "${TEST_RESP}")"
  TEST_BODY="$(extract_http_body "${TEST_RESP}")"
  [[ "${TEST_CODE}" == "200" ]] || die "ZITADEL test email failed (HTTP ${TEST_CODE}): ${TEST_BODY}"
  log "INFO" "ZITADEL test email sent successfully to '${TEST_RECIPIENT}'."
fi
