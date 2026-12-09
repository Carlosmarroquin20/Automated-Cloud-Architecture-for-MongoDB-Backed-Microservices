# Kubernetes platform on kind (Terraform)

Two Terraform roots that create a local Kubernetes cluster and deploy the
platform on it, with the same plan, apply, re-plan, and destroy lifecycle as the
AWS stacks. Design and rejected alternatives: ADR-0038.

| Root | Provider | What it manages |
|------|----------|-----------------|
| `cluster` | `tehcyx/kind` | A single-node kind cluster from a node image pinned by digest; writes its kubeconfig |
| `platform` | `hashicorp/helm`, `hashicorp/kubernetes` | metrics-server (Helm chart, image pinned by digest), the admission policies (`k8s/policies`), and the `dev` overlay (`k8s/overlays/dev`) |

The roots are separate because the Kubernetes and Helm providers need the
cluster's address when they are configured, before any resource exists. Both
keep a local state: the cluster lives as long as the machine or job that created
it.

The platform root reads the manifests Kustomize renders, so this stack and the
deployment verification in CI (ADR-0015) deploy the same objects. Objects are
applied in order: admission policies, namespaces, then everything else, and the
Deployments and StatefulSets last, each waiting for its rollout. An apply
therefore returns once the platform is running.

## Running it

```bash
make platform                    # build the images, deploy, verify, destroy
KEEP_PLATFORM=1 make platform    # leave the cluster running afterwards
```

`scripts/platform-deploy.sh` creates the cluster, imports the service images
(`mongodb-microservice-{backend,frontend,audit}:latest`) into the node, applies
both roots, and requires that:

- both roots re-plan with no changes;
- metrics-server reports node metrics, and the backend's HorizontalPodAutoscaler
  reads CPU utilization;
- the end-to-end smoke test (`scripts/smoke-test.sh`) passes through the
  frontend;
- drift is told apart from ownership (ADR-0039): the backend scaled outside
  Terraform, as its autoscaler would, plans clean, while a ConfigMap edited
  with `kubectl` is planned as an update of exactly that object and restored by
  applying the plan.

It then destroys the platform, then the cluster, and checks that the node
container is gone. It needs Docker, Terraform 1.11 or later, `kubectl`, `curl`,
and `jq`; state, kubeconfig, and rendered manifests go to `PLATFORM_DIR` (a
temporary directory by default). CI runs it in the `Platform on kind (Terraform)`
job of the `Infrastructure` workflow on every pull request that changes the
Terraform, its scripts, or the manifests.

## Notes

- The kubeconfig holds an administrator credential for the cluster. It is
  written outside the repository and the API server listens on the loopback
  interface only.
- metrics-server runs with `--kubelet-insecure-tls` because kind's kubelets
  serve self-signed certificates. The flag belongs to this local platform only.
- A `kubernetes_manifest` resource needs the API server to plan, so the platform
  root is validated offline and planned only against a running cluster.
- Fields absent from a manifest are not compared. A workload scaled by a
  HorizontalPodAutoscaler therefore declares no `spec.replicas`, and a
  precondition refuses one that does: the declared count would be reported as
  drift whenever the autoscaler scales and restored on every apply.
- The manifests force field-manager conflicts: a field changed with `kubectl`
  belongs to another field manager, and server-side apply would otherwise
  refuse the plan that reverts it. Only declared fields are taken back.
- The `Drift` workflow runs this script daily as well.
