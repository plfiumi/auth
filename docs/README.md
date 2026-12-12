# Centro de Documentación — eWapp Identity Platform (`auth.ewapp.com.ar`)

Bienvenido al portal documental oficial de la **Central de Autenticación, Autorización y Gobierno de Identidades de eWapp**, diseñada para operar como el plano de control único (SSO / IAM / Licenciamiento) tanto para **aplicaciones propias de eWapp (1st-Party)** como para **aplicaciones de terceros licenciadas por eWapp (3rd-Party / ISVs)**.

![eWapp Identity Platform — Central de Autenticación](assets/01-hero-platform-overview.jpg)

---

## Mapa de Documentación

| Categoría | Documento | Contenido Principal |
| :--- | :--- | :--- |
| **Funcional & Negocio** | [01 — Visión, Dominio Multi-Tenant y Modelo de Licenciamiento](functional/01-vision-y-modelo-funcional.md) | Misión de la central, jerarquía ZITADEL (Instancia → Orgs → Proyectos → *Project Grants*), diferencias 1P vs 3P, actores, casos de uso `UC-01`..`UC-12`, matriz RF/RNF y ciclo de vida de licencias. |
| **Funcional & Integración** | [02 — Guía de Integración de Aplicaciones (1P y 3P)](functional/02-guia-integracion-aplicaciones.md) | Matriz OIDC/PKCE/BFF/M2M/SAML, endpoints canónicos, contrato de scopes y claims JWT, ejemplos productivos TypeScript (`jose`) y Python (`FastAPI`/`PyJWT`), checklist de onboarding y rate limits. |
| **Técnico & Arquitectura** | [01 — Arquitectura Técnica y Decisiones de Diseño (ADRs)](technical/01-arquitectura-tecnica.md) | Diagramas C4, topología de red, inventario de servicios y recursos, routing Nginx → Traefik (prioridades 400/250/200/100), tuning PostgreSQL 17, referencia `.env`, Terraform IaC y `ADR-001`..`ADR-008`. |
| **Técnico & Seguridad** | [02 — Seguridad, Modelo de Amenazas (STRIDE) y Hardening](technical/02-seguridad-y-hardening.md) | Defensa en profundidad en 6 capas, matriz de endurecimiento de contenedores verificada en código, análisis STRIDE, custodia/rotación de `ZITADEL_MASTERKEY` y secretos, CI/CD y matriz de compliance. |
| **Técnico & SRE** | [03 — Operaciones, Observabilidad, Runbooks y DR](technical/03-operaciones-runbooks-y-dr.md) | Matriz de capacidades administrables, catálogo de scripts `scripts/*.sh`, calendario Systemd Timers, métricas Prometheus/Alertmanager + `alerts.yml`, RTO/RPO y 11 Runbooks ejecutables (`RB-01`..`RB-11`). |
| **Auditorías** | [01 — Auditoría Integral Baseline (`EWAPP-IAM-AUD-2026-01`)](audits/01-auditoria-integral-tecnica-seguridad-operativa.md) | Scorecard de madurez por dominio, análisis forense del commit `ef43b15`, 18 hallazgos detallados (`AUD-001`..`AUD-018`) con evidencia línea por línea y plan de remediación 30/60/90 días. |
| **Escalabilidad** | [01 — Plan Maestro de Escalabilidad y Roadmap (4 Fases)](scalability/01-plan-escalabilidad-y-roadmap.md) | Modelado de capacidad (25k → >1M MAU), cuellos de botella actuales, arquitectura target Fase 1→4 (HA, Zero-Downtime, Licensing Control Plane, Kubernetes Multi-AZ) y KPIs de disparo (*Scale Triggers*). |
| **Historial de Cambios** | [CHANGELOG.md](../CHANGELOG.md) | Registro completo de versiones (`v1.0.0` → `Unreleased`), notas de migración y política SemVer de releases. |

---

## Rutas de Lectura Recomendadas por Rol

### Dirección Técnica (CTO), Producto y Licenciamiento Comercial
1. [Visión y Modelo Funcional Multi-Tenant](functional/01-vision-y-modelo-funcional.md)
2. [Auditoría Integral Baseline (Resumen y Scorecard)](audits/01-auditoria-integral-tecnica-seguridad-operativa.md#1-resumen-ejecutivo-y-scorecard-por-dominio)
3. [Plan de Escalabilidad y Roadmap](scalability/01-plan-escalabilidad-y-roadmap.md)

### Equipos de Desarrollo (Apps Propias eWapp y Terceros Licenciados)
1. [Guía de Integración de Aplicaciones](functional/02-guia-integracion-aplicaciones.md)
2. [Modelo Multi-Tenant y Reglas de Licenciamiento](functional/01-vision-y-modelo-funcional.md#3-modelo-multi-tenant-y-de-licenciamiento)

### Seguridad Informática y Auditores Externos
1. [Seguridad, STRIDE y Hardening](technical/02-seguridad-y-hardening.md)
2. [Auditoría Integral Baseline](audits/01-auditoria-integral-tecnica-seguridad-operativa.md)
3. [Arquitectura Técnica y ADRs](technical/01-arquitectura-tecnica.md)

### SRE, DevOps y Operadores de Producción
1. [Manual de Operaciones, Runbooks y DR](technical/03-operaciones-runbooks-y-dr.md)
2. [Arquitectura Técnica (Red, Contenedores y `.env`)](technical/01-arquitectura-tecnica.md)
3. [CHANGELOG y Notas de Migración](../CHANGELOG.md)

---

## Galería de Diagramas Visuales (`docs/assets/`)

| Archivo | Propósito |
| :--- | :--- |
| `01-hero-platform-overview.jpg` | Vista ejecutiva Hub-and-Spoke de eWapp Identity Platform (1st-Party y 3rd-Party). |
| `02-system-architecture.jpg` | Blueprint de producción: Host Nginx → Traefik v3 Socketless → ZITADEL v4 + Login V2 → PostgreSQL 17 + Overlay de Observabilidad. |
| `03-multitenant-licensing-model.jpg` | Jerarquía multi-tenant, *Project Grants* de licenciamiento y proyección de claims JWT. |
| `04-auth-security-flows.jpg` | Flujo criptográfico OIDC Authorization Code + PKCE (S256), validación stateless JWKS y pilares de seguridad. |
| `05-ops-dr-lifecycle.jpg` | Pipelines operacionales automatizados: backup cifrado `age`, actualización con rollback y simulacro DR mensual. |
| `06-scalability-roadmap.jpg` | Evolución arquitectónica en 4 fases (Q1 Hardening → Q2 HA → Q3 Motor de Licencias → Q4+ Kubernetes Multi-Región). |

---

## Glosario Técnico y Funcional

| Término | Definición en el Contexto de eWapp Identity |
| :--- | :--- |
| **1st-Party (1P)** | Aplicación o servicio desarrollado y operado directamente por eWapp. |
| **3rd-Party (3P) / ISV** | Aplicación desarrollada por un tercero licenciado por eWapp o solución white-label que delega su autenticación/autorización en `auth.ewapp.com.ar`. |
| **BYO-IdP** | *Bring Your Own Identity Provider*: federación que permite a un cliente enterprise iniciar sesión usando su propio directorio corporativo (Entra ID, Google Workspace, Okta, SAML 2.0). |
| **Event Sourcing (`eventstore.events2`)** | Patrón de persistencia de ZITADEL donde todo cambio se guarda como evento inmutable en PostgreSQL y alimenta proyecciones de lectura. |
| **`h2c`** | HTTP/2 Cleartext; protocolo usado internamente entre Traefik y `zitadel-api:8080` para multiplexar REST y gRPC dentro de la red Docker. |
| **IdP / RP / SP** | *Identity Provider* (`auth.ewapp.com.ar`), *Relying Party* (cliente OIDC) y *Service Provider* (cliente SAML 2.0). |
| **JWKS** | *JSON Web Key Set* (`/oauth/v2/keys`); conjunto de llaves públicas usado por las APIs consumidoras para verificar firmas `RS256` sin consultar la base de datos. |
| **Masterkey (`ZITADEL_MASTERKEY`)** | Clave simétrica de exactamente 32 caracteres que cifra secretos internos de ZITADEL en PostgreSQL. Irrecuperable si se pierde. |
| **PAT (`login-client.pat`)** | *Personal Access Token* del usuario máquina `login-client` compartido por volumen `zitadel-bootstrap` (`ro` para Login V2). |
| **PITR** | *Point-in-Time Recovery*; restauración de PostgreSQL a cualquier segundo exacto mediante archivado continuo de registros WAL. |
| **PKCE (`S256`)** | *Proof Key for Code Exchange* (RFC 7636); protección criptográfica obligatoria contra intercepción de códigos de autorización en clientes públicos y confidenciales. |
| **Project Grant** | Mecanismo nativo de ZITADEL mediante el cual la organización `eWapp` autoriza a otra organización (cliente/tercero) a usar un Proyecto y un subconjunto específico de sus Roles. |
| **RPO / RTO** | *Recovery Point Objective* (pérdida máxima tolerable de datos) y *Recovery Time Objective* (tiempo máximo tolerable de indisponibilidad). |
| **Socketless Proxy** | Despliegue de Traefik sin montar `/var/run/docker.sock`, cargando rutas exclusivamente desde archivo estático/dinámico (`traefik/dynamic.yml`). |
