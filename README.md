# azure-aks-terraform

**English** | [简体中文](README.zh-CN.md)

Create an AKS (Azure Kubernetes Service) cluster on Azure with Terraform.

Sibling repos: [gcp-gke-terraform](https://github.com/lai3d/gcp-gke-terraform) (GKE) · [aws-eks-terraform](https://github.com/lai3d/aws-eks-terraform) (EKS) · [alicloud-ack-terraform](https://github.com/lai3d/alicloud-ack-terraform) (ACK) · [tencentcloud-tke-terraform](https://github.com/lai3d/tencentcloud-tke-terraform) (TKE) · [digitalocean-doks-terraform](https://github.com/lai3d/digitalocean-doks-terraform) (DOKS) · [oci-oke-terraform](https://github.com/lai3d/oci-oke-terraform) (OKE) · [kubeadm-on-aws](https://github.com/lai3d/kubeadm-on-aws) (self-managed, no EKS).

## Resources created

| Resource | Description |
|---|---|
| Resource Group | `<prefix>-aks-rg` |
| Virtual Network + Subnet | `10.10.0.0/16`, node subnet `10.10.0.0/22` |
| Log Analytics Workspace | Container Insights monitoring (if `monitoring_enabled`) |
| User-Assigned Identity | Cluster control-plane identity, granted Network Contributor on the subnet |
| AKS Cluster | Azure CNI Overlay + Cilium, OIDC / Workload Identity, Azure Policy, autoscaling |
| User Node Pool (optional) | Created when `user_node_pool_enabled = true` |

## Docs

- [What runs in the cluster](docs/cluster-components.md): what each system pod does and which variable controls it
- [Storage](docs/storage.md): StorageClasses, Azure Disk / Files CSI drivers, mapping to AWS EBS / EFS / FSx / S3

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) >= 1.6
- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (`brew install azure-cli`)
- **Owner**, or **Contributor + User Access Administrator**, on the subscription (a role assignment is created)

## Usage

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

cp terraform.tfvars.example terraform.tfvars   # edit as needed
terraform init -backend-config=backend.hcl   # see "Remote state" below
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
| `azure_policy_enabled` | `true` | Azure Policy add-on (OPA Gatekeeper); `false` removes the `gatekeeper-system` and `azure-policy` pods |
| `monitoring_enabled` | `true` | Container Insights (`ama-logs` pods) + Log Analytics workspace; `false` removes both (saves ~300m CPU / 1.1Gi requests and ingestion cost) |
| `system_node_vm_size` | `Standard_D2s_v6` | System node pool VM size |
| `system_node_min_count` / `max_count` | `1` / `3` | System node pool autoscaling range |
| `user_node_pool_enabled` | `false` | Create a workload node pool |

See [`variables.tf`](variables.tf) for the full list.

## Remote state

State is stored in an Azure Storage Account (Blob container), configured as the `azurerm` backend in `versions.tf`. The account uses Entra ID auth only (shared keys disabled), blob versioning and 30-day soft delete; Terraform locks state with a blob lease.

**One-time setup** (skip if the storage account already exists and you were granted access):

```bash
terraform -chdir=bootstrap init
terraform -chdir=bootstrap apply                            # creates tfstate-rg / tfstateXXXXXXXX / tfstate
terraform -chdir=bootstrap output -raw backend_config > backend.hcl
terraform init -backend-config=backend.hcl
```

`bootstrap/` keeps its own small state locally and grants **Storage Blob Data Contributor** to whoever runs it. Other team members need that role on the storage account, then just copy `backend.hcl.example` to `backend.hcl` with the real account name. The storage account has `prevent_destroy`; `terraform destroy` in the root module does not touch it.

## vCPU quota

New subscriptions often have **0 quota for some VM families** (e.g. `Dsv5`) and ~10 regional vCPUs in total. Check before applying and pick a `*_vm_size` whose family has quota:

```bash
az vm list-usage -l southeastasia -o table
```

Max nodes × vCPUs across all pools must also fit the regional `cores` limit.

## Cost note

The default setup (Free control plane + one `Standard_D2s_v6` node + Log Analytics) incurs ongoing charges. Run `terraform destroy` when you are done.
