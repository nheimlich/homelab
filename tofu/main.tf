terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
  backend "local" {
    path = "./.ic_state/homelab/terraform.tfstate"
  }
}

module "github" {
  source = "./github/"
}

module "gcp" {
  source = "./gcp"
  providers = {
    google.bootstrap = google
  }
}

provider "google" {}

provider "github" {}

output "gcp_project_id" {
  value = module.gcp.project_id
}

output "gcp_oidc_issuer" {
  value = module.gcp.oidc_issuer
}

output "gcp_workload_identity_provider" {
  value = module.gcp.workload_identity_provider
}
