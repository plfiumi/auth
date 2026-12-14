# Manual de Operaciones (SRE), Observabilidad, Runbooks y Disaster Recovery

> **Audiencia:** Ingenieros SRE, DevOps, Administradores de Sistemas y Guardia de Producción  
> **Entorno de comandos:** Todos los comandos de este manual asumen consola `bash` nativa (Ubuntu 24.04 / WSL) dentro del directorio raíz del proyecto.

![Operación Automatizada, Backups Cifrados y Disaster Recovery](../assets/05-ops-dr-lifecycle.jpg)

---

## 0. Matriz de Capacidades Administrables (Puntos de Intervención del Operador)

Resumen de **todas las features operativas del proyecto** sobre las que un administrador/operador puede intervenir, activar, tunear o verificar:

| Feature / Capacidad | Dónde se Configura | Activación / Intervención | Verificación | Runbook |
| :--- | :--- | :--- | :--- | :---: |
| **Despliegue & Bootstrap Admin** | `.env`, `docker-compose.yml` | `ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED=true`, `docker compose up -d --wait` | `./scripts/doctor.sh` + `./scripts/smoke-test.sh` | [RB-01](#rb-01-despliegue-inicial-greenfield--preflight) |
| **Perfiles de Memoria (`a`/`b`/`c`/`baseline`)** | `.env` (`RESOURCE_PROFILE`), `docker-compose.profile-*.yml`, `nginx/*.example` | `./scripts/profile.sh list` / `sudo ./scripts/profile.sh switch <a\|b\|c\|baseline>` | `./scripts/profile.sh status` (`IN_SYNC` + RSS real) | [RB-13](#rb-13-inspección-y-conmutación-de-perfiles-de-memoria-a--b--c--baseline) |
| **Masterkey como Docker Secret** | `docker-compose.secrets.yml`, `secrets/zitadel_masterkey` | `chown 1000:1000`, `chmod 400`, `COMPOSE_FILE=...:docker-compose.secrets.yml` | `./scripts/doctor.sh` (valida largo 32 y UID `1000`) | [RB-01](#rb-01-despliegue-inicial-greenfield--preflight) |
| **Actualizaciones de ZITADEL y Rollback** | `.env` (`ZITADEL_VERSION`, `GITHUB_TOKEN`, `AUTO_ROLLBACK_ON_FAILURE`) | `./scripts/update.sh --check` / `--dry-run` / `sudo ./scripts/update.sh --version vX.Y.Z` | `./scripts/smoke-test.sh` + `docker compose ps` | [RB-02](#rb-02-actualización-segura-de-zitadel-y-manejo-de-rollback) |
| **Backups Cifrados (`age`) y Offsite (`rclone`)** | `.env` (`BACKUP_AGE_RECIPIENT`, `BACKUP_ENCRYPTION_REQUIRED`, `BACKUP_RCLONE_REMOTE`) | `sudo ./scripts/backup.sh --tag manual` + configurar remoto `rclone` | `cat *.meta` + `rclone ls "$BACKUP_RCLONE_REMOTE"` | [RB-03](#rb-03-backup-ad-hoc-cifrado-age-y-sincronización-offsite-rclone) |
| **Restauración ante Desastres (DR)** | `.env`, backups `.dump` / `.dump.age` | `sudo ./scripts/restore.sh [--identity key.txt] <archivo>` | Smoke test interno automático (`die` ante fallo) | [RB-04](#rb-04-restauración-ante-desastres-disaster-recovery) |
| **Simulacro Mensual de DR** | `scripts/test-restore.sh` | `sudo ./scripts/test-restore.sh [--identity key.txt]` | Log `DR restore drill PASSED (tables=..., events2=...)` | [RB-05](#rb-05-simulacro-de-dr-sin-afectar-producción) |
| **Automatización (`systemd` / `cron`)** | `scripts/install-automation.sh` | `sudo ./scripts/install-automation.sh --with-dr-drill [--auto-update]` | `systemctl list-timers 'ewapp-identity-*'` | [Sección 2](#2-calendario-de-automatización-systemd-timers) |
| **Observabilidad, Alertmanager y Blackbox** | `docker-compose.observability.yml`, `observability/*.yml`, `.env` | Perfil `--profile observability` (+ `--profile tracing`), editar webhook en `alertmanager.yml` | API Prometheus `/api/v1/targets` (6/6 `up`) + prueba alerta | [RB-09](#rb-09-observabilidad-webhooks-de-alertmanager-y-verificación-de-targets) |
| **Roles PostgreSQL (`zitadel` y `zitadel_exporter`)** | `.env`, `scripts/setup-db-exporter-role.sh` | `sudo ./scripts/setup-db-exporter-role.sh` / `ALTER ROLE` para rotación | Target `postgres -> up` + `zitadel-api` `healthy` | [RB-10](#rb-10-rotación-de-credenciales-postgresql-zitadel-y-zitadel_exporter) |
| **Proxy TLS (Host Nginx o Proxy Externo)** | `nginx/auth.ewapp.com.ar.conf.example`, `traefik/dynamic.yml`, `.env` | Ajustar `PROXY_HTTP_BIND_IP`, `PROXY_HTTP_PUBLISHED_PORT`, `TRAEFIK_TRUSTED_IPS` y vhost Nginx | `./scripts/smoke-test.sh --external-only` (`/debug/metrics` → `403`/`404`) | [RB-11](#rb-11-operación-detrás-de-host-nginx-local-o-proxy-tls-externo) |
| **Envío de Correo y Selector de Provider (`mail-relay`)** | `.env` (`MAIL_PROVIDER`, `BREVO_*`, `SMTP_*`), `mail-relay/` | Elegir `brevo` \| `brevo-smtp` \| `smtp` \| `log` y ejecutar `docker compose up -d mail-relay` | `./scripts/doctor.sh` + `./scripts/test-mail.sh <email>` | [RB-12](#rb-12-gestión-y-cambio-de-provider-de-email-brevo-smtp-log) |
| **Gobierno Multi-Tenant y Licencias (IaC)** | `terraform/*.tf`, `terraform/terraform.tfvars` | `terraform plan` / `apply` (`licensed_orgs`, `zitadel_project_grant`, `zitadel_login_policy`) | `terraform output` + prueba login con/sin grant | [RB-08](#rb-08-gestión-de-cambios-de-iam-con-terraform) |
| **Respuesta a Incidentes y Kill Switch** | Consola ZITADEL / API v2 / volumen `zitadel-bootstrap` | Revocar sesiones, desactivar `Project Grant`, rotar `login-client.pat` | Verificación `401`/`403` y auditoría en `eventstore.events2` | [RB-06](#rb-06-respuesta-ante-incidentes-de-seguridad) |

---

## 1. Catálogo de Scripts Operacionales (`scripts/`)

Todos los scripts cargan `scripts/_common.sh`, que provee:
- Parsing seguro de `.env` sin ejecutar código arbitrario (`load_env_file`).
- Wrapper `dc()` que respeta `COMPOSE_FILE` (soportando overlays como `docker-compose.yml:docker-compose.secrets.yml`).
- Control de concurrencia exclusiva mediante `flock` sobre `.ops.lock` (evita solapamientos entre backup, update y restore).
- Logging estructurado UTC a `${OPS_LOG_DIR}/ewapp-identity.log` (con fallback a `./logs/` si corre sin permisos de root) y notificaciones webhook JSON (`ALERT_WEBHOOK_URL`).

| Script | Flags Principales | Requiere `sudo` | Adquiere `.ops.lock` | Función Principal |
| :--- | :--- | :---: | :---: | :--- |
| `scripts/profile.sh` | `[status [--short\|--json] \| list \| switch <a\|b\|c\|baseline> [--dry-run] [--no-apply] [--yes] [--token-file <pat>]]` | Solo en `switch` live | Solo en `switch` | Muestra qué perfil de recursos está configurado en `.env` vs corriendo en Docker (RSS en vivo, techo `mem_limit` y alerta de `DRIFT`) y conmuta perfiles en producción reconciliando contenedores y feature `loginV2`. |
| `scripts/doctor.sh` | `[--skip-mail\|--skip-smtp] [--skip-docker]` | Opcional | No | Diagnóstico preflight de solo lectura: perfil activo y sincronía con Docker, permisos `.env` (`600`/`400`), coherencia de dominio, masterkey de 32 chars (con resolución de rutas relativas), admin bootstrap, vigencia PAT, rol exporter, `MAIL_PROVIDER` + conectividad upstream, `traefik/dynamic.yml`, bloqueo de offsite sin `age`, `docker compose config` y herramientas CLI. |
| `scripts/test-mail.sh` | `[--status] [--subject TEXT] <email>` | Opcional | No | Consulta `/healthz` del sidecar `mail-relay` y envía un correo de prueba extremo a extremo usando el `MAIL_PROVIDER` activo en `.env`. |
| `scripts/configure-zitadel-mail.sh` | `[--token-file PATH] [--test EMAIL] [--external]` | No | No | Vincula idempotentemente una instancia **ya inicializada** de ZITADEL al sidecar `mail-relay:2525` vía Admin API v1 y activa el provider SMTP. |
| `scripts/smoke-test.sh` | `[--internal-only \| --external-only] [--cert-warn-days N]` | No | No | Pruebas sintéticas: `/debug/ready` (`200`), Login V2 health (`200`), Login V2 UI (`200/30x`), bloqueo `/debug/metrics` (`404` interno / `403\|404` externo), validación JSON de OIDC Discovery, llaves activas en JWKS (`/oauth/v2/keys`) y vencimiento del certificado TLS. |
| `scripts/setup-db-exporter-role.sh` | *(sin flags)* | Sí | Sí | Aprovisiona idempotentemente `POSTGRES_EXPORTER_USER` con privilegio mínimo `pg_monitor` (`NOSUPERUSER`, `CONNECTION LIMIT 5`) sin exponer contraseñas en CLI. |
| `scripts/backup.sh` | `[--tag daily\|pre-update\|manual]` | Sí (Docker/dir) | Sí | `pg_dump -F c` verificado con `pg_restore --list`, cifrado opcional `age`, generación de `.meta` con `sha256` y `dump_sha256`, retención escalonada (`7d`/`min 5` daily-manual, `30d`/`min 3` pre-update) y sync opcional `rclone`. |
| `scripts/restore.sh` | `[--yes] [--identity <key>] [--allow-version-mismatch] <file>` | Sí | Sí | Valida SHA-256 y `zitadel_version` contra `.meta`, descifra `.dump.age`, verifica archivo, detiene `zitadel-login`/`zitadel-api`, recrea DB, restaura con `pg_restore`, levanta stack y corre smoke test interno. |
| `scripts/test-restore.sh` | `[--identity <key>] [file]` | Sí | No | **Simulacro DR automatizado:** levanta un contenedor efímero `postgres` con `--network none`, espera disponibilidad TCP real post-`initdb`, restaura con `--exit-on-error`, cuenta tablas y registros en `eventstore.events2`, y elimina el contenedor. |
| `scripts/update.sh` | `[--check] [--dry-run] [--auto] [--allow-major] [--skip-backup] [--version vX.Y.Z]` | Sí (salvo check/dry-run) | Sí | Consulta GitHub Releases API (soporta `GITHUB_TOKEN`), bloquea saltos de versión mayor sin `--allow-major`, advierte si hay actualización de Traefik, crea backup `pre-update`, hace `pull`, ejecuta migraciones `setup`, verifica health + smoke test y hace rollback automático ante fallo. |
| `scripts/maintain.sh` | *(sin flags)* | Sí | Sí | Rota logs, verifica salud de los 4 servicios, corre smoke test interno, ejecuta `VACUUM (ANALYZE)` online, limpia imágenes antiguas según `DOCKER_PRUNE_SCOPE=project` (retiene versión activa + 1 de rollback; **nunca toca volúmenes**) y alerta si el disco ≥ `DISK_WARN_PERCENT` (`85%`). |
| `scripts/install-automation.sh` | `[--mode systemd\|cron] [--with-dr-drill] [--auto-update] [--dry-run]` | Sí (salvo dry-run) | No | Instala unidades y timers de `systemd` (con `OnFailure=ewapp-identity-notify-failure@%n.service`) o `/etc/cron.d/ewapp-identity`, además de `/etc/logrotate.d/ewapp-identity`. Por defecto programa `update.sh --check` (seguro); `--auto-update` habilita upgrades desatendidos. |

---

## 2. Calendario de Automatización (Systemd Timers)

Recomendado instalar en modo `systemd` con simulacro DR habilitado:

```bash
./scripts/install-automation.sh --with-dr-drill --dry-run
sudo ./scripts/install-automation.sh --with-dr-drill
systemctl list-timers 'ewapp-identity-*'
```

| Timer Systemd | Frecuencia (UTC) | Equivalente ART (UTC-3) | Comando Ejecutado | Alerta en Fallo |
| :--- | :--- | :--- | :--- | :--- |
| `ewapp-identity-backup.timer` | Diario `02:30` (+jitter ≤5m) | Diario `23:30` | `scripts/backup.sh --tag daily` | `ewapp-identity-notify-failure@` → Webhook |
| `ewapp-identity-update.timer` | Domingo `03:30` | Domingo `00:30` | `scripts/update.sh --check` *(o `--auto` si `--auto-update`)* | `ewapp-identity-notify-failure@` → Webhook |
| `ewapp-identity-maintain.timer` | Domingo `04:30` | Domingo `01:30` | `scripts/maintain.sh` | `ewapp-identity-notify-failure@` → Webhook |
| `ewapp-identity-dr-drill.timer` | Día 1 de cada mes `05:00` | Día 1 `02:00` | `scripts/test-restore.sh` | `ewapp-identity-notify-failure@` → Webhook |

> [!WARNING]
> **Consideración crítica sobre `ewapp-identity-update.timer`:** en entornos con alta criticidad comercial o cuando el backup utiliza cifrado `age` con llave privada offline (donde el auto-rollback no puede descifrar el dump), se recomienda **deshabilitar `update.sh --auto` automático en producción**, ejecutar primero en staging y promover en una ventana de mantenimiento anunciada (ver **AUD-011**).

---

## 3. Observabilidad, Métricas, Trazas y Alertas

### 3.1 Activación del Stack de Observabilidad

```bash
# Métricas (Prometheus en 127.0.0.1:9090 + postgres-exporter + ZITADEL /debug/metrics)
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability up -d

# Métricas + OpenTelemetry Collector (trazas OTLP gRPC :4317 / HTTP :4318)
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability --profile tracing up -d
```

### 3.2 Targets Scrapeados (`observability/prometheus.yml`, cada 15s)

| Job Prometheus | Target Interno | Ruta | Métricas Clave |
| :--- | :--- | :--- | :--- |
| `zitadel-api` | `zitadel-api:8080` | `/debug/metrics` | Latencia gRPC/HTTP, proyecciones EventStore, go runtime, errores internos. |
| `blackbox-login` | `blackbox-exporter:9115` → `zitadel-login:3000` | `/probe` (`/ui/v2/login/healthy`) | Disponibilidad y latencia del frontend Login V2 (`probe_success`). |
| `traefik` | `proxy:8082` | `/metrics` | RPS por router/servicio, códigos HTTP `2xx/4xx/5xx`, duración de requests. |
| `postgres` | `postgres-exporter:9187` | `/metrics` | `pg_up`, conexiones activas vs `max_connections`, cache hit ratio, checkpoints, bloat/dead tuples. |
| `mail-relay` | `mail-relay:8025` | `/metrics` | `ewapp_mail_relay_up`, provider activo, `ewapp_mail_relay_messages_total` (`sent`/`temp_error`/`perm_error`), latencia y fallos AUTH. |
| `alertmanager` | `alertmanager:9093` | `/metrics` | Estado de entrega de alertas, silenciamientos y notificaciones fallidas. |
| `prometheus` | `localhost:9090` | `/metrics` | Salud del propio scraper y TSDB. |

### 3.3 Reglas de Alerta (`observability/alerts.yml`) y Respuesta Inmediata

| Alerta | Expresión PromQL | Ventana | Severidad | Acción de Guardia |
| :--- | :--- | :---: | :---: | :--- |
| **`ZitadelApiDown`** | `up{job="zitadel-api"} == 0` | `1m` | **CRITICAL** | Ver [RB-07](#rb-07-diagnóstico-de-caídas-y-alertas-críticas): revisar logs `zitadel-api`, estado de `postgres` y `zitadel-bootstrap`. |
| **`ZitadelLoginDown`** | `probe_success{job="blackbox-login"} == 0` | `1m` | **CRITICAL** | Revisar contenedor `zitadel-login`, lectura de `login-client.pat` y conectividad interna a `zitadel-api:8080`. |
| **`TraefikProxyDown`** | `up{job="traefik"} == 0` | `1m` | **CRITICAL** | Revisar contenedor `proxy`, validez de `traefik/dynamic.yml` y reinicios OOM. |
| **`PostgresDown`** | `pg_up == 0` | `1m` | **CRITICAL** | Revisar contenedor `postgres`, espacio en disco en `postgres-data` y logs de checkpoints/crash. |
| **`PostgresExporterDown`** | `up{job="postgres"} == 0` | `2m` | **WARNING** | Revisar credenciales de `POSTGRES_EXPORTER_USER` (`setup-db-exporter-role.sh`) y estado del contenedor `postgres-exporter`. |
| **`PostgresHighConnections`** | `sum(pg_stat_activity_count) / max(pg_settings_max_connections) > 0.8` | `5m` | **WARNING** | Inspeccionar `pg_stat_activity`, consultas bloqueadas (`pg_locks`), ajustar `ZITADEL_DB_MAX_OPEN_CONNS` / `POSTGRES_MAX_CONNECTIONS` o introducir PgBouncer. |
| **`TraefikHigh5xxErrorRate`** | Tasa `5xx / total > 5%` | `5m` | **WARNING** | Correlacionar logs de `proxy`, `zitadel-api` y `zitadel-login`; verificar conectividad PAT o saturación de CPU/DB. |
| **`MailRelayDown`** | `up{job="mail-relay"} == 0` | `1m` | **CRITICAL** | Revisar contenedor `mail-relay` (`docker compose logs mail-relay`) y validez de `MAIL_PROVIDER` en `.env`. |
| **`MailRelayDeliveryFailures`** | `increase(ewapp_mail_relay_messages_total{status=~"temp_error\|perm_error"}[10m]) > 0` | `2m` | **WARNING** | Revisar logs de `mail-relay`, vigencia de `BREVO_API_KEY`/credenciales SMTP, cuota Brevo y verificación del dominio remitente. |

> [!IMPORTANT]
> **Configuración de Alertmanager en Producción:** `observability/prometheus.yml` despacha automáticamente estas 7 alertas a `alertmanager:9093` (`127.0.0.1:9093`). Antes de operar en producción, reemplaza las URLs placeholder en `observability/alertmanager.yml` por tu receptor real (Slack, PagerDuty, Opsgenie o puente webhook) sin versionar secretos en Git.

---

## 4. Objetivos de Recuperación (RPO / RTO Actuales)

| Escenario de Desastre | RPO Actual | RTO Estimado | Procedimiento Aplicable |
| :--- | :---: | :---: | :--- |
| Error lógico / migración fallida en ZITADEL | ~0 min (backup `pre-update`) | 5–15 min | Rollback automático o [RB-04](#rb-04-restauración-ante-desastres-disaster-recovery) con backup `pre-update`. |
| Corrupción de base de datos o borrado accidental | Hasta 24h (backup diario `02:30 UTC`) | 15–30 min | [RB-04](#rb-04-restauración-ante-desastres-disaster-recovery) con último backup local/offsite. |
| Pérdida total del servidor / VPS | Hasta 24h (requiere `BACKUP_RCLONE_REMOTE`) | 45–90 min | Reaprovisionar host + clonar repo + restaurar `.env`/`masterkey` + descargar dump offsite + [RB-04](#rb-04-restauración-ante-desastres-disaster-recovery). |

---

## 5. Runbooks Operacionales (RB-01 a RB-12)

### RB-01: Despliegue Inicial Greenfield & Preflight

```bash
# 1. Preparar entorno y permisos estrictos
cp .env.example .env
chmod 600 .env
# Editar .env: ZITADEL_MASTERKEY (exactamente 32 chars: openssl rand -hex 16),
# POSTGRES_ADMIN_PASSWORD, ZITADEL_DB_PASSWORD, SMTP_*, BACKUP_AGE_RECIPIENT, ALERT_WEBHOOK_URL.

# 2. (Recomendado Prod) Mover masterkey a Docker secret file (propietario UID 1000 = ZITADEL_UID)
mkdir -p secrets && chmod 700 secrets
printf '%s' "$(openssl rand -hex 16)" > secrets/zitadel_masterkey
chown 1000:1000 secrets/zitadel_masterkey && chmod 400 secrets/zitadel_masterkey
# Agregar a .env:
#   COMPOSE_FILE=docker-compose.yml:docker-compose.secrets.yml
#   ZITADEL_MASTERKEY_HOST_FILE=./secrets/zitadel_masterkey

# 3. Validar preflight antes de arrancar
chmod +x scripts/*.sh
./scripts/doctor.sh

# 4. Configurar Host Nginx y certificado TLS (Let's Encrypt / PKI)
sudo cp nginx/auth.ewapp.com.ar.conf.example /etc/nginx/sites-available/auth.ewapp.com.ar.conf
sudo ln -sf /etc/nginx/sites-available/auth.ewapp.com.ar.conf /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx

# 5. Levantar stack y verificar extremo a extremo
docker compose up -d --wait
./scripts/smoke-test.sh

# 6. INMEDIATO POST-BOOT: iniciar sesión en Consola ZITADEL, cambiar clave del admin inicial
#    y habilitar MFA/Passkey obligatorio antes de abrir tráfico a usuarios.
```

---

### RB-02: Actualización Segura de ZITADEL y Manejo de Rollback

```bash
# 1. Consultar versiones disponibles (ZITADEL + advisory Traefik)
./scripts/update.sh --check

# 2. Previsualizar plan sin modificar nada
./scripts/update.sh --dry-run

# 3. Ejecutar actualización controlada (o apuntar a versión validada en staging)
sudo ./scripts/update.sh --version v4.14.0

# 4. Validar tráfico externo e interno tras la actualización
./scripts/smoke-test.sh
```

**Si falla con backup cifrado `age` (clave privada offline):**
1. El script revertirá `.env` a la versión anterior y emitirá alerta `CRITICAL` indicando la ruta exacta del backup `pre-update`.
2. Transferir temporalmente la clave privada `age` al host en un archivo `chmod 600` (en `/dev/shm` o `/tmp` seguro).
3. Ejecutar `sudo ./scripts/restore.sh --yes --identity /dev/shm/backup-key.txt <BACKUP_PRE_UPDATE.dump.age>`.
4. Eliminar inmediatamente la clave privada temporal (`shred -u /dev/shm/backup-key.txt`).

---

### RB-03: Backup Ad-Hoc, Cifrado `age` y Sincronización Offsite (`rclone`)

```bash
# 1. Generar par de claves age (hacer UNA VEZ en estación segura offline; NO dejar la privada en el server):
#    age-keygen -o ~/ewapp-backup-age-key.txt
#    chmod 600 ~/ewapp-backup-age-key.txt
#    Copiar SOLO la clave pública (age1...) a BACKUP_AGE_RECIPIENT en .env
#    y fijar BACKUP_ENCRYPTION_REQUIRED=true en producción.

# 2. (Opcional recomendado) Configurar copia offsite con rclone (S3 / Cloudflare R2 / GCS / B2):
#    sudo rclone config   # crear remoto, p.ej. 'ewapp-s3'
#    En .env definir: BACKUP_RCLONE_REMOTE=ewapp-s3:ewapp-backups/zitadel
#    (doctor.sh bloquea con [FAIL] si BACKUP_RCLONE_REMOTE está activo sin BACKUP_AGE_RECIPIENT)

# 3. Ejecutar backup manual verificado (cifra con age, genera .meta SHA-256 y sube a rclone)
sudo ./scripts/backup.sh --tag manual

# 4. Inspeccionar metadatos locales y confirmar copia offsite
ls -la /opt/ewapp-identity/backups/
cat /opt/ewapp-identity/backups/zitadel_manual_*.meta
# Si configuraste rclone:
sudo rclone ls "$(grep '^BACKUP_RCLONE_REMOTE=' .env | cut -d= -f2-)"
```

---

### RB-04: Restauración ante Desastres (Disaster Recovery)

```bash
# 1. Confirmar qué versión de ZITADEL creó el backup
cat /opt/ewapp-identity/backups/zitadel_daily_YYYYMMDD_HHMMSSZ.dump.age.meta

# 2. Alinear ZITADEL_VERSION en .env si difiere de zitadel_version del .meta
# 3. Verificar que ZITADEL_MASTERKEY (o secrets/zitadel_masterkey) sea EXACTAMENTE la clave original

# 4. Ejecutar restauración verificada (con clave age si está cifrado)
sudo ./scripts/restore.sh --identity /ruta/segura/backup-key.txt \
  /opt/ewapp-identity/backups/zitadel_daily_YYYYMMDD_HHMMSSZ.dump.age

# 5. Confirmar salud externa e interna y limpieza de clave temporal
./scripts/smoke-test.sh
```

---

### RB-05: Simulacro de DR sin Afectar Producción

```bash
# Si el backup no está cifrado o BACKUP_AGE_IDENTITY_FILE está configurado:
sudo ./scripts/test-restore.sh

# Si se suministra la clave privada puntualmente para el simulacro:
sudo ./scripts/test-restore.sh --identity /ruta/segura/backup-key.txt

# Resultado esperado en logs:
#   DR restore drill PASSED for ... (tables=<N>, eventstore.events2=<M>).
```

---

### RB-06: Respuesta ante Incidentes de Seguridad

| Tipo de Incidente | Acciones Inmediatas (Primeros 15 Minutos) | Contención y Erradicación |
| :--- | :--- | :--- |
| **Compromiso de cuenta admin o usuario** | Bloquear usuario y revocar sesiones activas desde Consola/API ZITADEL (`POST /v2/sessions/{id}`). | Revisar `eventstore.events2` y logs de Nginx/Traefik; forzar reset de clave y reenrolamiento MFA. |
| **Fuga o abuso de licencia de tercero** | Desactivar el `Project Grant` de la Organización licenciada y revocar sesiones/refresh tokens de sus usuarios. | Auditar logs de `/oauth/v2/token`, notificar contacto técnico/comercial del licenciatario. |
| **Sospecha de compromiso de `login-client.pat`** | Rotar PAT del Service User `login-client` en Consola ZITADEL, actualizar `/zitadel/bootstrap/login-client.pat` (`chmod 640`, `1000:1000`) y reiniciar `zitadel-login`. | Auditar accesos al host Docker y volumen `zitadel-bootstrap`. |
| **Ataque de fuerza bruta / DDoS a Login** | Confirmar respuestas `429` en logs de Nginx; ajustar `limit_req` o bloquear ASN/IPs maliciosas en firewall/WAF perimetral. | Evaluar promoción urgente de WAF/Edge anti-bot (Fase 4). |

---

### RB-07: Diagnóstico de Caídas y Alertas Críticas

```bash
# 1. Vista rápida del estado de contenedores y healthchecks
docker compose ps
./scripts/smoke-test.sh --internal-only

# 2. Inspeccionar logs recientes por servicio
docker compose logs --tail=100 zitadel-api
docker compose logs --tail=100 zitadel-login
docker compose logs --tail=100 proxy
docker compose logs --tail=100 postgres

# 3. Revisar conexiones activas y bloqueos en PostgreSQL (ante PostgresHighConnections)
docker compose exec -T postgres psql -U postgres -d zitadel -c \
  "SELECT state, count(*) FROM pg_stat_activity GROUP BY state ORDER BY count DESC;"

# 4. Revisar estado de timers systemd y logs de operaciones
journalctl -u 'ewapp-identity-*' -n 80 --no-pager
tail -n 100 /var/log/ewapp-identity/ewapp-identity.log
```

---

### RB-08: Gestión de Cambios de IAM con Terraform

```bash
cd terraform
cp -n terraform.tfvars.example terraform.tfvars
# Verificar que secrets/zitadel-terraform-sa.json tenga chmod 600

terraform init
terraform fmt -check -recursive
terraform validate
terraform plan -out=tfplan
# Revisar el plan minuciosamente (especialmente destrucciones de proyectos/grants/apps)
terraform apply tfplan
rm -f tfplan
```

---

### RB-09: Observabilidad, Webhooks de Alertmanager y Verificación de Targets

El overlay `docker-compose.observability.yml` fuerza automáticamente `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=prometheus` (mediante `ZITADEL_OBS_METRIC_EXPORTER_TYPE`) incluso si `.env` tiene `none` para el stack base.

```bash
# 1. Configurar el receptor real de alertas en observability/alertmanager.yml
#    (reemplazar las URLs placeholder http://127.0.0.1:9999/... por Slack, Discord bridge, PagerDuty o ntfy).
#    Para no subir URLs secretas a Git, mantén un override local o marca skip-worktree en producción:
#    git update-index --skip-worktree observability/alertmanager.yml

# 2. Validar sintaxis de Alertmanager y reiniciar/levantar el perfil observability
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability up -d --wait
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability restart alertmanager

# 3. Verificar que los 6 targets de Prometheus estén UP (compatible con Python 3.8+)
curl -fsS http://127.0.0.1:9090/api/v1/targets | python3 -c '
import json, sys
for t in json.load(sys.stdin)["data"]["activeTargets"]:
    job = t["labels"]["job"]
    health = t["health"]
    err = t.get("lastError", "")
    print(f"{job:18s} -> {health:5s} {err}")
'

# 4. Consultar reglas cargadas y alertas activas en Alertmanager
curl -fsS http://127.0.0.1:9093/api/v2/status | python3 -m json.tool | head -n 30
```

---

### RB-10: Rotación de Credenciales PostgreSQL (`zitadel` y `zitadel_exporter`)

> [!IMPORTANT]
> Cuando el rol runtime `ZITADEL_DB_USER` (`zitadel`) **ya existe** en PostgreSQL, ZITADEL `start-from-init` omite crearlo y **no actualiza su contraseña automáticamente**. Por eso toda rotación de `ZITADEL_DB_PASSWORD` debe sincronizarse explícitamente en PostgreSQL antes de recrear `zitadel-api`.

#### A. Rotar contraseña del rol de monitoreo (`POSTGRES_EXPORTER_USER` = `zitadel_exporter`)

```bash
NEW_EXPORTER_PASS="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
sed -i "s/^POSTGRES_EXPORTER_PASSWORD=.*/POSTGRES_EXPORTER_PASSWORD=${NEW_EXPORTER_PASS}/" .env
sudo ./scripts/setup-db-exporter-role.sh
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability restart postgres-exporter
```

#### B. Rotar contraseña del rol runtime de ZITADEL (`ZITADEL_DB_USER` = `zitadel`)

```bash
NEW_ZITADEL_PASS="$(openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 32)"
sed -i "s/^ZITADEL_DB_PASSWORD=.*/ZITADEL_DB_PASSWORD=${NEW_ZITADEL_PASS}/" .env

# Sincronizar el rol existente en PostgreSQL sin imprimir la contraseña
(
  set -euo pipefail
  source scripts/_common.sh
  dc exec -T \
    -e RT_USER="${ZITADEL_DB_USER}" \
    -e RT_PASS="${ZITADEL_DB_PASSWORD}" \
    postgres psql -q -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
\getenv rt_user RT_USER
\getenv rt_pass RT_PASS
SELECT set_config('ewapp.rt_user', :'rt_user', false);
SELECT set_config('ewapp.rt_pass', :'rt_pass', false);
DO $$
BEGIN
  EXECUTE format('ALTER ROLE %I WITH LOGIN PASSWORD %L',
    current_setting('ewapp.rt_user'),
    current_setting('ewapp.rt_pass'));
END
$$;
SQL
  echo "OK: contraseña del rol '${ZITADEL_DB_USER}' sincronizada"
)

# Recrear zitadel-api para tomar la nueva clave y validar
docker compose up -d --force-recreate --wait zitadel-api
./scripts/smoke-test.sh
```

---

### RB-11: Operación Detrás de Host Nginx Local o Proxy TLS Externo

El stack soporta dos topologías de terminación TLS sin modificar `traefik/dynamic.yml`:

| Escenario | Variables en `.env` | Dónde Aplicar `nginx/auth.ewapp.com.ar.conf.example` |
| :--- | :--- | :--- |
| **Host Nginx en la misma VM** | `PROXY_HTTP_BIND_IP=127.0.0.1`, `PROXY_HTTP_PUBLISHED_PORT=8080` (o `8090`), `TRAEFIK_TRUSTED_IPS=127.0.0.1/32,172.16.0.0/12` | En `/etc/nginx/sites-available/auth.ewapp.com.ar.conf` de la misma VM. |
| **Reverse Proxy / LB TLS en otro host o contenedor** | `PROXY_HTTP_BIND_IP=<IP_PRIVADA_O_LOOPBACK>`, `PROXY_HTTP_PUBLISHED_PORT=8090` (según puerto publicado), `TRAEFIK_TRUSTED_IPS=127.0.0.1/32,172.16.0.0/12,<CIDR_PROXY_TLS>` | En el host/gateway Nginx externo apuntando el `upstream` al IP:puerto publicado de esta VM. |

**Checklist obligatorio en el Proxy TLS (local o externo):**
1. Terminación TLS 1.2/1.3 + `Strict-Transport-Security` (`preload`) + envío de `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto https`, `X-Forwarded-Host`, `X-Forwarded-Port 443`.
2. Bloqueo explícito de `^~ /debug/` con `return 403;` (verificado por `./scripts/smoke-test.sh --external-only`).
3. Zonas de rate limit separadas: `ewapp_auth_token` (`120r/m`, `burst=60`) en `= /oauth/v2/token` y `ewapp_auth_sensitive` (`20r/m`, `burst=20`) en sesiones (`v2/sessions` / `SessionService`).
4. Deduplicación de headers con `proxy_hide_header` para evitar respuestas duplicadas entre Traefik y Nginx.

```bash
# Verificar cabeceras públicas (sin duplicados) y bloqueo /debug/metrics desde el exterior
curl -sSI https://auth.ewapp.com.ar/ui/v2/login/healthy
./scripts/smoke-test.sh --external-only
```

---

### RB-12: Gestión y Cambio de Provider de Email (`brevo`, `brevo-smtp`, `smtp`, `log`)

`zitadel-api` entrega siempre los correos por SMTP interno a `mail-relay:2525` (sin puertos públicos). El contenedor `mail-relay` resuelve el envío saliente según `MAIL_PROVIDER` en `.env`:

| `MAIL_PROVIDER` | Mecanismo | Variables Requeridas en `.env` | Caso de Uso |
| :--- | :--- | :--- | :--- |
| **`brevo`** *(default)* | Brevo Transactional Email REST API v3 (`HTTPS :443`) | `BREVO_API_KEY`, `MAIL_SENDER_ADDRESS` | Producción recomendada (evita bloqueos de puertos SMTP `25`/`587`, soporta `BREVO_TAGS` y `BREVO_SANDBOX=true`). |
| **`brevo-smtp`** | Brevo SMTP Relay (`smtp-relay.brevo.com:587`, STARTTLS) | `BREVO_SMTP_USER`, `BREVO_SMTP_PASSWORD`, `MAIL_SENDER_ADDRESS` | Alternativa Brevo vía protocolo SMTP clásico. |
| **`smtp`** | SMTP genérico (Gmail, SES, Mailgun, Resend, Mailpit) | `SMTP_HOST`, `SMTP_USER`, `SMTP_PASSWORD`, `SMTP_TLS`, `SMTP_SSL_MODE` | Cualquier proveedor SMTP externo o servidor local de pruebas. |
| **`log`** | Solo logs en `stdout` (sin envío externo) | *(opcional)* `MAIL_LOG_BODY=false` | Desarrollo local, pruebas offline o staging sin salida de correo. |

#### A. Cambiar de provider en caliente (sin tocar la base de ZITADEL)

```bash
# 1. Editar .env eligiendo MAIL_PROVIDER (brevo | brevo-smtp | smtp | log) y sus credenciales
# 2. Validar configuración y conectividad upstream
./scripts/doctor.sh

# 3. Recrear únicamente mail-relay para aplicar el nuevo provider
docker compose up -d --force-recreate --wait mail-relay

# 4. Verificar estado y enviar un correo de prueba extremo a extremo
./scripts/test-mail.sh --status
./scripts/test-mail.sh tu-correo@ewapp.com.ar
```

#### B. Migración única para instancias de ZITADEL ya inicializadas (anteriores a `mail-relay`)

Las bases nuevas se configuran automáticamente vía `ZITADEL_DEFAULTINSTANCE_SMTPCONFIGURATION_*`. Si tu base PostgreSQL ya existía antes de incorporar `mail-relay`, apuntá ZITADEL a `mail-relay:2525` **una sola vez** con cualquiera de estas tres opciones:

1. **Vía Script Admin API (recomendado):**
   ```bash
   ZITADEL_PAT="<pat-iam-owner>" ./scripts/configure-zitadel-mail.sh --test tu-correo@ewapp.com.ar
   ```
2. **Vía Terraform:** establecer `manage_email_provider = true` en `terraform/terraform.tfvars` y ejecutar `terraform apply`.
3. **Vía Consola ZITADEL (`IAM_OWNER`):** *Default Settings → Notifications / Email Provider → Generic SMTP*:
   - **Host:** `mail-relay:2525` · **TLS:** `false` · **Auth:** `None` (o usuario/clave si configuraste `MAIL_RELAY_AUTH_USER`/`PASSWORD`) · **Sender Address:** `auth@ewapp.com.ar` → Guardar y **Activar**.

---

### RB-13: Inspección y Conmutación de Perfiles de Memoria (`a` / `b` / `c` / `baseline`)

> **Guía completa e infografías visuales:** consulta [05-perfiles-memoria-y-optimizacion-recursos.md](./05-perfiles-memoria-y-optimizacion-recursos.md) para las 4 láminas comparativas (*Wins vs. Losses*) y el detalle de cada parámetro de tuning.

```bash
# 1. Ver de forma inmediata qué perfil está corriendo, estado de sincronía (.env vs Docker) y RAM real por contenedor
./scripts/profile.sh
./scripts/profile.sh --short
./scripts/profile.sh --json

# 2. Listar los 4 perfiles disponibles (a [764 MB default], b [652 MB], c [400 MB], baseline [3,776 MB])
./scripts/profile.sh list

# 3. Previsualizar y aplicar un cambio de perfil en producción (ej. activar Perfil A por defecto)
./scripts/profile.sh switch a --dry-run
sudo ./scripts/profile.sh switch a --yes
```
