# azure-aks-terraform

[English](README.md) | **简体中文**

用 Terraform 在 Azure 上创建 AKS (Azure Kubernetes Service) 集群。

姊妹仓库：[gcp-gke-terraform](https://github.com/lai3d/gcp-gke-terraform) (GKE) · [aws-eks-terraform](https://github.com/lai3d/aws-eks-terraform) (EKS) · [alicloud-ack-terraform](https://github.com/lai3d/alicloud-ack-terraform) (ACK) · [tencentcloud-tke-terraform](https://github.com/lai3d/tencentcloud-tke-terraform) (TKE) · [digitalocean-doks-terraform](https://github.com/lai3d/digitalocean-doks-terraform) (DOKS) · [oci-oke-terraform](https://github.com/lai3d/oci-oke-terraform) (OKE) · [kubeadm-on-aws](https://github.com/lai3d/kubeadm-on-aws) （自建，不用 EKS）。

## 会创建的资源

| 资源 | 说明 |
|---|---|
| Resource Group | `<prefix>-aks-rg` |
| Virtual Network + Subnet | `10.10.0.0/16`，节点子网 `10.10.0.0/22` |
| Log Analytics Workspace | Container Insights 监控（`monitoring_enabled` 为 true 时） |
| User-Assigned Identity | 集群控制面身份，并授予子网 Network Contributor |
| AKS Cluster | Azure CNI Overlay + Cilium，OIDC / Workload Identity，Azure Policy，自动伸缩 |
| User Node Pool (可选) | `user_node_pool_enabled = true` 时创建 |

## 文档

- [集群里运行的组件](docs/cluster-components.zh-CN.md)：每个系统 pod 的作用，以及由哪个变量控制
- [存储](docs/storage.zh-CN.md)：StorageClass、Azure Disk / Files CSI 驱动、和 AWS EBS / EFS / FSx / S3 的对应关系

## 前置条件

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.6
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)（`brew install azure-cli`）
- 订阅上有 **Owner** 或 **Contributor + User Access Administrator** 权限（需要创建 role assignment）

## 使用

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

cp terraform.tfvars.example terraform.tfvars   # 按需修改
terraform init -backend-config=backend.hcl   # 见下方「远程状态」
terraform plan -out tfplan
terraform apply tfplan

# 获取 kubeconfig
$(terraform output -raw get_credentials_command)
kubectl get nodes
```

## 销毁

```bash
terraform destroy
```

## 主要变量

| 变量 | 默认值 | 说明 |
|---|---|---|
| `prefix` | `demo` | 资源名前缀 |
| `location` | `southeastasia` | 区域 |
| `kubernetes_version` | `null` | `null` 表示使用区域默认版本 |
| `sku_tier` | `Free` | `Free` / `Standard` / `Premium` |
| `azure_policy_enabled` | `true` | Azure Policy 插件（OPA Gatekeeper）；设为 `false` 会移除 `gatekeeper-system` 和 `azure-policy` 的 pod |
| `monitoring_enabled` | `true` | Container Insights（`ama-logs` pod）+ Log Analytics 工作区；设为 `false` 两者都移除（省下约 300m CPU / 1.1Gi requests 和数据写入费用） |
| `system_node_vm_size` | `Standard_D2s_v6` | 系统节点池 VM 规格 |
| `system_node_min_count` / `max_count` | `1` / `3` | 系统节点池自动伸缩范围 |
| `user_node_pool_enabled` | `false` | 是否创建工作负载节点池 |

完整列表见 [`variables.tf`](variables.tf)。

## 远程状态

State 存在 Azure Storage Account（Blob 容器）里，由 `versions.tf` 中的 `azurerm` backend 配置。该存储账户只允许 Entra ID 认证（禁用共享密钥），开启了 Blob 版本控制和 30 天软删除；Terraform 通过 blob lease 加锁。

**一次性初始化**（如果存储账户已存在且你已被授权，可跳过）：

```bash
terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply                            # 创建 tfstate-rg / tfstateXXXXXXXX / tfstate
terraform -chdir=bootstrap output -raw backend_config > backend.hcl
terraform init -backend-config=backend.hcl
```

`bootstrap/` 自己的少量 state 保存在本地，并给执行者授予 **Storage Blob Data Contributor** 角色。其他成员需要在该存储账户上拥有这个角色，然后把 `backend.hcl.example` 复制为 `backend.hcl` 并填入真实账户名即可。存储账户设置了 `prevent_destroy`，在根模块执行 `terraform destroy` 不会删除它。

## vCPU 配额

新订阅常常对**部分 VM 系列配额为 0**（例如 `Dsv5`），整个区域总共也只有约 10 个 vCPU。apply 前先检查，选一个有配额的系列作为 `*_vm_size`：

```bash
az vm list-usage -l southeastasia -o table
```

所有节点池的最大节点数 × vCPU 之和也不能超过区域 `cores` 上限。

## 费用提示

默认配置（Free 控制面 + 1 台 `Standard_D2s_v6` + Log Analytics）会持续产生费用，用完请 `terraform destroy`。
