# ---------------------------------------------------------------------------
# OCI 인증 및 리전 설정 (실제 값은 .gitignore 대상인 terraform.tfvars에 작성)
# ---------------------------------------------------------------------------

variable "tenancy_ocid" {
  type        = string
  sensitive   = true
  description = "OCI Tenancy OCID."
}

variable "user_ocid" {
  type        = string
  sensitive   = true
  description = "OCI API User OCID."
}

variable "fingerprint" {
  type        = string
  sensitive   = true
  description = "OCI API 공개키 Fingerprint."
}

variable "private_key_path" {
  type        = string
  description = "로컬 OCI API 개인키(.pem) 경로 (예: ~/.oci/oci_api_key.pem)."
}

variable "compartment_ocid" {
  type        = string
  default     = ""
  sensitive   = true
  description = "리소스를 배포할 Compartment OCID. 비워 두면 루트 컴파트먼트(tenancy_ocid)를 사용한다."
}

variable "region" {
  type        = string
  default     = "ap-osaka-1"
  description = "OCI 홈 리전 (Always Free 오사카 고정)."

  validation {
    condition     = var.region == "ap-osaka-1"
    error_message = "리전은 Always Free 홈 리전인 ap-osaka-1 로 고정되어야 합니다."
  }
}

variable "project_prefix" {
  type        = string
  default     = "oci-osaka"
  description = "네트워크 및 버킷 리소스 이름 접두사."
}

# ---------------------------------------------------------------------------
# 네트워크 및 접근 제어
# ---------------------------------------------------------------------------

variable "admin_cidr" {
  type        = string
  description = "SSH(22) 허용 관리자 CIDR (예: 203.0.113.10/32). 전체 공개 금지."

  validation {
    condition     = var.admin_cidr != "0.0.0.0/0" && var.admin_cidr != "::/0" && can(cidrhost(var.admin_cidr, 0))
    error_message = "SSH를 전체 공개로 열 수 없습니다. 유효한 관리자 CIDR(예: x.x.x.x/32)을 입력하세요."
  }
}

variable "ssh_public_key_path" {
  type        = string
  description = "노드 SSH 접속용 공개키(.pub) 로컬 경로 (예: ~/.ssh/oci_id_ed25519.pub)."
}

variable "vcn_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "VCN CIDR 블록."

  validation {
    condition     = can(cidrhost(var.vcn_cidr, 0))
    error_message = "vcn_cidr 은 유효한 IPv4 CIDR 이어야 합니다."
  }
}

variable "public_subnet_cidr" {
  type        = string
  default     = "10.0.1.0/24"
  description = "Public Subnet CIDR 블록."

  validation {
    condition     = can(cidrhost(var.public_subnet_cidr, 0))
    error_message = "public_subnet_cidr 은 유효한 IPv4 CIDR 이어야 합니다."
  }
}

# ---------------------------------------------------------------------------
# Always Free 자원 상한 가드레일 (docs/knowledge/free-tier-limits.md 4장)
# ---------------------------------------------------------------------------

variable "max_arm_ocpus" {
  type        = number
  default     = 2
  description = "ARM(A1.Flex) OCPU 수. 프로젝트 상한 2."

  validation {
    condition     = var.max_arm_ocpus >= 1 && var.max_arm_ocpus <= 2
    error_message = "ARM OCPU 상한은 2입니다 (공식 한도 확인 없이 올리지 말 것)."
  }
}

variable "max_arm_memory_gb" {
  type        = number
  default     = 12
  description = "ARM(A1.Flex) 메모리(GB). 프로젝트 상한 12GB."

  validation {
    condition     = var.max_arm_memory_gb >= 1 && var.max_arm_memory_gb <= 12
    error_message = "ARM 메모리 상한은 12GB입니다."
  }
}

variable "arm_boot_gb" {
  type        = number
  default     = 100
  description = "node-main-arm 부트 볼륨 크기(GB)."

  validation {
    condition     = var.arm_boot_gb >= 50 && var.arm_boot_gb <= 100
    error_message = "node-main-arm 부트 볼륨은 50GB 이상 100GB 이하로 명시해야 합니다."
  }
}

variable "amd1_boot_gb" {
  type        = number
  default     = 50
  description = "node-ops-amd1 부트 볼륨 크기(GB)."

  validation {
    condition     = var.amd1_boot_gb >= 50 && var.amd1_boot_gb <= 50
    error_message = "node-ops-amd1 부트 볼륨은 50GB로 고정되어야 합니다 (합계 200GB 준수)."
  }
}

variable "amd2_boot_gb" {
  type        = number
  default     = 50
  description = "node-worker-amd2 부트 볼륨 크기(GB)."

  validation {
    condition     = var.amd2_boot_gb >= 50 && var.amd2_boot_gb <= 50
    error_message = "node-worker-amd2 부트 볼륨은 50GB로 고정되어야 합니다 (합계 200GB 준수)."
  }
}

# ---------------------------------------------------------------------------
# OS 이미지 설정 (비워 두면 아키텍처별 Ubuntu LTS 자동 조회, ignore_changes 보호)
# ---------------------------------------------------------------------------

variable "ubuntu_version" {
  type        = string
  default     = "24.04"
  description = "Canonical Ubuntu LTS 버전 (data.oci_core_images 조회용)."
}

variable "arm_image_id" {
  type        = string
  default     = ""
  description = "ARM(A1.Flex)용 Ubuntu 이미지 OCID 고정값(선택). 비우면 최신 Ubuntu LTS를 자동 조회한다."
}

variable "amd_image_id" {
  type        = string
  default     = ""
  description = "AMD(E2.1.Micro)용 Ubuntu 이미지 OCID 고정값(선택). 비우면 최신 Ubuntu LTS를 자동 조회한다."
}

# ---------------------------------------------------------------------------
# Object Storage 백업 및 선택적 Budget 알림
# ---------------------------------------------------------------------------

variable "backup_bucket_name" {
  type        = string
  default     = "oci-osaka-encrypted-backups"
  description = "암호화 백업용 Object Storage 버킷 이름 (리전/네임스페이스 내 고유)."
}

variable "backup_retention_days" {
  type        = number
  default     = 30
  description = "오래된 백업 객체 자동 삭제 주기(일). Standard 10GB 한도 유지용."

  validation {
    condition     = var.backup_retention_days >= 7 && var.backup_retention_days <= 90
    error_message = "backup_retention_days 는 7일 이상 90일 이하로 설정하세요."
  }
}

variable "create_budget" {
  type        = bool
  default     = false
  description = "월 $1 예산 알림 생성 여부. 콘솔의 free-tier-alert 가 이미 활성이므로 기본 false."
}

variable "budget_amount" {
  type        = number
  default     = 1
  description = "월 예산 상한(USD). 무료 인프라 감시용으로 1달러 이하 유지."

  validation {
    condition     = var.budget_amount >= 1 && var.budget_amount <= 1
    error_message = "무료 인프라 감시 예산은 $1로 유지해야 합니다."
  }
}

variable "budget_alert_email" {
  type        = string
  default     = ""
  description = "예산 알림 수신 이메일 (create_budget = true 일 때만 필요)."
}

# ---------------------------------------------------------------------------
# 공통 로컬 값 및 Terraform 1.5+ check 블록
# ---------------------------------------------------------------------------

locals {
  compartment_ocid = var.compartment_ocid != "" ? var.compartment_ocid : var.tenancy_ocid
  boot_gb_total    = var.arm_boot_gb + var.amd1_boot_gb + var.amd2_boot_gb
  ssh_public_key   = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

# 총 스토리지 합계 검사 (Terraform >= 1.5 check 블록)
check "storage_within_free_tier" {
  assert {
    condition     = local.boot_gb_total <= 200
    error_message = "Boot+Block 합계가 200GB를 초과합니다."
  }
}

check "budget_email_required_when_enabled" {
  assert {
    condition     = !var.create_budget || var.budget_alert_email != ""
    error_message = "create_budget = true 를 사용할 때는 budget_alert_email 을 입력해야 합니다."
  }
}
