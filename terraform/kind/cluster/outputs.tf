output "kubeconfig_path" {
  description = "Kubeconfig file for the platform root and for kubectl."
  value       = kind_cluster.this.kubeconfig_path
}

output "context_name" {
  description = "Kubeconfig context of the cluster."
  value       = kind_cluster.this.context_name
}

output "endpoint" {
  description = "API server endpoint, bound to the loopback interface."
  value       = kind_cluster.this.endpoint
}

output "node_container" {
  description = "Docker container of the single node, where locally built images are imported."
  value       = "${kind_cluster.this.name}-control-plane"
}
