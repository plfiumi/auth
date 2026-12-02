# eWapp Identity Platform (ZITADEL)

Deployment stack for the eWapp Identity Platform built on **ZITADEL v4** (API + Login V2), **Traefik**, and **PostgreSQL**, intended to sit behind a host **Nginx** reverse proxy that terminates TLS.

## Architecture

```
Internet ─HTTPS (443)─▶ Host Nginx ─HTTP (127.0.0.1:8080)─▶ Traefik (proxy)
                                                               ├── /ui/v2/login, /  ─▶ zitadel-login:3000
                                                               └── /api, gRPC/OIDC  ─▶ zitadel-api:8080 (h2c) ─▶ postgres:5432
```

- Traefik binds only to `127.0.0.1:${PROXY_HTTP_PUBLISHED_PORT}` (`8080` by default) and trusts `X-Forwarded-*` headers from Nginx.
- Docker `json-file` log rotation is enabled on all services (`DOCKER_LOG_MAX_SIZE`, `DOCKER_LOG_MAX_FILE`).

## Quick Start (Ubuntu 24)

1. Ensure Docker and Docker Compose v2 are installed.
2. Copy `.env.example` to `.env` (or review the existing `.env`) and **replace all placeholder secrets**:
   - `ZITADEL_MASTERKEY`: **exact 32-character** secret (e.g. `openssl rand -hex 16`).
   - `POSTGRES_ADMIN_PASSWORD` and matching password in `ZITADEL_DATABASE_POSTGRES_DSN`.
   - `SMTP_USER` and `SMTP_PASSWORD`.
3. Configure host Nginx to proxy `https://auth.ewapp.com.ar` to `http://127.0.0.1:8080` (preserving `Host`, `X-Forwarded-Proto`, `X-Forwarded-For`, and HTTP/1.1 or HTTP/2 for gRPC/Web).
4. Start the stack:
   ```bash
   docker compose up -d
   ```
5. Make scripts executable:
   ```bash
   chmod +x scripts/*.sh
   ```

## Operations & Automation

All scripts load `.env` automatically, serialize concurrent runs with `flock`, and log to `OPS_LOG_DIR` (`/var/log/ewapp-identity` or `./logs` fallback).

- **Backup**:
  ```bash
  ./scripts/backup.sh [--tag daily|manual|pre-update]
  ```
  Creates a verified PostgreSQL custom-format dump (`pg_restore --list` checked) with metadata and enforces tiered retention (`BACKUP_RETENTION_DAYS`, `BACKUP_MIN_KEEP`, `PRE_UPDATE_BACKUP_RETENTION_DAYS`).

- **Restore**:
  ```bash
  ./scripts/restore.sh [--yes] /opt/ewapp-identity/backups/<file>.dump
  ```
  Validates the archive first, stops `zitadel-login` and `zitadel-api`, terminates active DB connections, recreates the database, restores, and waits for all services to report healthy.

- **Update ZITADEL**:
  ```bash
  ./scripts/update.sh --check          # Check latest stable release
  ./scripts/update.sh                  # Interactive upgrade
  ./scripts/update.sh --auto           # Unattended minor/patch upgrade
  ./scripts/update.sh --version v4.14.0
  ```
  Takes a verified `pre-update` backup first, blocks unintended major-version jumps unless `--allow-major` (or `AUTO_UPDATE_ALLOW_MAJOR=true`) is set, runs `zitadel-api setup` migrations, verifies healthchecks, and rolls back automatically on failure (`AUTO_ROLLBACK_ON_FAILURE=true`).

- **Periodic Maintenance**:
  ```bash
  ./scripts/maintain.sh
  ```
  Verifies all service healthchecks, runs online PostgreSQL `VACUUM (ANALYZE)`, rotates/compresses ops logs, prunes unused Docker images older than `DOCKER_PRUNE_UNTIL` (never touching volumes), and alerts on high disk usage (`DISK_WARN_PERCENT`).

- **Install Cron & Logrotate (Recommended)**:
  ```bash
  ./scripts/install-automation.sh --dry-run   # Preview cron & logrotate files
  sudo ./scripts/install-automation.sh        # Install /etc/cron.d & /etc/logrotate.d
  ```
  Schedules daily backups (`02:30 UTC`), weekly automated minor/patch updates (`Sun 03:30 UTC`), and weekly maintenance (`Sun 04:30 UTC`).
