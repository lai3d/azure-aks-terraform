# terraform-azure-aks

**English** | [简体中文](README.zh-CN.md)

Create an AKS (Azure Kubernetes Service) cluster on Azure with Terraform.

## Resources created

| Resource | Description |
|---|---|
| Resource Group | `<prefix>-aks-rg` |
| Virtual Network + Subnet | `10.10.0.0/16`, node subnet `10.10.0.0/22` |
| Log Analytics Workspace | Container Insights monitoring |
| User-Assigned Identity | Cluster control-plane identity, granted Network Contributor on the subnet |
| AKS Cluster | Azure CNI Overlay + Cilium, OIDC / Workload Identity, Azure Policy, autoscaling |
| User Node Pool (optional) | Created when `user_node_pool_enabled = true` |

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.6
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`brew install azure-cli`)
- **Owner**, or **Contributor + User Access Administrator**, on the subscription (a role assignment is created)

## Usage

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

cp terraform.tfvars.example terraform.tfvars   # edit as needed
terraform init
terraform plan -out tfplan
terraform apply tfplan

# Fetch kubeconfig
$(terraform output -raw get_credentials_command)
kubectl get nodes
```

## Destroy

```bash
terraform destroy
```

## Main variables

| Variable | Default | Description |
|---|---|---|
| `prefix` | `demo` | Resource name prefix |
| `location` | `southeastasia` | Azure region |
| `kubernetes_version` | `null` | `null` uses the region's default version |
| `sku_tier` | `Free` | `Free` / `Standard` / `Premium` |
| `system_node_vm_size` | `Standard_D2s_v6` | System node pool VM size |
| `system_node_min_count` / `max_count` | `1` / `3` | System node pool autoscaling range |
| `user_node_pool_enabled` | `false` | Create a workload node pool |

See [`variables.tf`](variables.tf) for the full list.

## Remote state (recommended)

For team use, uncomment the `backend "azurerm"` block in `versions.tf` to store state in Azure Storage.

## vCPU quota

New subscriptions often have **0 quota for some VM families** (e.g. `Dsv5`) and ~10 regional vCPUs in total. Check before applying and pick a `*_vm_size` whose family has quota:

```bash
az vm list-usage -l southeastasia -o table
```

Max nodes × vCPUs across all pools must also fit the regional `cores` limit.

## Cost note

The default setup (Free control plane + one `Standard_D2s_v6` node + Log Analytics) incurs ongoing charges. Run `terraform destroy` when you are done.
