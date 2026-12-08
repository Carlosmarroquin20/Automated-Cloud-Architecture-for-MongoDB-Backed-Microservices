# Applied after terraform/kind/cluster, against the cluster it created
# (ADR-0038). State stays local, like the cluster's; the path is given at init
# time. The Kubernetes provider's manifest_decode_multi function needs
# Terraform 1.8 or later, below the 1.11 floor every stack here shares.
terraform {
  required_version = ">= 1.11.0, < 2.0.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.6.0"
    }
  }

  backend "local" {}
}
