# Runbook — Terraform State(`terraform.tfstate`) 복구 절차

로컬 `infra/terraform.tfstate` 파일이 유실·손상되었을 때 OCI 리소스를 삭제·재생성하지 않고 안전하게 상태를 복구하는 절차서이다.

> 근거 문서: [`AGENTS.md`](../../AGENTS.md) 2.3·2.4장, [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 11장, [`docs/runbooks/restore.md`](restore.md)

---

## 1. 1차 복구 — 암호화 백업에서 복원 (권장)

Phase 4 `restic/tfstate` 암호화 스냅샷이 있는 경우 가장 빠르고 안전하다.

```powershell
$env:AWS_ACCESS_KEY_ID = "<CUSTOMER_SECRET_ACCESS_KEY>"
$env:AWS_SECRET_ACCESS_KEY = "<CUSTOMER_SECRET_KEY>"
$env:AWS_DEFAULT_REGION = "ap-osaka-1"
$env:RESTIC_REPOSITORY = "s3:https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com/oci-osaka-encrypted-backups/restic/tfstate"
$env:RESTIC_PASSWORD = "<OFFLINE_RESTIC_PASSWORD>"

restic snapshots --tag tfstate
restic restore latest --target C:\temp\tfstate-restore
```
1. 복원된 `terraform.tfstate`를 `d:\work\oci-infra\infra\terraform.tfstate`로 이동하고 `C:\temp\tfstate-restore`를 삭제한다.
2. `make init` → `make plan`을 실행해 **`No changes. Your infrastructure matches the configuration.`** (및 `destroy/replace 0건`)을 확인한다.

---

## 2. 2차 복구 — 백업 유실 시 `terraform import` 수동 재수입

백업 파일까지 모두 유실된 경우에도 OCI 클라우드 리소스는 그대로 유지되어 있으므로, `terraform import`로 12개 리소스를 빈 상태 파일에 다시 연결한다.

> **주의 (`AGENTS.md` 2.4절):** `terraform import`는 상태를 변경하는 작업이므로 반드시 사용자 승인 후 실행하며, 모든 수입 완료 전에는 `terraform apply`를 절대 실행하지 않는다.

### 2.1 사전 준비
1. `infra/terraform.tfvars`가 로컬에 존재하는지 확인하고 `make init`을 실행한다.
2. OCI 콘솔(오사카 리전 `ap-osaka-1`)에서 아래 리소스들의 OCID를 조회한다:
   * VCN (`oci-osaka-vcn`), Internet Gateway (`oci-osaka-igw`), Route Table (`oci-osaka-public-rt`), Security List (`oci-osaka-public-sl`), Public Subnet (`oci-osaka-public-subnet`)
   * NSG (`oci-osaka-tailscale-exit-nsg`) 및 인그레스 룰 ID (`UDP 41641`)
   * 인스턴스 3대 (`node-main-arm`, `node-ops-amd1`, `node-worker-amd2`)
   * Object Storage 네임스페이스(`ax221rb5w1ow`) 및 버킷(`oci-osaka-encrypted-backups`)

### 2.2 12개 리소스 Import 명령어

```bash
# 1. 네트워크 (7개)
terraform -chdir=infra import oci_core_vcn.main <VCN_OCID>
terraform -chdir=infra import oci_core_internet_gateway.main <IGW_OCID>
terraform -chdir=infra import oci_core_route_table.public_rt <RT_OCID>
terraform -chdir=infra import oci_core_security_list.public_sl <SL_OCID>
terraform -chdir=infra import oci_core_subnet.public_subnet <SUBNET_OCID>
terraform -chdir=infra import oci_core_network_security_group.tailscale_exit_nsg <NSG_OCID>
terraform -chdir=infra import oci_core_network_security_group_security_rule.tailscale_udp_41641 networkSecurityGroups/<NSG_OCID>/securityRules/<RULE_ID>

# 2. 컴퓨트 인스턴스 (3개 — lifecycle.ignore_changes 덕분에 OS 이미지 변경으로 재생성되지 않음)
terraform -chdir=infra import oci_core_instance.node_main_arm <NODE_MAIN_ARM_OCID>
terraform -chdir=infra import oci_core_instance.node_ops_amd1 <NODE_OPS_AMD1_OCID>
terraform -chdir=infra import oci_core_instance.node_worker_amd2 <NODE_WORKER_AMD2_OCID>

# 3. Object Storage 백업 버킷 및 Lifecycle Policy (2개)
terraform -chdir=infra import oci_objectstorage_bucket.backup n/ax221rb5w1ow/b/oci-osaka-encrypted-backups
terraform -chdir=infra import oci_objectstorage_object_lifecycle_policy.backup_retention n/ax221rb5w1ow/b/oci-osaka-encrypted-backups/l
```

### 2.3 Import 후 필수 검증 (Plan Gate)
1. `make plan` 실행 → `scripts/verify.sh --plan infra/tfplan.json` 결과에서:
   * **`destroy` / `replace` 항목이 정확히 0건**인지 확인 (특히 3개 `oci_core_instance`와 `oci_objectstorage_bucket.backup`에 replace가 뜨면 즉시 중단하고 원인 속성 확인!)
   * 무료 한도 합계(`ARM 2/12GB`, `AMD 2대`, `Boot 200GB`, `VPU <= 10`) PASS 확인
2. 복구가 완료되면 즉시 Section 1의 암호화 백업을 다시 수행해 최신 `terraform.tfstate` 스냅샷을 저장한다.
