# Architecture — OCI Osaka Always Free Infrastructure

오사카 리전(`ap-osaka-1`, 단일 AD) Always Free 한도($0) 내에서 운영하는 3노드 인프라의 네트워크, 포트, 서브도메인, 백업 설계 문서이다.

---

## 1. 노드 토폴로지 및 자원 배분

| 노드 | Shape | 아키텍처 | OCPU / RAM | 부트 볼륨 (VPU) | 주요 역할 |
|---|---|---|---|---|---|
| `node-main-arm` | `VM.Standard.A1.Flex` | `arm64` | 2 OCPU / 12GB | 100GB (10) | Coolify, Traefik/Caddy(80/443), n8n(원격 MCP), Vaultwarden, 웹/API |
| `node-ops-amd1` | `VM.Standard.E2.1.Micro` | `amd64` | 1/8 OCPU / 1GB (+2GB Swap) | 50GB (10) | Tailscale Exit Node(일본 IP VPN), Uptime Kuma 모니터링 |
| `node-worker-amd2` | `VM.Standard.E2.1.Micro` | `amd64` | 1/8 OCPU / 1GB (+2GB Swap) | 50GB (10) | 봇, 크롤러, 독립 실행 MCP 서버 및 경량 워커 |

* **합계:** ARM 2 OCPU / 12GB RAM, AMD 2대, Block Storage 200GB (추가 블록 볼륨 및 OCI 볼륨 백업 정책 미사용).
* **OS:** Canonical Ubuntu 24.04 LTS (아키텍처별 이미지 조회, `ignore_changes` + `prevent_destroy = true`로 강제 재생성 차단).

---

## 2. 네트워크 구조 (`infra/network.tf`)

```text
Internet
   │
   ▼
[Internet Gateway]
   │
   ▼
[VCN: 10.0.0.0/16] (oci-osaka-vcn)
   └── [Public Subnet: 10.0.1.0/24] (Security List: public_sl)
         ├── node-main-arm      (Public IP, 80/443, SSH via admin_cidr)
         ├── node-ops-amd1      (Public IP, SSH via admin_cidr + NSG: UDP 41641)
         └── node-worker-amd2   (Public IP, SSH via admin_cidr)
```

* **단일 방화벽 원칙:** 호스트에서 `UFW`를 활성화하지 않고 **OCI Security List + NSG**를 단일 방화벽으로 운영한다. Phase 2 부트스트랩 시 OCI Ubuntu 기본 `iptables`의 `REJECT` 규칙만 멱등하게 제거한다.
* **NAT Gateway / OCI Load Balancer 미사용:** 비용 발생(또는 관리 복잡도) 방지를 위해 모든 노드는 Public Subnet에 배치하고, 인바운드 프록시는 `node-main-arm`의 Coolify 내장 프록시(Traefik/Caddy)를 사용한다.

---

## 3. 포트 및 접근 제어 정책

### 인바운드 (Ingress)

| 대상 | 프로토콜 / 포트 | 허용 소스 | 적용 리소스 | 용도 및 비고 |
|---|---|---|---|---|
| 전체 노드 | TCP `22` | `var.admin_cidr` (`/32` 권장) | `public_sl` | 초기 SSH 관리 접속. `0.0.0.0/0` 절대 금지. Tailscale 개통 후 내부망으로 전환 예정 |
| 전체 노드 | TCP `80`, `443` | `0.0.0.0/0` | `public_sl` | HTTP/HTTPS 웹 서비스 및 Let's Encrypt 인증 (`node-main-arm` Coolify 프록시 수신) |
| 전체 노드 | ICMP Type 3 Code 4 | `0.0.0.0/0` | `public_sl` | Path MTU Discovery |
| 전체 노드 | ICMP Type 3 | `10.0.0.0/16` (VCN) | `public_sl` | VCN 내부 네트워크 진단 |
| `node-ops-amd1` 전용 | UDP `41641` | `0.0.0.0/0` | `tailscale_exit_nsg` | Tailscale 직접 연결(WireGuard) / Exit Node |

### 외부 공개 절대 금지 포트 (내부망/SSH 터널 전용)

| 포트 | 서비스 | 접근 방법 |
|---|---|---|
| TCP `8000` | Coolify Web UI | `ssh -L 8000:localhost:8000 ubuntu@<ARM_IP>` 또는 Tailscale 내부망 |
| TCP `6001`, `6002` | Coolify Soketi(실시간 로그/터미널) | Tailscale 내부망 또는 리버스 프록시 + 인증 |
| TCP `3001` | Uptime Kuma (`node-ops-amd1`) | Tailscale IP (`100.113.162.108:3001`) 전용 바인딩 |
| TCP `8090` | Beszel Hub (`node-ops-amd1`) | Tailscale IP (`100.113.162.108:8090`) 전용 바인딩 |
| TCP `45876` | Beszel Agent (전 노드) | 각 노드 Tailscale IP (`100.x.x.x:45876`) 전용 리스닝 |

### 아웃바운드 (Egress)

| 대상 | 프로토콜 / 포트 | 목적지 | 비고 |
|---|---|---|---|
| 전체 노드 | All | `0.0.0.0/0` | 패키지 업데이트, 컨테이너 이미지 풀, OCI Object Storage 백업, Tailscale Exit Node |

---

## 4. 도메인 및 서비스 접근 매핑 (Phase 3 · Cloudflare Proxy 전환)

> 루트 도메인: `j1hoon.store` (**Cloudflare 무료 플랜 DNS + Proxy(주황 구름)**, `Full (strict)` SSL/TLS, `WebSockets ON`, `Bot Fight Mode OFF`). 공개 서브도메인은 Cloudflare 엣지(Universal SSL) → OCI `129.225.177.43` Coolify 내장 Traefik(Let's Encrypt HTTP-01) 경로로 종단간 암호화된다.

| 엔드포인트 | 대상 노드 | 내부 대상 | 노출 범위 / TLS·인증 | 비고 |
|---|---|---|---|---|
| `n8n.j1hoon.store` | `node-main-arm` | n8n (`5678`) | 공개 HTTPS (Cloudflare Proxy `Full (strict)` → Traefik) + MCP Bearer Token | `WEBHOOK_URL=https://n8n.j1hoon.store/`, `N8N_PROXY_HOPS=2` |
| `vault.j1hoon.store` | `node-main-arm` | Vaultwarden (`80`) | 공개 HTTPS (Cloudflare Proxy `Full (strict)` → Traefik) + `SIGNUPS_ALLOWED=false` | `IP_HEADER=CF-Connecting-IP` |
| `http://100.80.50.100:8000` | `node-main-arm` | Coolify UI (`8000`, `6001`, `6002`) | **Tailscale 내부망 또는 SSH 터널 전용** (공인 미노출) | DNS A 레코드 미등록 |
| `http://100.113.162.108:3001` | `node-ops-amd1` | Uptime Kuma (`3001`) | **Tailscale IP 전용 바인딩** (공인 미노출) | `stacks/ops-amd1/docker-compose.yml` |
| `http://100.113.162.108:8090` | `node-ops-amd1` | Beszel Hub (`8090`) | **Tailscale IP 전용 바인딩** (공인 미노출) | `stacks/ops-amd1/docker-compose.yml` (`henrygd/beszel:0.21.2`) |
| `100.x.x.x:45876` | 전 노드 | Beszel Agent (`45876`) | **Tailscale IP 전용 리스닝** + Docker 소켓 `:ro` | `stacks/{ops-amd1,main-arm/beszel-agent,worker-amd2}/` |
| `news.j1hoon.store` | `node-worker-amd2` (프록시: `node-main-arm`) | `cloud-news` (`100.75.250.37:8080`) | 공개 읽기 (Cloudflare Proxy `Full (strict)` → Traefik 동적 프록시 → Tailscale, 쓰기 API Bearer 보호) | `apps/cloud-news/` (`256m`, SQLite + React SPA, `/webhook/llm-json` 연동) |

---

## 5. 백업 및 스토리지 아키텍처 (`infra/storage_backup.tf`)

* **백업 저장소:** OCI Object Storage 버킷 1개 (`NoPublicAccess`, `Standard` 티어, 버저닝/Auto-Tiering 비활성화, `prevent_destroy = true`).
* **보수적 한도 관리:** Always Free 계정 유형과 무관하게 안전하도록 **Standard 10GB / 월 API 요청 50,000건 이내**로 설계한다.
* **Lifecycle Policy:**
  1. `delete-expired-backups`: 기본 `30일` 경과 객체 자동 삭제 (`var.backup_retention_days`).
  2. `abort-incomplete-multipart-uploads`: `1일` 경과 미완료 멀티파트 업로드 자동 중단.
* **암호화:** Phase 4에서 `restic` 또는 `rclone`으로 클라이언트 측 암호화 후 업로드하며, 암호화 키는 서버 외부(오프라인)에 별도 보관한다.

---

## 6. AI 자동화 허브 (Phase 5 · Step C-1: 4-Provider / 4-Lane LLM Gateway)

`node-main-arm`의 `n8n`(`3.6.2`) 위에서 실전 검증된 100% 무료 티어 API 4종만 조합해 C-1 알림 허브, C-2 원격 MCP, C-3 크롤러가 공용으로 사용하는 LLM 게이트웨이 계층을 구성한다. (템플릿: `workflows/n8n/`)

* **수신 엔드포인트:** `POST https://n8n.j1hoon.store/webhook/ai-hub` (`[C1] AI Notification Hub`)
  * `Header Auth` (`X-Webhook-Secret`) 인증 필수, `Respond Immediately` (`onReceived`) 모드로 즉시 `200 OK`를 반환하여 Cloudflare 100초 오리진 타임아웃을 회피한다.
  * `<script>`/`<style>` 선제거 후 실제 HTML 태그만 안전하게 정리하여 `[Core] LLM Gateway`를 호출하고, 결과를 Discord 2,000자 제한 이내로 분할 전송한다. 전 제공사 한도 소진/실패(`ok: false`) 시에는 `[무료 LLM 한도/오류 — AI 요약 생략]` 헤더 + 정제 원문 최대 1,800자 안전 폴백으로 전송한다.
* **4개 정식 무료 제공사 (중앙 `Config & Normalize` 장애 격리 스위치 + n8n Credentials 5종):**
  * Google Gemini (AI Studio Free Tier, 3.x 계열), Groq (`openai/gpt-oss-20b` / `openai/gpt-oss-120b`), Cloudflare Workers AI (`cf_account_id` 미설정 시 자동 스킵), OpenRouter (`openrouter/free`). (신규 계정 `402` 차단된 Mistral 및 Cerebras 제외)
* **4-Lane 라우팅 · 차등 타임아웃 · 추론 토큰 소진 방어 (`onError: continueErrorOutput`, 내부 `Wait` 노드 금지):**
  * `FAST` (15초, `temp=0.1`): Groq (`openai/gpt-oss-20b`, `low` / min `1024`) → Cloudflare Workers AI → Gemini (`gemini-3.5-flash-lite`, `thinkingLevel: minimal`) → OpenRouter (`:free`, `low` / min `1024`)
  * `LONG` (28초, `temp=0.3`): Gemini (`gemini-3.8-flash`, `low` / min `2048`) → Gemini (`gemini-3.5-flash-lite`, `minimal`) → `Truncate LONG` (앞 4,500 + `[...중략...]` + 뒤 1,500자) → Groq (`openai/gpt-oss-120b`, `low` / min `2048`) → OpenRouter (`:free`, `low` / min `2048`)
  * `SMART` (28초, `temp=0.2`): Gemini (`gemini-3.8-flash`, `thinkingLevel: medium` / `maxOutputTokens >= 4096`) → Groq (`openai/gpt-oss-120b`, `medium` / min `2048`) → OpenRouter (`:free`, `low` / min `2048`)
  * `EMBED` (15초): Cloudflare Workers AI (`/v1/embeddings`, `@cf/baai/bge-m3`) → Gemini Embedding API (`gemini-embedding-001`)
  * 단일 `Normalize Success` 노드에서 빈 응답(`EMPTY_RESPONSE`) 차단 및 `json_mode` 시 재호출 없는 마크다운/JSON 정제·파싱(`parsed_json`, `valid_json`, 원문 `content` 보존) 수행.
* **원격 MCP 엔드포인트 (Step C-2 / C-2.5):** `POST https://n8n.j1hoon.store/mcp/oci-hub` (`[C2] Remote MCP Server`, `mcpTrigger` v2.1 **Streamable HTTP** + `Bearer Auth` 필수)
  * 보조 서브 워크플로 `[C2] MCP Tool Runner`를 통해 3개 Tool(`research_reference_url`, `distill_long_context`, `notify_discord`)을, `[C2] Knowledge Runner`를 통해 2개 개인 RAG Tool(`save_knowledge`, `search_knowledge`)을 노출한다.
  * `research_reference_url`은 내부/사설/Tailscale(`100.64.0.0/10`)/메타데이터(`169.254.169.254`)/IPv6 내부 대역·비표준 포트·`3xx` 리다이렉트를 차단하고 12초 타임아웃 + 200KB/18K 상한으로 `n8n`(`1536m`) 메모리를 보호한다.
  * 개인 지식 저장소(`infra/sql/knowledge_init.sql`)는 별도 벡터 DB 컨테이너 없이 기존 `coolify-db`(`postgres:15-alpine`, `pgvector` 미설치) 내 전용 DB(`knowledge`)·최소 권한 역할(`knowledge_app`)에 `JSONB` 임베딩 벡터를 저장하며, 모델·차원 일치 시 코사인(0.75)+키워드(0.25) 하이브리드 랭킹(불일치/장애 시 키워드 폴백)을 수행한다. `scripts/backup_to_oci.sh` (`--profile main-arm`)의 일일 `knowledge-db.sql` 논리 덤프 및 암호화 `restic` 백업에 자동 포함된다.
* **프라이버시 경계선:** 무료 티어(Gemini·OpenRouter `:free` 등)는 입력 데이터가 모델 학습·개선에 활용될 수 있으므로 **공개·비민감 데이터 전용**으로 제한하며, Vaultwarden·시크릿·민감 로그 투입을 금지한다.
* **클라우드·IT 브리핑 대시보드 & 크롤러 (Step C-3, `apps/cloud-news/`):**
  * `node-worker-amd2`(`256m` 상한)에서 단일 컨테이너(`Python 3.12 + FastAPI + SQLite + React/Vite/Tailwind SPA`)로 실행하며, 호스트 Tailscale IP(`100.75.250.37:8080`)에만 바인딩하고 `node-main-arm`의 기존 `coolify-proxy`(Traefik v3.8 동적 설정 + Let's Encrypt) 및 Cloudflare Proxy(`Full (strict)`)로 `https://news.j1hoon.store`를 공개한다.
  * 검증된 19개 피드(트랙 A 10개: 6시간 주기 보안·OCI/OSS 릴리스 알림, 트랙 B 9개: 매일 08:00 KST 차등 룩백 30~72h · 이전 일자 중복 제거 · 소스당 최대 2건/최소 3개 소스 혼합 강제 핵심 5선 브리핑)를 수집하며, LLM 키 중복 저장 없이 `[C3] LLM JSON Webhook`(`/webhook/llm-json`)으로 `[Core] LLM Gateway`를 재사용하고 Discord에는 짧은 헤드라인과 대시보드 링크만 발송한다. (`coolify-db/knowledge` 자동 적재 금지)

---

## 7. 변경 이력

| 날짜 | Phase | 변경 내용 |
|---|---|---|
| 2026-12-11 | Phase 0 / 1 | 초기 아키텍처 문서 작성 (3노드 토폴로지, Security List/NSG 포트 정책, 서브도메인 계획, 백업 버킷 설계) |
| 2026-12-12 | Phase 3 준비 | `j1hoon.store`(가비아 DNS) 도메인 매핑 확정(`n8n`/`vault` 공개 HTTPS, Coolify/Uptime Kuma Tailscale 비공개 전용) |
| 2026-12-16 | Phase 5 사전(Step A) | `j1hoon.store` DNS를 Cloudflare 무료 플랜(Proxy `Full (strict)`, `WebSockets ON`, `Bot Fight Mode OFF`)으로 전환, `N8N_PROXY_HOPS=2`·`IP_HEADER=CF-Connecting-IP` 반영 |
| 2026-12-16 | Phase 5 (Step B) | Beszel Hub(`100.113.162.108:8090`) 및 3노드 Beszel Agent(`100.x.x.x:45876`, Docker `:ro`) 아키텍처·백업(`data.db`) 추가 |
| 2026-12-17 | Phase 5 (Step C-1) | Free Tier 6-Provider / 4-Lane `[Core] LLM Gateway` 및 `[C1] AI Notification Hub` (`/webhook/ai-hub`) 워크플로 템플릿·프라이버시 경계선 추가 |
| 2026-12-18 | Phase 5 (Step C-1) | 5-Provider(Cerebras 제거)·Groq 무료 모델(`openai/gpt-oss-20b/120b`) 전환, 차등 타임아웃(15s/28s)·앞뒤 6,000자 절삭·단일 `Normalize Success`·Discord 원문 안전 폴백 리팩터링 |
| 2026-12-18 | Phase 5 (Step C-1) | Mistral(`402` 차단) 제거 및 4-Provider(Gemini/Groq/Cloudflare/OpenRouter) 최종 확정, 제공사별 추론 토큰 방어(`reasoning_effort`/`reasoning`/`thinkingLevel` + 토큰 하한 보정) 반영 |
| 2026-12-20 | Phase 5 (Step C-2) | `n8n 3.6.2` Streamable HTTP 원격 MCP 서버(`/mcp/oci-hub`, `Bearer Auth`) 및 SSRF 방어 기반 3종 Tool(`research_reference_url`, `distill_long_context`, `notify_discord`) 설계·템플릿 추가 |
| 2026-12-20 | Phase 5 (Step C-2.5) | 기존 `coolify-db`(`postgres:15-alpine`) 전용 `knowledge` DB(`JSONB` 벡터 + 하이브리드 검색) 기반 개인 RAG MCP Tool 2종(`save_knowledge`, `search_knowledge`) 스키마·워크플로 추가 |
| 2026-12-20 | Phase 5 (Step C-3) | `news.j1hoon.store` 단일 컨테이너 풀스택 크롤러·브리핑 대시보드(`apps/cloud-news/`, `256m`, Cloudflare Tunnel) 및 동기 JSON 요약 브릿지(`workflows/n8n/c3-llm-json-webhook.json`) 설계·구현 |
