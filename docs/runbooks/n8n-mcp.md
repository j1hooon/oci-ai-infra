# Runbook — n8n 및 원격 MCP 서버 (`n8n.j1hoon.store`)

`node-main-arm`의 Coolify 위에서 `n8n.j1hoon.store`를 배포하고, 원격 MCP(Model Context Protocol) 엔드포인트(`https://n8n.j1hoon.store/mcp/oci-hub`)를 안전하게 운영하기 위한 절차서이다.

> 근거 문서: [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 8장, [`docs/runbooks/coolify.md`](coolify.md), [`workflows/n8n/README.md`](../../workflows/n8n/README.md)

---

## 1. 사전 조건

1. `j1hoon.store` Cloudflare Proxy(`Full (strict)`, `WebSockets ON`, `Bot Fight Mode OFF`) + `n8n.j1hoon.store` → `129.225.177.43` (Coolify Traefik HTTP-01) 구성 완료.
2. Step C-1 완료: `[Core] LLM Gateway` (4-Provider / 4-Lane) 및 `[C1] AI Notification Hub` (`/webhook/ai-hub`, `AI Hub Webhook Auth (X-Webhook-Secret)`) 실전 배포 완료.
3. 시크릿 준비 (코드·문서 커밋 절대 금지):
   * `N8N_ENCRYPTION_KEY`: Coolify 환경변수로 주입 및 오프라인 별도 보관 완료.
   * `MCP_BEARER_TOKEN`: 32바이트 이상 랜덤 hex (`openssl rand -hex 32`) — n8n `Bearer Auth` (`httpBearerAuth`) Credential 전용.

---

## 2. Coolify Docker Compose 배포 요약 (`node-main-arm`, `arm64`)

실제 배포용 템플릿은 [`stacks/main-arm/n8n/docker-compose.yml`](../../stacks/main-arm/n8n/docker-compose.yml)과 [`stacks/main-arm/n8n/.env.example`](../../stacks/main-arm/n8n/.env.example)에서 SSOT로 관리한다 (`n8nio/n8n:3.6.2` 멀티아키 고정, `:latest` 금지).

* `WEBHOOK_URL=https://n8n.j1hoon.store/`, `N8N_PROXY_HOPS=2`, `N8N_BLOCK_ENV_ACCESS_IN_NODE=true`.
* `EXECUTIONS_DATA_PRUNE=true` (`MAX_AGE=168`), `NODE_OPTIONS=--max-old-space-size=1024`, `mem_limit: 1536m`, 호스트 5678 포트 미노출(`expose: ["5678"]`).

---

## 3. Step C-2 원격 MCP 서버 구성 및 보안 원칙 (CRITICAL)

`oci-gotchas.md` 8장 및 `AGENTS.md` 2.3절에 따라 공개 HTTPS(`n8n.j1hoon.store`)로 노출되는 모든 MCP 서버는 아래 규칙을 준수한다.

1. **Streamable HTTP (`mcpTrigger` `typeVersion: 2.1`) 사용:**
   * `n8n 3.6.2`의 `mcpTrigger` v1.x는 장기 SSE 연결(`/sse`)을 사용해 Cloudflare Proxy 100초 오리진 타임아웃에 취약하다.
   * v2.1(`POST /mcp/oci-hub`)은 요청-응답 기반 Streamable HTTP로 동작해 Cloudflare Proxy 뒤에서도 안정적이다.
2. **Bearer Auth 강제 (`httpBearerAuth`):**
   * `OCI Remote MCP Server` 노드는 `Authentication = Bearer Auth`로 고정하며 `None` 선택을 금지한다.
   * 토큰은 n8n Credentials(`OCI MCP Server Bearer Token`)에만 저장하고 워크플로 JSON·문서에 하드코딩하지 않는다.
3. **공개·비민감 데이터 전용 (프라이버시 경계선):**
   * 백엔드 `[Core] LLM Gateway`가 무료 티어 LLM(Gemini, Groq, Cloudflare, OpenRouter)을 사용하므로 Vaultwarden 데이터, 시크릿, 개인키, `.env`, 개인정보(PII)를 MCP Tool에 절대 전달하지 않는다.
4. **SSRF 및 메모리(`1536m`) 방어 (`[C2] MCP Tool Runner`):**
   * `research_reference_url`: `http`/`https` 외 스킴, `80`/`443` 외 포트, `localhost`·`127/8`·`10/8`·`172.16/12`·`192.168/16`·`100.64/10`(Tailscale)·`169.254.169.254`(메타데이터)·내부 IPv6·Docker 단일 라벨 호스트명·`3xx` 리다이렉트(`followRedirects: false`)를 전부 차단하며 12초 타임아웃 + 200KB/18K 텍스트 상한을 적용한다.
   * `distill_long_context`: 입력 40,000자 상한, `LONG` 기본(선택 `SMART`), 비신뢰 데이터 `<untrusted_context>` 격리.
   * `notify_discord`: 내부 루프백 `http://127.0.0.1:5678/webhook/ai-hub` + 기존 `AI Hub Webhook Auth (X-Webhook-Secret)`으로 `[C1] AI Notification Hub` 호출.

### n8n UI Import 순서
1. n8n Credentials에 **`Bearer Auth`** (`OCI MCP Server Bearer Token`) 생성.
2. [`workflows/n8n/c2-mcp-tool-runner.json`](../../workflows/n8n/c2-mcp-tool-runner.json) 먼저 Import → `[Core] LLM Gateway` 2곳 연결 + `AI Hub Webhook Auth` 연결 → **Save** → 워크플로 ID 메모.
3. [`workflows/n8n/c2-remote-mcp-server.json`](../../workflows/n8n/c2-remote-mcp-server.json) Import → `OCI Remote MCP Server`에 Bearer Credential 연결 → 3개 Tool 노드에 `[C2] MCP Tool Runner` 연결(`workflowInputs`의 `$fromAI` 유지) → **Save & Active**.

---

## 4. 배포 후 보안·동작 검증 체크리스트

```bash
# 1. HTTPS 및 healthcheck 확인
curl -fsS -I https://n8n.j1hoon.store/healthz

# 2. MCP 무인증 차단 확인 (Phase 3 이월 체크리스트 — 401 또는 403 반환 필수)
curl -i -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl-check","version":"1.0"}}}'

# 3. MCP Bearer 인증 성공 확인 (HTTP 200 및 서버 capabilities 반환 확인)
curl -sS -i -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Authorization: Bearer <MCP_BEARER_TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl-check","version":"1.0"}}}'

# 4. 노출 Tool 3종(research_reference_url, distill_long_context, notify_discord) 목록 조회
curl -sS -X POST https://n8n.j1hoon.store/mcp/oci-hub \
  -H "Authorization: Bearer <MCP_BEARER_TOKEN>" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
```

* SSRF 차단 검증: `c2-mcp-tool-runner`의 `Manual Trigger` 또는 MCP Tool 호출에서 `url: "http://169.254.169.254/opc/v2/instance/"`·`"http://100.80.50.100:8000"` 입력 시 `SSRF_BLOCKED`로 즉시 거부되는지 확인한다.
* `node-main-arm`에서 `docker stats --no-stream`으로 n8n 메모리 사용량이 `1536m` 상한 이내에서 안정적인지 확인한다.

---

## 5. Antigravity MCP 클라이언트 연동 예시

로컬 Windows 환경의 `%USERPROFILE%\.gemini\config\mcp_config.json`에 아래 서버 항목을 추가한다 (`<MCP_BEARER_TOKEN>`은 실제 토큰으로 치환, Git 커밋 금지).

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

## 6. Step C-2.5 — 개인 지식 저장소 RAG (`save_knowledge`, `search_knowledge`)

`node-main-arm`의 기존 `coolify-db` (`postgres:15-alpine`)에는 `pgvector` 확장이 없으므로 별도 컨테이너를 추가하지 않고 **`knowledge` 전용 DB + `knowledge_app` 최소 권한 역할 + `JSONB` 임베딩 + 하이브리드(코사인+키워드) 검색**으로 구성한다.

### 1) DB·역할 생성 및 스키마 초기화 (`node-main-arm`, 사용자 승인 후 실행)
```bash
# 1. 랜덤 비밀번호로 knowledge_app 역할 및 knowledge DB 생성 (비밀번호는 오프라인/Vaultwarden 보관)
sudo docker exec -i coolify-db psql -U coolify -d postgres <<'SQL'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'knowledge_app') THEN
    CREATE ROLE knowledge_app LOGIN PASSWORD '<STRONG_RANDOM_PASSWORD>';
  END IF;
END $$;
SQL
sudo docker exec -i coolify-db psql -U coolify -d postgres -c \
  "CREATE DATABASE knowledge OWNER knowledge_app ENCODING 'UTF8';"

# 2. idempotent 스키마 적용 (knowledge_docs, knowledge_chunks, 인덱스)
sudo docker exec -i coolify-db psql -U coolify -d knowledge < infra/sql/knowledge_init.sql
```
* **자동 백업 연동:** `scripts/backup_to_oci.sh`가 `coolify-db` 전체를 `pg_dumpall`로 일일 암호화 백업하므로 `knowledge` DB도 추가 설정 없이 자동 백업된다.

### 2) `n8n` ↔ `coolify-db` 내부 네트워크 연결 (Coolify UI)
* 현재 `coolify-db`는 `coolify` 네트워크(`172.20.1.3`), `n8n`은 자체 스택 네트워크(`172.20.3.2`)에 분리되어 있다.
* Coolify UI(`http://100.80.50.100:8000`) → `n8n` 리소스 → **Settings → Connect To Predefined Network** 활성화 후 재배포한다. (5432 포트는 호스트·공인망에 절대 노출하지 않는다.)

### 3) n8n Credential 등록 및 워크플로 Import / Publish
1. n8n **`Credentials` → `+ Add Credential` → `Postgres`**:
   * 이름: `OCI Knowledge Postgres (knowledge_app)`
   * Host: `coolify-db` / Port: `5432` / Database: `knowledge` / User: `knowledge_app` / Password: `<생성한 비밀번호>` / SSL: `Disable`
2. [`workflows/n8n/c2-knowledge-runner.json`](../../workflows/n8n/c2-knowledge-runner.json) Import:
   * 3개 Postgres 노드에 `OCI Knowledge Postgres (knowledge_app)` 연결.
   * `Embed Chunks (LLM Gateway)`·`Embed Query (LLM Gateway)`에 `[Core] LLM Gateway` 연결.
   * **Save & Publish** 후 워크플로 ID 메모.
3. [`workflows/n8n/c2-remote-mcp-server.json`](../../workflows/n8n/c2-remote-mcp-server.json) 업데이트:
   * `save_knowledge`·`search_knowledge` 노드에 `[C2] Knowledge Runner` 연결(기존 3개 Tool 및 Bearer Credential 유지) → **Save & Publish**.
   * Antigravity MCP 패널에서 `oci-n8n-hub` **Restart/Refresh**.

### 4) E2E 검증 체크리스트
1. **시크릿 필터 차단 확인:** `save_knowledge`에 `Bearer test_secret_...` 같은 민감 패턴 전달 시 `ok: false`, `SECRET_DETECTED`로 DB 저장·외부 EMBED 호출 전 즉시 차단되는지 확인.
2. **Idempotent Upsert 확인:** 동일 `doc_key`로 2회 저장 시 `knowledge_docs` 행이 중복 생성되지 않고 `updated_at`·청크가 갱신되는지 확인.
3. **하이브리드 검색 확인:** `search_knowledge` 질의 시 `search_mode: "hybrid_vector_keyword"`(또는 EMBED 폴백 시 `keyword_fallback`)로 상위 `top_k` 청크와 점수(`vector_score`, `keyword_score`)가 정상 반환되는지 확인.
4. **메모리 점검:** `node-main-arm`에서 `docker stats --no-stream`으로 `n8n`(`1536m` 상한) 및 `coolify-db` 메모리 여유 확인.

### 5) 지식 DB 유지보수 (월 1회 점검 SQL)
`search_knowledge`는 최근 500청크 윈도우(`LIMIT 500`) 내에서 하이브리드 랭킹을 수행하므로 월 1회 아래 읽기 전용 SQL로 문서·청크 누적량과 중복 키를 점검한다.

```bash
sudo docker exec -i coolify-db psql -U coolify -d knowledge <<'SQL'
-- 1. 전체 문서 목록 및 최근 갱신일 확인
SELECT id, category, doc_key, title, chunk_count, updated_at
FROM knowledge_docs
ORDER BY category, updated_at DESC;

-- 2. 카테고리별 문서·청크 수량 요약
SELECT category,
       count(*) AS doc_count,
       coalesce(sum(chunk_count), 0) AS total_chunks
FROM knowledge_docs
GROUP BY category
ORDER BY category;

-- 3. 총 청크 수 vs 500청크 검색 윈도우 사용률 점검
SELECT count(*) AS stored_chunks,
       500 AS search_window_limit,
       round(count(*) * 100.0 / 500, 1) AS window_usage_pct
FROM knowledge_chunks;
SQL
```

* **오래된 테스트·중복 문서 정리 (삭제 시 `knowledge_chunks` 자동 `ON DELETE CASCADE`):**
  ```bash
  sudo docker exec -i coolify-db psql -U coolify -d knowledge -c \
    "DELETE FROM knowledge_docs WHERE doc_key = '<TARGET_DOC_KEY>';"
  ```
* 총 청크 수가 400개(윈도우 80%)를 넘으면 오래된 단발성 메모를 정리하거나 `category` 필터 검색을 기본으로 사용한다.
