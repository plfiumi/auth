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
