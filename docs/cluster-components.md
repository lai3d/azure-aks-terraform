# What runs in the cluster

**English** | [简体中文](cluster-components.zh-CN.md)

What each system pod you see in `kubectl get pods -A` does, and which Terraform setting controls it. Everything here is managed by AKS — don't patch or Helm-install these yourself.

| Pod(s) | Namespace | Purpose | Controlled by |
|---|---|---|---|
| `gatekeeper-*`, `azure-policy*` | `gatekeeper-system`, `kube-system` | Azure Policy add-on (OPA Gatekeeper) | `azure_policy_enabled` |
| `ama-logs*` | `kube-system` | Container Insights log/metric agent | `monitoring_enabled` |
| `azure-wi-webhook-controller-manager` | `kube-system` | Workload Identity webhook | `workload_identity_enabled` (always on here) |
| `cilium`, `cilium-operator` | `kube-system` | Network dataplane + NetworkPolicy | `network_data_plane = "cilium"` |
| `azure-cns` | `kube-system` | Pod IP address management | `network_plugin = "azure"` (overlay) |
| `azure-ip-masq-agent` | `kube-system` | SNAT rules for pod egress | network plugin |
| `konnectivity-agent`, `konnectivity-agent-autoscaler` | `kube-system` | Control plane → node tunnel | always on |
| `cloud-node-manager` | `kube-system` | Azure ↔ Node metadata | always on |
| `coredns`, `coredns-autoscaler` | `kube-system` | Cluster DNS | always on |
| `metrics-server` | `kube-system` | `kubectl top`, HPA | always on |
| `csi-azuredisk-node`, `csi-azurefile-node` | `kube-system` | Storage drivers — see [storage.md](storage.md) | always on |

---

## Gatekeeper / Azure Policy (optional)

Admission controller that checks every create/update request against policy rules, and audits existing resources.

- `azure-policy` / `azure-policy-webhook` sync policies assigned in Azure into Gatekeeper constraints and report compliance back to the Azure Portal.
- `gatekeeper-controller` (2 replicas) is the admission webhook; `gatekeeper-audit` periodically scans existing objects.
- Subscriptions often have a default security baseline (Defender for Cloud) assigned, which shows up as ~16 constraint templates in **dryrun** (audit-only) mode — they don't block deployments unless the Azure policy effect is changed to `Deny`.
- Cost: ~10m CPU / ~200Mi memory actual. Worth keeping for production; optional for a personal lab cluster.

## ama-logs — Container Insights (optional)

Azure Monitor Agent shipping data to the Log Analytics workspace.

| Pod | Kind | Collects |
|---|---|---|
| `ama-logs-xxxxx` | DaemonSet (per node) | Container stdout/stderr, container & node CPU/memory, Kubernetes events |
| `ama-logs-rs-*` | Deployment (one per cluster) | Cluster inventory (nodes, pods, workloads), cluster-wide Prometheus metrics |

- Enables the **Insights** blade in the portal, KQL queries (`ContainerLogV2`), and alerts.
- Resource requests are ~150m CPU + 550Mi memory **per pod** — significant on small nodes.
- Log Analytics bills **per GB ingested**; with chatty apps this can exceed the node cost.
- Turning it off also deletes the workspace (soft-deleted for 14 days).
- AKS creates a `ContainerInsights(<workspace>)` solution resource (`Microsoft.OperationsManagement/solutions`) in the resource group that Terraform doesn't manage and that is **not removed** when monitoring is turned off. `terraform destroy` then fails with "the Resource Group still contains Resources". Delete it and re-run destroy:

  ```bash
  az resource list -g <prefix>-aks-rg -o table
  az resource delete --ids "$(az resource list -g <prefix>-aks-rg --resource-type Microsoft.OperationsManagement/solutions --query '[].id' -o tsv)"
  ```

## Workload Identity webhook

Lets pods access Azure resources (Key Vault, Storage, SQL…) with **no secrets**: a Kubernetes service-account token is exchanged for an Entra ID token via the cluster's OIDC issuer (`terraform output oidc_issuer_url`).

When a pod has label `azure.workload.identity/use: "true"` and its ServiceAccount has annotation `azure.workload.identity/client-id: <client-id>`, the webhook injects `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_AUTHORITY_HOST` and a projected token volume. `DefaultAzureCredential` in the Azure SDKs picks them up.

To use it you still need, on the Azure side: a user-assigned managed identity with the right role, and a **federated identity credential** on it with issuer = OIDC issuer URL and subject = `system:serviceaccount:<namespace>:<sa-name>`.

A restart or two right after cluster creation is normal (webhook certs / API server not ready yet).

## Cilium

eBPF-based network dataplane ("Azure CNI Powered by Cilium").

- **Replaces kube-proxy** — there is no `kube-proxy` DaemonSet; ClusterIP / NodePort / LoadBalancer services are implemented in eBPF.
- **Enforces NetworkPolicy**, plus `CiliumNetworkPolicy` (L7 HTTP rules, FQDN egress rules).
- Identity-based security: policies follow pod labels, not IPs.
- Hubble (flow visibility) and WireGuard encryption are part of the paid **Advanced Container Networking Services** and are off by default.

## azure-cns

Container Networking Service — the IPAM for Azure CNI.

- In overlay mode the control plane gives each node a `/24` from `pod_cidr` (via the `NodeNetworkConfig` CRD); `azure-cns` hands out and reclaims pod IPs from it.
- Pod IPs (`192.168.0.0/16`) **don't consume VNet subnet addresses** — the subnet only needs room for nodes.
- `/24` per node ≈ 250 pods per node; a `/16` pod CIDR ≈ 256 nodes max.
- Failure symptom: new pods stuck in `ContainerCreating` with IP allocation errors.

**Division of labour:** azure-cns decides *which IP a pod gets*; Cilium decides *how its traffic flows*.

## azure-ip-masq-agent

Decides which pod egress traffic is SNATed to the node IP. Default config here:

```yaml
NonMasqueradeCIDRs: [192.168.0.0/16]   # pod-to-pod: keep pod IP
MasqLinkLocal: true                    # 169.254.x.x (e.g. IMDS): SNAT
```

| Destination | SNAT? | Source IP seen |
|---|---|---|
| Other pods | No | Pod IP |
| VNet resources (`10.10.x.x`) | Yes | Node IP |
| Internet | Yes | Node IP → load balancer outbound public IP |

To let peered/on-prem networks see real pod IPs, create ConfigMap `kube-system/azure-ip-masq-agent-config` with extra `nonMasqueradeCIDRs` (they also need a route back to the pod CIDR).

## konnectivity-agent

Reverse tunnel from nodes to the control plane. The AKS API server lives in a Microsoft-managed subscription and cannot reach into your VNet, so agents dial *out* and keep a long-lived tunnel open. Everything where the API server calls into the cluster goes through it:

`kubectl logs` / `exec` / `attach` / `port-forward`, `kubectl top` and HPA (metrics-server), admission webhooks, aggregated APIs.

Symptom when broken: `kubectl get` works but `logs`/`exec`/`top` time out, or webhook calls fail.

**konnectivity-agent-autoscaler** (cluster-proportional-autoscaler) scales the agents by node count only: 1–99 nodes → 2, 100 → 3, 250 → 4, 500 → 5, … 5000 → 10.

## cloud-node-manager

Node-side half of the Azure cloud provider. The other half, cloud-controller-manager, runs in the managed control plane (load balancers, routes, removing nodes whose VMs are gone).

On each node it fills in:

| Field | Example | Used for |
|---|---|---|
| `spec.providerID` | `azure:///subscriptions/<sub>/resourceGroups/<prefix>-aks-nodes-rg/.../virtualMachineScaleSets/<vmss>/virtualMachines/0` | Autoscaler, LB backend pools |
| `topology.kubernetes.io/region` / `zone` | `southeastasia` / `0` | Scheduling, disk zone affinity, topology spread |
| `node.kubernetes.io/instance-type` | `Standard_D2s_v6` | `nodeSelector` |
| `status.addresses` | `InternalIP=10.10.0.4` | Node IP |

`zone = 0` means the node pool is **not zonal** (no `zones` set in Terraform). Adding `zones = ["1","2","3"]` to the node pool spreads nodes across availability zones but rotates the pool.

## CoreDNS + coredns-autoscaler

CoreDNS resolves in-cluster names (`svc.cluster.local`) and forwards the rest. `coredns-autoscaler` (cluster-proportional-autoscaler) sizes it by cluster size, taking the larger of:

- nodes: 1–7 → 2, 8 → 3, 16 → 4, 32 → 5
- cores: 1 → 2, 512 → 3, 1024 → 4, 2048 → 5

Minimum 2 for HA. Unlike HPA it ignores CPU usage. For heavy DNS load, consider NodeLocal DNSCache rather than tuning the ladder.

## metrics-server

Scrapes CPU/memory from each kubelet every ~15s and serves the latest values via the `metrics.k8s.io` API. Used by `kubectl top`, HPA and VPA.

- Holds **only current values** — no history, no dashboards, no alerts (that's Container Insights or Prometheus/Grafana). Disabling `monitoring_enabled` does not affect it.
- 2 replicas for HA; each pod has a `metrics-server-vpa` sidecar (addon-resizer) that scales metrics-server's own requests with cluster size.

## CSI storage drivers

`csi-azuredisk-node` and `csi-azurefile-node` — see [storage.md](storage.md).
