# eWapp Identity Platform (ZITADEL)

Production-ready Docker Compose deployment stack for the **eWapp Identity Platform**, powered by **ZITADEL v4** (API + Login V2), **Traefik v3**, and **PostgreSQL 17**, designed to sit behind a host **Nginx** reverse proxy that terminates TLS.

---

## Table of Contents

- [Architecture & Request Routing](#architecture--request-routing)
- [Services & Volumes](#services--volumes)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Configuration Reference (`.env`)](#configuration-reference-env)
- [Operations & Maintenance Scripts](#operations--maintenance-scripts)
- [Automated Scheduling (Cron & Logrotate)](#automated-scheduling-cron--logrotate)
- [Logging, Tracing & Alerting](#logging-tracing--alerting)
- [Project Structure](#project-structure)

---

## Architecture & Request Routing

```text
Internet ──HTTPS (443)──▶ Host Nginx ──HTTP (127.0.0.1:8080)──▶ Traefik (proxy:80)
                                                                   ├── /                 (prio 400, rewrite ─▶ /ui/v2/login/) ─▶ zitadel-login:3000
                                                                   ├── /ui/v2/login*     (prio 250)                           ─▶ zitadel-login:3000
                                                                   ├── /api*             (prio 200, strip /api)               ─▶ zitadel-api:8080 (h2c)
                                                                   └── /* (OIDC/SAML/gRPC, prio 100)                          ─▶ zitadel-api:8080 (h2c)
                                                                                                                                      │
                                                                                                                                      ▼
                                                                                                                                postgres:5432
```

- **TLS Termination**: Host Nginx handles HTTPS on port `443` and proxies to Traefik on `127.0.0.1:8080` (`${PROXY_HTTP_BIND_IP}:${PROXY_HTTP_PUBLISHED_PORT}`).
- **Proxy Trust**: Traefik runs on entrypoint `web` (`:80`), trusts `X-Forwarded-*` headers from `${TRAEFIK_TRUSTED_IPS}`, and communicates with `zitadel-api` over cleartext HTTP/2 (`h2c`).
- **Container Hardening**: All four services enforce `security_opt: ["no-new-privileges:true"]`. `zitadel-api` and `zitadel-login` retain `user: "0"` (and `start-from-init --masterkey` on `zitadel-api`) to preserve `zitadel-bootstrap` PAT sharing permissions across restarts and upgrades.
- **Bootstrap PAT Sharing**: On initialization, `zitadel-api` generates a machine user Personal Access Token (`login-client.pat`) on the shared `zitadel-bootstrap` volume; `zitadel-login` mounts it read-only to authenticate against `http://zitadel-api:8080`.

---

## Services & Volumes

| Component | Image (default in `.env.example`) | Role | Healthcheck |
| :--- | :--- | :--- | :--- |
| `proxy` | `traefik:v3.6.8` | Internal L7 router (`127.0.0.1:8080 -> :80`) | `traefik healthcheck --ping` |
| `zitadel-api` | `ghcr.io/zitadel/zitadel:v4.13.0` | Core ZITADEL API, OIDC/SAML, gRPC (`start-from-init`) | `/app/zitadel ready` |
| `zitadel-login` | `ghcr.io/zitadel/zitadel-login:v4.13.0` | Next.js Login V2 UI (`/ui/v2/login`) | `node /app/healthcheck.mjs http://localhost:3000/ui/v2/login/healthy` |
| `postgres` | `postgres:17.2-alpine` | Primary relational database | `pg_isready -d "$POSTGRES_DB" -U "$POSTGRES_ADMIN_USER"` |

- **Network**: `zitadel` (bridge network shared by all four services).
- **Named Volumes**:
  - `postgres-data` (`/var/lib/postgresql/data`): Persistent PostgreSQL data directory.
  - `zitadel-bootstrap` (`/zitadel/bootstrap`): Shared bootstrap volume for `login-client.pat` (`rw` on `zitadel-api`, `ro` on `zitadel-login`).

---

## Prerequisites

- **OS**: Ubuntu 24.04 (or compatible Linux host for operational scripts, `flock`, `cron`, and `logrotate`).
- **Docker** & **Docker Compose v2** (`docker compose`).
- **Host Nginx** configured to terminate TLS and forward `Host`, `X-Forwarded-Proto`, `X-Forwarded-For` (with HTTP/1.1 or HTTP/2 for gRPC/Web) to `http://127.0.0.1:8080`.
- **Optional CLI tools** used by scripts: `curl`, `gzip`, `python3` (falls back to `grep`/`sed` for GitHub API parsing if absent), `flock`, and `rclone` (for optional offsite backup sync).

---

## Quick Start

1. **Create and configure `.env`**:
   ```bash
   cp .env.example .env
   chmod 600 .env
   ```
   Replace all placeholder secrets in `.env`:
   - `ZITADEL_MASTERKEY`: **Exact 32-character** master key (e.g., `openssl rand -hex 16`).
   - `POSTGRES_ADMIN_PASSWORD` and the matching password inside `ZITADEL_DATABASE_POSTGRES_DSN`.
   - `SMTP_USER`, `SMTP_PASSWORD`, and sender details (`SMTP_HOST`, `SMTP_SENDER_ADDRESS`, `SMTP_SENDER_NAME`).
   - Domain settings (`ZITADEL_DOMAIN`, `ZITADEL_BASE_URL`) if deploying outside `auth.ewapp.com.ar`.

2. **Configure Host Nginx**:
   Proxy `https://<ZITADEL_DOMAIN>` to `http://127.0.0.1:8080` preserving `Host`, `X-Forwarded-Proto`, and `X-Forwarded-For`.

3. **Start the stack**:
   ```bash
   docker compose up -d --wait
   ```

4. **Make operational scripts executable**:
   ```bash
   chmod +x scripts/*.sh
   ```

5. **Verify container health**:
   ```bash
   docker compose ps --format "table {{.Service}}\t{{.Status}}"
   ```

---

## Configuration Reference (`.env`)

All configuration is driven by `.env` (see `.env.example` for defaults):

### Domain & Reverse Proxy
| Variable | Default / Example | Description |
| :--- | :--- | :--- |
| `ZITADEL_DOMAIN` | `auth.ewapp.com.ar` | External hostname matched by Traefik & sent in `CUSTOM_REQUEST_HEADERS` |
| `ZITADEL_PUBLIC_SCHEME` | `https` | Public scheme forwarded by Nginx (`X-Forwarded-Proto`) |
| `ZITADEL_EXTERNALPORT` | `443` | External HTTPS port advertised by ZITADEL |
| `ZITADEL_EXTERNALSECURE` | `true` | Marks external URLs as HTTPS |
| `ZITADEL_BASE_URL` | `https://auth.ewapp.com.ar` | Base URL used for Login V2, OIDC, and SAML login/logout URLs |
| `PROXY_HTTP_BIND_IP` | `127.0.0.1` | Host IP Traefik binds to (`127.0.0.1` for local Nginx; set `0.0.0.0` if an external proxy connects by IP; legacy `PROXY_BIND_IP` still accepted as fallback) |
| `PROXY_HTTP_PUBLISHED_PORT` | `8080` | Host port mapped to Traefik `:80` |
| `TRAEFIK_TRUSTED_IPS` | `127.0.0.1/32,10.0.0.0/8,...` | Trusted CIDR ranges for `X-Forwarded-*` headers (legacy `PROXY_TRUSTED_IPS` still accepted as fallback) |
| `TRAEFIK_DASHBOARD_ENABLED` | `false` | Enables/disables Traefik dashboard |
| `TRAEFIK_LOG_LEVEL` | `INFO` | Traefik log level |
| `TRAEFIK_ACCESSLOG_ENABLED` | `true` | Enables/disables Traefik access logs |

### Security, Images & Database
| Variable | Default / Example | Description |
| :--- | :--- | :--- |
| `ZITADEL_MASTERKEY` | *(32-char secret)* | Master encryption key for ZITADEL (must be exactly 32 characters) |
| `LOGIN_CLIENT_PAT_EXPIRATION` | `2099-01-01T00:00:00Z` | Expiration timestamp for the `login-client` bootstrap PAT |
| `ZITADEL_VERSION` | `v4.13.0` | Pinned tag for `zitadel` and `zitadel-login` images (updated by `update.sh`) |
| `TRAEFIK_IMAGE` | `traefik:v3.6.8` | Traefik image |
| `POSTGRES_IMAGE` | `postgres:17.2-alpine` | PostgreSQL image |
| `POSTGRES_DB` | `zitadel` | PostgreSQL database name |
| `POSTGRES_ADMIN_USER` | `postgres` | PostgreSQL superuser |
| `POSTGRES_ADMIN_PASSWORD` | *(strong password)* | PostgreSQL password |
| `ZITADEL_DATABASE_POSTGRES_DSN` | `postgresql://postgres:...@postgres:5432/zitadel?sslmode=disable` | Connection DSN for `zitadel-api` |

### SMTP Notifications
| Variable | Default / Example | Description |
| :--- | :--- | :--- |
| `SMTP_HOST` | `smtp-relay.brevo.com:587` | SMTP server host and port (Brevo example) |
| `SMTP_USER` | `your_brevo_smtp_login` | SMTP username |
| `SMTP_PASSWORD` | `your_brevo_smtp_key` | SMTP password or relay key |
| `SMTP_SENDER_ADDRESS` | `auth@ewapp.com.ar` | Outgoing From email address |
| `SMTP_SENDER_NAME` | `"eWapp Auth"` | Outgoing From display name |
| `SMTP_TLS` | `true` | Enforce TLS for SMTP |

### Logging, Tracing & Operations
| Variable | Default | Description |
| :--- | :--- | :--- |
| `DOCKER_LOG_MAX_SIZE` / `DOCKER_LOG_MAX_FILE` | `20m` / `5` | Docker `json-file` log rotation per container |
| `ZITADEL_ACCESS_LOG_STDOUT_ENABLED` | `true` | Enables ZITADEL stdout access logs |
| `ZITADEL_INSTRUMENTATION_*` / `LOGIN_OTEL_*` | `none` / `grpc` | Optional OpenTelemetry trace exporter settings |
| `BACKUP_DIR` | `/opt/ewapp-identity/backups` | Destination directory for `.dump` and `.meta` files |
| `BACKUP_RETENTION_DAYS` / `BACKUP_MIN_KEEP` | `7` / `5` | Retention window and minimum kept dumps for `daily` & `manual` backups |
| `PRE_UPDATE_BACKUP_RETENTION_DAYS` | `30` | Retention days for `pre-update` backups (always keeps at least 3) |
| `BACKUP_RCLONE_REMOTE` | *(empty)* | Optional `rclone` remote (e.g. `s3:ewapp-backups/zitadel`) for offsite backup copy |
| `OPS_LOG_DIR` | `/var/log/ewapp-identity` | Directory for `ewapp-identity.log` (falls back to `./logs` if not writable) |
| `OPS_LOG_MAX_BYTES` / `OPS_LOG_KEEP` | `10485760` / `10` | Script-level log rotation threshold (10 MiB) and rotated `.gz` count |
| `AUTO_UPDATE_ALLOW_MAJOR` | `false` | Blocks automatic major version upgrades unless `true` or `--allow-major` |
| `AUTO_ROLLBACK_ON_FAILURE` | `true` | Automatically restores `pre-update` backup if an upgrade fails |
| `DOCKER_PRUNE_UNTIL` | `168h` | Age threshold for unused Docker image and build cache pruning |
| `DISK_WARN_PERCENT` | `85` | Filesystem usage percentage threshold that triggers a warning alert |
| `ALERT_WEBHOOK_URL` | *(empty)* | Optional JSON webhook URL (Slack, Discord, ntfy, etc.) |

---

## Operations & Maintenance Scripts

All scripts source `scripts/_common.sh`, automatically parse `.env`, prevent concurrent execution using `flock` (`.ops.lock`), and write timestamped logs to `ewapp-identity.log`.

### 1. Backup (`scripts/backup.sh`)
```bash
sudo ./scripts/backup.sh [--tag daily|pre-update|manual]
```
- Verifies Docker daemon access upfront (instructing to run with `sudo` if inaccessible) and waits for `postgres` to be healthy.
- Streams a PostgreSQL custom-format dump (`pg_dump -F c`) to a `.tmp` file guarded by an `EXIT` cleanup `trap`, verifies it is non-empty (`-s`) and readable with `pg_restore --list`, then moves it with `chmod 600` to `zitadel_<tag>_<YYYYMMDD_HHMMSSZ>.dump` alongside a `.meta` file.
- Enforces tiered retention per tag group (`BACKUP_RETENTION_DAYS`, default `7`, for `daily` and `manual`; `PRE_UPDATE_BACKUP_RETENTION_DAYS` for `pre-update`).
- If `BACKUP_RCLONE_REMOTE` is configured and `rclone` is installed, copies the verified `.dump` and `.meta` offsite.

### 2. Restore (`scripts/restore.sh`)
```bash
sudo ./scripts/restore.sh /opt/ewapp-identity/backups/<file>.dump
RESTORE_CONFIRM=yes sudo -E ./scripts/restore.sh /opt/ewapp-identity/backups/<file>.dump
```
- Verifies Docker daemon access, waits for `postgres` to be healthy, and validates the dump archive with `pg_restore --list` **before** stopping containers or dropping the database.
- Requires explicit confirmation: typing `yes` interactively, setting `RESTORE_CONFIRM=yes`, or passing `--yes` (`-y`).
- Stops `zitadel-login` and `zitadel-api`, terminates active database connections, drops and recreates `POSTGRES_DB`, restores with `--no-owner --no-privileges`, brings the stack up with `docker compose up -d --wait`, verifies service health, and prints `docker compose ps --format "table {{.Service}}\t{{.Status}}"`.

### 3. Update ZITADEL (`scripts/update.sh`)
```bash
./scripts/update.sh --check                 # Check for newer stable releases
sudo ./scripts/update.sh                    # Interactive upgrade to latest stable release
sudo ./scripts/update.sh --auto             # Non-interactive minor/patch upgrade
sudo ./scripts/update.sh --skip-backup      # Skip pre-update backup (or SKIP_PRE_UPDATE_BACKUP=1)
sudo ./scripts/update.sh --version v4.14.0  # Upgrade to a specific vX.Y.Z tag
sudo ./scripts/update.sh --allow-major      # Permit major version bumps (e.g. v4 -> v5)
```
- Queries the GitHub Releases API for the latest non-draft, non-prerelease `vX.Y.Z` tag (unless `--version` is specified).
- Prevents accidental major-version jumps unless `--allow-major` or `AUTO_UPDATE_ALLOW_MAJOR=true` is set (sends a `WARN` alert when blocked).
- Automatically runs `scripts/backup.sh --tag pre-update` before pulling images or running migrations (unless `--skip-backup` or `SKIP_PRE_UPDATE_BACKUP=1` is set).
- Updates `ZITADEL_VERSION` in `.env` and pulls `zitadel-api` and `zitadel-login` images before stopping running services (reverts `.env` if pull fails).
- Stops `zitadel-login` and `zitadel-api`, runs `zitadel-api setup --masterkey ...` migrations, brings the stack up with `docker compose up -d --wait`, verifies healthchecks, and prints `docker compose ps --format "table {{.Service}}\t{{.Status}}"`.
- If migrations, startup, or healthchecks fail and `AUTO_ROLLBACK_ON_FAILURE=true`, automatically reverts `.env` and restores the `pre-update` backup via `restore.sh --yes`.

### 4. Periodic Maintenance (`scripts/maintain.sh`)
```bash
./scripts/maintain.sh
```
- Verifies health of `postgres`, `zitadel-api`, `zitadel-login`, and `proxy`.
- Runs online non-blocking `VACUUM (ANALYZE);` on PostgreSQL and logs the resulting database size.
- Prunes unused Docker images and build cache older than `DOCKER_PRUNE_UNTIL` (**never** prunes Docker volumes).
- Checks disk usage on the project directory and `BACKUP_DIR`, emitting a warning and webhook alert if usage meets or exceeds `DISK_WARN_PERCENT`.

---

## Automated Scheduling (Cron & Logrotate)

Preview or install the system cron and logrotate configuration on Ubuntu/Debian:

```bash
./scripts/install-automation.sh --dry-run   # Preview generated config files
sudo ./scripts/install-automation.sh        # Install /etc/cron.d & /etc/logrotate.d
```

Installed schedule (`/etc/cron.d/ewapp-identity`):
- **Daily at `02:30 UTC`**: `backup.sh --tag daily`
- **Weekly on Sunday at `03:30 UTC`**: `update.sh --auto`
- **Weekly on Sunday at `04:30 UTC`**: `maintain.sh`

Installed logrotate (`/etc/logrotate.d/ewapp-identity`):
- Rotates `${OPS_LOG_DIR}/*.log` weekly, keeps 12 compressed archives (`delaycompress`, `copytruncate`, `missingok`, `notifempty`).

---

## Logging, Tracing & Alerting

- **Container Logs**: Managed via Docker `json-file` driver (`DOCKER_LOG_MAX_SIZE`, `DOCKER_LOG_MAX_FILE`).
- **Operational Logs**: Written to `${OPS_LOG_DIR}/ewapp-identity.log` (or `./logs/ewapp-identity.log` when running without write access to `/var/log/ewapp-identity`).
- **Webhook Alerts**: If `ALERT_WEBHOOK_URL` is configured, `send_alert` posts JSON payloads containing both `"text"` and `"content"` fields (`[ewapp-identity][<host>][<severity>] <message>`) on script failures, major-update blocks, disk space warnings, update rollbacks, and successful upgrades.
- **OpenTelemetry**: Tracing can be enabled for both `zitadel-api` (`ZITADEL_INSTRUMENTATION_TRACE_EXPORTER_*`) and `zitadel-login` (`OTEL_EXPORTER_OTLP_*`).

---

## Project Structure

```text
.
├── .env.example                  # Environment template (copy to .env; .env is gitignored)
├── .gitignore                    # Excludes .env, backups/, logs/, *.dump, *.sql, .ops.lock
├── docker-compose.yml            # Traefik + ZITADEL API + Login V2 + PostgreSQL stack
├── README.md                     # Project documentation
└── scripts/
    ├── _common.sh                # Env loader, flock locking, logging, healthchecks, webhooks
    ├── backup.sh                 # Verified PostgreSQL dumps with tiered retention
    ├── restore.sh                # Safe archive validation and database restore
    ├── update.sh                 # Automated ZITADEL updater with major guard & rollback
    ├── maintain.sh               # Health verification, VACUUM ANALYZE, image prune, disk check
    └── install-automation.sh     # Installs /etc/cron.d and /etc/logrotate.d configs
```
