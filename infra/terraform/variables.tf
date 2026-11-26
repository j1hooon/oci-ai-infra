variable "tenancy_ocid" {
  description = "OCI Tenancy OCID"
  type        = string
}

variable "user_ocid" {
  description = "OCI User OCID"
  type        = string
}

variable "fingerprint" {
  description = "OCI API Key Fingerprint"
  type        = string
}

variable "private_key_path" {
  description = "Path to OCI API private key (.pem)"
  type        = string
  default     = "~/.oci/oci_api_key.pem"
}

variable "compartment_ocid" {
  description = "Target Compartment OCID (can be root tenancy OCID)"
  type        = string
}

variable "region" {
  description = "OCI Home Region (Always Free compute must be in home region)"
  type        = string
  default     = "ap-seoul-1"
}

variable "project_name" {
  description = "Prefix for resource names (alphanumeric and hyphens only)"
  type        = string
  default     = "oci-free-lab"
}

variable "admin_cidr" {
  description = "Your public IP CIDR for Bastion and AMD SSH access (e.g., 203.0.113.10/32)"
  type        = string
}

variable "ssh_public_key_path" {
  description = "Path to your SSH public key for VM instances"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "vcn_cidr" {
  description = "VCN CIDR block"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "Public subnet CIDR block"
  type        = string
  default     = "10.0.1.0/24"
}

variable "private_subnet_cidr" {
  description = "Private subnet CIDR block"
  type        = string
  default     = "10.0.2.0/24"
}

variable "arm_ocpus" {
  description = "Always Free Ampere A1 OCPUs (2026 limit: max 2 OCPUs)"
  type        = number
  default     = 2
}

variable "arm_memory_in_gbs" {
  description = "Always Free Ampere A1 RAM in GB (2026 limit: max 12 GB)"
  type        = number
  default     = 12
}

variable "arm_boot_volume_gb" {
  description = "Boot volume size for Arm A1 VM (150 GB + 50 GB AMD = 200 GB Always Free max)"
  type        = number
  default     = 150
}

variable "amd_boot_volume_gb" {
  description = "Boot volume size for AMD Micro VM (minimum 47 GB, default 50 GB)"
  type        = number
  default     = 50
}

variable "arm_swap_size_gb" {
  description = "Swap file size in GB on Arm A1 VM (prevents OOM during RAG/AI bursts)"
  type        = number
  default     = 6
}

variable "amd_swap_size_gb" {
  description = "Swap file size in GB on AMD Micro VM (1 GB RAM stability)"
  type        = number
  default     = 2
}

variable "nlb_tcp_idle_timeout" {
  description = "TCP idle timeout in seconds on NLB listeners (600s+ for WebSocket/SSE/LLM streaming)"
  type        = number
  default     = 600
}

variable "enable_boot_volume_backup" {
  description = "Attach Always Free weekly backup policy (max 4 retained backups <= 5 free limit) to Arm A1 boot volume"
  type        = bool
  default     = true
}
