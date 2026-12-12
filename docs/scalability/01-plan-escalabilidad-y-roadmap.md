# Plan Maestro de Escalabilidad, Alta Disponibilidad y Roadmap Estratégico

> **Objetivo:** Garantizar que `auth.ewapp.com.ar` escale sin fricción desde una implementación hardened single-host hasta una plataforma IAM/Licenciamiento multi-región capaz de sustentar cientos de aplicaciones propias y de terceros licenciados por eWapp con SLO de hasta **99.99%**.

![Plan de Escalabilidad — eWapp Identity Platform](../assets/06-scalability-roadmap.jpg)

---

## 1. Modelado de Capacidad y Perfiles de Carga del Ecosistema eWapp

Al centralizar **todas** las aplicaciones propias y licenciadas de eWapp en una sola autoridad de identidad, el tráfico crece de forma multiplicativa con cada nuevo producto, cada cliente B2B incorporado y cada integración M2M.

| Dimensión | Tier 1 — Actual / Arranque | Tier 2 — Crecimiento B2B | Tier 3 — Plataforma Regional | Tier 4 — Escala Enterprise Global |
| :--- | :---: | :---: | :---: | :---: |
| **Aplicaciones Integradas (1P + 3P)** | 1 – 10 apps | 10 – 50 apps | 50 – 200 apps | 200+ apps |
| **Organizaciones / Tenants Licenciados** | 1 – 15 orgs | 15 – 150 orgs | 150 – 1.500 orgs | 1.500+ orgs |
| **MAU (Usuarios Activos Mensuales)** | < 25.000 | 25.000 – 250.000 | 250.000 – 1.000.000 | > 1.000.000 |
| **Picos de Autenticación / Token RPS** | 5 – 30 RPS | 30 – 150 RPS | 150 – 800 RPS | 800 – 3.000+ RPS |
| **SLO de Disponibilidad Objetivo** | **99.9%** (~43m/mes) | **99.95%** (~21m/mes) | **99.95%** (~21m/mes) | **99.99%** (~4.3m/mes) |
| **Latencia p95 `/oauth/v2/token`** | < 300 ms | < 200 ms | < 150 ms | < 120 ms |
| **RPO / RTO Objetivo** | 15 min / 30 min | 5 min / 10 min | < 1 min / 5 min | ~0 / < 2 min |
| **Fase Arquitectónica Requerida** | **Fase 1** | **Fase 2** | **Fase 3** | **Fase 4** |

> [!TIP]
> **Ventaja arquitectónica de JWT Stateless (JWKS):** las APIs consumidoras validan los Access Tokens localmente usando las llaves públicas cacheadas de `/oauth/v2/keys`. Por lo tanto, el tráfico de negocio de las aplicaciones (miles de RPS hacia APIs propias o licenciadas) **NO impacta** a `auth.ewapp.com.ar` excepto en: (1) logins interactivos, (2) refresh de tokens cada 5–15 min, (3) introspecciones puntuales de alta criticidad y (4) refrescos de JWKS.

---

## 2. Análisis de Cuellos de Botella Actuales (Post-`v1.1.1`)

| Componente Actual | Límite / Configuración Actual | Cuello de Botella Proyectado | Señal de Alerta (Scale Trigger) |
| :--- | :--- | :--- | :--- |
| **Proxy Perimetral `limit_req`** | `120r/m` (`burst=60`) en `/oauth/v2/token` y `20r/m` en sesiones (`v1.1.1+`) | Adecuado para Tier 1; requiere exención `geo` o ajuste si un BFF supera 120 tokens/min desde una misma IP. | Incremento de HTTP `429` en logs Nginx/Traefik. |
| **PostgreSQL Single Container** | `1g` RAM, `1.5` vCPU, `max_connections=100`, pool ZITADEL `25`/`10`, `shared_buffers=256MB` | Saturación de conexiones y contención de escritura en `eventstore.events2` y actualizaciones de proyecciones. | `PostgresHighConnections > 80%` o CPU PG > 70% sostenido o queries > 500ms frecuentes. |
| **Crecimiento de `eventstore.events2`** | Append-only sin particionamiento ni archivado de eventos antiguos | Aumento progresivo de tiempos de `VACUUM`, tamaño de backups `pg_dump` y duración de DR restore. | Base de datos > `10 GB` o tiempo de `backup.sh` > 10 minutos. |
| **`zitadel-api` / `zitadel-login` (1 réplica)** | `1g` / `512m` RAM, instancia única | SPOF y ventana de corte controlada durante `update.sh` (hoy sin cortes desatendidos gracias a `--check`). | Necesidad de SLA comercial B2B ≥ 99.95% o >10 apps productivas dependientes. |
| **Backups `pg_dump` Diarios** | 1 snapshot cifrado `age`/día a las `02:30 UTC` | RPO de hasta 24h inaceptable para plataforma con altas frecuentes de usuarios y licencias. | Incorporación del primer cliente enterprise B2B con contrato SLA. |
| **Logs Locales sin SIEM / Grafana** | Prometheus + Alertmanager + Blackbox activos (`v1.1.1+`), pero `json-file` local de 100 MB | Falta pista de auditoría centralizada a 365 días y dashboards visuales persistentes. | Requisito de auditoría enterprise / SOC 2 / Ley 25.326. |

---

## 3. Hoja de Ruta Arquitectónica en 4 Fases

### Fase 1 — Hardening Total & Zero-Gap Production (Q1 | Meses 1–2 — *Mayormente Completada en `v1.1.1`*)

**Objetivo:** Consolidar la topología single-host existente eliminando todos los hallazgos críticos y altos de la Auditoría Baseline sin complejidad prematura de Kubernetes.

- **Alerting y Visibilidad Real:** *(Hecho en `v1.1.1`)* `Alertmanager` + `Blackbox Exporter` + 7 reglas + `ZITADEL_OBS_METRIC_EXPORTER_TYPE=prometheus`. *(Pendiente Fase 1)*: configurar webhook productivo en `observability/alertmanager.yml` + agregar `Node Exporter` y `Grafana`.
- **Endurecimiento de Datos y Backups:**
  - *(Hecho en `v1.1.1`)* Rol mínimo `zitadel_exporter` (`pg_monitor`), `PASSWORDCHANGEREQUIRED=true`, `--exit-on-error` en `restore.sh`, `--lock-wait-timeout=30000`, cifrado `age` activo y fix de rutas en `update.sh`/`doctor.sh`.
  - *(Pendiente Fase 1)*: configurar bucket offsite `BACKUP_RCLONE_REMOTE` (S3/R2/GCS con *Object Lock*) e introducir **PITR con WAL Archiving** (`pgBackRest` o `WAL-G`) bajando RPO de **24 horas a ≤ 15 minutos**.
- **Gobierno IAM Base en Terraform:** *(Hecho en `v1.1.1`)* `has_project_check = true`, `project_role_check = true`, `zitadel_login_policy` (MFA/Passkeys), `zitadel_project_grant` (`licensed_orgs`) y plantilla de backend remoto S3. *(Pendiente Fase 1)*: activar el backend remoto S3 real y separar ambiente espejo `staging` (`auth-stg.ewapp.com.ar`).
- **Ajuste de Proxy para Apps Multi-Proyecto:** *(Hecho en `v1.1.1`)* rate limit `/oauth/v2/token` (`120r/m`), deduplicación de cabeceras y `TRAEFIK_TRUSTED_IPS` acotado. *(Pendiente Fase 1)*: aplicar plantilla Nginx en el proxy externo y afinar `Content-Security-Policy`.

**Especificación de Infraestructura Recomendada (Fase 1):** 1 VPS/VM dedicada de 4 vCPU, 8 GB RAM, 100 GB NVMe + Bucket S3/R2 cifrado para backups/WAL + 1 VM espejo de Staging (2 vCPU, 4 GB RAM).

---

### Fase 2 — Alta Disponibilidad y Zero-Downtime (Q2 | Meses 3–5)

**Objetivo:** Eliminar todos los puntos únicos de fallo (SPOF) y permitir actualizaciones de ZITADEL y mantenimiento de nodos sin interrumpir el inicio de sesión de ninguna aplicación de eWapp.

```mermaid
flowchart TB
    Edge["Load Balancer L4/L7 HA<br/>(HAProxy / Cloud ALB / Nginx HA)<br/>TLS 1.3 + Healthchecks"]

    subgraph AppTier["Capa Stateless Active-Active (≥ 2 Nodos)"]
        direction LR
        N1["Nodo A:<br/>Traefik + zitadel-api + zitadel-login"]
        N2["Nodo B:<br/>Traefik + zitadel-api + zitadel-login"]
    end

    subgraph DataTier["Capa de Datos HA (TLS verify-full)"]
        PGB["PgBouncer HA<br/>(Pool Transaction/Session)"]
        PGP[("PostgreSQL 17 Primary<br/>(Managed RDS/CloudSQL o Patroni)")]
        PGS[("PostgreSQL 17 Standby<br/>Replicación Síncrona / Semi-Síncrona")]
        WAL[("WAL Archive + PITR<br/>S3 Object Lock")]
    end

    subgraph ObsTier["Observabilidad y Auditoría Centralizada"]
        Graf["Prometheus + Alertmanager + Grafana"]
        SIEM["Loki / SIEM Inmutable (365d+)<br/>+ Tempo (OTel Traces)"]
    end

    Edge --> N1 & N2
    N1 & N2 -->|TLS| PGB
    PGB --> PGP
    PGP -.->|Streaming Replication| PGS
    PGP -.->|WAL continuo| WAL
    N1 & N2 -.-> Graf & SIEM
```

**Cambios Técnicos Clave de Fase 2:**
1. **Externalizar PostgreSQL a HA:** migrar desde contenedor local hacia **PostgreSQL 17 Gestionado Multi-AZ** (AWS RDS / GCP Cloud SQL / DigitalOcean Managed DB) o cluster **Patroni + etcd + PgBouncer**, habilitando `POSTGRES_SSL_MODE=verify-full`.
2. **Escalado Horizontal Stateless:** tanto `zitadel-api` como `zitadel-login` son stateless (salvo la lectura inicial de `login-client.pat`, que pasa a inyectarse vía gestor de secretos / Vault en lugar de volumen compartido). Desplegar ≥ 2 réplicas detrás de un Balanceador HA.
3. **Actualizaciones Zero-Downtime:** ejecutar `zitadel setup` (migraciones backward-compatible en versiones minor/patch) como job previo y realizar *rolling update* nodo por nodo validando `/debug/ready` y `/ui/v2/login/healthy`.
4. **Centralización de Logs y Trazas:** reemplazar `exporters: [debug]` en `observability/otel-collector.yml` por OTLP hacia Grafana Tempo/Jaeger, y enviar logs estructurados de Nginx, Traefik y ZITADEL a Loki/SIEM con retención mínima de 365 días.

---

### Fase 3 — Motor de Licenciamiento Multi-Tenant y Federación Enterprise (Q3 | Meses 6–9)

**Objetivo:** Transformar la central de autenticación en un acelerador comercial capaz de onboardear decenas de terceros licenciados y clientes enterprise B2B de forma automatizada y autoservicio.

```mermaid
flowchart LR
    CRM["Sistema Comercial / Billing eWapp<br/>(Altas, Upgrades, Mora, Bajas)"] -->|Webhook / API| LCP["Licensing Control Plane<br/>(Microservicio / Pipeline Terraform)"]
    LCP -->|gRPC API v2| ZIT["ZITADEL v4<br/>Orgs + Project Grants + Metadata"]
    ZIT -->|ZITADEL Actions v2| JWT["Token JWT Enriquecido<br/>roles + org_id + license_tier + seat_cap"]
    JWT --> Apps["Apps Propias (1P) &<br/>Apps de Terceros Licenciadas (3P)"]
    Ent["Clientes Enterprise B2B"] -->|SAML 2.0 / Entra ID / Google| ZIT
```

**Capacidades Clave de Fase 3:**
1. **Módulos Terraform Multi-Tenant:** `modules/ewapp-product` (proyectos 1P) y `modules/licensed-tenant` (crea Org cliente + `zitadel_project_grant` con roles del plan contratado + políticas MFA + dominios verificados + branding `zitadel_label_policy`).
2. **Licensing Control Plane + ZITADEL Actions v2:**
   - Al crearse o renovarse un contrato comercial, sincroniza automáticamente el `Project Grant` y metadatos de organización (`license_status`, `license_tier`, `license_exp`, `max_seats`).
   - Una **ZITADEL Action** proyecta esos metadatos como claims firmados en el Access Token y bloquea el flujo de login si `license_status != "active"`.
   - Ante falta de pago o rescisión, la suspensión del `Project Grant` + revocación de sesiones actúa como **Kill Switch global** en < 15 minutos (o instantáneo en endpoints críticos vía `/oauth/v2/introspect`).
3. **BYO-IdP Enterprise Self-Service:** plantillas estandarizadas y guías para federar Microsoft Entra ID, Google Workspace, Okta y ADFS/SAML 2.0 por organización cliente con *Home Realm Discovery* por dominio de correo.
4. **Custom Domains & White-Label:** habilitar dominios dedicados (p. ej. `auth.partner-licenciado.com`) apuntando a la misma instancia ZITADEL cuando el contrato comercial lo requiera.

---

### Fase 4 — Escala Multi-AZ / Multi-Región sobre Kubernetes y Certificación (Q4+ | Meses 10–14)

**Objetivo:** Soportar >1M MAU, picos masivos de tráfico, resistencia ante caída completa de zona/región y cumplimiento certificable (SOC 2 Type II / ISO 27001).

- **Orquestación Kubernetes (Helm oficial de ZITADEL):**
  - `HorizontalPodAutoscaler` (HPA) / KEDA para `zitadel-api` y `zitadel-login` basado en CPU, latencia p95 y RPS.
  - `PodDisruptionBudgets` (`minAvailable: 2`) y *pod anti-affinity* distribuidos entre 3 Zonas de Disponibilidad (Multi-AZ).
  - *External Secrets Operator* integrado con KMS/Vault (eliminando archivos `.env` y `secrets/` estáticos en nodos).
- **Seguridad Perimetral Edge:** Cloudflare / AWS WAF delante de `auth.ewapp.com.ar` con protección DDoS L3/L4/L7, bot management, geolocalización adaptativa y detección de credential stuffing distribuido.
- **Base de Datos de Escala Global:**
  - Evaluar **CloudNativePG** (PostgreSQL Multi-AZ con failover automático + Read Replicas) o **CockroachDB** (soportado nativamente por ZITADEL para multi-región active-active real con RPO ~0).
- **Gobernanza y Certificación:** simulacros DR trimestrales multi-región (GameDays), auditoría pentest anual externa (caja gris sobre flujos OIDC/SAML/multi-tenant) y preparación formal SOC 2 Type II / ISO 27001.

---

## 4. Matriz de KPIs de Disparo ("Scale Triggers")

No se debe sobre-ingenierizar antes de tiempo, pero tampoco reaccionar tarde. Estos umbrales medidos en Prometheus/Grafana disparan automáticamente el inicio de la fase siguiente:

| Métrica / Evento de Negocio | Umbral de Disparo | Acción Disparada |
| :--- | :--- | :--- |
| **Aplicaciones productivas conectadas** | ≥ 5 apps (o primer tercero licenciado con SLA) | Completar **Fase 1** al 100% y arrancar diseño **Fase 2**. |
| **PostgreSQL `pg_stat_activity_count` / `max_connections`** | > 65% en picos diarios recurrentes | Introducir **PgBouncer** y evaluar escalado vertical/HA (Fase 2). |
| **Latencia p95 `/oauth/v2/token` o `/ui/v2/login`** | > 300 ms (token) o > 800 ms (login) durante 3 días | Escalar réplicas `zitadel-api` / `zitadel-login` y auditar índices/proyecciones PG. |
| **Tamaño DB `zitadel` / duración `backup.sh`** | > 10 GB o backup > 10 min | Migrar de `pg_dump` único a **pgBackRest incremental + WAL PITR**. |
| **Organizaciones clientes B2B activas** | ≥ 10 clientes con licencias activas | Implementar **Fase 3** (módulos Terraform + Licensing Control Plane + ZITADEL Actions). |
| **Solicitudes de clientes enterprise (BYO-IdP / SOC 2)** | Primer contrato enterprise con requisito SLA 99.95%+ o auditoría formal | Priorizar **Fase 2 + Fase 4** (Multi-AZ, SIEM inmutable 365d, WAF). |
| **CPU / RAM sostenida de `zitadel-api` o `postgres`** | > 70% sostenido en horario pico | Escalar límites de contenedor primero; al superar 8 vCPU / 16 GB pasar a cluster Multi-Nodo/K8s. |

---

## 5. Resumen Comparativo de Evolución

| Atributo | Baseline Actual (`ef43b15`) | Fase 1 (Q1) | Fase 2 (Q2) | Fase 3 (Q3) | Fase 4 (Q4+) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Topología** | Single-Host Compose | Single-Host + Staging | Multi-Nodo + PG HA | Multi-Nodo + Licensing Plane | Kubernetes Multi-AZ / Multi-Región |
| **Disponibilidad (SLO)** | ~99.5% | 99.9% | 99.95% | 99.95% | 99.99% |
| **Zero-Downtime Updates** | No | No (ventana corta) | **Sí** | **Sí** | **Sí (Rolling / Canary)** |
| **RPO / RTO** | 24h / 30–60m | ≤15m / 30m | ≤5m / 10m | ≤5m / 10m | ~0 / <2m |
| **Alerting Activo** | Manual / Webhook scripts | Alertmanager + Blackbox | Alertmanager + PagerDuty + SIEM | + Alertas de licencia/cuotas | Full Observability + SOC |
| **Multi-Tenant 3P Automatizado** | Manual / Starter IaC | Terraform Multi-Org | Terraform + CI/CD | Automático + ZITADEL Actions | Portal Self-Service Partners |
| **Inversión Infra Relativa** | `$` (1 VM) | `$` (Prod + Staging + S3) | `$$` (2 VMs + Managed PG HA) | `$$` (+ Licensing Worker) | `$$$` (K8s Multi-AZ + WAF + DB HA) |
