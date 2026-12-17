# n8n Step C-1 Workflows — Free-Tier 6-Provider / 4-Lane LLM Gateway & AI Hub

`node-main-arm`에서 실행 중인 `n8nio/n8n:3.6.2`용 Import 템플릿이다.  
모든 API 키·Webhook 시크릿·Account ID·Discord Webhook URL은 저장소에 하드코딩하지 않으며, n8n UI의 **Credentials** 및 **중앙 Config 노드**에서 관리한다. (`N8N_BLOCK_ENV_ACCESS_IN_NODE=true` 환경 호환)

---

## 1. 포함 파일 및 역할

| 파일 | 워크플로 이름 | 역할 |
|---|---|---|
| [`core-llm-gateway.json`](core-llm-gateway.json) | `[Core] LLM Gateway` | 공용 서브 워크플로. 4-Lane(`FAST`/`LONG`/`SMART`/`EMBED`) 라우팅, 6개 무료 제공사 `HTTP Request` + `continueErrorOutput` 폴백 체인, 정규화 응답 반환 |
| [`c1-ai-notification-hub.json`](c1-ai-notification-hub.json) | `[C1] AI Notification Hub` | 외부 Webhook(`POST /webhook/ai-hub`, Header Auth, `Respond Immediately`) 수신 → HTML/노이즈 정제 → `[Core] LLM Gateway` 호출 → Discord 2,000자 안전 분할 전송 |

### 4-Lane 라우팅 & 폴백 순서 (`Config & Normalize` 중앙 관리)

| Lane | 용도 | 폴백 체인 (타임아웃 25~30초, `429`/`5xx`/타임아웃 시 자동 이동) |
|---|---|---|
| `FAST` | 초고속 분류, 크롤러 필터링, JSON 추출 | **Groq** (`llama-3.1-8b-instant`) → **Cerebras** (`qwen-3.8-27b`) → **Cloudflare Workers AI** (`@cf/meta/llama-3.1-8b-instruct-fast`) → **Gemini Lite** (`gemini-3.5-flash-lite`) → **OpenRouter** (`openrouter/free`) |
| `LONG` | 장문 요약, 한국어 데일리 브리핑 | **Gemini Flash** (`gemini-3.8-flash`) → **Gemini Lite** (`gemini-3.5-flash-lite`) → **6,000자 안전 트렁케이션(`Truncate LONG Prompt`)** → **Mistral** (`mistral-small-latest`) → **Groq 70B** (`llama-3.3-70b-versatile`) → **OpenRouter** (`openrouter/free`) |
| `SMART` | 복합 추론, C-2 MCP 에이전트, 코드/인프라 분석 | **Gemini** (`gemini-3.8-flash`) → **Mistral** (`mistral-large-latest`) → **Cerebras** (`gpt-oss-120b`) → **Groq 70B** (`llama-3.3-70b-versatile`) → **OpenRouter** (`openrouter/free`) |
| `EMBED` | RAG·중복 기사 의미 유사도 벡터 임베딩 | **Cloudflare Workers AI** (`/ai/v1/embeddings`, `@cf/baai/bge-m3`) → **Gemini Embedding** (`:embedContent`, `gemini-embedding-001`) |

> **참고:** 종료된 Gemini 2.5 계열과 GitHub Models(2026-07-30 종료)는 제외했으며, 모든 모델 ID는 `[Core] LLM Gateway`의 **`Config & Normalize`** 노드 한곳에서만 수정하면 전체 레인에 즉시 반영된다.

### `[Core] LLM Gateway` 입출력 계약

* **입력:**
  ```json
  {
    "lane": "FAST | LONG | SMART | EMBED",
    "system": "선택적 시스템 프롬프트",
    "prompt": "필수 사용자 프롬프트",
    "json_mode": false,
    "max_tokens": 512
  }
  ```
* **출력 (항상 정규화):**
  ```json
  {
    "ok": true,
    "lane": "FAST",
    "provider": "groq",
    "model": "llama-3.1-8b-instant",
    "content": "생성 텍스트 (EMBED 레인은 null)",
    "embedding": null,
    "fallback_used": false,
    "attempts": [
      { "provider": "groq", "model": "llama-3.1-8b-instant", "status": "succeeded" }
    ],
    "error": null
  }
  ```

---

## 2. Free Tier 프라이버시 경계선 (필독)

> **경고 — 공개·비민감 데이터 전용**
>
> 무료 티어 API 중 **Google Gemini (AI Studio Free Tier)**, **Mistral (Experiment 무료 플랜)**, **OpenRouter (`:free` 라우팅 대상 무료 모델)** 는 제공사 정책에 따라 입력 프롬프트·응답이 모델 개선·학습 또는 품질 검토에 사용될 수 있다.

* **투입 허용:** 공개 기술 뉴스/RSS/릴리스 노트, 공개 문서 요약, 비민감 서버 상태 지표(노드명·CPU/메모리 비율·HTTP 상태코드 등).
* **투입 절대 금지:** Vaultwarden 데이터, 비밀번호·API 키·토큰·SSH 개인키, `.env`·`backup.env`·`terraform.tfstate` 내용, 개인 식별 정보(PII), 민감한 내부 인증 로그.

---

## 3. n8n Credentials 등록 가이드 (6개 제공사 + Webhook 인증)

n8n UI 좌측 메뉴 **`Credentials` → `+ Add Credential` → `Header Auth`** 를 선택해 아래 항목을 생성한다. (이미 보유한 제공사부터 먼저 만들고, 나머지는 나중에 추가해도 된다.)

| # | 권장 Credential 이름 | Header Name | Header Value 형식 | 발급 위치 / 비고 |
|---|---|---|---|---|
| 1 | `Gemini API Key (x-goog-api-key)` | `x-goog-api-key` | `<GEMINI_API_KEY>` (**`Bearer` 접두사 없음**) | Google AI Studio → Get API key |
| 2 | `Groq API Key (Bearer)` | `Authorization` | `Bearer <GROQ_API_KEY>` | Groq Console → API Keys |
| 3 | `Cerebras API Key (Bearer)` | `Authorization` | `Bearer <CEREBRAS_API_KEY>` | Cerebras Inference Cloud → API Keys |
| 4 | `Mistral API Key (Bearer)` | `Authorization` | `Bearer <MISTRAL_API_KEY>` | Mistral La Plateforme (Experiment 플랜) → API Keys |
| 5 | `Cloudflare Workers AI Token (Bearer)` | `Authorization` | `Bearer <CF_WORKERS_AI_TOKEN>` | Cloudflare Dashboard → My Profile → API Tokens → `Workers AI - Read` 권한 토큰 |
| 6 | `OpenRouter API Key (Bearer)` | `Authorization` | `Bearer <OPENROUTER_API_KEY>` | OpenRouter → Keys (`HTTP-Referer`·`X-Title` 헤더는 노드에 자동 설정됨) |
| 7 | `AI Hub Webhook Auth (X-Webhook-Secret)` | `X-Webhook-Secret` | `<32자 이상 랜덤 시크릿>` | `openssl rand -hex 32` 등으로 생성해 C-1/C-2/C-3 호출자만 공유 |

### Cloudflare `Account ID` 확인 위치
1. Cloudflare 대시보드 로그인 → 좌측 **Account Home** (또는 `j1hoon.store` 도메인 개요 페이지 우측 하단 **API** 섹션)
2. **Account ID** (32자리 16진수)를 복사한다.
3. `[Core] LLM Gateway`의 **`Config & Normalize`** 노드에서:
   * `cf_account_id: 'REPLACE_WITH_CLOUDFLARE_ACCOUNT_ID'` 값을 실제 Account ID로 교체
   * `enabled_providers.cloudflare: true` 로 변경
   *(Account ID가 `REPLACE_` 플레이스홀더 상태이면 `cloudflare`는 자동으로 스킵된다.)*

### Discord Webhook 설정
1. Discord 서버 → 알림 전용 채널 설정 → **연동(Integrations) → 웹후크(Webhooks) → 새 웹후크** → URL 복사.
2. `[C1] AI Notification Hub`의 **`Send to Discord Webhook`** 노드 `URL` 필드에 복사한 Discord Webhook URL을 붙여 넣는다.
   * **주의:** 실제 Discord Webhook URL이 채워진 워크플로를 다시 Export하여 Git 저장소에 커밋하지 않는다. (URL 자체가 인증 토큰이므로 유출 시 즉시 Discord에서 웹후크를 삭제·재발급한다.)

---

## 4. Import 순서 및 서브 워크플로 연결

반드시 **`core-llm-gateway.json`을 먼저** Import해야 서브 워크플로 ID를 연결할 수 있다.

### Step 1: `[Core] LLM Gateway` Import 및 설정
1. `https://n8n.j1hoon.store` 로그인 → 우측 상단 **`+ Create Workflow` → 우측 `⋯` 메뉴 → `Import from File...`** → `workflows/n8n/core-llm-gateway.json` 선택.
2. **`Config & Normalize`** 노드를 열어 현재 키가 준비된 제공사만 `enabled_providers`에서 `true`, 아직 키가 없는 제공사는 `false`로 설정한다.
3. `true`로 켠 제공사의 HTTP Request 노드들(예: `FAST: Groq`, `LONG: Groq 70B`, `SMART: Groq 70B`)에서 앞서 만든 해당 `Header Auth` Credential을 선택한다.
4. **Save** 후 브라우저 주소창의 워크플로 ID(예: `https://n8n.j1hoon.store/workflow/<CORE_WF_ID>`)를 메모한다.
5. `Manual Trigger`로 1회 실행(`Test workflow`)해 `Sample Test Input`이 `ok: true` 정규화 JSON을 반환하는지 확인한다.

### Step 2: `[C1] AI Notification Hub` Import 및 연결
1. 새 워크플로 생성 → `Import from File...` → `workflows/n8n/c1-ai-notification-hub.json` 선택.
2. **`AI Hub Webhook`** 노드:
   * `Authentication: Header Auth` 확인 → `AI Hub Webhook Auth (X-Webhook-Secret)` Credential 연결.
   * `Respond: Immediately` (`onReceived`) 유지 — Cloudflare 100초 오리진 타임아웃을 회피하기 위해 즉시 `200 OK`를 반환하고 백그라운드에서 LLM 및 Discord 전송을 완료한다.
3. **`Call Core LLM Gateway`** 노드:
   * `Workflow` 필드에서 Step 1의 **`[Core] LLM Gateway`** (또는 `<CORE_WF_ID>`)를 선택.
4. **`Send to Discord Webhook`** 노드:
   * `URL`의 `REPLACE_WITH_DISCORD_WEBHOOK_URL`을 실제 Discord Webhook URL로 교체.
5. **Save** → `Manual Trigger`로 1회 테스트(Discord 수신 확인) → 우측 상단 토글을 **`Active`** 로 전환한다.

---

## 5. 단계적 제공사 활성화 (`enabled_providers`)

처음부터 6개 키를 모두 발급할 필요는 없다. 예를 들어 **Gemini + Groq** 키만 먼저 발급했다면 `[Core] LLM Gateway`의 **`Config & Normalize`** 노드만 아래처럼 설정하고 바로 운영할 수 있다:

```js
enabled_providers: {
  gemini: true,
  groq: true,
  cerebras: false,
  mistral: false,
  cloudflare: false,
  openrouter: false,
}
```

* `false`인 제공사는 각 레인의 `Gate ...` (`If`) 노드에서 즉시 `false` 분기로 넘어가므로 불필요한 401/타임아웃 지연 없이 다음 활성 제공사로 이동한다.
* 나중에 Cerebras, Mistral, Cloudflare, OpenRouter 키를 추가할 때마다 Credential 연결 후 해당 스위치만 `true`로 바꾸면 된다.

---

## 6. 동작 및 폴백 검증용 `curl` 테스트 명령

> 아래 명령의 `<WEBHOOK_SECRET>`은 `AI Hub Webhook Auth (X-Webhook-Secret)`에 등록한 실제 시크릿 값으로 치환해 실행한다.  
> Webhook은 `Respond Immediately`이므로 `curl`은 즉시 `HTTP 200` (`{"message":"Workflow was started"}`)을 반환하고, 몇 초 뒤 Discord 채널과 n8n `Executions` 탭에서 실제 결과(`lane`, `provider`, `model`, `fallback_used`, `attempts`)를 확인할 수 있다.

### 1) 무인증 차단 확인 (`403` 기대)
```bash
curl -i -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -d '{"lane":"FAST","prompt":"unauthorized test"}'
```

### 2) `FAST` 레인 테스트 (분류·JSON 추출)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "FAST",
    "source": "curl-test",
    "title": "FAST 레인 JSON 추출 테스트",
    "system": "Return a JSON object with keys: category, priority, summary_ko.",
    "prompt": "Node node-main-arm disk usage reached 45%. All Docker containers are healthy.",
    "json_mode": true,
    "max_tokens": 256
  }'
```

### 3) `LONG` 레인 테스트 (HTML 정제 + 장문 한국어 요약)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "LONG",
    "source": "curl-test",
    "title": "LONG 레인 한국어 브리핑 테스트",
    "prompt": "<article><h1>Release Notes</h1><script>ignore()</script><p>Cloudflare Proxy Full Strict SSL과 Beszel 3노드 모니터링이 활성화되었습니다. 무료 한도 내에서 자동 암호화 백업과 AI 알림 허브를 운영 중입니다.</p></article>",
    "max_tokens": 1024
  }'
```

### 4) `SMART` 레인 테스트 (복합 추론·인프라 분석)
```bash
curl -sS -X POST https://n8n.j1hoon.store/webhook/ai-hub \
  -H "Content-Type: application/json" \
  -H "X-Webhook-Secret: <WEBHOOK_SECRET>" \
  -d '{
    "lane": "SMART",
    "source": "curl-test",
    "title": "SMART 레인 아키텍처 점검 테스트",
    "prompt": "1GB RAM AMD Micro 노드에서 크롤러를 실행할 때 OOM을 방지하는 Docker Compose 핵심 옵션 4가지를 한국어로 설명해 주세요.",
    "max_tokens": 1024
  }'
```

### 5) `EMBED` 레인 테스트 (벡터 임베딩 차원 확인)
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

### 6) 폴백 동작 검증 방법
1. `[Core] LLM Gateway`의 **`Config & Normalize`** 노드에서 `FAST`의 1순위(`groq`)를 임시로 `false`로 변경(또는 `FAST: Groq`에 임시 잘못된 테스트 키 연결) 후 저장한다.
2. 위 `FAST` 테스트 `curl`을 실행한다.
3. Discord 메시지 헤더에 `fallback=true` 및 2순위 제공사(`cerebras` 또는 활성화된 다음 순위)가 출력되고, n8n `Executions`의 `Format Success` 출력에서 `attempts` 배열에 `skipped` 또는 `failed` → `succeeded` 이력이 기록되는지 확인한다.
4. 검증 완료 후 `groq: true`로 원복한다.
