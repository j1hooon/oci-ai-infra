# OCI Osaka Always Free Cloud & AI Automation Platform (`oci-infra`)

[![OCI Always Free](https://img.shields.io/badge/OCI-Always%20Free%20(%240%2Fmo)-F80000?style=flat-square&logo=oracle&logoColor=white)](docs/knowledge/free-tier-limits.md)
[![Terraform](https://img.shields.io/badge/IaC-Terraform-7B42BC?style=flat-square&logo=terraform&logoColor=white)](infra/)
[![Guardrails](https://img.shields.io/badge/Guardrails-verify.sh%20(FAIL%200)-10B981?style=flat-square)](scripts/verify.sh)
[![Live Demo](https://img.shields.io/badge/Live%20Demo-news.j1hoon.store-4F46E5?style=flat-square)](https://news.j1hoon.store)

오라클 클라우드(OCI) 오사카 리전(`ap-osaka-1`) **Always Free 한도($0/월) 3노드** 위에서 Terraform(IaC), Tailscale 사설망, Coolify/Traefik 리버스 프록시, 무료 티어 멀티 프로바이더 LLM 게이트웨이, 원격 MCP 하이브리드 RAG, 그리고 풀스택 클라우드·IT 브리핑 서비스까지 일관된 보안·비용 가드레일 아래 구축·운영하는 개인 클라우드 인프라 플랫폼입니다.

* **Live Demo (Step C-3 `cloud-news`):** [https://news.j1hoon.store](https://news.j1hoon.store) — 19개 클라우드·보안·엔지니어링·테크 피드 자동 수집, 무료 티어 LLM 한국어 브리핑, 릴리스·보안 타임라인 대시보드 (`FastAPI + SQLite + React/Vite/shadcn/ui`, 저사양 워커 노드 실측 `~54MiB`)

---

## 1. 전체 아키텍처

```mermaid
flowchart TB
  User["User / Browser / Antigravity MCP Client"]
  CF["Cloudflare DNS & Proxy<br/>(Full strict SSL · ACME Rule · Rate Limit)"]

  subgraph ARM["node-main-arm (A1.Flex · 2 OCPU · 12GB RAM · 100GB · arm64)"]
    Proxy["coolify-proxy (Traefik v3.8)<br/>Let's Encrypt HTTP-01 · Dynamic File Provider"]
    Coolify["Coolify 4.7.10<br/>(Tailscale Only :8000)"]
    Vault["Vaultwarden 1.37.5<br/>vault.j1hoon.store (512m)"]
    N8N["n8n 3.6.2 (1536m)<br/>n8n.j1hoon.store<br/>• Core LLM Gateway (4-Provider / 4-Lane)<br/>• Remote MCP Server (5 Tools, Bearer Auth)<br/>• AI Notification Hub & LLM JSON Webhook"]
    PG["coolify-db (PostgreSQL 15)<br/>Dedicated knowledge DB<br/>(JSONB Embedding Hybrid RAG)"]
  end

  subgraph WORKER["node-worker-amd2 (E2.1.Micro · 1/8 OCPU · 1GB+2GB Swap · 50GB · amd64)"]
    News["cloud-news (FastAPI + SQLite + React SPA)<br/>Tailscale-Only :8080 · 256m cap (~54MiB)<br/>Track A (10 Feeds, 6h) · Track B (9 Feeds, 08:00 KST Top 5)"]
  end

  subgraph OPS["node-ops-amd1 (E2.1.Micro · 1/8 OCPU · 1GB+2GB Swap · 50GB · amd64)"]
    TS["Tailscale Exit Node (Osaka VPN)<br/>WireGuard Mesh (UDP 41641)"]
    Kuma["Uptime Kuma 2.5.13-slim<br/>(Tailscale Only :3001 · 384m)"]
    Beszel["Beszel Hub 0.21.2<br/>(Tailscale Only :8090 · 192m)<br/>+ 3-Node Agents (:45876, Docker :ro)"]
  end

  ExtLLM["Free-Tier LLM APIs<br/>(Gemini · Groq · Cloudflare AI · OpenRouter)"]
  Feeds["19 Verified RSS/Atom Feeds<br/>(OCI/AWS/GCP/CF · GitHub Eng · InfoQ · THN · HN · GeekNews)"]
  Discord["Discord Webhook Alerts<br/>(Briefings · Releases · Disk/Backup)"]
  OCI["OCI Object Storage<br/>(restic AES-256 Daily Backup · <=10GB)"]

  User -->|HTTPS| CF
  CF -->|HTTPS 443| Proxy
  Proxy --> Vault
  Proxy --> N8N
  Proxy -->|"Tailscale WireGuard<br/>(Dynamic Route · No Public :8080)"| News
  N8N --> PG
  N8N --> ExtLLM
  Feeds --> News
  News -->|"/webhook/llm-json"| N8N
  News --> Discord
  N8N --> Discord
  Kuma -.->|"Health & Backup Heartbeat"| ARM
  Kuma -.->|"Health"| WORKER
  Beszel -.->|"Metrics over Tailscale"| ARM
  Beszel -.->|"Metrics over Tailscale"| WORKER
  ARM -->|"Nightly restic + pg_dump"| OCI
  OPS -->|"Nightly restic"| OCI
```

---

## 2. 완료된 핵심 시스템 요약 (Phase 0 ~ Phase 5 완료)

| 영역 | 구성 요소 | 핵심 설계 및 운영 수치 |
|---|---|---|
| **멀티노드 인프라 & 네트워크/보안** | Terraform (`infra/`), OCI VCN/IGW/Security List, Cloudflare Proxy(`Full strict`), Coolify, Vaultwarden, Tailscale | • 총 자원: **ARM 2 OCPU / 12GB** + **AMD Micro 2대(각 1GB + 2GB Swap)** + **Boot 200GB(100+50+50, Zero-Headroom)**<br>• 전 인스턴스 `prevent_destroy = true` + `ignore_changes(source_id)` 재생성 차단<br>• SSH(22) `admin_cidr` 제한, Coolify(`8000`/`6001`/`6002`)·Kuma(`3001`)·Beszel(`8090`/`45876`)·`cloud-news`(`8080`) **공인 포트 전면 비노출** |
| **관측성 & 암호화 백업** | Beszel Hub & 3노드 Agent, Uptime Kuma, `restic` AES-256, OCI Object Storage | • 모든 컨테이너 고정 버전 태그(`:latest` 금지), `mem_limit`/`memswap_limit`/`healthcheck`/`json-file` `10m×3` 로그 로테이션 강제<br>• `restic` 일일 암호화 백업(SQLite `.backup` + `coolify`/`knowledge` `pg_dump` + Coolify `.env`/SSH 키/Traefik 동적 라우트) + 주간 `forget --group-by host,tags --prune` + **격리 복원 리허설(`PRAGMA integrity_check=ok`) 검증 완료**<br>• Uptime Kuma Push 백업 하트비트 + 3노드 6시간 주기 디스크 `>=80%` Discord 경보 (`node-worker-amd2`는 백업 키 노출 최소화를 위해 디스크 감시만 유지) |
| **AI 라우팅 & 개인 지식 저장소** | `[Core] LLM Gateway`, `[C1] AI Notification Hub`, `[C2] Remote MCP Server` (`oci-n8n-hub`), `PostgreSQL 15` | • **100% 무료 4-Provider(Gemini · Groq · Cloudflare Workers AI · OpenRouter) / 4-Lane(`FAST`/`LONG`/`SMART`/`EMBED`)** 자동 폴백, 차등 타임아웃(`15s`/`28s`), 제공사별 추론 토큰 소진(`EMPTY_RESPONSE`) 방어<br>• Streamable HTTP(`mcpTrigger` v2.1 + Bearer Auth) 원격 MCP 5종(`research_reference_url` SSRF 방어, `distill_long_context`, `notify_discord`, `save_knowledge`, `search_knowledge`)<br>• 별도 벡터 DB 없이 기존 `coolify-db`(`PostgreSQL 15`) 전용 `knowledge` DB에 **`JSONB` 임베딩(`@cf/baai/bge-m3` 1024차원) + 코사인(0.75)/키워드(0.25) 하이브리드 RAG** 구현 |
| **`cloud-news` (`news.j1hoon.store`)** | `Python 3.12 + FastAPI + SQLite WAL`, `React + TypeScript + Vite + Tailwind + shadcn/ui` | • 단일 컨테이너 풀스택 앱(`node-worker-amd2` 배치, `256m` 상한 / **실측 `~54MiB`**)<br>• **트랙 A(10개 피드, 6시간 주기):** GitHub Releases 6종 + AWS/GCP/Oracle 보안 권고 + OCI Release Notes(핵심 인프라 키워드 필터), 신규 소스 자동 무알림 baseline 시드, 신규 건만 `/releases/{id}` + Discord 링크 알림<br>• **트랙 B(9개 피드, 매일 08:00 KST):** 공식 블로그 `72h`/커뮤니티 `30~36h` 차등 룩백, 이전 일자 중복·임베디드 취미 노이즈 제거, 코드 레벨 **동일 소스 최대 2건·최소 3개 소스 혼합** 강제 + PQC·인프라·AI DevX 우선 LLM 큐레이션 → `/briefings/{YYYY-MM-DD}` + 5줄 Discord 링크<br>• Cold Start `baseline` 과거 폭탄 발송 차단, 공개 읽기 API + Bearer 보호 쓰기 API(`/api/admin/*`) |

---

## 3. 실전 트러블슈팅 & 보안 설계 하이라이트 (5선)

1. **저사양 노드(`952MiB` RAM) OOM 회피 멀티스테이지 빌드 & 경량 런타임:** `node-worker-amd2`(`E2.1.Micro`)에서 React/Vite 빌드 OOM을 막기 위해 2GB Swap 선행 구성과 `Dockerfile` Stage 1 `NODE_OPTIONS="--max-old-space-size=512"`를 적용해 **피크 RAM `566MiB` / Swap `214MiB`로 OOM 0회 빌드**를 달성했고, 런타임은 비루트 단일 프로세스로 **`~54MiB`**(`256MiB` 상한 대비 21%)를 유지합니다.
2. **공인 포트 무개방 Tailscale 전용 바인딩 & 동적 프록시 연동:** `cloud-news`를 워커 노드 Tailscale 사설망(`:8080`)에만 바인딩하고 `node-main-arm` 기존 `coolify-proxy`(Traefik v3.8 `--providers.file.watch=true`) 동적 라우트로 연결해, 추가 터널 데몬이나 OCI Security List 포트 개방 없이 `Let's Encrypt` + Cloudflare `Full (strict)` HTTPS를 무중단 개통했습니다.
3. **로그 민감 경로 차단(`httpx`) & Docker Compose `.env` `$` 치환 해결:** `httpx`/`httpcore` 로거 레벨을 `WARNING`으로 상향해 컨테이너 stdout의 Discord Webhook URL 노출을 **`0건`** 으로 차단했고, Docker Compose v2가 `.env` 내 따옴표 없는 `$` 문자열을 환경변수로 치환해 n8n Webhook `403`을 유발한 원인을 진단·해결(작은따옴표 리터럴 고정 + 신규 내부 시크릿 `openssl rand -hex 32` 표준화)한 뒤 `oci-n8n-hub` 트러블슈팅 카드로 자산화했습니다.
4. **`knowledge` DB 백업 누락 보강 & `restic forget --group-by host,tags` 버그 해결:** 실제 백업 감사에서 `pg_dump` 단일 DB 지정으로 누락된 `knowledge` DB(`knowledge-db.sql`)와 Traefik 동적 라우트를 추가하고, 매 실행마다 달라지는 `mktemp` 스테이징 경로 때문에 `restic` 기본 그룹화(`host,paths`)가 구 스냅샷을 삭제하지 못하던 버그를 `--group-by host,tags` + `--dry-run` 선검증 후 `--prune`으로 해결했습니다(`4.12 MiB` 회수, 총 **`15.18 MiB / 10 GiB`** 유지).
5. **워커 노드(`node-worker-amd2`) 최소 권한 분리 & 정적 가드레일 (`scripts/verify.sh`):** 외부 RSS/웹 피드를 수집하는 워커 노드에는 OCI 백업 자격증명(`Customer Secret Key`·`RESTIC_PASSWORD`)을 배치하지 않고 6시간 디스크 감시만 유지해 침해 시 백업 저장소 접근을 원천 차단하며, 모든 변경은 `make verify`(`PASS 55 / FAIL 0`)로 비용·보안·Compose·Plan 파괴 0건을 자동 검증합니다.

---

## 4. 저장소 구조 및 문서 인덱스

```text
.
├── README.md                        # 프로젝트 개요, 아키텍처, 하이라이트 (본 문서)
├── AGENTS.md                        # AI 에이전트 하네스, 하드 가드레일, 승인 게이트, RAG 규칙
├── Makefile                         # 표준 명령어 (verify, verify-strict, fmt, init, plan, apply)
├── apps/
│   └── cloud-news/                  # Step C-3 풀스택 앱 (FastAPI + SQLite + React/Vite/shadcn/ui)
├── infra/                           # Phase 1 OCI Terraform IaC + SQL 스키마 + ARM 재시도 스크립트
│   ├── *.tf                         # network, compute, storage_backup, budget, providers, variables
│   ├── sql/knowledge_init.sql       # Step C-2.5 개인 RAG PostgreSQL 스키마
│   └── scripts/retry_apply.{sh,ps1} # ARM Out of Host Capacity 대응 지터 재시도
├── stacks/                          # 노드별 Docker Compose 운영 스택 (고정 태그·mem_limit·healthcheck)
│   ├── main-arm/                    # n8n, vaultwarden, beszel-agent
│   ├── ops-amd1/                    # uptime-kuma, beszel hub + agent
│   └── worker-amd2/                 # beszel-agent
├── workflows/n8n/                   # Step C-1 ~ C-3 n8n 워크플로 Import 템플릿 6종 & 가이드
├── scripts/                         # verify.sh(가드레일), bootstrap_{arm,amd}.sh, tailscale, backup_to_oci.sh
└── docs/
    ├── STATUS.md                    # 노드별 자원 현황, 배포 서비스, 백업 및 전체 Work Log
    ├── architecture.md              # 네트워크 토폴로지, 포트·도메인 매핑, AI 허브 설계
    ├── decisions/                   # ADR (0001-account-tier.md: PAYG 계정 및 과금 통제 기준)
    ├── knowledge/                   # free-tier-limits.md, oci-gotchas.md
    └── runbooks/                    # coolify, tailscale, n8n-mcp, cloud-news, restore, tfstate-recovery
```

### 빠른 문서 바로가기
* **현황 및 설계:** [`docs/STATUS.md`](docs/STATUS.md) · [`docs/architecture.md`](docs/architecture.md) · [`docs/decisions/0001-account-tier.md`](docs/decisions/0001-account-tier.md)
* **운영 런북:** [`cloud-news.md`](docs/runbooks/cloud-news.md) · [`n8n-mcp.md`](docs/runbooks/n8n-mcp.md) · [`coolify.md`](docs/runbooks/coolify.md) · [`tailscale.md`](docs/runbooks/tailscale.md) · [`restore.md`](docs/runbooks/restore.md) · [`tfstate-recovery.md`](docs/runbooks/tfstate-recovery.md)
* **자동화 워크플로 & 가드레일:** [`workflows/n8n/README.md`](workflows/n8n/README.md) · [`scripts/verify.sh`](scripts/verify.sh) · [`AGENTS.md`](AGENTS.md)

---

## 5. 표준 검증 및 IaC 실행 흐름

모든 인프라·스택·문서 변경은 **정적 검증(`verify`) → 계획(`plan`) → 승인 → 적용(`apply`)** 순서를 따릅니다. 민감 파일(`*.tfvars`, `*.tfstate*`, `*.pem`, `*.key`, `.env`, `tfplan*`)은 `.gitignore`와 `scripts/verify.sh`로 커밋을 원천 차단합니다.

```bash
# 1. 정적 가드레일 전체 검사 (한도·금지 리소스·시크릿·LF·Compose 규칙·Plan 파괴 검사)
make verify
# (make 미설치 환경)
bash scripts/verify.sh

# 2. Terraform 포맷 · 초기화 · 실행 계획 + Plan JSON 한도/파괴 검사
make fmt
make init
make plan

# 3. [사람 승인 게이트] destroy/replace 0건 및 무료 한도 통과 확인 후 적용
make apply
```

---

## 6. 구축 로드맵 현황

| Phase | 목표 | 상태 | 핵심 산출물 |
|---|---|---|---|
| **Phase 0** | 저장소 골격 · 가드레일 | 완료 | `AGENTS.md`, `scripts/verify.sh`, `Makefile`, `.gitignore`/`.gitattributes` |
| **Phase 1** | OCI Terraform 3노드 인프라 | 완료 | VCN/IGW/Security List, 3노드(200GB), Object Storage 백업 버킷 + Lifecycle |
| **Phase 2** | OS 보안 · Tailscale 메시 | 완료 | SSH 키 전용, `fail2ban`, `iptables` 정리, 2GB Swap, 오사카 Exit Node |
| **Phase 3** | Coolify · 핵심 서비스 HTTPS | 완료 | Coolify(`4.7.10`), `n8n`(`3.6.2`), `Vaultwarden`(`1.37.5`), Uptime Kuma |
| **Phase 4** | 암호화 백업 · 복원 리허설 · 하드닝 | 완료 | `restic` 일일 백업·주간 `prune`, 격리 복원 리허설(`ok`), 보안 감사·하드닝 |
| **Phase 5** | Cloudflare · 관측성 · AI/MCP · 앱 | 완료 | Cloudflare Proxy(Step A), Beszel(Step B), 4-Provider LLM Gateway(C-1), 원격 MCP 5종 + 하이브리드 RAG(C-2/C-2.5), `news.j1hoon.store`(C-3) |
