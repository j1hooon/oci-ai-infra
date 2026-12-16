# ADR-0001: OCI 계정 유형(PAYG) 확정 및 무료 한도 과금 통제 기준

- **날짜:** 2026-12-12
- **상태:** Accepted
- **관련 문서:** [`AGENTS.md`](../../AGENTS.md) 2장, [`docs/knowledge/free-tier-limits.md`](../knowledge/free-tier-limits.md), [`docs/STATUS.md`](../STATUS.md)

---

## 1. 배경 (Context)

OCI 오사카 리전(`ap-osaka-1`)에서 Always Free 3노드(`node-main-arm`, `node-ops-amd1`, `node-worker-amd2`)와 백업용 Object Storage 버킷(`oci-osaka-encrypted-backups`)을 운영한다. OCI는 계정 유형(**Always Free 전용** vs **PAYG 유료 전환**)에 따라 유휴 회수 정책, Object Storage 무료 한도 계산 방식, 한도 초과 시 동작이 다르다.

---

## 2. 결정 (Decision)

본 프로젝트의 OCI 테넌시는 **PAYG(Pay-As-You-Go)** 계정으로 운영한다. 단, **월 실과금 \$0.00 유지**를 최우선 원칙(AGENTS.md 1장)으로 삼고 모든 Always Free 상한을 코드·검증 스크립트·예산 알림으로 강제 통제한다.

---

## 3. PAYG 전환의 이점과 위험

### 이점
1. **유휴 회수(Idle Reclamation) 면제:** Always Free 전용 계정에 적용되는 7일 연속 저부하(<20% CPU/네트워크/메모리) 인스턴스 자동 회수 위험이 해소된다.
2. **ARM(A1.Flex) 용량 확보 유리:** 오사카 리전 `Out of host capacity` 발생 시 Always Free 전용 계정 대비 프로비저닝 성공률이 높다.

### 위험 (CRITICAL)
1. **초과 즉시 실과금:** Always Free 전용 계정과 달리, 무료 상한을 1GB·1 OCPU·1건이라도 초과하면 차단되지 않고 **즉시 과금**된다.
2. **Object Storage 티어별 분리 한도:** PAYG 계정에서는 Standard **10GB** / Infrequent **10GB** / Archive **10GB**로 각각 분리 집계된다(Always Free 전용 계정의 합산 20GB와 다름).

---

## 4. 과금 원천 차단을 위한 통제 기준 (Hard Controls)

| 영역 | 프로젝트 상한 | 강제 통제 수단 |
|---|---|---|
| **ARM (`A1.Flex`)** | 2 OCPU / 12GB RAM | `infra/variables.tf` `validation` + `scripts/verify.sh` Plan JSON 합산 검사 |
| **AMD (`E2.1.Micro`)** | 최대 2대 | `scripts/verify.sh` Plan JSON 대수 검사 |
| **Block Storage** | Boot+Block 합계 **200GB** (100+50+50), VPU ≤ 10 | `check "storage_within_free_tier"`, `create_before_destroy` 금지, 추가 볼륨/OCI 볼륨 백업 블랙리스트 |
| **Object Storage** | **Standard 10GB** 이내 / 월 **API 요청 50,000건** 이내 | 버킷 `versioning = Disabled`·`auto_tiering = Disabled`, `restic` 중복 제거 + 일 1회 백업 / 주 1회 `forget --prune` (`--pack-size 16`) |
| **Outbound 트래픽** | 월 **10TB** 이내 | Tailscale Exit Node(`node-ops-amd1`) 포함 월간 트래픽 추적 (`docs/STATUS.md`) |
| **예산 알림** | **월 \$1 경보** | OCI 콘솔 **`free-tier-alert`** 활성 유지 (`infra/budget.tf`는 중복 방지를 위해 `var.create_budget = false` 유지) |
| **금지 유료 리소스** | 0개 | NAT Gateway, Service Gateway, Bastion, OCI Load Balancer, 추가 Public IP — `scripts/verify.sh` 자동 차단 |

---

## 5. 후속 영향 (Consequences)

* PAYG로 유휴 회수 위험은 사라졌으나, **하드웨어 장애·OS/컨테이너 손상·인적 실수**에 대비해 Phase 4 일일 암호화 백업(`scripts/backup_to_oci.sh`)과 분기 1회 복원 리허설(`docs/runbooks/restore.md`)은 동일하게 필수 유지한다.
* 매월 1회 OCI 콘솔 **Billing & Cost Management → Cost Analysis**에서 \$0.00 여부와 Object Storage 용량(<10GB)·API 요청 수(<50,000건)를 점검한다.
