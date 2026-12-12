terraform {
  required_version = ">= 1.6.0"

  required_providers {
    zitadel = {
      source  = "zitadel/zitadel"
      version = "~> 2.0"
    }
  }

  # Production multi-operator recommendation (AUD-009):
  # Uncomment and configure an encrypted remote backend with state locking (S3/R2/GCS).
  #
  # backend "s3" {
  #   bucket       = "ewapp-terraform-state"
  #   key          = "identity/prod/terraform.tfstate"
  #   region       = "us-east-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "zitadel" {
  domain           = var.zitadel_domain
  insecure         = var.zitadel_insecure
  port             = var.zitadel_port
  jwt_profile_file = var.zitadel_jwt_profile_file
}
