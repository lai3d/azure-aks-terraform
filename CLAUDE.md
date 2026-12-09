# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A single flat Terraform root module (no submodules) that provisions an AKS cluster on Azure with the `hashicorp/azurerm` provider `~> 4.0` (locked in `.terraform.lock.hcl`).

## Commands

```bash
terraform fmt -recursive                 # format (CI runs `fmt -check -recursive`)
terraform init -backend=false            # init without touching remote state, enough for validate
terraform validate                       # the only "test"; CI runs fmt-check + init + validate

# Real deploy (needs `az login` and ARM_SUBSCRIPTION_ID; az CLI may not be installed locally)
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
cp terraform.tfvars.example terraform.tfvars
terraform init -backend-config=backend.hcl   # backend.hcl: see backend.hcl.example / bootstrap output
terraform plan -out tfplan && terraform apply tfplan
$(terraform output -raw get_credentials_command)
```

CI: `.github/workflows/terraform.yml` runs fmt-check / init / validate on push to `main` and on PRs. Nothing in CI talks to Azure.

## Architecture notes

- **Identity ordering matters.** The cluster uses a *user-assigned* identity (not system-assigned) so `azurerm_role_assignment.aks_network` (Network Contributor on the subnet) exists *before* the cluster is created; the cluster has an explicit `depends_on` on it. Applying therefore requires the caller to have Owner or User Access Administrator.
- **Networking:** Azure CNI Overlay + Cilium dataplane/policy. Nodes live in the BYO subnet; pods use `pod_cidr` 192.168.0.0/16 and services 172.16.0.0/16, which must not overlap `vnet_address_space` (10.10.0.0/16). Change these together.
- **Node pools:** the default pool `system` autoscales. When `user_node_pool_enabled = true`, the `user` pool (count-based) is created *and* the system pool flips to `only_critical_addons_enabled`, so workloads move to the user pool. `node_count` is in `ignore_changes` on both because the autoscaler owns it. `temporary_name_for_rotation` lets VM-size changes on the system pool rotate instead of forcing cluster replacement.
- **Naming:** everything derives from `var.prefix` (`<prefix>-aks`, `<prefix>-aks-rg`, node RG `<prefix>-aks-nodes-rg`, …).
- **Provider config:** `subscription_id` defaults to `null`, which falls back to the `ARM_SUBSCRIPTION_ID` env var (azurerm 4.x requires one or the other).
- **State:** remote `azurerm` backend (partial config in `versions.tf`, account details in gitignored `backend.hcl`), Entra ID auth only (`use_azuread_auth`; shared keys are disabled on the account, so access needs *Storage Blob Data Contributor*). The storage account is created by the separate `bootstrap/` module, which keeps its own local state and has `prevent_destroy` — never manage it from the root module. `*.tfvars`, `backend.hcl`, state and plan files, and `kubeconfig*` are gitignored.

## Conventions

- Docs are English by default with a Simplified Chinese twin (`README.md` ↔ `README.zh-CN.md`, `docs/*.md` ↔ `docs/*.zh-CN.md`), cross-linked by a language switcher on line 3. `docs/` explains the cluster's system pods and storage; keep it in sync when toggles or add-ons change. Update both when changing docs (e.g. the variables table when adding variables).
- When adding variables, also add them to `terraform.tfvars.example` if user-facing.
