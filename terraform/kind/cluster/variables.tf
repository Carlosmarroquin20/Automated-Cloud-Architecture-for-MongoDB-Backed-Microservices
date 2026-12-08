variable "cluster_name" {
  description = "Name of the kind cluster; its node container is <name>-control-plane."
  type        = string
  default     = "platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,30}$", var.cluster_name))
    error_message = "cluster_name must be up to 31 lowercase letters, digits, or hyphens, starting with a letter."
  }
}

# The default image of the kind release the provider embeds (kind v0.33.0),
# pinned by digest so every run boots the same node.
variable "node_image" {
  description = "Node image, pinned by digest."
  type        = string
  default     = "kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.node_image))
    error_message = "node_image must be pinned by digest."
  }
}

variable "kubeconfig_path" {
  description = "File the cluster's kubeconfig is written to. It holds an administrator credential for the cluster."
  type        = string
}
