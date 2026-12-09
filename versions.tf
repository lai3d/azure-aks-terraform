terraform {
  required_version = ">= 1.6.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # Remote state in Azure Storage (created by ./bootstrap).
  # resource_group_name / storage_account_name / container_name come from
  # backend.hcl: terraform init -backend-config=backend.hcl
  backend "azurerm" {
    key              = "aks.terraform.tfstate"
    use_azuread_auth = true
  }
}

provider "azurerm" {
  features {}
  # subscription_id is read from ARM_SUBSCRIPTION_ID if not set here.
  subscription_id = var.subscription_id
}
