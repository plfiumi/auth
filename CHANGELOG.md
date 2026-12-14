# Changelog — eWapp Identity Platform (`auth.ewapp.com.ar`)

Todos los cambios notables en la plataforma central de autenticación de **eWapp** se documentan en este archivo.

El formato se basa en [Keep a Changelog 1.1.0](https://keepachangelog.com/es-ES/1.1.0/) y el proyecto adhiere a [Versionado Semántico (SemVer 2.0.0)](https://semver.org/lang/es/).

---

## [Unreleased]

### Added (Añadido)
- **Sistema de 4 Perfiles de Memoria Conmutables en Producción (`ADR-010`, `scripts/profile.sh`, Perfil A por defecto):**
  - **Perfil A (`a` — Default en `docker-compose.yml` y `.env.example`):** reduce el techo total `mem_limit` de `3,776 MB` a **`764 MB` (`-80%`)** y el consumo real a **`~360–470 MB` RSS** (5 contenedores) sin sacrificar capacidades de autenticación, UI Login V2 ni `mail-relay` HTTPS a Brevo (`GOMEMLIMIT`/`GOGC` en Go, `--max-old-space-size=96` en V8 y `16` en healthcheck, `shared_buffers=32MB` en PostgreSQL 17, `start_interval: 5s` + `interval: 60s` en healthchecks, zonas `1m`/`2m` en Host Nginx y tope `96m` en contenedor de simulacro DR `test-restore.sh`).
  - **Overlays y plantillas Host Nginx para perfiles minimalistas:**
    - `docker-compose.profile-b.yml` + `nginx/auth.ewapp.com.ar.profile-b.conf.example` (**Perfil B — Lean Stack**, 3 contenedores, **`652 MB`** techo / `~280–370 MB` RSS, `grpc_pass` directo sin Traefik ni `mail-relay`).
    - `docker-compose.profile-c.yml` + `nginx/auth.ewapp.com.ar.profile-c.conf.example` (**Perfil C — Zero-Moment Ultra-Minimal**, solo 2 contenedores `postgres` + `zitadel-api` con Login V1 integrado, **`400 MB`** techo / `~185–250 MB` RSS y alias `/ui/v2/login/healthy` → `/debug/ready`).
    - **Perfil Baseline (`baseline`)** preserva la topología completa de 9 contenedores (`3,776 MB`) con Prometheus, Alertmanager, `postgres-exporter` y `blackbox-exporter`.
  - **Nuevo CLI `scripts/profile.sh` y etiqueta `com.ewapp.resource.profile`:** inspección inmediata (`status`, `--short`, `--json`, `list`) con cruce `.env` vs contenedores vivos (`IN_SYNC` / `DRIFT` + RSS real de `docker stats`) y conmutación atómica (`switch <a|b|c|baseline> [--dry-run] [--no-apply] [--yes] [--token-file <pat>]`).
  - **Scripts operacionales conscientes del perfil activo (`_common.sh`, `doctor.sh`, `smoke-test.sh`, `maintain.sh`, `restore.sh`, `update.sh`, `test-restore.sh`):** adaptan dinámicamente los servicios esperados y endpoints internos al perfil activo.
  - **Documentación e Infografías (`docs/technical/05-perfiles-memoria-y-optimizacion-recursos.md` + `docs/assets/07..10`):** 4 infografías de alta resolución (*Wins vs. Losses* para Perfiles A, B, C y Baseline), matriz comparativa integral y Runbook `RB-13`.
- **Sidecar interno `mail-relay` y selector de provider en `.env` (`MAIL_PROVIDER`):**
  - Nuevo servicio endurecido `mail-relay` (`python:3.12.16-alpine`, `read_only: true`, `cap_drop: [ALL]`, non-root `UID 1000`, cero dependencias externas) en `mail-relay/` con servidor SMTP interno (`:2525`, compatible con `AUTH PLAIN`/`LOGIN`), parser MIME/RFC 2047 y endpoints `/healthz` + `/metrics` (`:8025`).
  - Soporte seleccionable desde `.env` mediante `MAIL_PROVIDER`:
    - `brevo`: **Brevo Transactional Email REST API v3** sobre HTTPS (`:443`), con soporte de `BREVO_TAGS`, `BREVO_SANDBOX` (`X-Sib-Sandbox: drop`) y reintentos con backoff ante `429`/`5xx`.
    - `brevo-smtp`: Brevo SMTP Relay (`smtp-relay.brevo.com:587`, STARTTLS).
    - `smtp`: SMTP genérico (Gmail, Amazon SES, Mailgun, Resend, Mailpit) con `SMTP_SSL_MODE=auto|starttls|ssl|none`.
    - `log`: sink local de desarrollo sin envío externo (`MAIL_LOG_BODY=false` por defecto para proteger OTP/links).
  - Nuevos scripts operacionales: `scripts/test-mail.sh` (prueba E2E y chequeo `/healthz`) y `scripts/configure-zitadel-mail.sh` (vinculación idempotente de instancias ZITADEL ya inicializadas vía Admin API).
  - Recurso Terraform opcional `zitadel_email_provider_smtp.mail_relay` (`manage_email_provider = true`).
  - Observabilidad de correo en Prometheus (`mail-relay:8025/metrics`) y 2 nuevas alertas en `observability/alerts.yml` (`MailRelayDown`, `MailRelayDeliveryFailures`).
  - Suite de 19 tests unitarios y E2E integrada en `.github/workflows/ci.yml`.
- **Documentación de Estrategia MFA/2FA Multicanal (`ADR-009`, `RF-13`):**
  - Nuevo documento técnico-estratégico [docs/technical/04-estrategia-mfa-multicanal-whatsapp-sms-totp.md](docs/technical/04-estrategia-mfa-multicanal-whatsapp-sms-totp.md) detallando factores a costo cero (`SECOND_FACTOR_TYPE_OTP` compatible con Google Authenticator y Apple Passwords/iCloud Keychain, Passkeys y Email OTP), comparativa económica en Argentina (`+54`), 4 alternativas arquitectónicas con `zitadel_sms_provider_http` (WhatsApp Cloud API directa + fallback automático a SMS) y plan de implementación en 4 etapas.
  - Registrados `ADR-009` en [docs/technical/01-arquitectura-tecnica.md](docs/technical/01-arquitectura-tecnica.md), `RF-13` en [docs/functional/01-vision-y-modelo-funcional.md](docs/functional/01-vision-y-modelo-funcional.md), amenaza STRIDE contra *SMS / WhatsApp Pumping* en [docs/technical/02-seguridad-y-hardening.md](docs/technical/02-seguridad-y-hardening.md) y enlaces en `README.md` / `docs/README.md`.

### Fixed (Corregido)
- **Variables SMTP de ZITADEL v4 (`docker-compose.yml`):** reemplazadas las variables inexistentes `ZITADEL_SYSTEMDEFAULTS_NOTIFICATIONS_ENDPOINTS_SMTP_*` por `ZITADEL_DEFAULTINSTANCE_SMTPCONFIGURATION_*` y `ZITADEL_DEFAULTINSTANCE_DOMAINPOLICY_SMTPSENDERADDRESSMATCHESINSTANCEDOMAIN=false` apuntando a `mail-relay:2525`.
- **Precedencia de métrica Prometheus en overlay (`docker-compose.observability.yml`):** sustituido `${ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE:-prometheus}` por `${ZITADEL_OBS_METRIC_EXPORTER_TYPE:-prometheus}` para garantizar que el overlay de observabilidad siempre habilite `/debug/metrics` en `zitadel-api` incluso cuando `.env` base declara `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=none`.

### Changed (Modificado)
- Sincronización final de `docs/technical/02-seguridad-y-hardening.md`, `docs/functional/01-vision-y-modelo-funcional.md`, `docs/technical/03-operaciones-runbooks-y-dr.md` y `docs/scalability/01-plan-escalabilidad-y-roadmap.md` con el estado post-remediación `v1.1.1+`.

---

## [1.1.1] — 2026-12-12

> **Tag Git:** `v1.1.1` *(Hotfix post-despliegue de `v1.1.0`)*

### Fixed (Corregido)
- **Variables de pool PostgreSQL en ZITADEL v4 (`docker-compose.yml`):** corregidos nombres de variables a `ZITADEL_DATABASE_POSTGRES_MAXOPENCONNS` y `ZITADEL_DATABASE_POSTGRES_MAXIDLECONNS` (antes tenían el segmento erróneo `_USER_`).
- **Rol de monitoreo PostgreSQL (`scripts/setup-db-exporter-role.sh`, `.env.example`, `scripts/doctor.sh`):**
  - Renombrado usuario default de `pg_exporter` a `zitadel_exporter` porque PostgreSQL reserva el prefijo `pg_*`.
  - Silenciada la salida estándar de `psql` (`psql -q ... >/dev/null`) y separada la asignación de contraseña para que `set_config` ni errores `CONTEXT` impriman nunca credenciales en consola/logs.
  - Agregada validación explícita contra prefijo `pg_` en `setup-db-exporter-role.sh` y `doctor.sh`.
- **Verificación de propietario UID en secreto de masterkey (`scripts/doctor.sh`, `docker-compose.secrets.yml`):** `doctor.sh` ahora detecta si `secrets/zitadel_masterkey` (`chmod 400`) pertenece a un UID distinto de `ZITADEL_UID` (`1000`), evitando fallos de permiso al iniciar `zitadel-api`.
- **Formato HTTP `000` en `scripts/smoke-test.sh`:** corregido doble `000000` cuando `curl` falla por conexión rechazada.
- **Selección del backup más reciente en `scripts/test-restore.sh`:** cambiado ordenamiento de alfabético (`sort -r`, que priorizaba el tag `pre-update` sobre `manual`/`daily`) a fecha real de modificación (`-printf '%T@ %p\n' | sort -rn`).

---

## [1.1.0] — 2026-12-12

> **Tag Git:** `v1.1.0` · **Commits incluidos desde `v1.0.0`:** `dc0e9a3` → `500d785` → `8bfb355` → `33b39e1` → `ef43b15` + Suite Documental Integral y Remediación de Auditoría Ronda 1.

### Added (Añadido)
- **Suite Documental Técnica, Funcional, Auditoría y Escalabilidad (`docs/` y `CHANGELOG.md`):**
  - Portal documental con rutas de lectura por rol y glosario ([docs/README.md](docs/README.md)).
  - Documento Funcional Maestro multi-tenant y modelo de licenciamiento 1P/3P ([docs/functional/01-vision-y-modelo-funcional.md](docs/functional/01-vision-y-modelo-funcional.md)).
  - Guía de Integración OIDC/PKCE/M2M/SAML con ejemplos TypeScript y Python ([docs/functional/02-guia-integracion-aplicaciones.md](docs/functional/02-guia-integracion-aplicaciones.md)).
  - Arquitectura Técnica C4, referencia `.env` completa y ADRs `ADR-001`..`ADR-008` ([docs/technical/01-arquitectura-tecnica.md](docs/technical/01-arquitectura-tecnica.md)).
  - Arquitectura de Seguridad, Threat Model STRIDE y matriz de compliance ([docs/technical/02-seguridad-y-hardening.md](docs/technical/02-seguridad-y-hardening.md)).
  - Manual SRE, Observabilidad, alertas y Runbooks `RB-01`..`RB-08` ([docs/technical/03-operaciones-runbooks-y-dr.md](docs/technical/03-operaciones-runbooks-y-dr.md)).
  - Auditoría Integral Baseline con scorecard y 18 hallazgos verificados `AUD-001`..`AUD-018` ([docs/audits/01-auditoria-integral-tecnica-seguridad-operativa.md](docs/audits/01-auditoria-integral-tecnica-seguridad-operativa.md)).
  - Plan Maestro de Escalabilidad en 4 Fases y KPIs de disparo ([docs/scalability/01-plan-escalabilidad-y-roadmap.md](docs/scalability/01-plan-escalabilidad-y-roadmap.md)).
  - 6 láminas arquitectónicas de alta resolución en `docs/assets/`.
- **Traefik v3 Socketless (`traefik/dynamic.yml`, commit `8bfb355`):** configuración dinámica por archivo con expansión Go template `{{ env "ZITADEL_DOMAIN" }}`, headers de seguridad, rate limiting en Login V2 y eliminación total del montaje de `/var/run/docker.sock`.
- **Plantilla Host Nginx endurecida (`nginx/auth.ewapp.com.ar.conf.example`, commit `8bfb355`):** terminación TLS 1.2/1.3, HSTS preload, buffers OIDC/SAML, bloqueo `403` de `/debug/` y zonas `limit_req` diferenciadas.
- **Overlay de Secretos (`docker-compose.secrets.yml`, commit `8bfb355`):** soporte para inyectar `ZITADEL_MASTERKEY` vía archivo montado `/run/secrets/zitadel_masterkey` (`--masterkeyFile`).
- **Overlay de Observabilidad y Tracing (`docker-compose.observability.yml`, `observability/`, commits `8bfb355`, `ef43b15` y remediación Ronda 1):**
  - Prometheus v3.2.1 (`127.0.0.1:9090`), Alertmanager v0.28.1 (`127.0.0.1:9093`), Blackbox Exporter v0.25.0, `postgres-exporter` v0.16.0 (con rol mínimo `pg_monitor`) y OpenTelemetry Collector Contrib `0.120.0`.
  - 7 reglas de alerta en `observability/alerts.yml` (`ZitadelApiDown`, `ZitadelLoginDown`, `TraefikProxyDown`, `PostgresDown`, `PostgresExporterDown`, `PostgresHighConnections`, `TraefikHigh5xxErrorRate`) ruteadas a `observability/alertmanager.yml`.
  - Activación automática de `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=prometheus` al usar el overlay (`ef43b15`).
- **Infraestructura IAM Multi-Tenant como Código (`terraform/`, commit `8bfb355` + remediación Ronda 1):** proveedor `zitadel/zitadel (~> 2.0)` gestionando Organización Core, `zitadel_login_policy` (Passkeys + TOTP/U2F + `force_mfa_local_only` + anti-enumeración), políticas de contraseña/lockout, Proyecto con `has_project_check=true` y `project_role_check=true`, Roles, app OIDC PKCE y `zitadel_project_grant` multi-tenant (`licensed_orgs`).
- **Nuevos Scripts Operacionales (commit `8bfb355` + remediación Ronda 1):**
  - `scripts/doctor.sh`: diagnósticos preflight de solo lectura (`.env`, masterkey 32 chars con resolución de rutas relativas, política admin bootstrap, expiración PAT, rol exporter, SMTP TCP, compose config y bloqueo de offsite `rclone` sin `age`).
  - `scripts/smoke-test.sh`: pruebas sintéticas internas/externas (OIDC discovery validado con parser JSON, JWKS `/oauth/v2/keys`, `/debug/ready`, Login V2 health, aislamiento `/debug/metrics`, vencimiento certificado TLS).
  - `scripts/test-restore.sh`: simulacro DR automatizado en contenedor `postgres` efímero aislado (`--network none`) validando tablas y `eventstore.events2`.
  - `scripts/setup-db-exporter-role.sh`: aprovisionamiento idempotente del rol mínimo `pg_monitor` para `postgres-exporter` sin exponer contraseñas en CLI.
- **Automatización Systemd Timers (`scripts/install-automation.sh`, commit `8bfb355` + remediación Ronda 1):** modo `systemd` por defecto con captura en `journald`, unidad `ewapp-identity-notify-failure@.service` (`OnFailure=`), chequeo semanal seguro `update.sh --check` por defecto (flag opt-in `--auto-update`) y opción `--with-dr-drill` mensual; mantiene compatibilidad `--mode cron`.
- **Cifrado de Backups y Verificación de Integridad (`scripts/backup.sh`, `scripts/restore.sh`, commit `8bfb355` + remediación Ronda 1):** cifrado asimétrico `age` (`BACKUP_AGE_RECIPIENT`), `--lock-wait-timeout=30000`, archivos `.meta` con `sha256`, `dump_sha256`, validación `zitadel_version`, `pg_restore --exit-on-error` y fallo estricto si falla el smoke test post-restore.
- **Pipeline CI en GitHub Actions (`.github/workflows/ci.yml`, commit `8bfb355` + remediación Ronda 1):** `bash -n`, `shellcheck`, `docker compose config`, validación YAML, `promtool check config/rules`, `amtool check-config`, `terraform fmt/validate`, dry-run de automatización, chequeo anti-typo de dominio y escaneo de secretos `gitleaks` sobre historial completo.

### Changed (Modificado)
- **Endurecimiento integral de contenedores (`docker-compose.yml`, commits `500d785` y `8bfb355`):**
  - Eliminado `user: "0"` en `zitadel-api` y `zitadel-login`; incorporado servicio one-shot `bootstrap-init` (`alpine:3.21`) para inicializar `/zitadel/bootstrap` como `1000:1000` (`chmod 750`/`640`).
  - `proxy` (Traefik `v3.6.8`) ejecutando como `65534:65534` (`nobody`) en puerto interno `:8080` y métricas en `:8082`.
  - Aplicados `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, `tmpfs` (`noexec,nosuid`), `mem_limit`, `cpus` y `pids_limit` en todos los servicios.
  - Reemplazado `--masterkey "${ZITADEL_MASTERKEY}"` por `--masterkeyFromEnv` (evita exposición en línea de comandos/`ps`).
  - Separación de roles PostgreSQL: `POSTGRES_ADMIN_USER` para migraciones/backups y `ZITADEL_DB_USER` (`zitadel`) como rol runtime (con fallback retrocompatible).
  - Tuning de PostgreSQL 17.2 (`--data-checksums`, `shared_buffers`, `effective_cache_size`, `work_mem`, `maintenance_work_mem`, `max_connections`, `log_min_duration_statement`, `log_checkpoints`, `log_lock_waits`).
- **Scripts de mantenimiento y actualización (`scripts/update.sh`, `scripts/maintain.sh`, commits `500d785` y `8bfb355`):**
  - `update.sh`: soporte `GITHUB_TOKEN`, modo `--dry-run`, aviso de actualizaciones de Traefik, ejecución de smoke test post-upgrade y soporte de `--masterkeyFile` en `setup`.
  - `maintain.sh`: smoke test interno y poda segura `DOCKER_PRUNE_SCOPE=project` (conserva imagen activa + 1 tag anterior de rollback; nunca toca volúmenes).
- **Documentación inicial (`README.md`, commits `dc0e9a3`, `500d785`, `8bfb355`):** reescritura alineada al despliegue endurecido y consolidación del índice hacia `docs/`.

### Fixed (Corregido)
- **Condición de carrera en simulacro DR (`scripts/test-restore.sh`, commit `33b39e1`):** espera explícita sobre TCP `127.0.0.1` (`pg_isready -h 127.0.0.1` + `psql SELECT 1`) para no ejecutar `pg_restore` durante la fase transitoria de `initdb` por socket Unix.
- **Métricas Prometheus en ZITADEL (`docker-compose.observability.yml`, `docker-compose.yml`, `.env.example`, commit `ef43b15`):** habilitado `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=prometheus` en el overlay de observabilidad para que `/debug/metrics` responda al scrape de Prometheus.
- **Remediaciones de Auditoría Ronda 1 (`AUD-001`..`AUD-018`):**
  - `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORDCHANGEREQUIRED` activado a `"true"` por defecto y `LOGIN_CLIENT_PAT_EXPIRATION` acotado a horizonte anual (`2027-12-31`).
  - Separado rate limit de Nginx en `/oauth/v2/token` (`120r/m`, `burst=60`) respecto de sesiones (`20r/m`), deduplicadas cabeceras de seguridad con `proxy_hide_header` y acotado `TRAEFIK_TRUSTED_IPS` a `127.0.0.1/32,172.16.0.0/12`.
  - Corregida resolución de ruta relativa de `ZITADEL_MASTERKEY_HOST_FILE` en `update.sh` y `doctor.sh`, validación estricta de identificadores PostgreSQL con `psql -v` en `restore.sh`/`maintain.sh`, prevención de doble rotación en `_common.sh`, límites explícitos de pool DB (`25`/`10`) y registro local de fallos de `send_alert`.

### Security (Seguridad)
- Eliminado el acceso de Traefik a `/var/run/docker.sock` (mitigación directa de escalación de privilegios al host).
- Retirada la `ZITADEL_MASTERKEY` de los argumentos de proceso (`--masterkeyFromEnv` / `--masterkeyFile`).
- Bloqueo en doble capa de `/debug/metrics` (`403` en Nginx, `404` en Traefik).
- Excluidos `secrets/`, `*.dump.age`, `*.meta`, `terraform/*.tfstate*` y `terraform/*.tfvars` en `.gitignore` y protegidos por `gitleaks` en CI.

### Notas de Migración (`v1.0.0` → `Unreleased / v1.1.0`)
1. **Revisar `.env` contra `.env.example`:** incorporar `ZITADEL_DB_USER`, `ZITADEL_DB_PASSWORD`, `ZITADEL_UID=1000`, `ZITADEL_GID=1000`, `BACKUP_AGE_RECIPIENT`, `DOCKER_PRUNE_SCOPE=project`. Si se omite `ZITADEL_DB_USER`, el stack mantiene fallback a `POSTGRES_ADMIN_USER`.
2. **Verificar checksums de PostgreSQL:** `POSTGRES_INITDB_ARGS="--data-checksums"` solo aplica en clusters nuevos; para bases existentes creadas en `v1.0.0`, consultar `SHOW data_checksums;` y planificar `pg_checksums --enable` offline si se requiere habilitarlos.
3. **Migrar de Cron a Systemd Timers:** ejecutar `sudo ./scripts/install-automation.sh --with-dr-drill`; el instalador remueve automáticamente `/etc/cron.d/ewapp-identity` para evitar ejecuciones duplicadas.
4. **Revisar Host Nginx:** actualizar el vhost desde `nginx/auth.ewapp.com.ar.conf.example` confirmando proxy hacia `127.0.0.1:8080` y bloqueo de `/debug/`.

---

## [1.0.0] — 2026-12-02

> **Tag Git:** `v1.0.0` (commit `5b63319`)

### Added (Añadido)
- Despliegue inicial de **eWapp Identity Platform** con Docker Compose:
  - ZITADEL v4 (`zitadel-api` + `zitadel-login`), Traefik v3 (con Docker provider) y PostgreSQL 17.
  - Plantilla inicial `.env.example`, `.gitignore` y `README.md`.
- Suite inicial de scripts operacionales en `scripts/`:
  - `_common.sh` (carga segura de `.env`, `flock`, logging, webhooks, `dc()`).
  - `backup.sh` (`pg_dump -F c`, verificación `pg_restore --list`, retención y `rclone`).
  - `restore.sh` (restauración interactiva con recreación de DB).
  - `update.sh` (chequeo contra GitHub Releases, backup previo, migraciones y rollback).
  - `maintain.sh` (`VACUUM (ANALYZE)`, chequeo de salud y disco).
  - `install-automation.sh` (instalación inicial de `/etc/cron.d/ewapp-identity` y `logrotate`).

---

## Política de Versionado y Releases

| Tipo de Cambio | Impacto SemVer | Ejemplo |
| :--- | :---: | :--- |
| Cambios incompatibles en `.env`, migración mayor de ZITADEL (`v4 → v5`) o cambio arquitectónico disruptivo | **MAJOR** (`X.0.0`) | Migración a PostgreSQL HA externo / Kubernetes |
| Nuevas capacidades backward-compatible (overlays, scripts, módulos Terraform multi-tenant, documentación mayor) | **MINOR** (`1.X.0`) | Hardening stack + Observabilidad + IaC (`v1.1.0`) |
| Correcciones de bugs en scripts, parches de imágenes, fixes de alertas/runbooks | **PATCH** (`1.1.X`) | Fix de readiness en `test-restore.sh` |

Para publicar una nueva versión tras pasar CI en `main`:

```bash
git tag -a v1.1.0 -m "Release v1.1.0: Hardened ZITADEL stack, observability, DR drills & full documentation"
git push origin v1.1.0
```
