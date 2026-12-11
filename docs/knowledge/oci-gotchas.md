# OCI & Stack Knowledge Base (Domain Gotchas)

AGENTS.md 4장에서 분리된 문서. 코드 작성 전 해당 절을 반드시 반영한다.

---

## 1. Terraform OS 이미지 갱신으로 인한 인스턴스 강제 재생성 방지 (CRITICAL)
* **문제:** `data.oci_core_images`로 최신 이미지를 동적 조회하면, 새 패치 이미지 배포 후 `terraform apply`만으로 서버가 삭제·재생성되어 데이터가 유실된다.
* **기준:** 모든 `oci_core_instance`에 아래 구문을 포함한다.
  ```hcl
  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],   # cloud-init 수정이 재생성을 유발하지 않도록
      defined_tags,
      freeform_tags,
    ]
  }
  ```
* **대안:** `var.image_id`로 이미지 OCID를 고정(권장)하고 data source 조회는 "새 이미지 확인용"으로만 쓴다.
* **이미지 OCID:** 플랫폼(Ubuntu) 이미지 OCID는 공개 값이라 `.tf`에 넣어도 된다(verify.sh 시크릿 검사 대상 아님). 다만 리전별로 다르므로 `var.image_id`로 받아 `terraform.tfvars`에 두는 방식을 권장한다.
* `ignore_changes`가 있어도 부트볼륨 크기, VPU, shape 변경은 재생성/중단을 유발할 수 있다 → **plan에서 `must be replaced`/`delete` 0개 확인** (AGENTS.md 2.4 Plan Gate).
* 부트볼륨 크기: `source_details { boot_volume_size_in_gbs = 100 }` 로 명시. VPU: `boot_volume_vpus_per_gb = 10`.

## 2. Ubuntu 방화벽: iptables vs UFW + Docker
* **문제:** OCI Ubuntu 이미지는 `/etc/iptables/rules.v4`에 `REJECT --reject-with icmp-host-prohibited`가 있어 80/443이 막힌다. UFW를 켜면 Docker의 iptables 체인과 충돌한다.
* **기준:** OCI Security List를 **단일 방화벽**으로 쓰고 호스트 UFW는 켜지 않는다. 부트스트랩에서 기본 `REJECT` 규칙만 제거한다.
* **안전 절차 (SSH 끊김 방지):**
  1. `iptables -S INPUT`으로 정책이 ACCEPT인지 확인.
  2. 규칙 삭제는 **멱등**하게 (`iptables -C`로 존재 확인 후 `-D`).
  3. **두 번째 SSH 세션**으로 접속이 유지되는지 확인.
  4. 확인 후에만 `netfilter-persistent save`.
* Security List 기본 원칙: 22는 `var.admin_cidr`(또는 Tailscale), 80/443은 공개, 그 외 최소화.
* **유동 IP 운영:** 가정용 공인 IP는 바뀔 수 있다. Phase 1~2 초기에는 현재 공인 IP `/32`를 `var.admin_cidr`에 넣고, Tailscale 개통 후 SSH 경로를 Tailscale 내부망으로 옮긴 뒤 22번 규칙을 제거/축소한다. IP가 바뀌어 접속이 막히면 `terraform.tfvars`의 `admin_cidr`만 갱신해 plan(변경 1건, destroy 0) 확인 후 apply한다.

## 3. ARM Out of Capacity
* 오사카는 단일 AD → `data.oci_identity_availability_domains`의 `[0].name` 사용.
* `retry_apply.sh|ps1` 규칙:
  * **실행 자체가 apply로 간주** → 시작 전 `make plan` 결과를 보여주고 사용자 승인 1회.
  * 간격 60~120초(지터), **최대 시도 횟수(기본 60)·총 시간 상한(기본 6시간)** 필수.
  * `Out of host capacity` / `Out of capacity` 문자열일 때만 재시도. 인증·문법·**할당량 초과·LimitExceeded** 등은 즉시 중단.
  * 종료 코드와 stderr를 함께 판단하고 `infra/scripts/retry_apply.log`(gitignore)에 기록.
  * 시작 시 `make verify` 실행.

## 4. AMD Micro (1GB) OOM
* `bootstrap_amd.sh` 최우선: **2GB Swap** 생성(`/swapfile`, `fstab` 등록) + `vm.swappiness=10`.
* 모든 컨테이너: `mem_limit`, `memswap_limit`, `cpus`, `restart: unless-stopped`, `healthcheck`.
* 빌드(`docker build`)는 AMD Micro에서 하지 않는다. 레지스트리의 이미지를 사용.

## 5. 멀티 아키텍처
* ARM 노드는 `linux/arm64` 지원 이미지만. AMD는 `linux/amd64`.
* 이미지 조회: ARM은 `shape = "VM.Standard.A1.Flex"`, AMD는 `shape = "VM.Standard.E2.1.Micro"`로 정확히 필터.

## 6. Coolify (CRITICAL)
* **프록시:** Coolify의 Traefik/Caddy가 80/443을 점유 → 호스트에 별도 Nginx/Caddy 금지.
* **Docker:** Snap Docker 금지. Coolify 공식 설치 스크립트에 위임.
* **설치 스크립트 실행:** `curl | bash`를 바로 실행하지 않는다. 다운로드 → 내용 확인 → 사용자 승인 → 실행. 버전 고정 가능하면 고정.
* **Root SSH:** Coolify는 localhost:22로 root 접속. `PermitRootLogin prohibit-password` 유지, 공개키 연동이 깨지지 않게 관리.
* **관리 포트 비노출:** 8000(UI), **6001/6002(실시간/터미널)** 를 Security List에서 `0.0.0.0/0`으로 열지 않는다. 최초 설정은 `ssh -L 8000:localhost:8000 ubuntu@<ARM_IP>` 또는 Tailscale.
* **Coolify 데이터 백업:** `/data/coolify`(DB 포함)와 `.env`의 `APP_KEY` 등을 암호화 백업에 포함. 키 분실 시 복구 불가.

## 7. Tailscale Exit Node
* `/etc/sysctl.d/99-tailscale.conf`: `net.ipv4.ip_forward = 1`, `net.ipv6.conf.all.forwarding = 1`.
* `tailscale up --advertise-exit-node` 후 Admin Console 승인 필요(Runbook에 명시).
* `node-ops-amd1` Security List에 UDP 41641 인바운드 허용.
* Auth Key는 코드·로그에 남기지 않는다(`TS_AUTHKEY` 환경변수로만 전달, 일회용/만료형 권장).
* Exit Node 트래픽은 OCI 아웃바운드로 집계 → 월 10TB 이내인지 STATUS.md에서 추적.

## 8. n8n / MCP
* Coolify 배포 시 `WEBHOOK_URL`을 실제 HTTPS 도메인으로 지정.
* MCP 엔드포인트는 Bearer Token/Header 인증 필수. 토큰은 Coolify 시크릿으로만 관리.

## 9. 백업 & 유휴 회수
* 인위적 CPU 부하 금지(약관 위반).
* `backup_to_oci.sh`: 일일 암호화 백업 + 로그 로테이션.
  * Customer Secret Key(권한 제한) + `restic`/`rclone`, 또는 Instance Principal(Dynamic Group + Policy를 `infra/iam.tf`에 포함).
  * **암호화 키(restic 비밀번호)는 서버 밖(오프라인)에도 보관.** 키 분실 = 백업 전체 손실.
  * 백업 대상: 앱 데이터, `/data/coolify`, **terraform.tfstate(암호화)**.
  * 성공 시 하트비트 전송(Healthchecks.io 등), 실패 시 Discord/Telegram 알림.
  * **복원 리허설**을 Phase 4 완료 조건으로 한다 (분기 1회 권장).
  * Object Storage API 월 50,000건 이내가 되도록 설계(2절 `free-tier-limits.md`).

## 10. 운영 위생
* **디스크:** Docker 로그 `max-size=10m`, `max-file=3` (`/etc/docker/daemon.json`), 주 1회 `docker system prune -f` (볼륨 제외).
* **패치:** `unattended-upgrades` 활성화, 커널 업데이트 후 재부팅 윈도우를 정하고 STATUS.md에 기록.
* **이미지 태그:** `latest` 금지, 업그레이드는 ADR/STATUS에 기록.
* **알림:** 디스크 80% 이상, 백업 실패, 서비스 다운을 Uptime Kuma → Discord/Telegram.

## 11. Terraform State
* 기본: 로컬 backend + 암호화 백업(tfstate는 시크릿 포함). 대안으로 OCI Object Storage S3 호환 backend가 있으나 **20GB/요청 한도에 영향**이 있으니 ADR로 결정한다.
* `.terraform.lock.hcl` 커밋, `required_version`·provider 버전 고정.
* tfstate 유실 시 `terraform import`로 복구하는 절차를 `docs/runbooks/tfstate-recovery.md`에 유지.
