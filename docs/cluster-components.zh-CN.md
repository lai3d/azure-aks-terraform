# 集群里运行的组件

[English](cluster-components.md) | **简体中文**

`kubectl get pods -A` 里看到的各个系统 pod 是干什么的，以及由哪个 Terraform 配置控制。这些组件都由 AKS 托管，不要自己修改或用 Helm 再装一套。

| Pod | Namespace | 作用 | 控制方式 |
|---|---|---|---|
| `gatekeeper-*`、`azure-policy*` | `gatekeeper-system`、`kube-system` | Azure Policy 插件（OPA Gatekeeper） | `azure_policy_enabled` |
| `ama-logs*` | `kube-system` | Container Insights 日志和指标采集 | `monitoring_enabled` |
| `azure-wi-webhook-controller-manager` | `kube-system` | Workload Identity webhook | `workload_identity_enabled`（本项目固定开启） |
| `cilium`、`cilium-operator` | `kube-system` | 网络数据面 + NetworkPolicy | `network_data_plane = "cilium"` |
| `azure-cns` | `kube-system` | Pod IP 地址管理 | `network_plugin = "azure"`（overlay） |
| `azure-ip-masq-agent` | `kube-system` | Pod 出站流量的 SNAT 规则 | 网络插件 |
| `konnectivity-agent`、`konnectivity-agent-autoscaler` | `kube-system` | 控制面 → 节点的隧道 | 始终开启 |
| `cloud-node-manager` | `kube-system` | Azure 与 Node 对象的元数据同步 | 始终开启 |
| `coredns`、`coredns-autoscaler` | `kube-system` | 集群 DNS | 始终开启 |
| `metrics-server` | `kube-system` | `kubectl top`、HPA | 始终开启 |
| `csi-azuredisk-node`、`csi-azurefile-node` | `kube-system` | 存储驱动，见 [storage.zh-CN.md](storage.zh-CN.md) | 始终开启 |

---

## Gatekeeper / Azure Policy（可选）

准入控制器：按策略规则检查每个创建或修改请求，并审计集群里已有的资源。

- `azure-policy` / `azure-policy-webhook` 把 Azure 上分配给集群的策略同步成 Gatekeeper 规则，并把合规结果上报到 Azure Portal。
- `gatekeeper-controller`（2 个副本）是准入 webhook；`gatekeeper-audit` 定期扫描已有对象。
- 订阅上通常默认分配了 Defender for Cloud 的安全基线，在集群里表现为约 16 个规则模板，处于 **dryrun**（只审计）模式。除非在 Azure 上把策略效果改成 `Deny`，否则不会拦截部署。
- 开销：实际约 10m CPU、200Mi 内存。生产环境建议保留，个人实验集群可以关掉。

## ama-logs：Container Insights（可选）

Azure Monitor Agent，把数据发送到 Log Analytics 工作区。

| Pod | 类型 | 采集内容 |
|---|---|---|
| `ama-logs-xxxxx` | DaemonSet（每节点一个） | 容器 stdout/stderr、容器和节点的 CPU/内存、Kubernetes 事件 |
| `ama-logs-rs-*` | Deployment（全集群一个） | 集群对象清单（节点、Pod、工作负载）、集群级 Prometheus 指标 |

- 用于 Portal 里的 **Insights** 页面、KQL 查询（`ContainerLogV2`）和告警。
- 每个 pod 的 resource requests 约 150m CPU + 550Mi 内存，在小节点上占比明显。
- Log Analytics **按写入数据量（GB）计费**，日志多的应用费用可能超过节点本身。
- 关闭时会同时删除工作区（Azure 保留 14 天软删除期）。
- AKS 会在资源组里创建一个 `ContainerInsights(<工作区名>)` 解决方案资源（`Microsoft.OperationsManagement/solutions`），它不归 Terraform 管理，关闭监控时**也不会被删除**，导致 `terraform destroy` 报错 "the Resource Group still contains Resources"。删掉它再重新 destroy：

  ```bash
  az resource list -g <prefix>-aks-rg -o table
  az resource delete --ids "$(az resource list -g <prefix>-aks-rg --resource-type Microsoft.OperationsManagement/solutions --query '[].id' -o tsv)"
  ```

## Workload Identity webhook

让 Pod **不用任何密钥**访问 Azure 资源（Key Vault、Storage、SQL……）：用 Kubernetes ServiceAccount token，通过集群的 OIDC issuer（`terraform output oidc_issuer_url`）换取 Entra ID token。

当 Pod 带标签 `azure.workload.identity/use: "true"`，且它的 ServiceAccount 带注解 `azure.workload.identity/client-id: <client-id>` 时，webhook 会注入环境变量 `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_FEDERATED_TOKEN_FILE`、`AZURE_AUTHORITY_HOST`，以及一个投射的 token 卷。Azure SDK 的 `DefaultAzureCredential` 会自动读取它们。

真正使用前还需要在 Azure 侧：创建一个有相应权限的 User-Assigned Managed Identity，并在上面创建 **Federated Identity Credential**，issuer 填 OIDC issuer URL，subject 填 `system:serviceaccount:<namespace>:<sa-name>`。

集群刚创建时重启一两次是正常的（webhook 证书或 API Server 尚未就绪）。

## Cilium

基于 eBPF 的网络数据面（Azure CNI Powered by Cilium）。

- **取代 kube-proxy**：集群里没有 `kube-proxy` DaemonSet，ClusterIP、NodePort、LoadBalancer Service 都由 eBPF 实现。
- **执行 NetworkPolicy**，也支持 `CiliumNetworkPolicy`（L7 HTTP 规则、按域名限制出站）。
- 基于身份的安全：策略跟着 Pod 标签走，而不是 IP。
- Hubble（流量可观测）和 WireGuard 加密属于付费的 **Advanced Container Networking Services**，默认关闭。

## azure-cns

Container Networking Service，Azure CNI 的 IP 地址管理（IPAM）。

- Overlay 模式下，控制面通过 `NodeNetworkConfig` CRD 从 `pod_cidr` 给每个节点分一个 `/24`，`azure-cns` 从中分配和回收 Pod IP。
- Pod IP（`192.168.0.0/16`）**不占 VNet 子网地址**，子网只需要容纳节点。
- 每节点 `/24` 约 250 个 Pod；`/16` 的 Pod 网段最多约 256 个节点。
- 出问题时的现象：新 Pod 卡在 `ContainerCreating`，事件里有 IP 分配失败的错误。

**分工：** azure-cns 决定 *Pod 用哪个 IP*，Cilium 决定 *流量怎么走*。

## azure-ip-masq-agent

决定 Pod 出站流量是否要 SNAT 成节点 IP。本集群的默认配置：

```yaml
NonMasqueradeCIDRs: [192.168.0.0/16]   # Pod 之间：保留 Pod IP
MasqLinkLocal: true                    # 169.254.x.x（如 IMDS）：做 SNAT
```

| 目标 | 是否 SNAT | 对方看到的源 IP |
|---|---|---|
| 其它 Pod | 否 | Pod IP |
| VNet 内资源（`10.10.x.x`） | 是 | 节点 IP |
| 公网 | 是 | 节点 IP → LoadBalancer 出口公网 IP |

如果希望对等网络或本地网络看到真实的 Pod IP，可以创建 ConfigMap `kube-system/azure-ip-masq-agent-config`，在 `nonMasqueradeCIDRs` 里加上对方网段（对方还需要有回到 Pod 网段的路由）。

## konnectivity-agent

节点到控制面的反向隧道。AKS 的 API Server 在 Microsoft 托管的订阅里，无法主动连进你的 VNet，所以由 agent 主动向外建立长连接。凡是 API Server 需要访问集群内部的操作都走这条隧道：

`kubectl logs` / `exec` / `attach` / `port-forward`、`kubectl top` 和 HPA（metrics-server）、准入 webhook、扩展 API。

出问题时的现象：`kubectl get` 正常，但 `logs`、`exec`、`top` 超时，或者 webhook 调用失败。

**konnectivity-agent-autoscaler**（cluster-proportional-autoscaler）只按节点数调整 agent 副本：1–99 个节点 → 2，100 → 3，250 → 4，500 → 5，……5000 → 10。

## cloud-node-manager

Azure 云厂商集成在节点上的部分。另一部分 cloud-controller-manager 运行在托管控制面里（负责 LoadBalancer、路由、清理 VM 已删除的节点）。

它在每个节点上填写：

| 字段 | 示例 | 用途 |
|---|---|---|
| `spec.providerID` | `azure:///subscriptions/<sub>/resourceGroups/<prefix>-aks-nodes-rg/.../virtualMachineScaleSets/<vmss>/virtualMachines/0` | 自动扩缩、LB 后端池 |
| `topology.kubernetes.io/region` / `zone` | `southeastasia` / `0` | 调度、磁盘可用区匹配、拓扑分布 |
| `node.kubernetes.io/instance-type` | `Standard_D2s_v6` | `nodeSelector` |
| `status.addresses` | `InternalIP=10.10.0.4` | 节点 IP |

`zone = 0` 表示节点池**没有放在可用区里**（Terraform 没设 `zones`）。给节点池加上 `zones = ["1","2","3"]` 可以把节点分散到多个可用区，但会让节点池轮换重建。

## CoreDNS + coredns-autoscaler

CoreDNS 解析集群内域名（`svc.cluster.local`），其它域名转发出去。`coredns-autoscaler`（cluster-proportional-autoscaler）按集群规模决定副本数，取下面两者的较大值：

- 节点数：1–7 → 2，8 → 3，16 → 4，32 → 5
- CPU 核数：1 → 2，512 → 3，1024 → 4，2048 → 5

最少 2 个副本保证高可用。和 HPA 不同，它不看 CPU 使用率。DNS 压力大时，优先考虑开启 NodeLocal DNSCache，而不是调整阶梯。

## metrics-server

每 15 秒左右从各节点的 kubelet 拉取 CPU 和内存用量，通过 `metrics.k8s.io` API 提供最新值。`kubectl top`、HPA、VPA 都依赖它。

- 只保存**当前值**，没有历史、图表和告警（那些需要 Container Insights 或 Prometheus/Grafana）。关闭 `monitoring_enabled` 不影响它。
- 2 个副本保证高可用；每个 Pod 带一个 `metrics-server-vpa` 边车（addon-resizer），按集群规模调整 metrics-server 自身的 requests。

## CSI 存储驱动

`csi-azuredisk-node` 和 `csi-azurefile-node` 见 [storage.zh-CN.md](storage.zh-CN.md)。
