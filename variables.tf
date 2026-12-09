variable "subscription_id" {
  description = "Azure subscription ID. Leave null to use the ARM_SUBSCRIPTION_ID environment variable."
  type        = string
  default     = null
}

variable "prefix" {
  description = "Name prefix for all resources."
  type        = string
  default     = "demo"
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "southeastasia"
}

variable "kubernetes_version" {
  description = "AKS Kubernetes version. null = latest default version in the region."
  type        = string
  default     = null
}

variable "sku_tier" {
  description = "AKS control plane tier: Free, Standard or Premium."
  type        = string
  default     = "Free"
}

variable "azure_policy_enabled" {
  description = "Install the Azure Policy add-on (Gatekeeper) to enforce/audit Azure Policy in the cluster."
  type        = bool
  default     = true
}

variable "monitoring_enabled" {
  description = "Enable Container Insights (ama-logs agent) and create its Log Analytics workspace. Log Analytics bills per GB ingested."
  type        = bool
  default     = true
}

variable "vnet_address_space" {
  description = "Address space of the virtual network."
  type        = list(string)
  default     = ["10.10.0.0/16"]
}

variable "aks_subnet_prefix" {
  description = "Address prefix of the AKS node subnet."
  type        = string
  default     = "10.10.0.0/22"
}

variable "system_node_vm_size" {
  description = "VM size of the system node pool."
  type        = string
  default     = "Standard_D2s_v6"
}

variable "system_node_min_count" {
  type    = number
  default = 1
}

variable "system_node_max_count" {
  type    = number
  default = 3
}

variable "user_node_pool_enabled" {
  description = "Create an extra user node pool for workloads."
  type        = bool
  default     = false
}

variable "user_node_vm_size" {
  type    = string
  default = "Standard_D4s_v6"
}

variable "user_node_min_count" {
  type    = number
  default = 1
}

variable "user_node_max_count" {
  type    = number
  default = 3
}

variable "tags" {
  type = map(string)
  default = {
    managed_by = "terraform"
  }
}
