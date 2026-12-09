variable "kubeconfig_path" {
  description = "Kubeconfig of the target cluster, as written by the cluster root."
  type        = string
}

variable "kube_context" {
  description = "Kubeconfig context of the target cluster."
  type        = string
}

variable "policies_manifest_path" {
  description = "Rendered admission policies (kubectl kustomize k8s/policies), applied before any workload."
  type        = string
}

variable "platform_manifest_path" {
  description = "Rendered platform (kubectl kustomize k8s/overlays/dev)."
  type        = string
}

variable "metrics_server_chart_version" {
  description = "Version of the metrics-server Helm chart."
  type        = string
  default     = "3.14.0"
}

# The chart's own application version, pinned by digest; the chart renders the
# repository and this tag into one reference.
variable "metrics_server_image_tag" {
  description = "metrics-server image tag, pinned by digest."
  type        = string
  default     = "v0.9.0@sha256:d9862115e7c7881280d3d75ca26bda8ffc0fc213315979575bf23ce9826205c0"

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.metrics_server_image_tag))
    error_message = "metrics_server_image_tag must be pinned by digest."
  }
}

variable "rollout_timeout" {
  description = "How long a Deployment or StatefulSet may take to roll out."
  type        = string
  default     = "5m"
}
