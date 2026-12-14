# ZITADEL Configuration as Code (Terraform)

Manage eWapp's ZITADEL organization, login/MFA/password/lockout policies, projects (with strict grant/role enforcement), roles, OIDC applications, and multi-tenant **Project Grants** for licensed third-party/B2B organizations declaratively so staging and production stay consistent.

## Managed Resources

- `zitadel_org.ewapp`: Primary eWapp Core organization.
- `zitadel_login_policy.ewapp`: Enables Passkeys/WebAuthn (`PASSWORDLESS_TYPE_ALLOWED`), TOTP/U2F second factors, `force_mfa_local_only = true`, domain discovery, and anti-enumeration (`ignore_unknown_usernames = true`).
- `zitadel_password_complexity_policy.ewapp` & `zitadel_lockout_policy.ewapp`: Min 12 chars (4 classes) and 5-attempt lockout.
- `zitadel_project.ewapp`: Enforces `has_project_check = true` and `project_role_check = true` by default so unlicensed users cannot authenticate.
- `zitadel_project_role` (`admin`, `user`) & `zitadel_application_oidc.web`: Production PKCE OIDC app (`dev_mode = false`, JWT role assertions).
- `zitadel_org.licensed` & `zitadel_project_grant.licensed`: Declarative multi-tenant licensing for B2B customers / third-party organizations via `var.licensed_orgs`.
- `zitadel_email_provider_smtp.mail_relay` *(optional, enabled with `manage_email_provider = true`)*: Configures ZITADEL's active SMTP provider to route outgoing emails through the internal `mail-relay` sidecar (`mail-relay:2525`), whose upstream backend (`brevo`, `brevo-smtp`, `smtp`, `log`) is controlled via `MAIL_PROVIDER` in `.env`.

## Prerequisites

1. Install [Terraform](https://developer.hashicorp.com/terraform/install) `>= 1.6`.
2. In the ZITADEL Console, create a **Service User** (e.g., `terraform-admin`), assign it **IAM Owner** (or Organization Owner), and generate a **JSON Key** (JWT profile).
3. Save the key outside git under `../secrets/zitadel-terraform-sa.json` with `chmod 600`.

## Usage

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your domain, key path, callback URIs, and licensed_orgs
terraform init
terraform fmt -check -recursive
terraform validate
terraform plan
terraform apply
```

> **Note:** `terraform.tfvars`, `*.tfstate*`, and `.terraform/` are gitignored. For multi-operator production teams, uncomment and configure the encrypted remote `s3` backend block in `versions.tf`.
