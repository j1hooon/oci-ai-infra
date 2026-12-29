# STATUS
- Last updated: 2026-12-29
- Current Phase: 5 완료 (Step A Cloudflare Proxy + Step B Beszel + Step C-1 4-Provider LLM Gateway/AI Hub + Step C-2 원격 MCP 3종 + Step C-2.5 개인 RAG 지식 저장소 + Step C-3 `https://news.j1hoon.store` 클라우드·IT 크롤러·모던 브리핑 대시보드·실제 LLM 요약·Discord 링크 알림 E2E 전체 완료)

## Nodes
| Node | Shape | OCPU | RAM | Disk(limit/used) | Public IP | Tailscale IP | 역할 |
|---|---|---|---|---|---|---|---|
| node-main-arm | VM.Standard.A1.Flex | 2 | 12GB | 100GB / 10% (여유 87GB) | 129.225.177.43 | 100.80.50.100 | Coolify, n8n(원격 MCP), Vaultwarden, 웹/API |
| node-ops-amd1 | VM.Standard.E2.1.Micro | 1/8 | 1GB(+2GB swap) | 50GB / 14% (여유 42GB) | 129.225.221.137 | 100.113.162.108 (Exit Node) | Tailscale Exit Node, Uptime Kuma |
| node-worker-amd2 | VM.Standard.E2.1.Micro | 1/8 | 1GB(+2GB swap) | 50GB / 12% (여유 42GB) | 161.33.33.74 | 100.75.250.37 | 봇, 크롤러, 독립 실행 MCP 서버 |

## Free-tier Budget
| 항목 | 한도 | 사용 | 여유 |
|---|---|---|---|
| ARM OCPU / RAM | 2 / 12GB | 2 / 12GB | 0 / 0GB (Zero-Headroom) |
| AMD Micro | 2대 | 2대 | 0대 |
| Block Storage | 200GB | 200GB (100+50+50) | 0GB (Zero-Headroom) |
| Object Storage | 10GB (보수적/PAYG Standard) | ~15.18MiB (`main-arm` 6.51MiB + `ops-amd1` 8.67MiB, 각 9스냅샷) | ~10GB |
| Object API 요청(월) | 50,000 | ~100 (일 1회 백업 / 주 1회 prune) | ~49,900 |
| Outbound(월) | 10TB | ~0GB (Tailscale Exit Node 개통 — 지속 추적) | 10TB |

## Services
| 서비스 | 노드 | 포트 | 도메인 | 이미지:태그 | 아키텍처 | mem_limit |
|---|---|---|---|---|---|---|
| Tailscale Mesh / Exit Node | 전 노드 (`node-ops-amd1` Exit) | UDP 41641 (`node-ops-amd1`) | - | apt (`tailscale`) | arm64 / amd64 | 호스트 서비스 |
| Uptime Kuma | `node-ops-amd1` | `100.113.162.108:3001` (Tailscale 전용) | - | `louislam/uptime-kuma:2.5.13-slim` | amd64 | `384m` |
| Beszel Hub | `node-ops-amd1` | `100.113.162.108:8090` (Tailscale 전용) | - | `henrygd/beszel:0.21.2` | amd64 | `192m` |
| Beszel Agent | 전 노드 (3대) | `100.x.x.x:45876` (Tailscale 전용, Docker `:ro`) | - | `henrygd/beszel-agent:0.21.2` | arm64 / amd64 | `96m` |
| Coolify (+ Traefik v3.8) | `node-main-arm` | `100.80.50.100:8000` (Tailscale 전용), `80`/`443` 공개 | - | `coollabsio/coolify:4.7.10` | arm64 | Coolify 관리 스택 |
| n8n | `node-main-arm` | `5678` (내부, Traefik 경유) | `https://n8n.j1hoon.store` | `n8nio/n8n:3.6.2` | arm64 | `1536m` |
| Vaultwarden | `node-main-arm` | `80` (내부, Traefik 경유) | `https://vault.j1hoon.store` | `vaultwarden/server:1.37.5` | arm64 | `512m` |
| Cloud News (`cloud-news`) | `node-worker-amd2` | `100.75.250.37:8080` (Tailscale 전용, `node-main-arm` Traefik 동적 프록시 경유) | `https://news.j1hoon.store` | `cloud-news:1.0.0` (로컬 빌드) | amd64 | `256m` |

## Backups
- 마지막 백업 성공: `2026-12-20 21:47 KST` (`main-arm` `6215cf50` — `coolify-db.sql`·`knowledge-db.sql`·`proxy-dynamic/cloud-news.yaml`·`n8n`·`vaultwarden` 포함, `ops-amd1` `5cfa91df` — `uptime-kuma`·`beszel` 포함, `--group-by host,tags --prune` 정상 정리)
- 마지막 복원 리허설: `2026-12-12` **성공** (격리 `/tmp/restore-drill`: Vaultwarden·n8n·Uptime Kuma SQLite `PRAGMA integrity_check = ok`, Coolify SQL 덤프 90개 테이블·`.env` `APP_KEY`·SSH 키 3개 확인 후 임시 폴더 정리)
- 암호화 키 오프라인 보관 확인: Y (`RESTIC_PASSWORD`, Customer Secret Key, `N8N_ENCRYPTION_KEY`, Vaultwarden 2FA 복구 코드)
- 백업 버킷: `oci-osaka-encrypted-backups` (`archives/` 30일 자동 만료 + 미완료 멀티파트 1일 정리, `restic/` 주 1회 `forget --group-by host,tags --prune`)
- 자동화 크론: `node-main-arm` 02:30 KST(일요일 prune), `node-ops-amd1` 02:45 KST(일요일 prune), 3노드 공통 6시간마다 루트 디스크 >=80% Discord 경보 (`node-worker-amd2`는 백업 키 노출 최소화를 위해 OCI 백업 의도적 제외)
- 하트비트·알림: Uptime Kuma Push(`Backup: node-main-arm`, `Backup: node-ops-amd1`) UP 수신 확인 + Discord Webhook 연동 완료

## Maintenance / Patch Window
- 커널 패치 재부팅 윈도우: 매주 일요일 04:00 KST (`unattended-upgrades` 자동 재부팅 비활성화, 계획 재부팅 운영)

## Open Issues / Decisions Pending
1. **OCI 계정 유형 확정 (ADR 완료):** PAYG 계정으로 확정 및 과금 통제 기준 문서화 완료 ([`docs/decisions/0001-account-tier.md`](decisions/0001-account-tier.md)).
2. **OCI 버킷 Lifecycle Policy 접두사 조정 (완료):** `infra/storage_backup.tf`의 `delete-expired-backups`를 `archives/` 접두사로 한정 적용 완료 (`0 added, 1 changed, 0 destroyed`). `restic/` 저장소는 주 1회 `restic forget --prune`으로만 안전 관리.
3. **Terraform State 저장소:** 로컬 `terraform.tfstate` 유지 + `restic/tfstate` 암호화 백업 방식 채택 (`docs/runbooks/tfstate-recovery.md` 작성 완료).
4. **도메인 및 DNS 구성 (Cloudflare Proxy 전환 완료):** `j1hoon.store` 네임서버를 Cloudflare 무료 플랜으로 이전(`Full (strict)`, Universal SSL Active, `WebSockets ON`, `Bot Fight Mode OFF`, `n8n`·`vault` 주황 구름 Proxied, Security rules에 ACME 예외 및 로그인 Rate limiting 적용). `n8n`(`N8N_PROXY_HOPS=2`)·`vaultwarden`(`IP_HEADER=CF-Connecting-IP`) 실반영 확인 완료. Coolify(`100.80.50.100:8000`) 및 Uptime Kuma(`100.113.162.108:3001`)는 Tailscale 전용 비공개 유지.
5. **공인 SSH(22) 정책:** `var.admin_cidr` 전용으로 잠겨 있으며, Phase 4 안정화까지 비상 접속용으로 유지.
6. **예산 알림:** OCI 콘솔의 `free-tier-alert`가 이미 활성이므로 `infra/budget.tf`는 `var.create_budget = false`로 유지.

## Work Log
| 날짜 | Phase | 변경 파일 | 작업 요약 |
|---|---|---|---|
| 2026-12-11 | 0 / 1 | `docs/STATUS.md`, `docs/architecture.md`, `infra/*.tf`, `infra/scripts/retry_apply.{sh,ps1}` | Phase 0 문서 마무리 및 Phase 1 Terraform 인프라·재시도 스크립트 작성 |
| 2026-12-11 | 1 | `scripts/verify.sh` | OCI 문자열 직렬화(`boot_volume_size_in_gbs`) 합산 버그 수정(`tonumber`) 및 `make plan` 검증 통과 (`PASS 31 / FAIL 0`) |
| 2026-12-11 | 1 | `docs/STATUS.md` | 단발 `terraform apply` 실행: 8개 생성 완료(네트워크 7 + 버킷 1), 컴퓨트 3대 `Out of host capacity` 및 Lifecycle IAM 권한 오류 확인 후 중단 |
| 2026-12-11 | 1 | `scripts/verify.sh` | 4번 시크릿 스캔에서 `.gitignore` 대상 `*.log` 제외(`--exclude='*.log'`) 반영 |
| 2026-12-12 | 1 | `docs/STATUS.md` | Phase 1 완료 반영: 12개 리소스(3노드·네트워크·백업 버킷/Lifecycle) 생성 및 3노드 SSH·아키텍처·메모리 확인 완료 |
| 2026-12-12 | 2 | `scripts/bootstrap_arm.sh`, `scripts/bootstrap_amd.sh`, `scripts/setup_tailscale_exit.sh`, `docs/runbooks/tailscale.md`, `docs/STATUS.md` | Phase 2 Step 1: 3노드 부트스트랩·Tailscale 스크립트 및 Runbook 작성, 재부팅 윈도우(일요일 04:00 KST) 반영 |
| 2026-12-12 | 2 | `scripts/bootstrap_arm.sh`, `docs/runbooks/tailscale.md`, `docs/STATUS.md` | Phase 2 Step 2: 3노드 순차 부트스트랩·새 SSH 검증·`netfilter-persistent save` 및 `setup_tailscale_exit.sh` 배포 완료 (`sshd -T` `without-password` 정규 출력 반영) |
| 2026-12-12 | 2 | `docs/STATUS.md` | Phase 2 완료: 3노드 Tailscale 메시·`node-ops-amd1` Exit Node 승인, 순차 재부팅 후 Swap·Docker·fail2ban·iptables(`ts-forward`)·Tailscale 복구 검증 완료 |
| 2026-12-12 | 3 | `stacks/ops-amd1/docker-compose.yml`, `stacks/ops-amd1/.env.example`, `docs/runbooks/coolify.md`, `docs/runbooks/n8n-mcp.md`, `docs/architecture.md`, `docs/STATUS.md` | Phase 3 계획·Runbook 및 Uptime Kuma Compose 스택 작성 (`j1hoon.store` 가비아 DNS 매핑 반영) |
| 2026-12-12 | 3 | `docs/runbooks/coolify.md`, `docs/STATUS.md` | 1단계 Coolify `install.sh` 사전 분석(`DOCKER_ADDRESS_POOL_BASE=172.20.0.0/16` 필수 발견) + 2단계 `node-ops-amd1` Uptime Kuma 배포·`healthy` 및 `100.113.162.108:3001` 전용 바인딩 검증 완료 |
| 2026-12-12 | 3 | `docs/STATUS.md` | 1단계 `node-main-arm` Coolify `4.7.10` 설치 완료 (`172.20.1.0/24` 할당, `daemon.json` `10m×3`, `sshd -T`, `iptables` `ts-input`/`ts-forward`, 8000/6001/6002 공인 차단 검증 및 `/tmp/coolify-install.sh` 삭제) |
| 2026-12-12 | 3 | `stacks/main-arm/n8n/docker-compose.yml`, `stacks/main-arm/n8n/.env.example`, `docs/runbooks/n8n-mcp.md`, `docs/STATUS.md` | 3단계 `n8n.j1hoon.store` Coolify 배포용 Compose(`n8nio/n8n:3.6.2` arm64, `mem_limit: 1536m`) 작성 및 DNS 전파 확인 |
| 2026-12-12 | 3 | `stacks/main-arm/vaultwarden/docker-compose.yml`, `stacks/main-arm/vaultwarden/.env.example`, `docs/runbooks/coolify.md`, `docs/STATUS.md` | `n8n.j1hoon.store` 원격 검증 통과(Let's Encrypt HTTPS·`/healthz`·`healthy`·`172.20.3.2`·5678 비노출) 및 `vault.j1hoon.store`(`vaultwarden/server:1.37.5`) 배포 스택 준비 |
| 2026-12-12 | 3 | `docs/STATUS.md` | Phase 3 완료: `vault.j1hoon.store` 원격 검증 통과(Let's Encrypt HTTPS·`/alive`·`healthy`·`512m`·`172.20.4.2`·호스트 80 미노출·신규 가입 `HTTP 400` 차단 확인) |
| 2026-12-12 | 4 | `scripts/backup_to_oci.sh`, `scripts/backup.env.example`, `docs/runbooks/restore.md`, `docs/runbooks/tfstate-recovery.md`, `docs/decisions/0001-account-tier.md`, `docs/STATUS.md` | Phase 4 Step 1: `restic` 암호화 백업·디스크/하트비트 스크립트, 복원·tfstate 복구 Runbook, PAYG 계정 ADR 작성 및 OCI Lifecycle `restic` 충돌 사전 식별 |
| 2026-12-12 | 4 | `infra/storage_backup.tf`, `scripts/backup_to_oci.sh`, `docs/STATUS.md` | OCI Lifecycle `archives/` 접두사 한정 `apply`(`0 add, 1 change, 0 destroy`), Kuma Push URL 쿼리 방어 추가 및 3노드 `restic`/`sqlite3`/`600` 템플릿 사전 설치 완료 |
| 2026-12-12 | 4 | `scripts/backup_to_oci.sh`, `docs/runbooks/restore.md`, `docs/STATUS.md` | Phase 4 완료: OCI S3 SigV4 `--init`·Coolify 동적 볼륨 탐색 반영, `main-arm`/`ops-amd1` 최초 암호화 백업·Uptime Kuma Push 수신·격리 복원 리허설(`PRAGMA integrity_check=ok`) 및 3노드 크론 활성화 완료 |
| 2026-12-16 | 4 | `docs/STATUS.md` | Phase 5 사전 보안 감사 및 하드닝 완료: `/data/coolify/source/.env`(`600 9999:root`)·`ops-amd1/.env`(`600`) 권한 강화, 3노드 `rpcbind`(111) 비활성화, 커널 패치(`7.0.0-1020-oracle`) 순차 재부팅 및 전 서비스·Uptime Kuma 11개 모니터 복구 확인 |
| 2026-12-16 | 5 (Step A) | `stacks/main-arm/n8n/docker-compose.yml`, `stacks/main-arm/vaultwarden/docker-compose.yml`, `docs/architecture.md`, `docs/STATUS.md` | `j1hoon.store` Cloudflare Proxy(`Full (strict)`, ACME 예외·로그인 Rate limit) 전환 완료, `N8N_PROXY_HOPS=2`·`IP_HEADER=CF-Connecting-IP` 실반영 및 Kuma 11개 `UP` 검증 |
| 2026-12-16 | 5 (Step B) | `stacks/ops-amd1/*`, `stacks/main-arm/beszel-agent/*`, `stacks/worker-amd2/*`, `scripts/backup_to_oci.sh`, `docs/architecture.md`, `docs/STATUS.md` | Step B 완료: Beszel Hub(`100.113.162.108:8090`)·3노드 Agent(`100.x.x.x:45876`, Docker `:ro`) 배포·`up` 메트릭 수집·공인 차단 및 `beszel/data.db`·`id_ed25519` 백업 검증 |
| 2026-12-17 | 5 (Step C-1) | `workflows/n8n/core-llm-gateway.json`, `workflows/n8n/c1-ai-notification-hub.json`, `workflows/n8n/README.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-1 준비: `n8n 3.6.2` 호환 6-Provider/4-Lane `[Core] LLM Gateway` 및 `[C1] AI Notification Hub`(`/webhook/ai-hub`) Import 템플릿·Credential/테스트 가이드 작성 |
| 2026-12-18 | 5 (Step C-1) | `workflows/n8n/core-llm-gateway.json`, `workflows/n8n/c1-ai-notification-hub.json`, `workflows/n8n/README.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-1 리팩터링: Cerebras 제거(5-Provider)·Groq `openai/gpt-oss-20b/120b` 전환, 차등 타임아웃(15s/28s)·레인별 온도·앞뒤 6,000자 절삭·단일 `Normalize Success`(JSON 복구/`EMPTY_RESPONSE`)·Discord 원문 안전 폴백 반영 |
| 2026-12-18 | 5 (Step C-1) | `workflows/n8n/core-llm-gateway.json`, `workflows/n8n/README.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-1 최종 확정: Mistral(`402` 차단) 제거→4-Provider(Gemini/Groq/Cloudflare/OpenRouter) 정리, 제공사별 추론 토큰 방어(`reasoning_effort`/`reasoning`/`thinkingLevel` + 토큰 하한 보정) 및 `Sample Test Input` 정리 |
| 2026-12-18 | 5 (Step C-1) | `workflows/n8n/core-llm-gateway.json`, `workflows/n8n/README.md`, `docs/architecture.md`, `docs/STATUS.md` | `LONG` 1순위 `gemini-3.8-flash`의 `thinkingLevel`을 `"low"` / `maxOutputTokens >= 2048`로 분리(`gemini-3.5-flash-lite` `"minimal"` 유지) |
| 2026-12-20 | 5 (Step C-1) | `docs/STATUS.md` | Step C-1 완료 반영: `[Core] LLM Gateway`(4-Provider) 및 `[C1] AI Notification Hub` n8n UI 실전 배포·End-to-End Discord 알림 검증 완료 |
| 2026-12-20 | 5 (Step C-2) | `workflows/n8n/c2-remote-mcp-server.json`, `workflows/n8n/c2-mcp-tool-runner.json`, `workflows/n8n/README.md`, `docs/runbooks/n8n-mcp.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-2 준비: `n8n 3.6.2` Streamable HTTP(`mcpTrigger` v2.1 + `httpBearerAuth`) 원격 MCP 서버, SSRF 방어 포함 3종 Tool(`ToolWorkflow` v2.2 + 공유 Runner) 템플릿 및 Antigravity 연동·보안 검증 가이드 작성 |
| 2026-12-20 | 5 (Step C-2) | `workflows/n8n/c2-mcp-tool-runner.json`, `docs/STATUS.md` | Step C-2 완료: Runner 9필드 `any` 스키마·순수 JS SSRF 가드(`URL` 전역 미노출 대응) 동기화, Antigravity `oci-n8n-hub` 3종 도구(`research_reference_url`, `distill_long_context`, `notify_discord`)·SSRF 차단(`127.0.0.1:5678`, `169.254.169.254`) 및 `n8n` 메모리(`570.7MiB/1.5GiB`) 실전 검증 완료 |
| 2026-12-20 | 5 (Step C-2.5) | `infra/sql/knowledge_init.sql`, `workflows/n8n/c2-knowledge-runner.json`, `workflows/n8n/c2-remote-mcp-server.json`, `workflows/n8n/README.md`, `docs/runbooks/n8n-mcp.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-2.5 준비: `coolify-db`(`postgres:15-alpine`, `pgvector` 미설치) 전용 `knowledge` DB 스키마(`JSONB` 벡터), `[C2] Knowledge Runner`(시크릿 필터·청킹·CTE Upsert·하이브리드 검색) 및 `save_knowledge`/`search_knowledge` MCP Tool 추가 |
| 2026-12-20 | 5 (Step C-2.5) | `docs/STATUS.md` | Step C-2.5 완료: `coolify-db` `knowledge` DB·`knowledge_app` 초기화, Coolify Predefined Network 연결, `oci-n8n-hub` 5종 도구 E2E(`SECRET_DETECTED` 차단·idempotent Upsert·초기 시드 4건/8청크 `@cf/baai/bge-m3` 1024차원 적재·`hybrid_vector_keyword` 1위 검색) 검증 완료 |
| 2026-12-20 | 5 (Step C-2.5) | `AGENTS.md`, `docs/runbooks/n8n-mcp.md`, `docs/STATUS.md` | `oci-n8n-hub` 개인 지식 저장소 운영 규칙(`AGENTS.md` 9장)·월간 유지보수 SQL(`n8n-mcp.md`) 추가 및 기본 개발 스택·UI 디자인 가이드 카드 2건 적재·검색 검증 |
| 2026-12-20 | 5 (Step C-3) | `apps/cloud-news/*`, `workflows/n8n/c3-llm-json-webhook.json`, `docs/runbooks/cloud-news.md`, `workflows/n8n/README.md`, `docs/architecture.md`, `docs/STATUS.md`, `.gitignore`, `scripts/verify.sh` | Step C-3 `news.j1hoon.store` 단일 컨테이너 풀스택(FastAPI+SQLite+React/Vite/Tailwind) 크롤러·브리핑 대시보드, n8n 동기 JSON Webhook 브릿지, OOM 안전 멀티스테이지 Dockerfile(`256m`) 구현 및 로컬 빌드·테스트 검증 완료 |
| 2026-12-20 | 5 (Step C-3) | `apps/cloud-news/{Dockerfile,.dockerignore,docker-compose.yml}`, `docs/runbooks/cloud-news.md`, `docs/architecture.md`, `docs/STATUS.md` | `node-worker-amd2` 원격 빌드(302s, 피크 RAM `566Mi`/Swap `214Mi`, OOM 없음)·Tailscale IP(`100.75.250.37:8080`) 단독 바인딩·`node-main-arm` 교차 접속 및 공인 8080 차단·유닛 테스트 6/6·실측 메모리 `69.68MiB/256MiB`·Cold Start baseline 검증 완료 |
| 2026-12-20 | 5 (Step C-3) | `apps/cloud-news/app/{main.py,cli.py}`, `docs/runbooks/cloud-news.md`, `docs/architecture.md`, `docs/STATUS.md` | Step C-3 완료: `node-main-arm` `coolify-proxy` 동적 라우팅(`cloud-news.yaml` + Let's Encrypt `YR2`) 및 Cloudflare `Full (strict)` HTTPS 개통, `httpx` 웹후크 로그 차단(`0`건), Docker Compose `.env` `$` 치환 해결 후 `[Core] LLM Gateway`(`gemini-3.5-flash-lite`) 실제 요약 및 Discord 5줄 링크 알림 E2E(`48.85MiB/256MiB`) 통과 |
| 2026-12-20 | 5 | `README.md`, `docs/STATUS.md` | 포트폴리오용 루트 `README.md` 전면 최신화(Mermaid 아키텍처, Phase 0~5 완료 시스템 요약, 엔지니어링 하이라이트, 실측 수치·문서 인덱스 반영, 민감 정보 비노출 검증) |
| 2026-12-20 | 5 (백업 보강) | `scripts/backup_to_oci.sh`, `docs/runbooks/restore.md`, `docs/runbooks/cloud-news.md`, `docs/architecture.md`, `docs/STATUS.md`, `README.md` | `main-arm` 백업에 `knowledge-db.sql`(272KB)·Traefik 동적 라우트(`/data/coolify/proxy/dynamic/`) 추가 및 `restic forget --group-by host,tags` 버그 수정·2노드 배포·`--dry-run`/`--prune` 실측 검증(`15.18MiB`, 각 9스냅샷, Kuma Push 정상, `worker-amd2` 의도적 제외 문서화) |
| 2026-12-20 | 5 (최종 마감) | `README.md`, `docs/STATUS.md` | `news.j1hoon.store` 트랙 A 초기 시드 3건 한국어 재요약(`groq/openai/gpt-oss-20b`, Discord 무발송), `oci-n8n-hub` 트러블슈팅 카드 2건(`docker-compose-env-dollar-interpolation`, `restic-forget-mktemp-group-by`) 적재 및 루트 `README.md` 포트폴리오 최종 마감 |
| 2026-12-21 | 5 (C-3 고도화) | `apps/cloud-news/app/{config,db,feeds,summarizer,pipeline}.py`, `apps/cloud-news/tests/test_cloud_news.py`, `docs/runbooks/cloud-news.md`, `docs/architecture.md`, `docs/STATUS.md`, `README.md` | `cloud-news` 19개 피드 확장(트랙 A OCI 보안·릴리스 2종 + 핵심 인프라 필터·신규 소스 무알림 baseline / 트랙 B AWS Security·The Hacker News·GitHub Eng·InfoQ 추가), 30~72h 차등 룩백·이전 일자 중복 제거·임베디드 취미 제외·코드 레벨 소스 다양성(`<=2/source`, `>=3 sources`)·PQC/AI DevX 프롬프트 반영, 유닛 테스트 9/9·`2026-12-21` 5개 소스 무알림 브리핑·실측 `53.72MiB/256MiB` 검증 완료 |
| 2026-12-29 | 5 (C-3 버그수정) | `apps/cloud-news/app/summarizer.py`, `apps/cloud-news/tests/test_cloud_news.py`, `docs/STATUS.md` | 트랙 B 다양성 백필 시 영문 원문 노출 버그 해결(`summarize_backfill_item` `FAST` 레인 한국어 번역·요약 + `[source=...]` 8건 다양성 프롬프트 강화 + 회귀 유닛 테스트 10/10 통과, `2026-12-28`/`2026-12-29` 브리핑 무알림 보정·폴백 문구 0건 확인) |
