# terraform-azure-aks

[English](README.md) | **简体中文**

用 Terraform 在 Azure 上创建 AKS (Azure Kubernetes Service) 集群。

## 会创建的资源

| 资源 | 说明 |
|---|---|
| Resource Group | `<prefix>-aks-rg` |
| Virtual Network + Subnet | `10.10.0.0/16`，节点子网 `10.10.0.0/22` |
| Log Analytics Workspace | Container Insights 监控 |
| User-Assigned Identity | 集群控制面身份，并授予子网 Network Contributor |
| AKS Cluster | Azure CNI Overlay + Cilium，OIDC / Workload Identity，Azure Policy，自动伸缩 |
| User Node Pool (可选) | `user_node_pool_enabled = true` 时创建 |

## 前置条件

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.6
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)（`brew install azure-cli`）
- 订阅上有 **Owner** 或 **Contributor + User Access Administrator** 权限（需要创建 role assignment）

## 使用

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

cp terraform.tfvars.example terraform.tfvars   # 按需修改
terraform init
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
| `system_node_vm_size` | `Standard_D2s_v6` | 系统节点池 VM 规格 |
| `system_node_min_count` / `max_count` | `1` / `3` | 系统节点池自动伸缩范围 |
| `user_node_pool_enabled` | `false` | 是否创建工作负载节点池 |

完整列表见 [`variables.tf`](variables.tf)。

## 远程状态（推荐）

团队使用时，取消 `versions.tf` 中 `backend "azurerm"` 的注释，把 state 存到 Azure Storage。

## vCPU 配额

新订阅常常对**部分 VM 系列配额为 0**（例如 `Dsv5`），整个区域总共也只有约 10 个 vCPU。apply 前先检查，选一个有配额的系列作为 `*_vm_size`：

```bash
az vm list-usage -l southeastasia -o table
```

所有节点池的最大节点数 × vCPU 之和也不能超过区域 `cores` 上限。

## 费用提示

默认配置（Free 控制面 + 1 台 `Standard_D2s_v6` + Log Analytics）会持续产生费用，用完请 `terraform destroy`。
