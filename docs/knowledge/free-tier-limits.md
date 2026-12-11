# Free Tier Limits & Guardrail Code

> Last verified: 2026-12-11 — https://docs.oracle.com/en-us/iaas/Content/FreeTier/resourceref.htm
> 수치가 달라졌다고 판단되면 **직접 수정하지 말고** 사용자에게 보고한다 (AGENTS.md 1.1-6).

## 1. 공식 한도 vs 프로젝트 상한

| 항목 | 공식 Always Free | 프로젝트 상한 | 비고 |
|---|---|---|---|
| ARM A1.Flex | 월 1,500 OCPU-hours / 9,000 GB-hours (= 2 OCPU / 12GB 상시) | 2 OCPU / 12GB | 공식 한도와 동일. 여유 없음 |
| AMD Micro | 최대 2대 (1/8 OCPU, 1GB) | 2대 | |
| Block Volume | Boot+Block 합계 200GB, 볼륨 백업 5개 | 200GB, 백업 정책 미사용 | 부트볼륨 최소: 문서 내 47GB/50GB 표기 상이 → **50GB 명시** |
| Object Storage | 아래 2절 참조 | Standard 10GB | 월 API 요청 50,000건 |
| Outbound | 월 10TB | 모니터링 | Tailscale Exit Node 트래픽 포함 |
| VCN | Free Tier 테넌시 최대 2개 | 1개 | |
| Load Balancer | Flexible LB 1개(10Mbps) 무료이나 | **생성 안 함** | Coolify 프록시 사용 |

## 2. Object Storage 한도는 계정 상태에 따라 다르다
* **Always Free 전용 상태**(체험 크레딧 만료, 유료 전환 안 함): **합계 20GB** (Standard + Infrequent + Archive 합산).
* **유료 계정(PAYG) 또는 체험 크레딧 보유:** **Standard 10GB / Infrequent 10GB / Archive 10GB** 각각.
* 어느 쪽인지 불확실하므로 **Standard 10GB 이내**로 설계하면 두 경우 모두 안전하다.
* 월 API 요청 50,000건: `restic`/`rclone`은 요청을 많이 쓴다. 일 1회 백업 + 작은 pack 수 유지, 요청 수 모니터링.
* **사용자 결정 필요:** 현재 계정이 Always Free 전용인지 PAYG인지 → `docs/decisions/`에 ADR로 기록.

## 3. 유휴 회수(Idle Reclamation)
7일 동안 아래가 **모두** 해당되면 회수될 수 있다: CPU 95퍼센타일 < 20%, 네트워크 < 20%, (A1만) 메모리 < 20%.
* 인위적 부하 생성 금지(약관 위반).
* 일일 백업 크론만으로 회수 방지가 **보장되지 않는다.** 회수를 전제로 `docs/runbooks/restore.md`(IaC 재생성 + 백업 복원)를 유지한다.
* PAYG 전환은 회수 위험을 줄이지만 과금 위험이 생긴다 → 사용자 결정 사항.

## 4. Terraform 한도 검증 코드 (compute.tf / variables.tf에 포함)

```hcl
variable "max_arm_ocpus" {
  type    = number
  default = 2
  validation {
    condition     = var.max_arm_ocpus <= 2
    error_message = "ARM OCPU 상한은 2입니다 (공식 한도 확인 없이 올리지 말 것)."
  }
}

variable "max_arm_memory_gb" {
  type    = number
  default = 12
  validation {
    condition     = var.max_arm_memory_gb <= 12
    error_message = "ARM 메모리 상한은 12GB입니다."
  }
}

variable "admin_cidr" {
  type        = string
  description = "SSH(22) 허용 관리자 CIDR. 0.0.0.0/0 금지."
  validation {
    condition     = var.admin_cidr != "0.0.0.0/0"
    error_message = "SSH를 전체 공개로 열 수 없습니다."
  }
}

# 총 스토리지 합계 검사 (Terraform >= 1.5 check 블록)
locals {
  boot_gb_total = var.arm_boot_gb + var.amd1_boot_gb + var.amd2_boot_gb
}

check "storage_within_free_tier" {
  assert {
    condition     = local.boot_gb_total <= 200
    error_message = "Boot+Block 합계가 200GB를 초과합니다."
  }
}
```

`scripts/verify.sh`는 위 선언과 별개로 **plan JSON의 실제 계획값**을 다시 합산해 검사한다 (이중 방어).

## 5. 변경 이력
| 날짜 | 변경 | 근거 |
|---|---|---|
| 2026-12-11 | 최초 작성 | 공식 문서 확인 |
