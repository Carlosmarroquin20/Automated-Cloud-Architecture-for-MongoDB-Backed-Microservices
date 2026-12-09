output "namespaces" {
  description = "Namespaces the platform created."
  value       = sort([for k in local.namespace_keys : local.platform[k].metadata.name])
}

output "workloads" {
  description = "Deployments and StatefulSets, as kind/namespace/name, each rolled out."
  value       = sort(local.workload_keys)
}

output "managed_objects" {
  description = "Number of Kubernetes objects this root manages, metrics-server excluded."
  value       = length(local.policies) + length(local.platform)
}

output "metrics_server_status" {
  description = "Status of the metrics-server Helm release."
  value       = helm_release.metrics_server.status
}
