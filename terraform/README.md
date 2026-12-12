# ZITADEL Configuration as Code (Terraform)

Manage eWapp's ZITADEL organization, password/lockout policies, projects, roles, and OIDC applications declaratively so staging and production stay consistent.

## Prerequisites

1. Install [Terraform](https://developer.hashicorp.com/terraform/install) `>= 1.6`.
2. In the ZITADEL Console, create a **Service User** (e.g., `terraform-admin`), assign it **IAM Owner** (or Organization Owner), and generate a **JSON Key** (JWT profile).
3. Save the key outside git under `../secrets/zitadel-terraform-sa.json` with `chmod 600`.

## Usage

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your domain, key path, and callback URIs
terraform init
terraform plan
terraform apply
```

> **Note:** `terraform.tfvars`, `*.tfstate*`, and `.terraform/` are gitignored. For multi-operator teams, configure a remote encrypted backend (e.g. S3/GCS) in `versions.tf`.
