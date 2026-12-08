# Both providers read the kubeconfig the cluster root wrote. Nothing here is
# specific to kind: pointed at another cluster's kubeconfig and context, the
# same root deploys the platform there.
provider "kubernetes" {
  config_path    = var.kubeconfig_path
  config_context = var.kube_context
}

provider "helm" {
  kubernetes = {
    config_path    = var.kubeconfig_path
    config_context = var.kube_context
  }
}
