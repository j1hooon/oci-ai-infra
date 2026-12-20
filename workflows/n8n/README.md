# n8n Step C-1 Workflows — Free-Tier 4-Provider / 4-Lane LLM Gateway & AI Hub

`node-main-arm`에서 실행 중인 `n8nio/n8n:3.6.2`용 Import 템플릿이다.  
실전 단위 테스트를 거쳐 **100% 무료 4-Provider(Google Gemini, Groq, Cloudflare Workers AI, OpenRouter)** 체제로 확정했으며, 모든 API 키·Webhook 시크릿·Account ID·Discord Webhook URL은 저장소에 하드코딩하지 않고 n8n **Credentials** 및 **중앙 Config 노드**에서 관리한다. (`N8N_BLOCK_ENV_ACCESS_IN_NODE=true` 환경 호환)

---

## 1. 포함 파일 및 역할

| 파일 | 워크플로 이름 | 역할 |
|---|---|---|
| [`core-llm-gateway.json`](core-llm-gateway.json) | `[Core] LLM Gateway` | 공용 서브 워크플로(총 40노드: 기능 34 + 스티키노트 6). 4-Provider 4-Lane(`FAST`/`LONG`/`SMART`/`EMBED`) 라우팅, 차등 타임아웃·레인별 `temperature`·제공사별 추론 토큰 방어·앞뒤 6,000자 보존 절삭·단일 `Normalize Success` 정제/JSON 복구 |
| [`c1-ai-notification-hub.json`](c1-ai-notification-hub.json) | `[C1] AI Notification Hub` | 외부 Webhook(`POST /webhook/ai-hub`, Header Auth, `Respond Immediately`) 수신 → `<script>`/`<style>` 선제거 기반 안전 HTML 정제 → `[Core] LLM Gateway` 호출 → Discord 2,000자 분할 전송 및 전 제공사 실패 시 원문 1,800자 안전 폴백 |
| [`c2-mcp-tool-runner.json`](c2-mcp-tool-runner.json) | `[C2] MCP Tool Runner` | Step C-2 보조 서브 워크플로(총 23노드: 기능 19 + 스티키노트 4). 3개 MCP 도구(`research_reference_url`, `distill_long_context`, `notify_discord`) 실행, SSRF·리다이렉트·바이트 상한 방어 및 `[Core] LLM Gateway` / `[C1] AI Notification Hub` 연동 |
| [`c2-remote-mcp-server.json`](c2-remote-mcp-server.json) | `[C2] Remote MCP Server` | Step C-2 / C-2.5 원격 MCP 서버(총 8노드: 기능 6 + 스티키노트 2). `MCP Server Trigger` v2.1 (**Streamable HTTP**, `https://n8n.j1hoon.store/mcp/oci-hub`, **Bearer Auth 필수**) + `ToolWorkflow` v2.2 5종 연결 |
| [`c2-knowledge-runner.json`](c2-knowledge-runner.json) | `[C2] Knowledge Runner` | Step C-2.5 개인 RAG 서브 워크플로(총 22노드: 기능 19 + 스티키노트 3). `Define using fields below` 8개 `any` 필드, 시크릿 필터·청킹·`EMBED`·Postgres CTE Upsert(`save_knowledge`) 및 코사인+키워드 하이브리드 검색(`search_knowledge`) |
| [`c3-llm-json-webhook.json`](c3-llm-json-webhook.json) | `[C3] LLM JSON Webhook` | Step C-3 동기 JSON 요약 Webhook(`POST /webhook/llm-json`, 기존 `AI Hub Webhook Auth` 재사용, `Respond to Webhook` v1.1). `cloud-news` 크롤러가 LLM API 키를 중복 저장하지 않고 `[Core] LLM Gateway`를 호출할 수 있도록 브릿지 제공 |

### 4-Lane 라우팅 · 타임아웃 · 온도 · 추론 토큰 방어 (`Config & Normalize` 중앙 관리)

| Lane | 용도 | 타임아웃 | 기본 `temperature` | 폴백 체인 (`onError: continueErrorOutput`, 내부 `Wait` 노드 없음) |
|---|---|---|---|---|
| `FAST` | 초고속 분류, 크롤러 필터링, JSON 추출 | **15초** (`15000ms`) | `0.1` | **Groq** (`openai/gpt-oss-20b`, `low` / min `1024`) → **Cloudflare** (`@cf/meta/llama-3.1-8b-instruct-fast`) → **Gemini** (`gemini-3.5-flash-lite`, `minimal`) → **OpenRouter** (`openrouter/free`, `low` / min `1024`) |
| `LONG` | 장문 요약, 한국어 데일리 브리핑 | **28초** (`28000ms`) | `0.3` | **Gemini** (`gemini-3.8-flash`, `low` / min `2048`) → **Gemini** (`gemini-3.5-flash-lite`, `minimal`) → **`Truncate LONG` (앞 4,500 + `[...중략...]` + 뒤 1,500자)** → **Groq** (`openai/gpt-oss-120b`, `low` / min `2048`) → **OpenRouter** (`openrouter/free`, `low` / min `2048`) |
| `SMART` | 복합 추론, C-2 MCP 에이전트, 코드/인프라 분석 | **28초** (`28000ms`) | `0.2` | **Gemini** (`gemini-3.8-flash`, `medium` / `maxOutputTokens >= 4096`) → **Groq** (`openai/gpt-oss-120b`, `medium` / min `2048`) → **OpenRouter** (`openrouter/free`, `low` / min `2048`) |
| `EMBED` | RAG·중복 기사 의미 유사도 벡터 임베딩 | **15초** (`15000ms`) | - | **Cloudflare** (`/ai/v1/embeddings`, `@cf/baai/bge-m3`) → **Gemini** (`:embedContent`, `gemini-embedding-001`) |

### 제공사별 추론 토큰 소진(`EMPTY_RESPONSE`) 방어 스펙

| 제공사 | 추론 제어 파라미터 | 출력 토큰 하한 보정 | 비고 |
|---|---|---|---|
| **Cloudflare Workers AI** | 없음 (표준 OpenAI 호환 바디) | 요청값 / 레인 기본값 | 비추론 모델 — 비표준 추론 필드 미전송 |
| **Groq (`gpt-oss-20b`/`120b`)** | `FAST`/`LONG`: `reasoning_effort: "low"`<br>`SMART`: `reasoning_effort: "medium"` | `FAST`: `>= 1024`<br>`LONG`/`SMART`: `>= 2048` | `gpt-oss`는 `"none"` 미지원(`400`)이므로 절대 미사용 |
| **OpenRouter (`openrouter/free`)** | 전 레인 `reasoning: { effort: "low" }` | `FAST`: `>= 1024`<br>`LONG`/`SMART`: `>= 2048` | 강제 추론 무료 모델 `400` 방지를 위해 `"none"` / `enabled: false` 미사용 |
| **Gemini 3.x** | `3.5-flash-lite` (`FAST`/`LONG`): `thinkingLevel: "minimal"`<br>`3.8-flash` (`LONG`): `thinkingLevel: "low"`<br>`3.8-flash` (`SMART`): `thinkingLevel: "medium"` | `FAST`: `>= 512`, `LONG Lite`: `>= 1536`<br>`LONG Flash`: `>= 2048`<br>`SMART`: `max(requested * 2, 4096)` | `gemini-3.8-flash`는 `"minimal"` 미지원(`400`)이므로 `"low"` 적용 (레거시 `thinkingBudget` 미혼용) |

> **무료 티어 정책 메모 (2026-12 실전 검증):**
> * 2026-12 실전 테스트에서 확인된 유료/종료 대상(Cerebras, Mistral `Experiment` 신규 계정 `402 code 2314`, Groq Enterprise 전용 Llama 3.1/3.3, Gemini 2.5, GitHub Models)은 모두 제외했다.
> * 모든 모델 ID와 `enabled_providers` 장애 격리 스위치는 `Config & Normalize` 한곳에서 관리한다. (`Wait`/배치/중복 제거는 게이트웨이 내부가 아니라 C-3 크롤러 호출 측에서 제어)

### `[Core] LLM Gateway` 입출력 계약

* **입력:**
  ```json
  {
    "lane": "FAST | LONG | SMART | EMBED",
    "system": "선택적 시스템 프롬프트",
    "prompt": "필수 사용자 프롬프트",
    "json_mode": false,
    "temperature": 0.1,
    "max_tokens": 512
  }
  ```
* **출력 (`Normalize Success` / `Normalize Failure` 통합 스키마):**
  ```json
  {
    "ok": true,
    "lane": "FAST",
    "provider": "groq",
    "model": "openai/gpt-oss-20b",
    "content": "{\"status\":\"ok\",\"summary_ko\":\"...\"}",
    "parsed_json": { "status": "ok", "summary_ko": "..." },
    "valid_json": true,
    "embedding": null,
    "fallback_used": false,
    "truncated": false,
    "attempts": [
      { "provider": "groq", "model": "openai/gpt-oss-20b", "status": "succeeded" }
    ],
    "error": null
  }
  ```
* **출력 안전 규칙:**
  * 빈 텍스트(`content` 공백) 또는 빈 임베딩 배열은 가짜 성공으로 넘기지 않고 `ok: false`, `error: "EMPTY_RESPONSE"`로 반환한다.
  * `json_mode: true`일 때만 마크다운 코드펜스 및 앞뒤 설명 문장을 제거해 최외곽 JSON 객체/배열을 `JSON.parse`한다. 파싱 실패 시에도 무료 쿼터를 낭비하는 재호출 없이 `valid_json: false`로 표시하고 원문 `content`를 그대로 보존한다.
  * `[C1] AI Notification Hub`는 `ok: false` 수신 시 `[무료 LLM 한도/오류 — AI 요약 생략]` 헤더와 정제된 원문(최대 1,800자, 비어 있으면 `(내용 없음)`)을 Discord 2,000자 제한 내에서 안전하게 전송한다.

---

## 2. Free Tier 프라이버시 경계선 (필독)

> **경고 — 공개·비민감 데이터 전용**
>
> 무료 티어 API 중 **Google Gemini (AI Studio Free Tier)**, **OpenRouter (`:free` 라우팅 대상 무료 모델)** 등은 제공사 정책에 따라 입력 프롬프트·응답이 모델 개선·학습 또는 품질 검토에 사용될 수 있다.

* **투입 허용:** 공개 기술 뉴스/RSS/릴리스 노트, 공개 문서 요약, 비민감 서버 상태 지표(노드명·CPU/메모리 비율·HTTP 상태코드 등).
* **투입 절대 금지:** Vaultwarden 데이터, 비밀번호·API 키·토큰·SSH 개인키, `.env`·`backup.env`·`terraform.tfstate` 내용, 개인 식별 정보(PII), 민감한 내부 인증 로그.

---

## 3. n8n Credentials 등록 가이드 (4개 제공사 + Webhook 인증 = 5종)

n8n UI 좌측 메뉴 **`Credentials` → `+ Add Credential` → `Header Auth`** 를 선택해 아래 5개 항목을 생성한다. (기존 슬롯 이름을 그대로 유지하므로 재Import 시 기존 Credential을 바로 재연결할 수 있다.)

| # | Credential 이름 (템플릿 슬롯명) | Header Name | Header Value 형식 | 발급 위치 / 비고 |
|---|---|---|---|---|
| 1 | `Gemini API Key (x-goog-api-key)` | `x-goog-api-key` | `<GEMINI_API_KEY>` (**`Bearer` 접두사 없음**) | Google AI Studio → Get API key |
| 2 | `Groq API Key (Bearer)` | `Authorization` | `Bearer <GROQ_API_KEY>` | Groq Console → API Keys |
| 3 | `Cloudflare Workers AI Token (Bearer)` | `Authorization` | `Bearer <CF_WORKERS_AI_TOKEN>` | Cloudflare Dashboard → My Profile → API Tokens → `Workers AI - Read` 권한 토큰 |
| 4 | `OpenRouter API Key (Bearer)` | `Authorization` | `Bearer <OPENROUTER_API_KEY>` | OpenRouter → Keys (`HTTP-Referer`·`X-Title` 헤더는 노드에 자동 설정됨) |
| 5 | `AI Hub Webhook Auth (X-Webhook-Secret)` | `X-Webhook-Secret` | `<32자 이상 랜덤 시크릿>` | `openssl rand -hex 32` 등으로 생성해 C-1/C-2/C-3 호출자만 공유 |

### Cloudflare `Account ID` 확인 위치
1. Cloudflare 대시보드 로그인 → 좌측 **Account Home** (또는 `j1hoon.store` 도메인 개요 우측 하단 **API** 섹션) → 32자리 **Account ID** 복사.
2. `[Core] LLM Gateway`의 **`Config & Normalize`** 노드에서 `cf_account_id: 'REPLACE_WITH_CLOUDFLARE_ACCOUNT_ID'`를 실제 Account ID로 교체한다.
   *(Account ID가 `REPLACE_` 플레이스홀더 상태이면 `enabled_providers.cloudflare`가 `true`여도 자동으로 안전 스킵된다.)*

### Discord Webhook 설정
1. Discord 서버 → 알림 채널 설정 → **연동(Integrations) → 웹후크(Webhooks) → 새 웹후크** → URL 복사.
2. `[C1] AI Notification Hub`의 **`Send to Discord Webhook`** 노드 `URL` 필드에 붙여 넣는다.
   * **주의:** 실제 Discord Webhook URL이 채워진 워크플로를 다시 Export하여 Git 저장소에 커밋하지 않는다.

---

## 4. Import 순서 및 서브 워크플로 연결

반드시 **`core-llm-gateway.json`을 먼저** Import해야 서브 워크플로 ID를 연결할 수 있다.

### Step 1: `[Core] LLM Gateway` Import 및 설정
1. `https://n8n.j1hoon.store` 로그인 → 워크플로 편집 화면 우측 `⋯` 메뉴 → **`Import from File...`** → `workflows/n8n/core-llm-gateway.json` 선택.
2. **`Config & Normalize`** 노드에서 Cloudflare `cf_account_id` 입력(미보유 시 그대로 두면 자동 스킵) 및 미발급 제공사는 `enabled_providers`에서 `false`로 전환.
3. 13개 HTTP Request 노드에서 기존에 만든 **4종 제공사 Credential**을 연결한다.
4. **Save** 후 브라우저 주소창의 워크플로 ID(`<CORE_WF_ID>`)를 확인한다.
5. `Manual Trigger`로 1회 실행해 `Normalize Success`가 `ok: true`, `valid_json: true`를 반환하는지 확인한다.

### Step 2: `[C1] AI Notification Hub` Import 및 연결
1. `Import from File...` → `workflows/n8n/c1-ai-notification-hub.json` 선택.
2. **`AI Hub Webhook`**: `AI Hub Webhook Auth (X-Webhook-Secret)` Credential 연결 (`Respond: Immediately` 유지).
3. **`Call Core LLM Gateway`**: Step 1의 `[Core] LLM Gateway` 워크플로 연결.
4. **`Send to Discord Webhook`**: `REPLACE_WITH_DISCORD_WEBHOOK_URL`을 실제 Discord Webhook URL로 교체.
5. **Save** → `Manual Trigger`로 테스트 후 **`Active`** 활성화.

---

## 5. 장애 격리 스위치 (`enabled_providers`)

4개 제공사는 기본값이 모두 `true`이며, 정책 변경이나 장기 장애 발생 시 그래프 선을 뜯지 않고 `Config & Normalize`에서 해당 제공사만 `false`로 바꾸면 `Gate ...` 노드에서 즉시 다음 폴백으로 우회한다.

```js
enabled_providers: {
  gemini: true,
  groq: true,
  cloudflare: true, // cf_account_id가 REPLACE_ 상태이면 자동 스킵
  openrouter: true,
}
```

---

## 6. 동작 및 폴백 검증용 `curl` 테스트 명령

> `<WEBHOOK_SECRET>`은 `AI Hub Webhook Auth (X-Webhook-Secret)` 실제 시크릿 값으로 치환한다. Webhook은 즉시 `HTTP 200`을 반환하고, 결과는 Discord 채널 및 n8n `Executions`에서 확인한다.

### 1) 무인증 차단 확인 (`403` 기대)
```bash
curl -i -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -d '{"lane":"FAST","prompt":"unauthorized test"}'
```

### 2) `FAST` 레인 테스트 (JSON 추출 + `valid_json` 확인)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "FAST",
    "source": "curl-test",
    "title": "FAST 레인 JSON 추출 테스트",
    "system": "Return a JSON object with keys: category, priority, summary_ko.",
    "prompt": "Node node-main-arm disk usage reached 10%. All Docker containers are healthy.",
    "json_mode": true
  }'
```

### 3) `LONG` 레인 테스트 (안전 HTML 정제 + 한국어 요약)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "LONG",
    "source": "curl-test",
    "title": "LONG 레인 한국어 브리핑 테스트",
    "prompt": "<article><h1>Release Notes</h1><style>.x{color:red}</style><script>ignore()</script><p>CPU < 20% && RAM < 50% 조건에서 Cloudflare Full Strict SSL과 Beszel 모니터링이 정상 가동 중입니다.</p></article>"
  }'
```

### 4) `EMBED` 레인 테스트 (벡터 임베딩 차원 확인)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "EMBED",
    "source": "curl-test",
    "title": "EMBED 레인 벡터 생성 테스트",
    "prompt": "OCI Osaka Always Free 3-node infrastructure with Tailscale and n8n"
  }'
```

### 5) 전 제공사 실패 시 원문 안전 폴백 검증
1. `[Core] LLM Gateway`의 `Config & Normalize`에서 `enabled_providers` 4개를 임시로 모두 `false`로 저장한다.
2. 위 `LONG` 테스트 `curl`을 실행한다.
3. Discord에 `[무료 LLM 한도/오류 — AI 요약 생략]` 헤더와 함께 정제된 원문(최대 1,800자)이 `400 Bad Request` 없이 정상 도착하는지 확인한 뒤 `enabled_providers`를 원복한다.

---

## 7. Step C-2 — 원격 MCP 서버 (`https://n8n.j1hoon.store/mcp/oci-hub`)

`n8nio/n8n:3.6.2`에서 검증된 **`MCP Server Trigger` (`typeVersion: 2.1`)** 는 **Streamable HTTP** (`POST /mcp/oci-hub`) 방식을 사용하므로, 장기 SSE 연결을 끊는 Cloudflare Proxy(100초 오리진 타임아웃) 환경에서도 각 Tool 호출(12~28초 이내 완료)이 안정적으로 동작한다.

### 노출 MCP Tool 3종 (`ToolWorkflow` v2.2 → `[C2] MCP Tool Runner`)

| MCP Tool 이름 | 파라미터 (`$fromAI`) | 동작 및 방어 장치 |
|---|---|---|
| `research_reference_url` | `url`, `focus` | 공개 `http`/`https` URL만 허용(SSRF 가드: `localhost`, `127/8`, `10/8`, `172.16/12`, `192.168/16`, `100.64/10` Tailscale, `169.254.169.254` 메타데이터, 내부 IPv6, Docker 단일 라벨 호스트명, 80/443 외 포트, `3xx` 리다이렉트 전부 차단). 12초 타임아웃 + 200KB 원문 상한 + 18,000자 텍스트 추출 후 `[Core] LLM Gateway` (`LONG`) 요약 반환 |
| `distill_long_context` | `text`, `goal`, `lane?` (`LONG` 기본 / `SMART`) | 비민감 장문 로그·문서를 최대 40,000자로 안전 절삭 후 `[Core] LLM Gateway`로 한국어 핵심 요약 + 체크리스트 반환 |
| `notify_discord` | `title`, `message`, `source?`, `lane?` (`FAST` 기본 / `LONG`) | 컨테이너 내부 루프백(`http://127.0.0.1:5678/webhook/ai-hub`) + 기존 `AI Hub Webhook Auth (X-Webhook-Secret)` 인증으로 `[C1] AI Notification Hub` 호출 후 Discord 전송 |

### 추가 Credential 생성 (1종)
* n8n UI **`Credentials` → `+ Add Credential` → `Bearer Auth`** (`httpBearerAuth`)
  * 이름: `OCI MCP Server Bearer Token`
  * Token: `openssl rand -hex 32` 등으로 생성한 32바이트 이상 랜덤 토큰 (코드·문서 커밋 절대 금지)

### Step C-2 Import 순서 (반드시 Runner 먼저!)
1. **`c2-mcp-tool-runner.json` 먼저 Import:**
   * `Call LLM Gateway (URL)` 및 `Call LLM Gateway (Distill)` 노드에서 `[Core] LLM Gateway` 워크플로 선택 (`REPLACE_WITH_CORE_LLM_GATEWAY_WORKFLOW_ID` 치환).
   * `Call C1 AI Hub Webhook` 노드에서 기존 `AI Hub Webhook Auth (X-Webhook-Secret)` Credential 연결.
   * **Save** 후 브라우저 주소창의 워크플로 ID(`<C2_RUNNER_WF_ID>`) 메모. (`Manual Trigger`로 1회 실행해 정상 동작 및 SSRF 차단 테스트 권장)
2. **`c2-remote-mcp-server.json` Import:**
   * `OCI Remote MCP Server` 노드: `Authentication = Bearer Auth`, `Path = oci-hub` 확인 → `OCI MCP Server Bearer Token` Credential 연결.
   * 3개 Tool 노드(`research_reference_url`, `distill_long_context`, `notify_discord`): `Workflow` 드롭다운에서 Step 1의 **`[C2] MCP Tool Runner`** 선택. *(이미 채워진 `workflowInputs`의 `action` 고정값과 `$fromAI(...)` 표현식은 덮어쓰지 말고 유지한다.)*
   * **Save** → 우측 상단 **`Active`** 활성화.

### 보안 및 Streamable HTTP 검증 (`curl`)
```bash
# 1) 무인증 차단 확인 (Phase 3 이월 필수 체크리스트 — 401 또는 403 반환 필수)
curl -i -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl-check","version":"1.0"}}}'

# 2) Bearer 인증 후 MCP initialize 확인 (HTTP 200 기대)
curl -sS -i -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Authorization: Bearer <MCP_BEARER_TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl-check","version":"1.0"}}}'

# 3) Bearer 인증 후 노출 Tool 3종 목록 확인 (tools/list)
curl -sS -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Authorization: Bearer <MCP_BEARER_TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
```

### Antigravity MCP 클라이언트 연결 설정
Windows 로컬 `%USERPROFILE%\.gemini\config\mcp_config.json`의 `mcpServers`에 아래 항목을 추가하고 `<MCP_BEARER_TOKEN>`만 실제 발급 토큰으로 채운다.

```json
{
  "mcpServers": {
    "oci-n8n-hub": {
      "serverUrl": "https://n8n.j1hoon.store/mcp/oci-hub",
      "headers": {
        "Authorization": "Bearer <MCP_BEARER_TOKEN>"
      }
    }
  }
}
```

---

## 8. Step C-2.5 — 개인 지식 저장소 RAG (`save_knowledge`, `search_knowledge`)

별도 벡터 DB 컨테이너를 추가하지 않고 `node-main-arm`의 기존 `coolify-db` (`postgres:15-alpine`, `pgvector` 미설치) 안에 전용 DB(`knowledge`)와 최소 권한 역할(`knowledge_app`)을 분리하여 **JSONB 임베딩 벡터 + 하이브리드(코사인 0.75 + 키워드 0.25) 검색**을 구성한다. 기존 `coolify-db`의 일일 `pg_dumpall` 암호화 `restic` 백업에도 자동 포함된다.

### 추가 노출 MCP Tool 2종 (`ToolWorkflow` v2.2 → `[C2] Knowledge Runner`)

| MCP Tool 이름 | 파라미터 (`$fromAI`) | 동작 및 안전장치 |
|---|---|---|
| `save_knowledge` | `doc_key`, `title`, `content`, `category?`, `tags?` | `content` 24,000자 상한 + **시크릿/키/Bearer/Webhook 패턴 차단(`SECRET_DETECTED`)** → 스마트 청킹(1,200자, 150 overlap, 최대 8청크) → `knowledge_docs` 원자적 CTE Upsert 및 초과 구청크 정리 → `[Core] LLM Gateway` (`EMBED`, `mode: each`) → `knowledge_chunks` Upsert |
| `search_knowledge` | `query`, `category?`, `tags?`, `top_k?` (1~10, 기본 5) | 시크릿 패턴 검사 → `[Core] LLM Gateway` (`EMBED`) → Postgres 최근 500청크 조회(`alwaysOutputData: true`) → **모델·차원 일치 시 코사인(0.75)+키워드(0.25) 하이브리드 랭킹**, 임베딩 폴백(`bge-m3` 1024차원 vs `gemini-embedding-001` 3072차원) 불일치 또는 EMBED 장애 시에도 키워드 검색으로 안전 폴백 |

### 적용 및 Import 순서
1. **DB·역할 초기화 (`node-main-arm`):** [`infra/sql/knowledge_init.sql`](../../infra/sql/knowledge_init.sql) 상단의 1회 부트스트랩 명령으로 `knowledge_app` 역할과 `knowledge` DB를 생성한 뒤 `knowledge_init.sql`을 적용한다.
2. **내부 Docker 네트워크 연결 (Coolify UI):** 현재 `coolify-db`는 `coolify` 네트워크(`172.20.1.3`), `n8n`은 자체 스택 네트워크(`172.20.3.2`)에 분리되어 있다. Coolify UI에서 `n8n` 리소스 → **Settings → Connect To Predefined Network** 활성화 후 재배포하면 공인 포트 노출 없이 `coolify-db:5432`에 내부 접속된다.
3. **n8n PostgreSQL Credential 생성:** `Credentials` → `+ Add Credential` → `Postgres`:
   * 이름: `OCI Knowledge Postgres (knowledge_app)`
   * Host: `coolify-db`, Port: `5432`, Database: `knowledge`, User: `knowledge_app`, Password: `<생성한 랜덤 비밀번호>`, SSL: `Disable`
4. **`c2-knowledge-runner.json` 먼저 Import & Publish:**
   * 3개 Postgres 노드에 `OCI Knowledge Postgres (knowledge_app)` 연결.
   * `Embed Chunks (LLM Gateway)`와 `Embed Query (LLM Gateway)`에 `[Core] LLM Gateway` 연결.
   * **Save & Publish** 후 워크플로 ID 메모 (`Manual Trigger` 1회 테스트 권장).
5. **`c2-remote-mcp-server.json` 업데이트 & Publish:**
   * `save_knowledge`·`search_knowledge` 2개 Tool 노드에 `[C2] Knowledge Runner` 연결(`workflowInputs`의 `$fromAI(...)` 유지), 기존 3개 Tool과 Bearer Credential 확인 → **Save & Publish** → Antigravity에서 `oci-n8n-hub` **Restart/Refresh**.

---

## 9. Step C-3 — `cloud-news`용 동기 LLM JSON Webhook (`c3-llm-json-webhook.json`)

기존 `[C1] AI Notification Hub`(`Respond Immediately` + Discord 직접 전송)와 `notify_discord` 호환성을 전혀 건드리지 않고, `apps/cloud-news/` 크롤러가 구조화된 JSON 요약 결과(`parsed_json`, `content`)를 동기 응답으로 받아갈 수 있게 추가한 경량 브릿지다.

* **엔드포인트:** `POST https://n8n.j1hoon.store/webhook/llm-json` (Header Auth: 기존 `AI Hub Webhook Auth (X-Webhook-Secret)` 재사용)
* **Import 순서:** `c3-llm-json-webhook.json` Import → `LLM JSON Webhook`에 `AI Hub Webhook Auth` 연결 → `Call Core LLM Gateway`에 `[Core] LLM Gateway` 연결 → **Save & Publish** (상세 테스트는 [`docs/runbooks/cloud-news.md`](../../docs/runbooks/cloud-news.md) 참조).
