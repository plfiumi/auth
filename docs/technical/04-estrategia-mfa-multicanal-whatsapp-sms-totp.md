# Estrategia de MFA / 2FA Multicanal: TOTP (Google & Apple), Passkeys, WhatsApp Cloud API y SMS

> **Sistema:** eWapp Identity Platform (`auth.ewapp.com.ar`)  
> **Motor IAM:** ZITADEL v4 (`v4.13.0`) + Login V2 + Sidecar Interno  
> **Estado:** Arquitectura Objetivo y Hoja de Ruta por Etapas (`ADR-009` / `RF-13`)

---

## 1. Resumen Ejecutivo y Capacidades Actuales a Costo Cero (`USD 0.00`)

La plataforma `auth.ewapp.com.ar` ya cuenta en producción e Infraestructura como Código (`terraform/main.tf`, recurso `zitadel_login_policy.ewapp`) con los mecanismos de segundo factor y autenticación sin contraseña de mayor seguridad y menor costo operativo del ecosistema, todos a **costo por transacción `USD 0.00`**:

| Factor en ZITADEL (`zitadel_login_policy`) | Estándar / Tecnología | Aplicaciones Compatibles | Costo por Login | Estado en `terraform/main.tf` |
| :--- | :--- | :--- | :---: | :--- |
| **`SECOND_FACTOR_TYPE_OTP`** | **TOTP (RFC 6238)** sobre URI `otpauth://totp/...` | **Google Authenticator**, **App Contraseñas de Apple (iCloud Keychain)** en iOS/iPadOS/macOS, Microsoft Authenticator, Authy, 1Password, Bitwarden | **USD 0.00** | **Activo** (`second_factors`) |
| **`PASSWORDLESS_TYPE_ALLOWED` + `SECOND_FACTOR_TYPE_U2F` + `MULTI_FACTOR_TYPE_U2F_WITH_VERIFICATION`** | **Passkeys / WebAuthn / FIDO2** | **Face ID / Touch ID (Apple Passwords)**, **Google Password Manager (Android/Chrome)**, Windows Hello, llaves físicas YubiKey | **USD 0.00** | **Activo** (`passwordless_type`, `second_factors`, `multi_factors`) |
| **`SECOND_FACTOR_TYPE_OTP_EMAIL`** | Código OTP por correo transaccional | Cualquier cliente de correo vía sidecar interno `mail-relay` (`Brevo API v3` / `SMTP`) | **USD 0.00** *(hasta 300/día free tier Brevo; ~USD 0.0005 en volumen)* | **Listo para habilitar** (solo sumar a `second_factors`) |

### Clarificación clave: Google Authenticator y el equivalente nativo de Apple

No existe integración separada ni SDK propietario para "Google Authenticator" vs. "Apple Authenticator":

1. **Estándar único abierto (RFC 6238):** Cuando `zitadel-login` (Login V2) genera el secreto TOTP y muestra el código QR (`otpauth://totp/...`), emite exactamente el mismo formato estándar para todos los gestores.
2. **Ecosistema Google / Android:** El usuario escanea el QR desde **Google Authenticator** (con sincronización en cuenta Google opcional).
3. **Ecosistema Apple (iOS / iPadOS / macOS):** El equivalente nativo oficial de Apple es la app **Contraseñas (Apple Passwords / iCloud Keychain)**. El usuario puede escanear el QR directamente con la **cámara nativa del iPhone/iPad** o desde *Ajustes → Contraseñas*; iOS guarda la semilla TOTP en iCloud Keychain y ofrece **autocompletado automático del código de 6 dígitos** sobre el teclado de Safari y apps nativas sin instalar software adicional.
4. **Cero fricción adicional:** Lo mismo aplica a **Passkeys**: Apple (Face ID / Touch ID vía iCloud Keychain) y Google (biometría Android / Chrome) comparten el estándar WebAuthn/FIDO2 ya habilitado.

---

## 2. Análisis Económico por Canal (Argentina `+54` / LatAm) y Pirámide de Deflexión

Cuando el producto incorpora **WhatsApp** y **SMS** como canales de 2FA, el costo deja de ser cero y pasa a depender de tarifas por país de destino (`+54` en Argentina) y de comisiones de intermediarios (BSPs o CPaaS).

### 2.1 Comparativa Económica y Operativa por Canal (`+54`)

| Canal 2FA | Costo Unitario Estimado (`+54`) | Costo Fijo Mensual | Moneda / Impacto Impositivo AR | Entrega y Latencia | Nivel NIST SP 800-63B |
| :--- | :---: | :---: | :--- | :--- | :---: |
| **Passkeys (Face ID / Touch ID / FIDO2)** | **USD 0.00** | USD 0 | Sin facturación externa | Inmediata (`< 1s`), offline/local | **AAL2 / AAL3** *(resistente a phishing)* |
| **TOTP (Google Auth / Apple Passwords)** | **USD 0.00** | USD 0 | Sin facturación externa | Inmediata, **funciona sin señal móvil** | **AAL2** |
| **Email OTP (vía `mail-relay` + Brevo)** | **USD 0.00 – USD 0.0005** | USD 0 *(free tier 300/día)* | USD en planes pagos | 2–10 s | **AAL2** *(depende de seguridad del buzón)* |
| **WhatsApp Cloud API Directa (Meta)** | **~USD 0.026** *(plantilla `AUTHENTICATION`)* | **USD 0** *(sin BSP)* | Billed in USD por Meta (sujeto a carga fiscal tarjeta/cuenta AR) | **> 98%**, 1–4 s | **AAL2** *(superior a SMS frente a SS7/SIM Swap)* |
| **SMS Transaccional (AWS SNS / Brevo SMS)** | **~USD 0.045 – USD 0.08** *(por segmento)* | USD 0 *(pay-as-you-go / prepago)* | USD | 85–95%, sujeto a filtros de carriers locales | **AAL2 restringido** *(riesgo SIM Swapping)* |
| **SMS CPaaS Tradicional (Twilio / Verify)** | **~USD 0.06 – USD 0.12+** *(Verify suma +USD 0.05)* | USD 0 – alquiler número | USD | 90–96% | **AAL2 restringido** |
| **SMS Agregador Local AR (en ARS)** | **~USD 0.025 – USD 0.045 eq.** *(en volumen)* | Suele requerir pack/abono | **ARS con factura local** *(sin recargos cambiarios)* | 92–97% rutas locales directas | **AAL2 restringido** |

### 2.2 Estrategia de Ahorro: Pirámide de Deflexión + Enrutamiento WhatsApp-First

La manera más económica de resolver 2FA multicanal se apoya en dos principios combinados:

```mermaid
flowchart TB
    P1["Nivel 1 (Objetivo >= 80% de logins): TOTP Google/Apple + Passkeys<br/>Costo: USD 0.00 | Mayor seguridad y UX"]
    P2["Nivel 2 (Recuperación / B2C sin app): Email OTP vía mail-relay<br/>Costo: USD 0.00 a 0.0005"]
    P3["Nivel 3 (Canal móvil primario): WhatsApp Cloud API Directa con Meta<br/>Costo: ~USD 0.026 por mensaje entregado (USD 0 fijo)"]
    P4["Nivel 4 (Fallback automático): SMS vía AWS SNS / Brevo<br/>Solo ante error de Meta o reenvío solicitado (&lt;= 90s)"]

    P1 --> P2 --> P3 --> P4
```

1. **Deflexión de canal:** promover **Passkeys** y **TOTP (Google Authenticator / Apple Passwords)** como método recomendado en el onboarding, y ajustar `second_factor_check_lifetime` (p. ej. `24h` en cuentas administrativas y `168h`–`720h` en usuarios finales B2C sobre dispositivo confiable) para evitar desafíos innecesarios en cada sesión.
2. **WhatsApp-First con SMS únicamente como fallback:** en Argentina, un mensaje `AUTHENTICATION` directo vía **Meta WhatsApp Cloud API** cuesta entre **la mitad y un cuarto** de un SMS internacional y ofrece mayor tasa de entrega que los operadores móviles tradicionales (Claro, Movistar, Personal). Al evitar intermediarios/BSPs con sobreprecio y disparar SMS únicamente si WhatsApp falla o el usuario pide reenvío, se reduce el gasto telefónico en un **60% a 75%**.

### 2.3 Simulación Financiera Mensual (Argentina `+54`)

Estimación comparativa del gasto mensual en mensajería según volumen de desafíos 2FA emitidos:

| Desafíos 2FA / Mes | Escenario A: 100% SMS CPaaS (~USD 0.08) | Escenario B: 100% WhatsApp vía BSP (~USD 0.045) | Escenario Recomendado eWapp *(80% TOTP/Passkeys/Email + 17% WhatsApp Meta + 3% SMS Fallback)* | Ahorro vs. SMS Puro |
| :---: | :---: | :---: | :---: | :---: |
| **1.000** | USD 80.00 / mes | USD 45.00 / mes | **~USD 6.37 / mes** | **~92%** |
| **10.000** | USD 800.00 / mes | USD 450.00 / mes | **~USD 63.70 / mes** | **~92%** |
| **50.000** | USD 4.000.00 / mes | USD 2.250.00 / mes | **~USD 318.50 / mes** | **~92%** |

> [!NOTE]
> Incluso en un escenario B2C extremo donde el **100% de los usuarios eligiera teléfono móvil** y ninguno usara Google/Apple Authenticator (85% entrega directa WhatsApp Meta + 15% fallback SMS a `USD 0.065`), el costo promedio ponderado por desafío es de **~USD 0.0318** (frente a `USD 0.08–0.12` de SMS puro/Verify, un ahorro directo de **60% a 73%**).

---

## 3. Alternativas de Arquitectura sobre ZITADEL v4

ZITADEL v4 no incluye un proveedor nativo denominado "WhatsApp", pero expone el factor **`SECOND_FACTOR_TYPE_OTP_SMS`** junto al proveedor genérico **`zitadel_sms_provider_http`** (Webhook HTTP). Cada vez que un usuario verifica su teléfono o enfrenta un desafío OTP, `zitadel-api` envía un `POST` JSON interno al endpoint configurado:

```json
{
  "contextInfo": {
    "eventType": "session.otp.sms.challenged",
    "provider": {
      "id": "123456789012345678",
      "description": "eWapp Smart OTP Router"
    },
    "recipientPhoneNumber": "+5491155550100"
  },
  "templateData": {
    "title": "ZITADEL - Verify OTP",
    "preHeader": "Verification Code",
    "subject": "Verification Code",
    "greeting": "Hola,",
    "text": "Tu código de verificación es 482913.",
    "buttonText": "Verify",
    "footerText": "eWapp Auth"
  }
}
```

Aprovechando este webhook interno, existen **4 alternativas arquitectónicas**:

### Alternativa A (Recomendada) — Sidecar Interno "Smart OTP Router" (Meta Cloud API Directa + Fallback SMS)

Reutiliza exactamente el mismo patrón arquitectónico que `mail-relay` (`docker-compose.yml`): un servicio Python interno en la red bridge `zitadel` (ya sea extendiendo `mail-relay` o desplegando un contenedor hermano `otp-relay` con `read_only: true`, `cap_drop: [ALL]`, `UID 1000`, sin dependencias pesadas).

```mermaid
sequenceDiagram
    participant U as Usuario (Login V2)
    participant API as zitadel-api (:8080)
    participant RELAY as Sidecar Interno (otp-relay / mail-relay)
    participant META as Meta WhatsApp Cloud API (:443)
    participant SMS as Proveedor SMS (AWS SNS / Brevo)

    U->>API: Solicita OTP móvil (+54911...)
    API->>RELAY: POST /hooks/zitadel-sms (Bearer interno + JSON)
    RELAY->>RELAY: Valida prefijo permitido, rate limit y budget diario
    RELAY->>RELAY: Normaliza teléfono AR (+549...) y revisa cache reintento (90s)
    alt Primer intento (WhatsApp-First)
        RELAY->>META: POST /messages (template AUTHENTICATION)
        alt Meta entrega OK (200)
            META-->>U: Mensaje WhatsApp con botón Copiar Código
            META-->>RELAY: 200 OK
        else Error Meta / Timeout > 3s
            RELAY->>SMS: Fallback automático SMS transaccional
            SMS-->>U: SMS con código OTP
        end
    else Reintento del mismo número dentro de 90s
        RELAY->>SMS: Envío directo por SMS (usuario no recibió WhatsApp)
        SMS-->>U: SMS con código OTP
    end
    RELAY-->>API: 200 OK
```

- **UI sin tocar código de Login V2:** Se configuran los *Custom Login Texts* en ZITADEL para mostrar al usuario la etiqueta *"Código por WhatsApp / SMS (si reenviás, se envía por SMS)"*, manteniendo intacta la imagen oficial `ghcr.io/zitadel/zitadel-login` y la compatibilidad total con `scripts/update.sh`.
- **Pros:** Costo fijo `USD 0`, costo variable mínimo del mercado, cero *vendor lock-in* entre proveedores, observabilidad unificada en Prometheus.
- **Contras:** Requiere verificación de negocio en Meta Business Manager (algunos días hábiles) y desarrollar/testear el adaptador HTTP en Python (~150–250 líneas con tests unitarios siguiendo el estándar de `mail-relay/tests/`).

### Alternativa B — Unificación Comercial 100% en Brevo (Email + WhatsApp + SMS)

Se conserva el mismo webhook HTTP interno (`zitadel_sms_provider_http` → sidecar), pero el sidecar delega tanto WhatsApp como SMS en la API de **Brevo**, unificando facturación y panel con el proveedor de correo ya integrado en `.env.example`.

- **Pros:** Un único proveedor, una sola API Key y créditos prepagos sin abono mensual; puesta en marcha más rápida que gestionar Meta + AWS por separado para volúmenes bajos (`< 5.000 OTPs/mes`).
- **Contras:** Brevo aplica margen comercial sobre los mensajes de WhatsApp y SMS respecto de la tarifa directa de Meta/AWS.

### Alternativa C — Conector Nativo Twilio (`zitadel_sms_provider_twilio`) o Twilio Verify

ZITADEL posee soporte nativo en HCL/API para Twilio SMS (`zitadel_sms_provider_twilio`) sin escribir ningún sidecar, o puede apuntarse `zitadel_sms_provider_http` a **Twilio Verify** (que orquesta WhatsApp + SMS + reputación antifraude).

- **Pros:** Menor esfuerzo de desarrollo inicial (`0` código si se usa solo SMS nativo) y excelente entregabilidad global.
- **Contras:** **Es la opción de mayor OPEX.** Twilio Verify suma `USD 0.05` por verificación exitosa *además* del costo del transporte (`~USD 0.076` total por WhatsApp y `~USD 0.10–0.15` por SMS en Argentina), con recargos impositivos sobre facturación en USD.

### Alternativa D — Fork de `zitadel-login` (Next.js) + Selección Explícita + Agregador Local en ARS

Se realiza un fork de `zitadel-login` para renderizar botones independientes en UI (*"Enviar por WhatsApp"* vs. *"Enviar por SMS"*), combinando Meta Cloud API directa con un agregador SMS argentino (ej. *SMS Masivos*, *LabsMobile*, *Chattigo*) con facturación local en pesos (`ARS`).

- **Pros:** UX explícita donde el usuario elige canal antes del envío y facturación local en ARS para el componente SMS.
- **Contras:** Alto costo de mantenimiento operativo: cada actualización de `ZITADEL_VERSION` en `scripts/update.sh` obliga a hacer *merge/rebase* del fork Next.js y compilar imágenes propias. **Solo se justifica si se supera el umbral de `> 50.000 OTPs/mes`**.

### Matriz Comparativa de Decisión

| Criterio | Alternativa A (Recomendada) | Alternativa B (Brevo All-in-One) | Alternativa C (Twilio / Verify) | Alternativa D (Fork UI + Local ARS) |
| :--- | :---: | :---: | :---: | :---: |
| **Costo por OTP (`+54`)** | **Muy Bajo (~USD 0.026 WA / 0.05 SMS)** | Bajo-Medio | Alto (USD 0.08–0.15) | Bajo en volumen alto |
| **Costo Fijo Mensual** | **USD 0** | **USD 0** | USD 0 | Abono pack agregador ARS |
| **Esfuerzo de Desarrollo** | Bajo-Medio (Sidecar Python) | Bajo (Sidecar Python) | Nulo / Muy Bajo | **Alto** (fork Next.js) |
| **Mantenimiento en Upgrades (`update.sh`)** | **Cero impacto en ZITADEL** | **Cero impacto en ZITADEL** | **Cero impacto** | **Alto** (rebases continuos) |
| **Lock-in de Proveedor** | **Ninguno** (abstraído en `.env`) | Medio (Brevo) | Alto (Twilio) | Medio |

---

## 4. Plan de Implementación por Etapas

### Etapa 1 — Consolidación Costo Cero (Google Authenticator, Apple Passwords, Passkeys y Email OTP)

- **Duración estimada:** 1 día.
- **Costo operativo:** `USD 0.00`.
- **Alcance técnico:**
  1. Mantener en `terraform/main.tf` (`zitadel_login_policy.ewapp`) `SECOND_FACTOR_TYPE_OTP`, `SECOND_FACTOR_TYPE_U2F`, `PASSWORDLESS_TYPE_ALLOWED` y `MULTI_FACTOR_TYPE_U2F_WITH_VERIFICATION`.
  2. Incorporar `"SECOND_FACTOR_TYPE_OTP_EMAIL"` a `second_factors` apalancando el sidecar `mail-relay` existente:
     ```hcl
     second_factors = [
       "SECOND_FACTOR_TYPE_OTP",       # Google Authenticator / Apple Passwords (TOTP)
       "SECOND_FACTOR_TYPE_U2F",       # Passkeys (Face ID / Touch ID / FIDO2)
       "SECOND_FACTOR_TYPE_OTP_EMAIL", # Respaldo gratuito vía mail-relay (Brevo)
     ]
     ```
  3. Ajustar `second_factor_check_lifetime` según perfil de riesgo organizacional: `24h` para organizaciones internas/administrativas y `168h`–`720h` para apps B2C de uso frecuente.
  4. Documentar en el onboarding de usuarios finales las instrucciones de 2 pasos para **Google Authenticator (Android/iOS)** y **App Contraseñas de Apple (escaneo directo con Cámara iOS)**.

### Etapa 2 — Canal WhatsApp OTP Directo con Meta vía Sidecar HTTP

- **Duración estimada:** 3 a 5 días (en paralelo al trámite de aprobación en Meta).
- **Requisitos previos en Meta Business Manager:**
  1. Verificar la entidad comercial de **eWapp** en Meta Business Manager.
  2. Dar de alta un número telefónico exclusivo para notificaciones transaccionales de `auth.ewapp.com.ar` en **WhatsApp Business Cloud API**.
  3. Generar un **System User Token** permanente con permiso `whatsapp_business_messaging`.
  4. Crear y aprobar una plantilla de categoría **`AUTHENTICATION`** en idioma `es_AR` con botón nativo *Copiar código* (sin texto promocional, para calificar en la tarifa de autenticación).
- **Cambios en la plataforma:**
  1. **Sidecar interno (`otp-relay` o extensión de `mail-relay`):** exponer un endpoint interno `POST /hooks/zitadel-sms` accesible únicamente en la red Docker `zitadel` (autenticado mediante token Bearer interno compartido entre ZITADEL y el sidecar):
     - Parsear `contextInfo.recipientPhoneNumber` y extraer el código numérico de `templateData.text`.
     - **Normalización Argentina (`+54` / `+549`):** normalizar el formato E.164 exigido por WhatsApp Cloud API para líneas móviles argentinas (consistencia del dígito `9` entre código de país `54` y código de área sin `0` ni `15`).
     - Invocar la Graph API de Meta (`https://graph.facebook.com/v21.0/${WHATSAPP_PHONE_NUMBER_ID}/messages`) con reintento acotado y timeout estricto (`<= 4s`).
     - Exponer métricas Prometheus (`ewapp_otp_requests_total`, `ewapp_otp_delivery_failures_total`, `ewapp_otp_latency_seconds`) en `/metrics`.
  2. **IaC en `terraform/`:** declarar el proveedor HTTP y habilitar el factor SMS en la política de login:
     ```hcl
     resource "zitadel_sms_provider_http" "ewapp_otp_router" {
       endpoint    = "http://otp-relay:8026/hooks/zitadel-sms"
       description = "eWapp Smart OTP Router (WhatsApp-First + SMS Fallback)"
       set_active  = true
     }
     ```
     Sumar `"SECOND_FACTOR_TYPE_OTP_SMS"` en `second_factors` y personalizar textos de UI (`zitadel_login_texts` o Consola) indicando *"Código por WhatsApp / SMS"*.

### Etapa 3 — Fallback Automático a SMS y Escudo Anti-Fraude Financiero

- **Duración estimada:** 2 a 3 días.
- **Lógica de Fallback Inteligente:**
  1. **Fallback por fallo técnico:** si Meta Cloud API devuelve error sincrónico (ej. número sin cuenta WhatsApp, error `131026` / `131047` o timeout), el sidecar dispara automáticamente el envío por el proveedor SMS configurado (`AWS SNS` o `Brevo SMS`) sin requerir intervención del usuario.
  2. **Fallback por reintento del usuario:** el sidecar mantiene una tabla TTL en memoria (p. ej. `90` segundos por hash del teléfono). Si el mismo teléfono vuelve a solicitar un código dentro de esa ventana, se interpreta que no recibió el mensaje por WhatsApp y se enruta **directamente a SMS**.
- **Variables `.env.example` recomendadas (con placeholders seguros para CI/Gitleaks):**
  ```bash
  # Enrutador OTP Móvil (Etapa 2/3)
  OTP_PRIMARY_CHANNEL=whatsapp_cloud       # whatsapp_cloud | sms | log
  OTP_FALLBACK_CHANNEL=aws_sns             # aws_sns | brevo_sms | none
  OTP_RETRY_FALLBACK_TTL_SECONDS=90
  OTP_INTERNAL_WEBHOOK_TOKEN=REPLACE_WITH_INTERNAL_WEBHOOK_TOKEN

  # Meta WhatsApp Business Cloud API
  WHATSAPP_PHONE_NUMBER_ID=REPLACE_WITH_PHONE_NUMBER_ID
  WHATSAPP_SYSTEM_USER_TOKEN=REPLACE_WITH_META_SYSTEM_USER_TOKEN
  WHATSAPP_AUTH_TEMPLATE_NAME=ewapp_auth_otp
  WHATSAPP_AUTH_TEMPLATE_LANG=es_AR

  # Escudo Anti-Fraude (SMS/WhatsApp Pumping)
  OTP_ALLOWED_COUNTRY_PREFIXES=+54,+598,+56
  OTP_MAX_PER_PHONE_15M=3
  OTP_DAILY_BUDGET_USD_CAP=15.00
  ```
- **Alertas en `observability/alerts.yml`:**
  - `OtpRelayDown`: target de scrape caído por > 1 minuto.
  - `OtpHighFallbackRate`: tasa de conmutación a SMS > `25%` en 15 minutos (indica problema en plantilla/cuenta Meta).
  - `OtpPumpingAnomaly`: volumen horario > 3x la línea base o activación del `OTP_DAILY_BUDGET_USD_CAP`.

### Etapa 4 — Segmentación Multi-Tenant por Plan de Licencia y Escala Local

- **Aprovechamiento del modelo multi-tenant (`terraform/main.tf`):**
  Como cada cliente B2B / tercero licenciado opera dentro de su propia organización (`zitadel_org.licensed` + `zitadel_project_grant.licensed`), la política de autenticación se segmenta por tier comercial:
  - **Organizaciones Plan Base / Starter:** `zitadel_login_policy` restringida a **TOTP (Google/Apple) + Passkeys + Email OTP** (`USD 0.00` de costo variable para eWapp).
  - **Organizaciones Plan Pro / Enterprise (o productos B2C masivos):** habilitan `SECOND_FACTOR_TYPE_OTP_SMS` (WhatsApp + Fallback SMS) cubierto por el margen del abono.
- **Scale Trigger de Volumen Local:**
  Si el tráfico efectivo de **SMS de fallback** en Argentina supera los `20.000–50.000` mensajes/mes, se agrega un adaptador en el sidecar hacia un agregador local con facturación en `ARS` cambiando únicamente `OTP_FALLBACK_CHANNEL` en `.env`, sin modificar ZITADEL ni Terraform.

---

## 5. Controles de Seguridad, Privacidad y Cumplimiento

1. **Aislamiento de Red del Webhook (`zitadel-api` → Sidecar):**
   - El endpoint `/hooks/zitadel-sms` escucha exclusivamente dentro de la red interna Docker `zitadel`.
   - Host Nginx y Traefik **no deben enrutar** ese puerto hacia el exterior.
   - El sidecar exige `Authorization: Bearer <OTP_INTERNAL_WEBHOOK_TOKEN>` en todas las invocaciones entrantes y corre endurecido (`read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, usuario no privilegiado `1000:1000`).
2. **Protección contra *SMS / WhatsApp Pumping (Toll Fraud)*:**
   - **Lista blanca estricta de prefijos:** rechazar con `403` cualquier destino fuera de `OTP_ALLOWED_COUNTRY_PREFIXES` (evita ataques a numeración satelital o prefijos internacionales de tarifa premium).
   - **Rate limit por destino:** máximo `3` OTPs por número cada `15` minutos en el sidecar, complementando el rate limit de Host Nginx (`20r/m` en sesiones) y el bloqueo `max_otp_attempts = 5` de ZITADEL (`zitadel_lockout_policy.ewapp`).
   - **Circuit Breaker de Presupuesto:** corte automático (o degradación exclusiva a Email OTP / TOTP) si el gasto estimado diario alcanza `OTP_DAILY_BUDGET_USD_CAP`.
3. **Privacidad de Datos y Logs (Ley 25.326):**
   - Prohibido registrar códigos OTP o cuerpos completos de mensajes en logs (`OTP_LOG_BODY=false`).
   - Enmascarar teléfonos en logs y métricas (`+54911****0100`; nunca usar el número completo como etiqueta de Prometheus para evitar alta cardinalidad y fuga de PII).
4. **Restricción para Cuentas Privilegiadas (`IAM_OWNER` / `ORG_OWNER`):**
   - Las cuentas administrativas de la plataforma y de organizaciones licenciadas **no deben depender de SMS** (vulnerable a *SIM Swapping* e interceptación SS7); deben enrolar **Passkeys (FIDO2 / Face ID / Touch ID)** y/o **TOTP (Google Authenticator / Apple Passwords)** conforme a **NIST SP 800-63B (AAL2/AAL3)**.
