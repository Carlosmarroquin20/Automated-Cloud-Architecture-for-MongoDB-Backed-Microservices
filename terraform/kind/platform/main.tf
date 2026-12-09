# The platform on a cluster: metrics-server from its Helm chart, the admission
# policies, and the dev overlay, each object managed as a Terraform resource.
#
# The manifests stay the single source of truth: Kustomize renders them, as it
# does for every other deployment path, and this root decodes the rendered
# documents rather than restating them in HCL.

# Without metrics-server the backend's HorizontalPodAutoscaler has no CPU
# readings and never scales. kind's kubelets serve self-signed certificates,
# which the server is told to accept; that flag is specific to local clusters.
resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version
  namespace  = "kube-system"
  timeout    = 300

  values = [yamlencode({
    image = { tag = var.metrics_server_image_tag }
    args  = ["--kubelet-insecure-tls"]
  })]
}

locals {
  policy_documents   = provider::kubernetes::manifest_decode_multi(file(var.policies_manifest_path))
  platform_documents = provider::kubernetes::manifest_decode_multi(file(var.platform_manifest_path))

  # Keys read like kubectl's kind/namespace/name, so plans name each object.
  policies = { for d in local.policy_documents : "${d.kind}/${d.metadata.name}" => d }
  platform = {
    for d in local.platform_documents :
    join("/", compact([d.kind, try(d.metadata.namespace, ""), d.metadata.name])) => d
  }

  workload_kinds = ["Deployment", "StatefulSet"]

  # Namespaces first, then everything workloads depend on (configuration,
  # Secrets, Services, NetworkPolicies, disruption budgets, the autoscaler),
  # then the workloads. The decoded documents differ in type, so for_each runs
  # over their keys.
  namespace_keys = [for k, d in local.platform : k if d.kind == "Namespace"]
  workload_keys  = [for k, d in local.platform : k if contains(local.workload_kinds, d.kind)]
  object_keys = [
    for k, d in local.platform : k
    if d.kind != "Namespace" && !contains(local.workload_kinds, d.kind)
  ]

  # Workloads whose replica count a HorizontalPodAutoscaler owns.
  autoscaled_keys = [
    for d in local.platform_documents :
    join("/", compact([d.spec.scaleTargetRef.kind, try(d.metadata.namespace, ""), d.spec.scaleTargetRef.name]))
    if d.kind == "HorizontalPodAutoscaler"
  ]
}

# Terraform owns every field its manifests declare. A field changed with kubectl
# (kubectl patch, edit, or apply) is recorded by the API server under another
# field manager, and server-side apply then refuses to take it back; forcing
# conflicts lets a plan that reverts drift apply (ADR-0039). Fields a controller
# owns, such as an autoscaled replica count, are not declared, so forcing never
# reaches them.
#
# The policies are admitted before any workload, so every Pod the platform
# creates passes through them.
resource "kubernetes_manifest" "policy" {
  for_each = toset(keys(local.policies))

  manifest = local.policies[each.key]

  field_manager {
    force_conflicts = true
  }
}

resource "kubernetes_manifest" "namespace" {
  for_each = toset(local.namespace_keys)

  manifest = local.platform[each.key]

  field_manager {
    force_conflicts = true
  }

  depends_on = [kubernetes_manifest.policy]
}

resource "kubernetes_manifest" "object" {
  for_each = toset(local.object_keys)

  manifest = local.platform[each.key]

  field_manager {
    force_conflicts = true
  }

  depends_on = [kubernetes_manifest.namespace]
}

# An apply completes only once every workload has rolled out, as
# `kubectl rollout status` reports it; a crash-looping Pod fails the apply.
resource "kubernetes_manifest" "workload" {
  for_each = toset(local.workload_keys)

  manifest = local.platform[each.key]

  field_manager {
    force_conflicts = true
  }

  wait {
    rollout = true
  }

  # Fields absent from a manifest are not compared, so an autoscaled workload
  # that omits spec.replicas leaves scaling to its autoscaler. Declaring it
  # would make every plan report the autoscaler's decisions as drift and every
  # apply undo them (ADR-0039).
  lifecycle {
    precondition {
      condition     = !(contains(local.autoscaled_keys, each.key) && can(local.platform[each.key].spec.replicas))
      error_message = "${each.key} is scaled by a HorizontalPodAutoscaler and must not declare spec.replicas."
    }
  }

  timeouts {
    create = var.rollout_timeout
    update = var.rollout_timeout
    delete = var.rollout_timeout
  }

  depends_on = [kubernetes_manifest.object, helm_release.metrics_server]
}
