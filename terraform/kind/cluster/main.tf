# A single-node kind cluster: Kubernetes in a Docker container on the runner or
# a workstation, with nothing billed and nothing reachable from outside.
#
# The cluster is its own root, applied before the platform root (ADR-0038):
# the Kubernetes and Helm providers read their connection settings when they
# are configured, which happens before any resource in the same run exists, so
# a cluster and the workloads on it cannot share one plan.

resource "kind_cluster" "this" {
  name            = var.cluster_name
  node_image      = var.node_image
  kubeconfig_path = var.kubeconfig_path
  wait_for_ready  = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
    }
  }
}
