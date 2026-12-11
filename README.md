# OCI Osaka Always Free Infrastructure (`oci-infra`)

오라클 클라우드(OCI) 오사카 리전(`ap-osaka-1`)의 **Always Free 한도($0 유지)** 안에서 Terraform(IaC)과 Docker/Coolify 기반 개인 클라우드 허브를 구축·운영하는 프로젝트입니다.

모든 인프라 변경은 코드로 관리되며, AI 에이전트(Antigravity)와 협업할 때도 과금·보안 사고·서버 강제 재생성을 원천 차단하도록 자동화된 가드레일(`AGENTS.md` + `scripts/verify.sh`)을 적용합니다.

---

## 1. 아키텍처 및 무료 한도 배분

> 공식 한도 근거 및 검증 기준: [`docs/knowledge/free-tier-limits.md`](docs/knowledge/free-tier-limits.md)

### 노드 구성 (총 스토리지 200GB / Zero-Headroom)

| 노드 이름 | Shape | 사양 | 부트 볼륨 (VPU) | 주요 역할 |
|---|---|---|---|---|
| `node-main-arm` | `VM.Standard.A1.Flex` | 2 OCPU / 12GB RAM (`arm64`) | 100GB (10) | Coolify, n8n(원격 MCP), Vaultwarden, 웹/API 서비스 |
| `node-ops-amd1` | `VM.Standard.E2.1.Micro` | 1/8 OCPU / 1GB RAM + 2GB Swap (`amd64`) | 50GB (10) | Tailscale Exit Node(일본 IP VPN), Uptime Kuma 모니터링 |
| `node-worker-amd2` | `VM.Standard.E2.1.Micro` | 1/8 OCPU / 1GB RAM + 2GB Swap (`amd64`) | 50GB (10) | 봇, 크롤러, 독립 실행 MCP 서버 및 워커 |

### 공통 무료 자원 상한

* **리전:** `ap-osaka-1` 고정 (단일 AD)
* **블록 스토리지:** Boot + Block 합계 **200GB 엄수** (추가 블록 볼륨, OCI 볼륨 백업 정책, `create_before_destroy` 금지)
* **오브젝트 스토리지:** 보수적 기준 **Standard 10GB 이내** / 월 API 요청 50,000건 이내 (암호화 백업 + Lifecycle Policy 자동 정리)
* **아웃바운드 트래픽:** 월 10TB 이내 (Tailscale Exit Node 트래픽 포함)
* **금지 리소스:** NAT Gateway, Service Gateway, Bastion, OCI Load Balancer, 추가 Public IP, VPU > 10
* **예산 알림:** OCI 콘솔에 `free-tier-alert`가 이미 활성 상태이므로 `budget.tf`는 기본 비활성화(`var.create_budget = false`)로 유지

---

## 2. 디렉터리 구조

```text
.
├── README.md                    # 프로젝트 개요, 아키텍처, 실행 가이드 (본 문서)
├── AGENTS.md                    # AI 에이전트(Antigravity) 하네스 및 절대 제약 규칙
├── Makefile                     # 표준 실행 명령어 (verify, fmt, init, plan, apply)
├── .gitignore / .gitattributes  # 시크릿·상태 파일 제외 / LF 줄바꿈 강제
├── docs/
│   ├── STATUS.md                # 현재 Phase, 배포 서비스, 자원 여유분 현황판
│   ├── architecture.md          # 네트워크·포트·서브도메인 매핑 및 변경 이력
│   ├── decisions/               # ADR (아키텍처 의사결정 기록)
│   ├── knowledge/               # OCI 도메인 노하우 및 무료 한도 기준
│   │   ├── free-tier-limits.md
│   │   └── oci-gotchas.md
│   └── runbooks/                # 서비스별 설치·복구 절차서 (coolify, n8n-mcp, tailscale, restore)
├── infra/                       # OCI Terraform 코드 (Phase 1)
│   ├── providers.tf             # Terraform 및 OCI Provider 버전 고정
│   ├── variables.tf             # 한도 validation 및 check 블록 포함
│   ├── terraform.tfvars.example # 입력 변수 템플릿 (실제 값은 terraform.tfvars에 로컬 보관)
│   ├── network.tf               # VCN, IGW, Route Table, Security Lists
│   ├── compute.tf               # ARM 1대 + AMD Micro 2대 (lifecycle 보호 포함)
│   ├── storage_backup.tf        # 백업용 Object Storage Bucket + Lifecycle Policy
│   ├── budget.tf                # 선택적 $1 예산 알림 (기본 create_budget = false)
│   ├── outputs.tf               # Public IP 및 SSH 접속 명령어 출력
│   └── scripts/                 # ARM Out of Capacity 대응 재시도 스크립트 (sh / ps1)
├── scripts/
│   ├── verify.sh                # 정적 가드레일 + Plan JSON 수치·파괴 자동 검사기
│   ├── bootstrap_arm.sh         # ARM 노드 초기화 (Coolify 사전 요건 반영)
│   ├── bootstrap_amd.sh         # AMD Micro 초기화 (2GB Swap 선행 + Docker)
│   ├── setup_tailscale_exit.sh  # 오사카 VPN Exit Node 설정
│   └── backup_to_oci.sh         # 일일 암호화 백업 및 알림 크론잡
└── stacks/                      # Coolify 외부 독립 Docker Compose 스택
    ├── ops-amd1/                # Uptime Kuma 등 운영 스택
    └── worker-amd2/             # 봇, 크롤러, 독립 MCP 서버 스택
```

---

## 3. 사전 준비 (로컬 환경)

### 필수 도구
* **Terraform**, **jq**, **GNU Make**, **Git Bash**
  ```powershell
  # Windows (PowerShell)
  winget install --id Hashicorp.Terraform -e
  winget install --id jqlang.jq -e
  winget install --id GnuWin32.Make -e
  ```
* `make` 없이도 `bash scripts/verify.sh [--strict] [--no-docker] [--plan infra/tfplan.json]`으로 동일하게 검증할 수 있습니다.

### 인증 키 및 외부 계정 (프로젝트 폴더 외부 보관)
* **OCI API 개인키 (`.pem`):** `~/.oci/` 경로에 보관 (Tenancy OCID, User OCID, Fingerprint 확인)
* **SSH 키 쌍 (`ed25519`):** `~/.ssh/oci_id_ed25519(.pub)`
* **Tailscale 계정:** 오사카 VPN Exit Node 및 내부망 관리 접속용
* **도메인 / Cloudflare DNS (선택):** Coolify 자동 HTTPS 및 n8n 원격 MCP 엔드포인트용

---

## 4. 표준 작업 흐름 및 명령어

모든 인프라 변경은 **검증(`verify`) → 계획(`plan`) → 사람 승인 → 적용(`apply`)** 순서를 따릅니다.

```bash
# 1. 정적 가드레일 검사 (한도, 금지 리소스, 시크릿, LF 줄바꿈, 문법)
make verify

# 2. Terraform 포맷 및 초기화
make fmt
make init

# 3. 실행 계획 생성 + Plan JSON 한도 합계·파괴(destroy/replace) 자동 검사
make plan

# 4. [승인 게이트] destroy/replace 0건 및 한도 통과 확인 후 실제 적용
make apply
```

### 초기 배포 시 로컬 변수 설정
1. `infra/terraform.tfvars.example`을 `infra/terraform.tfvars`로 복사합니다.
2. OCI OCID, Fingerprint, `.pem` 경로, SSH 공개키, 현재 공인 IP(`/32`)를 입력합니다.
3. `*.tfvars`, `*.tfstate*`, `*.pem`, `.env`, `tfplan*` 파일은 `.gitignore`로 커밋이 차단되며, AI 에이전트도 내용을 읽거나 출력하지 않습니다.

---

## 5. 핵심 운영·보안 원칙

* **인스턴스 재생성 방지:** 모든 `oci_core_instance`에 `prevent_destroy = true`와 `ignore_changes(source_details[0].source_id, metadata["user_data"], defined_tags, freeform_tags)`를 적용해 OS 패치 이미지 배포로 인한 서버 초기화를 차단합니다.
* **단일 방화벽 운영:** 호스트 OS에서 `UFW`를 켜지 않고 OCI Security List를 단일 방화벽으로 운영합니다. Ubuntu 기본 `iptables`의 `REJECT` 규칙만 안전하게 제거합니다.
* **관리 포트 비노출:** SSH(22)는 `var.admin_cidr`(Tailscale 개통 후 내부망 전환)로 제한하며, Coolify 관리 포트(`8000`, `6001`, `6002`)는 `0.0.0.0/0`에 절대 개방하지 않습니다.
* **컨테이너 위생:** Docker 이미지는 `:latest` 태그를 금지하고 버전을 고정하며, 모든 컨테이너에 `mem_limit`, `restart`, `healthcheck`, 로그 로테이션을 적용합니다.
* **재해 복구 전제:** OCI 무료 계정의 유휴 회수(Idle Reclamation) 가능성에 대비해 `/data/coolify`, 앱 데이터, 암호화된 `terraform.tfstate`를 매일 Object Storage로 암호화 백업하고 암호화 키는 오프라인으로 별도 보관합니다.

---

## 6. 구축 로드맵

| Phase | 목표 | 완료 기준 (Exit Criteria) |
|---|---|---|
| **Phase 0** | 저장소 골격·가드레일 | `make verify` 통과, `.gitignore`/`.gitattributes`/`Makefile`/`docs/STATUS.md` 준비 |
| **Phase 1** | Terraform 인프라 | `make plan` 한도 통과·destroy 0건, 승인 후 apply 성공, 3노드 SSH 접속 확인 |
| **Phase 2** | 노드 부트스트랩 | Swap·Docker·iptables 정리·fail2ban 완료, Tailscale 연결, 재부팅 후 정상 |
| **Phase 3** | Coolify·핵심 서비스 | HTTPS 도메인 연결, 8000 외부 비노출, n8n/MCP 및 서비스 healthcheck 통과 |
| **Phase 4** | 백업·모니터링 | 일일 암호화 백업 성공 + **복원 리허설 1회 성공**, 하트비트·장애 알림 동작 |
| **Phase 5** | 점진적 고도화 | `docs/STATUS.md` 기준 자원 여유분 계산 후 신규 서비스·워크로드 추가 |

---

## 7. 주요 문서

* [`AGENTS.md`](AGENTS.md) — 에이전트 운영 규칙, 승인 게이트, 검증 루프
* [`docs/STATUS.md`](docs/STATUS.md) — 현재 진행 단계, 노드별 자원 사용량, 배포 서비스 목록
* [`docs/architecture.md`](docs/architecture.md) — 네트워크 토폴로지, 포트·서브도메인 매핑
* [`docs/knowledge/free-tier-limits.md`](docs/knowledge/free-tier-limits.md) — OCI Always Free 공식 한도 및 Terraform 검증 코드
* [`docs/knowledge/oci-gotchas.md`](docs/knowledge/oci-gotchas.md) — OCI Ubuntu 방화벽, Out of Capacity, Coolify, 백업 실전 주의사항