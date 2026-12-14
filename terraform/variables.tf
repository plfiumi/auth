variable "zitadel_domain" {
  description = "External ZITADEL hostname (without scheme)."
  type        = string
  default     = "auth.ewapp.com.ar"
}

variable "zitadel_port" {
  description = "External ZITADEL port."
  type        = string
  default     = "443"
}

variable "zitadel_insecure" {
  description = "Set true only for local non-TLS testing."
  type        = bool
  default     = false
}

variable "zitadel_jwt_profile_file" {
  description = "Path to the ZITADEL Terraform service-user JWT JSON key file (kept outside git)."
  type        = string
  sensitive   = true
}

variable "org_name" {
  description = "Primary ZITADEL Organization name."
  type        = string
  default     = "eWapp"
}

variable "project_name" {
  description = "Primary ZITADEL Project name."
  type        = string
  default     = "eWapp Platform"
}

variable "has_project_check" {
  description = "Require users/organizations to hold a grant on the project before authenticating (AUD-009)."
  type        = bool
  default     = true
}

variable "project_role_check" {
  description = "Require users to hold at least one role on the project before authenticating (AUD-009)."
  type        = bool
  default     = true
}

variable "allow_self_registration" {
  description = "Allow public self-registration in the primary organization."
  type        = bool
  default     = false
}

variable "force_mfa" {
  description = "Require MFA for all users (including federated IdP users)."
  type        = bool
  default     = false
}

variable "force_mfa_local_only" {
  description = "Require MFA for all local password-based logins while allowing IdP-enforced MFA for federated users."
  type        = bool
  default     = true
}

variable "default_redirect_uri" {
  description = "Fallback redirect URI when login starts without explicit application context."
  type        = string
  default     = "https://app.ewapp.com.ar/"
}

variable "web_app_name" {
  description = "OIDC application display name."
  type        = string
  default     = "eWapp Web"
}

variable "oidc_redirect_uris" {
  description = "Allowed OIDC callback URLs for the web application."
  type        = list(string)
}

variable "oidc_post_logout_redirect_uris" {
  description = "Allowed OIDC post-logout redirect URLs."
  type        = list(string)
}

variable "licensed_orgs" {
  description = "Map of third-party / B2B customer organizations granted licensed access to the primary project."
  type = map(object({
    name      = string
    role_keys = list(string)
  }))
  default = {}
}

variable "manage_email_provider" {
  description = "Manage ZITADEL instance SMTP email provider pointing to the internal mail-relay sidecar."
  type        = bool
  default     = false
}

variable "mail_relay_host" {
  description = "Internal mail-relay host:port reachable from zitadel-api."
  type        = string
  default     = "mail-relay:2525"
}

variable "mail_relay_tls" {
  description = "Enable TLS between zitadel-api and mail-relay (false on internal Docker bridge network)."
  type        = bool
  default     = false
}

variable "mail_sender_address" {
  description = "Verified sender email address used for ZITADEL notifications."
  type        = string
  default     = "auth@ewapp.com.ar"
}

variable "mail_sender_name" {
  description = "Display name used for outgoing ZITADEL notifications."
  type        = string
  default     = "eWapp Auth"
}

variable "mail_reply_to_address" {
  description = "Optional Reply-To email address for outgoing ZITADEL notifications."
  type        = string
  default     = ""
}

variable "mail_relay_user" {
  description = "Optional internal SMTP auth username (must match MAIL_RELAY_AUTH_USER if enabled)."
  type        = string
  default     = null
}

variable "mail_relay_password" {
  description = "Optional internal SMTP auth password (must match MAIL_RELAY_AUTH_PASSWORD if enabled)."
  type        = string
  sensitive   = true
  default     = null
}
