# Runbook — n8n 및 원격 MCP 서버 (`n8n.j1hoon.store`)

`node-main-arm`의 Coolify 위에서 `n8n.j1hoon.store`를 배포하고, 원격 MCP(Model Context Protocol) 엔드포인트를 안전하게 운영하기 위한 절차서이다.

> 근거 문서: [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 8장, [`docs/runbooks/coolify.md`](coolify.md)

---

## 1. 사전 조건

1. 가비아 DNS에 `n8n.j1hoon.store` → `A 129.225.177.43` 등록 및 전파 완료.
2. Coolify 설치 및 Traefik Let's Encrypt HTTP-01 준비 완료 (`docs/runbooks/coolify.md` 1단계).
3. Coolify 환경 시크릿으로 주입할 임의 키 2개 사전 생성(코드·문서 커밋 절대 금지):
   * `N8N_ENCRYPTION_KEY`: 32바이트 이상 랜덤 hex (`openssl rand -hex 32`) — 오프라인 별도 보관 필수.
   * `MCP_BEARER_TOKEN`: 32바이트 이상 랜덤 hex (`openssl rand -hex 32`) — MCP Trigger 인증용.

---

## 2. Coolify Docker Compose 배포 템플릿 (`node-main-arm`, `arm64`)

실제 배포용 템플릿은 [`stacks/main-arm/n8n/docker-compose.yml`](../../stacks/main-arm/n8n/docker-compose.yml)과 [`stacks/main-arm/n8n/.env.example`](../../stacks/main-arm/n8n/.env.example)에서 SSOT로 관리한다(`n8nio/n8n:3.6.2` 멀티아키 `arm64`/`amd64` 고정, `:latest` 금지).

* Coolify UI에서 **Docker Compose Empty** 리소스 생성 후 `stacks/main-arm/n8n/docker-compose.yml` 내용을 그대로 붙여넣는다.
* 서비스 설정의 **Domains**에 `https://n8n.j1hoon.store:5678`을 지정해 Coolify 내장 Traefik HTTP-01 자동 HTTPS를 활성화한다(호스트 5678 포트 미노출, `expose: ["5678"]`만 사용).
* **Environment Variables** 탭에 `N8N_ENCRYPTION_KEY`(`openssl rand -hex 32`)를 시크릿으로 등록하고 오프라인에 별도 보관한다.
* `EXECUTIONS_DATA_PRUNE=true` 및 `MAX_AGE=168`(7일), `NODE_OPTIONS=--max-old-space-size=1024`, `mem_limit: 1536m`, `node` 내장 `fetch` 기반 `/healthz` 헬스체크가 포함되어 있다.

---

## 3. 원격 MCP 엔드포인트 보안 설정 (CRITICAL)

`oci-gotchas.md` 8장에 따라 공개 HTTPS(`n8n.j1hoon.store`)로 노출되는 모든 MCP 서버 트리거는 **인증 없는 공개를 절대 금지**한다.

1. n8n 워크플로에 **MCP Server Trigger** 노드를 추가할 때 **Authentication = Bearer Auth** 또는 **Header Auth**를 반드시 선택한다.
2. 인증 토큰은 하드코딩하지 않고 Coolify 시크릿/n8n Credentials에만 저장한다.
3. Webhook URL이 `https://n8n.j1hoon.store/mcp/...`로 생성되는지 확인한다(`WEBHOOK_URL` 환경변수 반영 확인).

---

## 4. 배포 후 검증 체크리스트

```bash
# 1. HTTPS 및 healthcheck 확인
curl -fsS -I https://n8n.j1hoon.store/healthz

# 2. MCP 인증 강제 확인 (토큰 없이 요청 시 401/403 반환 필수)
curl -i https://n8n.j1hoon.store/mcp/<YOUR_ENDPOINT_PATH>

# 3. MCP 인증 성공 확인 (Bearer Token 포함 시 정상 응답)
curl -i -H "Authorization: Bearer <YOUR_MCP_TOKEN>" https://n8n.j1hoon.store/mcp/<YOUR_ENDPOINT_PATH>
```
* Uptime Kuma(`http://100.113.162.108:3001`)에 `https://n8n.j1hoon.store/healthz` HTTPS 모니터를 추가한다.
* `node-main-arm`에서 `docker stats --no-stream`으로 n8n 메모리 사용량이 `1536m` 상한 이내에서 안정적인지 확인한다.
