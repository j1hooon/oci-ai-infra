# Terraform 및 OCI Provider 버전 고정 (AGENTS.md 3장, oci-gotchas.md 11장)
# init 후 생성되는 infra/.terraform.lock.hcl 도 함께 커밋한다.
terraform {
  required_version = ">= 1.5, < 2.0"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 9.15.0"
    }
  }
}

provider "oci" {
  tenancy_ocid     = var.tenancy_ocid
  user_ocid        = var.user_ocid
  fingerprint      = var.fingerprint
  private_key_path = pathexpand(var.private_key_path)
  region           = var.region
}
