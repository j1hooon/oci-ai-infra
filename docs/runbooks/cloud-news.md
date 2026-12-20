# Runbook — Cloud & IT Briefing Dashboard (`news.j1hoon.store`, Step C-3)

`node-worker-amd2`에서 실행하는 단일 컨테이너 풀스택 경량 크롤러 + 모던 웹 브리핑 대시보드 + Discord 링크 알림 앱(`apps/cloud-news/`)의 배포·운영·테스트 가이드다.

---

## 1. 아키텍처 및 리소스 예산

```text
[13 Verified RSS/Atom Feeds]
       │ (Track A: 6h / Track B: Daily 08:00 KST)
       ▼
[node-worker-amd2: cloud-news (Python 3.12 + FastAPI + SQLite + React SPA)]
  ├─ 100.75.250.37:8080 (Tailscale IP 전용 바인딩 — 공인 포트 미노출)
  ├─ Cloudflare Tunnel (cloudflared) ──► https://news.j1hoon.store
  ├─ POST https://n8n.j1hoon.store/webhook/llm-json ([C3] LLM JSON Webhook → [Core] LLM Gateway)
  └─ Discord Webhook (짧은 헤드라인 + https://news.j1hoon.store/... 링크만 발송)
```

| 항목 | 설정 / 예산 | 비고 |
|---|---|---|
| 대상 노드 | `node-worker-amd2` (`E2.1.Micro`, `amd64`, 1GB RAM + 2GB Swap) | 기존 `beszel-agent`(`96m`)와 공존 |
| 컨테이너 상한 | `mem_limit: 256m`, `memswap_limit: 512m`, `cpus: "0.50"` | `apps/cloud-news/docker-compose.yml` 고정 |
| 빌드 OOM 방어 | `NODE_OPTIONS="--max-old-space-size=512"` (`Dockerfile` Stage 1) | 1GB RAM + 2GB Swap 환경에서 Vite 빌드 안전성 확보 |
| 데이터 저장 | Docker 볼륨 `cloud-news-data` → `/data/cloud_news.db` (SQLite WAL) | `seen_items`, `releases`, `briefings`, `run_logs` |
| 지식 DB 격리 | **`coolify-db/knowledge` 자동 적재 절대 금지** | `AGENTS.md` 9장 준수 (대량 크롤링 분리) |
| LLM 키 무중복 | n8n `[C3] LLM JSON Webhook` 호출로 `[Core] LLM Gateway` 재사용 | 크롤러에 4개 LLM API 키 미저장, 기존 `[C1]`/`notify_discord` 무영향 |

### 피드 목록 (13개, 2026-12-20 `node-worker-amd2`에서 전 항목 HTTP 200 검증 완료)
* **트랙 A (8개, 기본 6시간 주기):** GitHub Releases (`n8n-io/n8n`, `coollabsio/coolify`, `henrygd/beszel`, `cloudflare/cloudflared`, `kubernetes/kubernetes`, `hashicorp/terraform`), AWS Security Bulletins RSS, Google Cloud Security Bulletins RSS
  * `prerelease`/`alpha`/`beta`/`rc`/`nightly`/`canary` 제외. 신규 항목 발생 시에만 `/releases/{id}` 저장 + Discord에 `[Security]`/`[Breaking]`/`[Release]` 짧은 헤드라인과 링크 발송.
* **트랙 B (5개, 매일 08:00 KST):** AWS News Blog, Google Cloud Blog, Cloudflare Blog, GeekNews, Hacker News (`hnrss.org/frontpage`)
  * 최근 24시간 미전송 후보에서 단순 리전 확장·고객 사례/홍보·마이너 패치를 제거한 뒤, n8n `LONG` 레인(장애 시 결정론적 폴백)으로 **핵심 5건**을 구조화해 `/briefings/{YYYY-MM-DD}` 발행 + Discord에 5줄 제목과 링크 1통 발송.

---

## 2. 사전 작업 — n8n `[C3] LLM JSON Webhook` Import

크롤러가 LLM API 키를 중복 보관하지 않도록 `workflows/n8n/c3-llm-json-webhook.json`을 먼저 배포한다.

1. `https://n8n.j1hoon.store` 접속 → **`Import from File...`** → `workflows/n8n/c3-llm-json-webhook.json` 선택.
2. **`LLM JSON Webhook`** 노드: `Header Auth`에 기존 **`AI Hub Webhook Auth (X-Webhook-Secret)`** Credential 연결 (`Path: llm-json`, `Response Mode: Using 'Respond to Webhook' Node`).
3. **`Call Core LLM Gateway`** 노드: Workflow 드롭다운에서 **`[Core] LLM Gateway`** 선택.
4. **Save & Publish** 후 간단 테스트:
   ```bash
   curl -sS -X POST https://n8n.j1hoon.store/webhook/llm-json \
     -H "Content-Type: application/json" \
     -H "X-Webhook-Secret: <X_WEBHOOK_SECRET>" \
     -d '{"lane":"FAST","prompt":"Return JSON {\"ok\":true}","json_mode":true,"max_tokens":128}'
   ```

---

## 3. 환경변수 (`apps/cloud-news/.env`)

`.env.example`을 복사해 `.env`를 생성하고 권한을 `600`으로 잠근다(Git 커밋 절대 금지).

| 변수명 | 기본값 / 예시 | 설명 |
|---|---|---|
| `PUBLIC_BASE_URL` | `https://news.j1hoon.store` | Discord 알림 링크의 기준 URL |
| `DB_PATH` | `/data/cloud_news.db` | SQLite 파일 경로 (컨테이너 내부 영구 볼륨) |
| `STATIC_DIR` | `/app/static` | 멀티스테이지 빌드된 React 정적 파일 경로 |
| `N8N_LLM_WEBHOOK_URL` | `https://n8n.j1hoon.store/webhook/llm-json` | `[C3] LLM JSON Webhook` 엔드포인트 |
| `N8N_WEBHOOK_SECRET` | `<X_WEBHOOK_SECRET>` | `AI Hub Webhook Auth` 시크릿 |
| `DISCORD_WEBHOOK_URL` | `https://discord.com/api/webhooks/...` | 알림 발송용 Discord Webhook (비워두면 전송 생략) |
| `ADMIN_TOKEN` | `<openssl rand -hex 32>` | `POST /api/admin/*` 보호용 Bearer 토큰 |
| `SCHEDULER_ENABLED` | `true` | 내장 스케줄러 활성 여부 |
| `TRACK_A_INTERVAL_HOURS` | `6` | 트랙 A 수집 주기 (1~24시간) |
| `TRACK_A_MAX_ALERTS_PER_RUN` | `5` | 트랙 A 1회 실행당 Discord 알림 상한 |
| `TRACK_B_HOUR_KST` / `TRACK_B_MINUTE_KST` | `8` / `0` | 트랙 B 모닝 브리핑 발행 시각 (KST) |
| `TRACK_B_TOP_N` | `5` | 모닝 브리핑 핵심 항목 수 |
| `COLD_START_MODE` | `baseline` | 최초 기동 시 과거 항목 폭탄 발송 방지 (`baseline`: 기존 항목 seen 처리 + 대시보드 초기 시드만 조용히 생성, Discord 미발송) |

---

## 4. 배포 방법

### 권장안 A: `node-worker-amd2` 단독 배포 + Cloudflare Tunnel (`news.j1hoon.store`)

OCI Security List에 `8080` 포트를 열지 않고, `cloud-news`는 `node-worker-amd2`의 **Tailscale IP(`100.75.250.37:8080`)**에만 바인딩한다. (`node-worker-amd2`에 이미 `/etc/sysctl.d/99-nonlocal-bind.conf`가 적용되어 있어 재부팅 시에도 안전하다.) 이렇게 하면 `cloudflared`를 `node-worker-amd2` 또는 `node-main-arm` 어느 노드에 두어도 `http://100.75.250.37:8080`으로 502 없이 연결되며, Tailscale 연결 기기에서도 즉시 대시보드를 미리 확인할 수 있다.

1. **소스 배치 및 `.env` 생성 (`node-worker-amd2`):**
   ```bash
   sudo mkdir -p /opt/stacks/cloud-news
   # 저장소의 apps/cloud-news/ 내용을 /opt/stacks/cloud-news 로 동기화
   cd /opt/stacks/cloud-news
   cp .env.example .env
   chmod 600 .env
   nano .env
   ```
2. **OOM 안전 빌드 및 기동:**
   * `Dockerfile`에 `NODE_OPTIONS="--max-old-space-size=512"`가 이미 고정되어 있어 `node-worker-amd2`(RAM 1GB + Swap 2GB)에서 바로 빌드할 수 있다. (1/8 OCPU 특성상 최초 빌드는 3~5분 소요 가능)
   * 더 빠른 빌드가 필요하면 로컬 PC 또는 GitHub Actions에서 `linux/amd64` 이미지를 빌드해 `docker save | ssh ... docker load` 또는 GHCR로 배포할 수 있다.
   ```bash
   cd /opt/stacks/cloud-news
   docker compose build
   docker compose up -d
   docker compose ps
   ```
3. **Tailscale 헬스 및 바인딩 확인:**
   ```bash
   curl -sS http://100.75.250.37:8080/health | jq .
   ss -tulpn | grep 8080   # 100.75.250.37:8080 만 리스닝 확인 (0.0.0.0 금지)
   ```
4. **Cloudflare Tunnel (`news.j1hoon.store`) 연결:**
   * Cloudflare Zero Trust 대시보드 → **Networks → Tunnels → Create a tunnel (`Cloudflared`)** → 이름 예: `oci-worker-amd2` (또는 `node-main-arm` 호스팅 터널).
   * **Public Hostname** 추가:
     * Subdomain: `news`, Domain: `j1hoon.store`
     * Service Type: `HTTP`, URL: `100.75.250.37:8080`
   * 선택한 노드(`node-worker-amd2` 또는 `node-main-arm`)에 `cloudflared` 서비스(또는 고정 태그 컨테이너) 설치 후 토큰 연결 → `https://news.j1hoon.store/health` `200 OK` 확인.

### 대안 B: Coolify Git 배포 (`node-main-arm` 또는 원격 서버)

`node-main-arm`의 Coolify UI에서 **New Resource → Public/Private Git Repository**로 본 저장소를 연결한다.
* **Build Pack:** `Dockerfile`
* **Base Directory:** `/apps/cloud-news`
* **Domains:** `https://news.j1hoon.store` (가비아/Cloudflare DNS A 레코드 → `129.225.177.43`, Proxied `Full (strict)`)
* **Ports Exposes:** `8080`
* **Persistent Storage:** `/data` (볼륨 마운트)
* **Environment Variables:** 3장의 필수 변수 입력 (`ADMIN_TOKEN`, `N8N_LLM_WEBHOOK_URL`, `N8N_WEBHOOK_SECRET`, `DISCORD_WEBHOOK_URL` 등)

---

## 5. 수동 테스트 및 운영 점검

### 컨테이너 CLI 테스트 (`--dry-run` / `--run-once`)
```bash
# 전체 13개 피드 파싱·필터링·페이로드만 점검 (DB 미변경, Discord 미발송)
docker exec cloud-news python -m app.cli --dry-run

# 트랙 A / 트랙 B 1회 수동 실행
docker exec cloud-news python -m app.cli --run-once track_a
docker exec cloud-news python -m app.cli --run-once track_b
```

### HTTP API 검증 (공개 읽기 vs Bearer 쓰기 보호)
```bash
# 1) 공개 헬스체크 (200 OK)
curl -sS https://news.j1hoon.store/health | jq .

# 2) 무인증 관리자 트리거 차단 확인 (401 Unauthorized 필수)
curl -i -X POST https://news.j1hoon.store/api/admin/run/track_a?dry_run=true

# 3) Bearer 인증 수동 dry-run 실행 (200 OK)
curl -sS -X POST "https://news.j1hoon.store/api/admin/run/track_b?dry_run=true" \
  -H "Authorization: Bearer <ADMIN_TOKEN>" | jq .
```

### 모니터링 및 백업 연동
* **Uptime Kuma (`http://100.113.162.108:3001`):** HTTP(s) 모니터 추가 → `https://news.j1hoon.store/health` (키워드 `"status":"ok"`, 60초 간격).
* **SQLite 백업:** `cloud-news-data` 볼륨의 `/data/cloud_news.db`는 크롤링 이력과 브리핑 아카이브가 누적되므로, 필요 시 호스트에서 `sqlite3 <mountpoint>/cloud_news.db ".backup ..."` 방식으로 백업할 수 있다.
