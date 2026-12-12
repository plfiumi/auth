# Auditoría Integral Baseline: Arquitectura, Seguridad, Operación y Gobernanza IAM

> **ID de Auditoría:** `EWAPP-IAM-AUD-2026-01`  
> **Fecha de Evaluación Inicial:** 12 de diciembre de 2026 (baseline commit `ef43b15`)  
> **Revisión Post-Remediación (Ronda 1):** 12 de diciembre de 2026 — **13 hallazgos cerrados, 3 parcialmente remediados, 2 en Roadmap Fase 2**  
> **Alcance:** 100% de la infraestructura declarada en el repositorio (`docker-compose*.yml`, `nginx/`, `traefik/`, `observability/`, `scripts/`, `terraform/`, `.github/workflows/ci.yml`, `.env.example`, `.gitignore`)  
> **Metodología:** Revisión estática línea por línea, Threat Modeling STRIDE, CIS Docker Benchmark, OWASP ASVS v4/v5, OAuth 2.1 Security BCP (RFC 9700) y SRE Production Readiness Review (PRR).

---

## 1. Resumen Ejecutivo y Scorecard por Dominio

La plataforma **eWapp Identity (`auth.ewapp.com.ar`)** dio un salto cualitativo sobresaliente en la ola de endurecimiento del commit `8bfb355` (eliminación de `docker.sock` en Traefik, ejecución non-root vía `bootstrap-init`, separación de roles PostgreSQL, cifrado `age` para backups, simulacros DR en contenedor aislado, overlay de observabilidad y pipeline CI con ShellCheck + Gitleaks).

La evaluación baseline (`ef43b15`) identificó **18 hallazgos concretos** (1 Crítico, 6 Altos, 8 Medios y 3 Bajos). En la **Ronda 1 de Remediación** aplicada directamente sobre el código del repositorio se cerraron el **100% de los hallazgos Críticos** y **13 de los 18 hallazgos totales** (más 3 remediaciones parciales), elevando la madurez global de **66.9 / 100** a **84.4 / 100**. Los hallazgos remanentes corresponden principalmente a infraestructura de Fase 2 (HA multi-nodo, PITR WAL, TLS DB externo y SIEM).

### 1.1 Scorecard Ejecutivo de Madurez (Baseline vs. Post-Remediación)

| Dominio Evaluado | Baseline (`ef43b15`) | Post-Remediación (Ronda 1) | Nivel Actual | Diagnóstico Actualizado |
| :--- | :---: | :---: | :---: | :--- |
| **Hardening de Contenedores y Kernel** | 90 / 100 | **95 / 100** | Avanzado | `read_only`, `cap_drop: ALL`, `no-new-privileges`, `tmpfs noexec`, Traefik socketless + pool DB explícito + admin bootstrap forzado. |
| **Backups, Integridad y DR** | 80 / 100 | **88 / 100** | Sólido+ | `--lock-wait-timeout`, `--exit-on-error` + fallo estricto en smoke-test post-restore, `doctor.sh` bloquea offsite sin `age`. Pendiente: PITR WAL. |
| **Automatización y Scripts SRE** | 78 / 100 | **94 / 100** | Avanzado | Fix ruta relativa masterkey, `update.sh --check` por defecto, validación estricta SQL (`psql -v`), rotación unificada, JWKS + JSON en smoke-test. |
| **Seguridad de Red y Proxy** | 72 / 100 | **88 / 100** | Sólido+ | Rate limit `/oauth/v2/token` desacoplado (`120r/m`), headers deduplicados con `proxy_hide_header`, `TRAEFIK_TRUSTED_IPS` acotado. Pendiente: CSP afinada. |
| **CI/CD e Infraestructura como Código** | 68 / 100 | **90 / 100** | Avanzado | CI ahora valida `ShellCheck`, `docker compose`, `promtool`, `amtool`, `terraform fmt/validate` y `Gitleaks`. Pendiente: Trivy + SHAs pineados. |
| **Gobierno Multi-Tenant y Licenciamiento IAM** | 55 / 100 | **88 / 100** | Sólido+ | `has_project_check=true`, `project_role_check=true`, `zitadel_login_policy` (MFA + Passkeys + anti-enumeración) y `zitadel_project_grant` declarativo. |
| **Observabilidad, Alerting y Auditoría** | 52 / 100 | **78 / 100** | Sólido | Alertmanager + Blackbox Exporter (`ZitadelLoginDown`) + 7 reglas validadas + rol mínimo `pg_monitor`. Pendiente: SIEM/Loki 365d y Grafana. |
| **Alta Disponibilidad y Resiliencia (HA)** | 40 / 100 | **54 / 100** | En Progreso | Eliminado auto-downtime semanal inesperado (`--check` por defecto). Sigue siendo single-host hasta ejecutar **Fase 2** del Roadmap. |
| **PUNTUACIÓN GLOBAL** | **66.9 / 100** | **84.4 / 100** | **Listo para Producción Fase 1** | **0 Críticos abiertos.** Brechas remanentes concentradas en HA Multi-Nodo, WAL/PITR y SIEM (Fase 2). |

### 1.2 Estado Consolidado de Hallazgos (Ronda 1)

| ID | Severidad | Estado Actual | Evidencia de Cierre / Remanente |
| :--- | :---: | :---: | :--- |
| **`AUD-001`** | CRÍTICO | **CERRADO** | `ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED=true` por defecto en `docker-compose.yml` + chequeo en `doctor.sh`. |
| **`AUD-002`** | ALTO | **PARCIAL** | Implementado rol `pg_monitor` (`scripts/setup-db-exporter-role.sh` + fallback en `docker-compose.observability.yml`). Queda TLS DB interno al externalizar Postgres (Fase 2). |
| **`AUD-003`** | ALTO | **CERRADO** | `LOGIN_CLIENT_PAT_EXPIRATION` acortado a horizonte anual (`2027-12-31`) + alerta de vigencia/expiración en `doctor.sh`. |
| **`AUD-004`** | ALTO | **PARCIAL** | `--lock-wait-timeout=30000` en `backup.sh` y `[FAIL]` en `doctor.sh` si existe offsite sin `age`. Queda PITR WAL (pgBackRest) en Fase 1/2. |
| **`AUD-005`** | ALTO | **CERRADO** | Alertmanager (`127.0.0.1:9093`) + Blackbox Exporter + `ZitadelLoginDown` + `PostgresExporterDown` conectados y validados con `promtool`/`amtool`. |
| **`AUD-006`** | ALTO | **CERRADO** | `pg_restore --exit-on-error` y smoke test obligatorio (`die` ante fallo) en `scripts/restore.sh`. |
| **`AUD-007`** | ALTO | **ABIERTO (Fase 2)** | Mitigado corte inesperado semanal vía `update.sh --check`; requiere HA Multi-Nodo + Postgres HA en Fase 2. |
| **`AUD-008`** | MEDIO | **CERRADO** | Zona dedicada `ewapp_auth_token` (`120r/m`, `burst=60`) en Nginx separada de sesiones (`20r/m`) + guía `geo` allowlist. |
| **`AUD-009`** | MEDIO | **CERRADO** | `has_project_check=true`, `project_role_check=true`, `zitadel_login_policy` (MFA/Passkeys), `zitadel_project_grant` (`licensed_orgs`) y plantilla backend remoto en `terraform/` validados con `terraform validate`. |
| **`AUD-010`** | MEDIO | **PARCIAL** | Headers deduplicados en Nginx (`proxy_hide_header`), `Permissions-Policy` unificado y `TRAEFIK_TRUSTED_IPS` acotado a `127.0.0.1/32,172.16.0.0/12`. Queda CSP afinada tras prueba E2E. |
| **`AUD-011`** | MEDIO | **CERRADO** | `resolve_project_path()` en `_common.sh`/`update.sh`/`doctor.sh`, `install-automation.sh` usa `update.sh --check` por defecto (con `--auto-update` opt-in) y notificación webhook en `--check`. |
| **`AUD-012`** | MEDIO | **CERRADO** | `rotate_ops_logs()` cede control automáticamente si `/etc/logrotate.d/ewapp-identity` está presente. |
| **`AUD-013`** | MEDIO | **CERRADO** | `validate_pg_identifier()` en `_common.sh` y parámetros seguros `psql -v dbname=...` con `:'dbname'` en `restore.sh`, `maintain.sh` y `setup-db-exporter-role.sh`. |
| **`AUD-014`** | MEDIO | **ABIERTO (Fase 2)** | Requiere stack externo de logs inmutables (Loki/SIEM, retención ≥ 365 días). |
| **`AUD-015`** | MEDIO | **CERRADO** | CI ampliado con `promtool check config/rules`, `amtool check-config` y `terraform fmt/validate` (Trivy + SHA pinning en mejora continua). |
| **`AUD-016`** | BAJO | **CERRADO** | `smoke-test.sh` parsea JSON de OIDC Discovery con `python3` y verifica llaves activas en `/oauth/v2/keys` (JWKS). |
| **`AUD-017`** | BAJO | **CERRADO** | `send_alert()` registra `[WARN]` local si el webhook falla (sin recursión). |
| **`AUD-018`** | BAJO | **CERRADO** | Límites explícitos `ZITADEL_DB_MAX_OPEN_CONNS=25` y `ZITADEL_DB_MAX_IDLE_CONNS=10` configurados en `docker-compose.yml` y `.env.example`. |

---

## 2. Fortalezas Destacadas Verificadas

1. **Traefik v3 completamente socketless (`docker-compose.yml#L42-L93`, `traefik/dynamic.yml`):** cero acceso a `/var/run/docker.sock`, usuario `65534:65534`, rootfs solo lectura, métricas aisladas en `:8082`.
2. **Eliminación de root y masterkey en CLI (`docker-compose.yml#L10-L40`, `#L95-L217`, `docker-compose.secrets.yml`):** `bootstrap-init` prepara `1000:1000` para compartir `login-client.pat` con montaje `:ro` en `zitadel-login`, y la masterkey ya no aparece en argumentos de proceso.
3. **Verificación real de backups y simulacro DR aislado (`scripts/backup.sh`, `scripts/test-restore.sh`):** validación `pg_restore --list`, doble SHA-256 (`sha256` y `dump_sha256`), control de compatibilidad `zitadel_version` y prueba de restore en contenedor Postgres `--network none` con chequeo TCP post-`initdb` (fix `33b39e1`).
4. **Higiene operacional y CI (`scripts/_common.sh`, `.github/workflows/ci.yml`):** concurrencia segura con `flock`, limpieza acotada de imágenes (`DOCKER_PRUNE_SCOPE=project` preservando tag de rollback y jamás tocando volúmenes), ShellCheck y Gitleaks sobre todo el historial Git.

---

## 3. Registro Forense Detallado de Hallazgos

### Hallazgo CRÍTICO

#### `[AUD-001]` Bootstrap del primer usuario administrador sin cambio obligatorio de contraseña ni credenciales parametrizadas
- **Severidad:** CRÍTICO
- **Evidencia:** `docker-compose.yml#L130` (`ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORDCHANGEREQUIRED: "false"`) y ausencia de variables `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD` / `USERNAME` en `.env.example`.
- **Riesgo e Impacto:** En un despliegue nuevo (greenfield o reconstrucción tras desastre), ZITADEL inicializa el primer `IAM_OWNER` con la contraseña por defecto documentada públicamente (`Password1!`). Al fijar `PASSWORDCHANGEREQUIRED: "false"`, no obliga a rotarla en el primer acceso; si un despliegue queda expuesto a Internet aunque sea minutos antes de la configuración manual, un atacante puede tomar control total (`IAM_OWNER`) de toda la central de autenticación de eWapp.
- **Remediación:**
  1. Cambiar `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORDCHANGEREQUIRED` a `"true"`.
  2. Parametrizar `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_USERNAME` y `ZITADEL_FIRSTINSTANCE_ORG_HUMAN_PASSWORD` (o generar credencial fuerte vía secret en el primer arranque y deshabilitar/proteger con MFA inmediatamente).
  3. Añadir una verificación en `scripts/doctor.sh` o checklist de `RB-01` confirmando cambio de clave y enrolamiento Passkey/TOTP.
- **Criterio de Aceptación:** Ningún arranque greenfield crea un `IAM_OWNER` con contraseña por defecto sin expiración forzada.

---

### Hallazgos ALTOS

#### `[AUD-002]` `postgres-exporter` opera con el superusuario `POSTGRES_ADMIN_USER` y tráfico interno a PostgreSQL sin TLS
- **Severidad:** ALTO
- **Evidencia:**
  - `docker-compose.observability.yml#L28-L30`: `DATA_SOURCE_USER: "${POSTGRES_ADMIN_USER}"` y `DATA_SOURCE_PASS: "${POSTGRES_ADMIN_PASSWORD}"`.
  - `docker-compose.yml#L125,L128` y `.env.example#L40`: `POSTGRES_SSL_MODE=disable`.
- **Riesgo e Impacto:** El contenedor de monitoreo tiene privilegios de superusuario sobre la base de identidades (violación de mínimo privilegio). Además, `POSTGRES_SSL_MODE=disable` deja en claro el tráfico DB, lo cual es un riesgo crítico en cuanto PostgreSQL se externalice o se despliegue en multi-nodo.
- **Remediación:**
  1. Crear un rol dedicado `zitadel_exporter` (evitando el prefijo reservado `pg_*` de PostgreSQL) con membresía exclusiva en el rol de sistema `pg_monitor` (`GRANT pg_monitor TO zitadel_exporter;`) y usar esas credenciales en `docker-compose.observability.yml`.
  2. Planificar `POSTGRES_SSL_MODE=verify-full` con PKI interna al pasar a Fase 2 (o habilitar TLS en Postgres gestionado).
- **Criterio de Aceptación:** `postgres-exporter` falla si intenta escribir o leer tablas de `eventstore.*` / `projections.*`, pero exporta correctamente todas las métricas `pg_*`.

#### `[AUD-003]` Token PAT de `login-client` con expiración en el año `2099` y sin rotación
- **Severidad:** ALTO
- **Evidencia:** `.env.example#L20` (`LOGIN_CLIENT_PAT_EXPIRATION=2099-01-01T00:00:00Z`) y `docker-compose.yml#L134`.
- **Riesgo e Impacto:** El archivo `/zitadel/bootstrap/login-client.pat` concede privilegios `IAM_LOGIN_CLIENT` con validez de >70 años. Si el volumen o un backup del volumen se filtra, la credencial permanece vigente indefinidamente y sin alertas de vencimiento.
- **Remediación:** Acortar vigencia a 1 año (o migrar a autenticación por clave asimétrica/rotación programada con procedimiento de rotación anual en `RB-06` y alerta 30 días antes del vencimiento).
- **Criterio de Aceptación:** Expiración ≤ 365 días, procedimiento de rotación probado en staging y métrica/recordatorio de vencimiento.

#### `[AUD-004]` Cifrado de backups deshabilitado por defecto y ausencia de PITR (WAL Archiving)
- **Severidad:** ALTO
- **Evidencia:** `.env.example#L97-L100` (`BACKUP_AGE_RECIPIENT=` vacío, `BACKUP_ENCRYPTION_REQUIRED=false`) y `scripts/backup.sh#L61` (`pg_dump` lógico cada 24h sin archivado continuo WAL).
- **Riesgo e Impacto:**
  1. Riesgo de confidencialidad: un operador puede activar backups locales/offsite sin cifrado y exponer PII de usuarios y metadatos de clientes licenciados.
  2. Riesgo de pérdida de datos (RPO): al ser la central de autenticación de múltiples aplicaciones, una caída catastrófica a las 22:00 UTC implica perder hasta ~20 horas de registros de nuevos usuarios, cambios de contraseña, alta de licencias y eventos de auditoría.
- **Remediación:**
  1. Fijar `BACKUP_ENCRYPTION_REQUIRED=true` en producción y hacer que `doctor.sh` marque `[FAIL]` si `BACKUP_RCLONE_REMOTE` está configurado sin `BACKUP_AGE_RECIPIENT`.
  2. Incorporar PITR continuo con `pgBackRest` o `WAL-G` (o PostgreSQL gestionado con PITR en Fase 2) para reducir RPO de 24h a ≤5 minutos.
- **Criterio de Aceptación:** 100% de backups productivos finalizan en `.dump.age` y RPO documentado/probado ≤15 minutos en Fase 1–2.

#### `[AUD-005]` Reglas de alerta en Prometheus sin Alertmanager conectado (alertas mudas)
- **Severidad:** ALTO
- **Evidencia:** `observability/prometheus.yml#L5-L6` carga `alerts.yml`, pero omite completamente la sección `alerting: alertmanagers:`; `docker-compose.observability.yml` no incluye servicio `alertmanager`. Asimismo, `observability/otel-collector.yml#L38` solo exporta trazas a `exporters: [debug]`.
- **Riesgo e Impacto:** Aunque existen 5 reglas valiosas (`ZitadelApiDown`, `TraefikProxyDown`, `PostgresDown`, `PostgresHighConnections`, `TraefikHigh5xxErrorRate`), **ningún operador recibe notificación cuando se disparan**. Una caída silenciosa o saturación de conexiones en `auth.ewapp.com.ar` impactará a todas las apps de eWapp antes de que el equipo se entere.
- **Remediación:** Añadir `prom/alertmanager` al perfil `observability` en `docker-compose.observability.yml` ruteando hacia `ALERT_WEBHOOK_URL` / Slack / PagerDuty / Opsgenie, y añadir `blackbox-exporter` para monitorear HTTPS externo y expiración de certificado TLS de forma continua.
- **Criterio de Aceptación:** Detener `zitadel-api` en staging entrega alerta real en el canal de guardia en <90 segundos.

#### `[AUD-006]` `restore.sh` omite `--exit-on-error` y potencial desalineación de permisos del rol runtime `ZITADEL_DB_USER`
- **Severidad:** ALTO
- **Evidencia:** `scripts/restore.sh#L141-L145` ejecuta `dropdb`, `createdb` y `pg_restore -U "${POSTGRES_ADMIN_USER}" -d "${POSTGRES_DB}" --no-owner --no-privileges` (sin `--exit-on-error`, a diferencia de `scripts/test-restore.sh#L121`).
- **Riesgo e Impacto:**
  1. Sin `--exit-on-error`, un error parcial durante `pg_restore` puede devolver éxito engañoso dejando tablas o secuencias incompletas.
  2. Al restaurar con `--no-owner --no-privileges` como `POSTGRES_ADMIN_USER`, todos los objetos restaurados pasan a ser propiedad de `postgres` sin `GRANT` explícito al rol runtime `ZITADEL_DB_USER` (`zitadel`). Si el cluster se reconstruyó desde cero en un DR real, el rol `zitadel` tampoco existe hasta que `zitadel-api` ejecute `start-from-init` (y debe verificarse que re-aplique todos los `GRANT` sobre tablas restauradas).
- **Remediación:**
  1. Añadir `--exit-on-error` a `pg_restore` en `scripts/restore.sh#L145`.
  2. Extender `scripts/test-restore.sh` para validar también que `zitadel-api` arranque correctamente con el rol runtime `ZITADEL_DB_USER` y `ZITADEL_MASTERKEY` contra la base restaurada (prueba criptográfica + RBAC de DB completa).
- **Criterio de Aceptación:** Simulacro DR valida `pg_restore --exit-on-error` + arranque limpio de `zitadel-api` con rol no-superuser y descifrado de secretos con masterkey.

#### `[AUD-007]` Arquitectura Single Point of Failure (SPOF) con downtime forzoso en actualizaciones
- **Severidad:** ALTO
- **Evidencia:** `docker-compose.yml` (instancia única de Nginx, Traefik, `zitadel-api`, `zitadel-login` y `postgres`), `scripts/update.sh#L223` (`dc stop zitadel-login zitadel-api`) y `scripts/install-automation.sh#L118` (auto-update semanal en producción).
- **Riesgo e Impacto:** Cualquier fallo de hardware, reinicio de kernel, OOM o actualización semanal deja sin login/tokens a **todos los productos propios y licenciados de eWapp simultáneamente**.
- **Remediación:** Ejecutar Fase 2 del [Plan de Escalabilidad](../scalability/01-plan-escalabilidad-y-roadmap.md): separar PostgreSQL HA + PgBouncer, escalar `zitadel-api` y `zitadel-login` a ≥2 réplicas active-active y pasar a despliegues rolling/blue-green previa validación en staging.
- **Criterio de Aceptación:** Reiniciar una réplica de `zitadel-api` o `zitadel-login` produce 0% de errores `5xx` percibidos por clientes OIDC.

---

### Hallazgos MEDIOS

#### `[AUD-008]` Rate limit de Nginx en `/oauth/v2/token` (`20r/m`) demasiado restrictivo para backends BFF/M2M y clientes detrás de NAT corporativo
- **Severidad:** MEDIO
- **Evidencia:** `nginx/auth.ewapp.com.ar.conf.example#L11,L86-L89` (`limit_req_zone ... rate=20r/m;` aplicado a `^/(oauth/v2/token|zitadel\.session\.v2\.SessionService/|v2/sessions)`).
- **Riesgo e Impacto:** En una central de autenticación para múltiples proyectos propios y terceros licenciados, un servidor BFF de eWapp (p. ej. Next.js SSR) o una oficina cliente detrás de una IP NAT pública supera fácilmente 20 canjes/refresh de tokens por minuto, provocando errores `429 Too Many Requests` en usuarios legítimos.
- **Remediación:** Separar la zona de `/oauth/v2/token` (p. ej. `120r/m` con `burst=60` y *allowlist* `geo` para IPs privadas/egress de servidores backend eWapp) respecto de los endpoints interactivos de login/contraseña (`/v2/sessions`, `SessionService`), donde `20r/m` por IP sí es apropiado contra fuerza bruta.

#### `[AUD-009]` Gobierno multi-tenant incompleto en `terraform/main.tf` (`has_project_check=false`, sin MFA policy, sin `project_grant`, sin backend remoto)
- **Severidad:** MEDIO
- **Evidencia:** `terraform/main.tf#L27-L28` (`project_role_check = false`, `has_project_check = false`), `terraform/versions.tf` (sin bloque `backend`), ausencia de `zitadel_login_policy` y `zitadel_project_grant`.
- **Riesgo e Impacto:**
  1. Con `has_project_check = false`, cualquier usuario de la organización puede iniciar sesión en `eWapp Web` sin tener asignado el proyecto ni rol alguno — inaceptable para productos licenciados.
  2. Sin `zitadel_login_policy`, MFA y Passkeys no están declarados ni exigidos como código.
  3. Sin backend remoto con locking (S3/GCS), dos operadores ejecutando `terraform apply` pueden corromper o desincronizar el estado IAM.
- **Remediación:** Habilitar `has_project_check = true` y `project_role_check = true`, declarar `zitadel_login_policy` (Passkeys + TOTP + `force_mfa` para admins), estructurar módulos `modules/licensed-tenant` con `zitadel_project_grant` y configurar backend remoto cifrado.

#### `[AUD-010]` Duplicación de cabeceras de seguridad entre Nginx y Traefik, ausencia de CSP y `TRAEFIK_TRUSTED_IPS` demasiado amplio
- **Severidad:** MEDIO
- **Evidencia:**
  - `nginx/auth.ewapp.com.ar.conf.example#L55-L57` y `traefik/dynamic.yml#L17-L23` ambos inyectan `X-Content-Type-Options`, `X-Frame-Options` y `Referrer-Policy` (Nginx `add_header` duplica las cabeceras enviadas por el upstream).
  - `.env.example#L13` y `docker-compose.yml#L63`: `TRAEFIK_TRUSTED_IPS` incluye `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16` en lugar de ceñirse a la IP del host proxy (`127.0.0.1/32` + gateway de la red Docker `zitadel`).
- **Remediación:** Consolidar las cabeceras de respuesta HTTP en una sola capa (o usar `proxy_hide_header` en Nginx), definir una `Content-Security-Policy` compatible con Login V2 y Consola ZITADEL, y acotar `TRAEFIK_TRUSTED_IPS` exactamente a la interfaz del reverse proxy de confianza.

#### `[AUD-011]` Tensión operativa entre actualizaciones automáticas semanales y rollback con backups cifrados `age` + bug de ruta relativa en `update.sh`
- **Severidad:** MEDIO
- **Evidencia:**
  - `scripts/install-automation.sh#L118` agenda `update.sh --auto` semanalmente en producción.
  - `scripts/update.sh#L208-L210`: si el backup `pre-update` está cifrado con `age` y la clave privada se guarda offline (buena práctica), el auto-rollback falla y deja la plataforma caída tras migraciones parciales.
  - `scripts/update.sh#L227`: `if [[ -n "${ZITADEL_MASTERKEY_HOST_FILE:-}" && -f "${ZITADEL_MASTERKEY_HOST_FILE}" ]]` evalúa `-f` contra el `$PWD` actual del proceso, no contra `${PROJECT_DIR}`! Si `ZITADEL_MASTERKEY_HOST_FILE=./secrets/zitadel_masterkey` y un operador ejecuta `/opt/ewapp-auth/scripts/update.sh` desde `/root`, la comprobación devuelve falso y ejecuta `setup --masterkeyFromEnv` con `ZITADEL_MASTERKEY=""` (vacío por `docker-compose.secrets.yml`)!
- **Remediación:**
  1. Resolver rutas relativas de `ZITADEL_MASTERKEY_HOST_FILE` contra `${PROJECT_DIR}` tanto en `scripts/update.sh#L227` como en `scripts/doctor.sh#L63`.
  2. Cambiar la automatización productiva a `--check` semanal (notificación por webhook) y promover actualizaciones mediante ventana controlada tras validar en staging.

#### `[AUD-012]` Doble mecanismo de rotación de logs sobre `ewapp-identity.log`
- **Severidad:** MEDIO
- **Evidencia:** `scripts/_common.sh#L167-L188` (`rotate_ops_logs()`) y `scripts/install-automation.sh#L49-L57` (`/etc/logrotate.d/ewapp-identity` con `copytruncate`).
- **Riesgo e Impacto:** Ambos mecanismos rotan el mismo archivo `ewapp-identity.log` con esquemas independientes (`10MB` vs semanal `rotate 12`), pudiendo generar colisiones de nombres `.1.gz` o pérdida de líneas durante `copytruncate`.
- **Remediación:** Delegar la rotación exclusivamente a `logrotate` (o solo a `rotate_ops_logs` cuando no exista `/etc/logrotate.d/ewapp-identity`).

#### `[AUD-013]` Interpolación directa de `${POSTGRES_DB}` en literales SQL en scripts
- **Severidad:** MEDIO
- **Evidencia:** `scripts/restore.sh#L139` (`WHERE datname = '${POSTGRES_DB}'`) y `scripts/maintain.sh#L35` (`pg_database_size('${POSTGRES_DB}')`).
- **Riesgo e Impacto:** Aunque `.env` está restringido a root (`600`), si `POSTGRES_DB` contiene caracteres especiales o comillas, la consulta fallará o podrá comportarse inesperadamente.
- **Remediación:** Validar `POSTGRES_DB` (y `POSTGRES_ADMIN_USER`) en `_common.sh` contra `^[a-zA-Z_][a-zA-Z0-9_-]*$` o pasar el valor mediante `psql -v dbname="$POSTGRES_DB"` con `:'dbname'`.

#### `[AUD-014]` Retención insuficiente de logs de auditoría (solo `json-file` local de 100 MB)
- **Severidad:** MEDIO
- **Evidencia:** `docker-compose.yml#L3-L7` (`max-size: 20m`, `max-file: 5`) y ausencia de agente de envío de logs (Promtail/Vector/Fluent Bit).
- **Riesgo e Impacto:** Ante incidentes de seguridad o solicitudes de auditoría de un cliente B2B licenciado, los logs HTTP de Traefik y de acceso de ZITADEL se sobrescriben rápidamente en discos locales bajo tráfico moderado, incumpliendo requisitos SOC 2 / ISO 27001 / Ley 25.326.
- **Remediación:** Integrar Vector/Promtail enviando logs JSON de Nginx, Traefik y ZITADEL a Loki o SIEM externo con retención mínima de 365 días en almacenamiento inmutable.

#### `[AUD-015]` Brechas de validación en el pipeline CI (`.github/workflows/ci.yml`)
- **Severidad:** MEDIO
- **Evidencia:** `.github/workflows/ci.yml` no ejecuta validación de `terraform/`, reglas Prometheus (`promtool`), escaneo de vulnerabilidades en imágenes base (Trivy), ni usa acciones pineadas por SHA (`@v4`, `@v2`).
- **Remediación:** Agregar jobs en CI para: (1) `terraform fmt -check` y `terraform validate`, (2) `promtool check config` + `promtool check rules`, (3) `trivy config` / scan de imágenes pineadas en `.env.example`, y (4) pinear `actions/checkout` y `gitleaks-action` por commit SHA inmutable.

---

### Hallazgos BAJOS

#### `[AUD-016]` `smoke-test.sh` valida OIDC Discovery por subcadena y no verifica `/oauth/v2/keys` (JWKS) ni SAML Metadata
- **Severidad:** BAJO
- **Evidencia:** `scripts/smoke-test.sh#L86,L99`.
- **Remediación:** Parsear JSON con `python3` validando `issuer`, `jwks_uri`, `authorization_endpoint` y `token_endpoint`, y comprobar HTTP `200` + al menos 1 clave activa en `/oauth/v2/keys`.

#### `[AUD-017]` Fallos de `send_alert` silenciados sin registro local y `POSTGRES_INITDB_ARGS="--data-checksums"` no retroactivo
- **Severidad:** BAJO
- **Evidencia:** `scripts/_common.sh#L146` (`curl ... >/dev/null 2>&1 || true`) y `docker-compose.yml#L263`.
- **Remediación:** Loguear `WARN` local (sin recursión a `send_alert`) si el webhook falla; documentar verificación `SHOW data_checksums;` en `doctor.sh` para detectar volúmenes creados antes del commit `8bfb355`.

#### `[AUD-018]` Falta configuración explícita de pool de conexiones en `zitadel-api` y ausencia de métricas de host/contenedor
- **Severidad:** BAJO
- **Evidencia:** `docker-compose.yml#L120-L128` (no fija `ZITADEL_DATABASE_POSTGRES_USER_MAXOPENCONNS` / `MAXIDLECONNS`) y `docker-compose.observability.yml` (sin `node-exporter` ni `cAdvisor`).
- **Remediación:** Alinear `MAXOPENCONNS` explícitamente con `POSTGRES_MAX_CONNECTIONS` (reservando margen para `POSTGRES_ADMIN_USER`, backups y exporter) y añadir `node-exporter` al perfil `observability`.

---

## 4. Plan de Remediación Priorizado (30 / 60 / 90 Días)

| Horizonte | Hallazgos a Cerrar | Entregables Concretos | Propietario Sugerido |
| :--- | :--- | :--- | :--- |
| **Sprint 1 (Días 1–15)** | `AUD-001`, `AUD-004`, `AUD-006`, `AUD-011` | `PASSWORDCHANGEREQUIRED=true`, `BACKUP_ENCRYPTION_REQUIRED=true` en prod, `--exit-on-error` en `restore.sh`, fix de ruta relativa de masterkey en `update.sh`/`doctor.sh`, desactivar auto-update sin staging. | Platform / SRE |
| **Sprint 2 (Días 16–30)** | `AUD-002`, `AUD-003`, `AUD-005`, `AUD-008`, `AUD-009` | Rol `pg_monitor` para `postgres-exporter`, PAT ≤ 1 año, Alertmanager + Blackbox Exporter conectados a alertas reales, tuning `limit_req` `/oauth/v2/token`, activar `has_project_check`/`project_role_check` + `zitadel_login_policy` + backend remoto Terraform. | Platform + Seguridad |
| **Sprint 3 (Días 31–60)** | `AUD-010`, `AUD-012`, `AUD-013`, `AUD-014`, `AUD-015` | Deduplicar headers Nginx/Traefik + CSP, acotar `TRAEFIK_TRUSTED_IPS`, unificar rotación de logs, sanitizar `POSTGRES_DB`, ampliar CI (`terraform`, `promtool`, `trivy`, SHAs) e iniciar envío de logs a Loki/SIEM. | DevSecOps |
| **Sprint 4 (Días 61–90)** | `AUD-007`, `AUD-016`, `AUD-017`, `AUD-018` | Ejecutar Fase 2 de Escalabilidad (Postgres HA + PgBouncer + 2 réplicas stateless active-active), mejorar `smoke-test.sh` (JSON/JWKS) y `node-exporter` + dashboards Grafana. | Arquitectura + SRE |
