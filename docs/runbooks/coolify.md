# Runbook — Phase 3 Coolify · Uptime Kuma · Vaultwarden 구축

Phase 3의 전체 배포 순서(1단계 Coolify → 2단계 Uptime Kuma → 3단계 n8n → Vaultwarden)와 보안·재검증·백업 연계 절차서이다.

> 근거 문서: [`AGENTS.md`](../../AGENTS.md) 2.3·2.4·8장, [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 6·8·9·10장, [`docs/runbooks/n8n-mcp.md`](n8n-mcp.md)

---

## 0. 도메인·DNS 및 자원 여유분 계획

### 0.1 가비아(Gabia) DNS 설정 (Cloudflare 미사용)
Coolify 내장 Traefik이 Let's Encrypt **HTTP-01** 챌린지(TCP 80/443)로 인증서를 자동 발급하므로, Stage 3 진입 전에 가비아 DNS에 아래 **A 레코드 2건**을 등록한다.

| 호스트 | 타입 | 값 (대상 IP) | TTL | 용도 |
|---|---|---|---|---|
| `n8n` (`n8n.j1hoon.store`) | `A` | `129.225.177.43` | 600 | n8n + 원격 MCP (공개 HTTPS) |
| `vault` (`vault.j1hoon.store`) | `A` | `129.225.177.43` | 600 | Vaultwarden 비밀번호 관리자 (공개 HTTPS) |

* **비공개 관리 서비스 (DNS A 레코드 미등록, 공인 노출 금지):**
  * Coolify UI/실시간(`8000`, `6001`, `6002`): `node-main-arm` Tailscale IP `100.80.50.100` 또는 SSH 터널(`ssh -L 8000:localhost:8000 ubuntu@129.225.177.43`) 전용
  * Uptime Kuma(`3001`): `node-ops-amd1` Tailscale IP `100.113.162.108` 전용

DNS 전파 확인:
```bash
nslookup n8n.j1hoon.store
nslookup vault.j1hoon.store
```

### 0.2 노드별 자원 여유분 계산 (`AGENTS.md` 8장)
| 노드 | 총 사양 | 배치 서비스 | 예상/상한 메모리 | 잔여 여유 |
|---|---|---|---|---|
| `node-main-arm` (`arm64`) | 2 OCPU / 12GB RAM / 100GB | Coolify + Traefik(~1.5GB), n8n(`1536m`), Vaultwarden(`512m`) | ~3.6GB 상한 | **> 8GB RAM 여유** |
| `node-ops-amd1` (`amd64`) | 1/8 OCPU / 1GB RAM + 2GB Swap / 50GB | OS + Tailscale(~280MB) + Uptime Kuma `2-slim`(`mem_limit: 384m`) | ~660MB 상한 | **RAM ~350MB + Swap 2GB 여유** |

---

## 1. [1단계] `node-main-arm` Coolify 공식 설치

### 1.1 설치 스크립트 사전 검토 및 승인 (`AGENTS.md` 2.3, `oci-gotchas.md` 6장)
`curl ... | bash`를 바로 실행하지 않는다. **다운로드 → 해시·내용 확인 → 사용자 승인 → 실행** 순서를 반드시 지킨다.

```bash
# node-main-arm (129.225.177.43 또는 100.80.50.100)
curl -fsSL https://cdn.coollabs.io/coolify/install.sh -o /tmp/coolify-install.sh
sha256sum /tmp/coolify-install.sh
less /tmp/coolify-install.sh
```
사용자가 스크립트 내용과 체크섬을 승인한 뒤에만 실행한다.
> **CRITICAL (VCN 대역 충돌 방지):** Coolify `install.sh`의 기본 `DOCKER_ADDRESS_POOL_BASE`는 `10.0.0.0/8`로, 본 프로젝트의 OCI VCN(`10.0.0.0/16`, Public Subnet `10.0.1.0/24`)과 정면 충돌한다. 실행 시 반드시 `DOCKER_ADDRESS_POOL_BASE="172.20.0.0/16"`과 고정 버전(`4.7.10`)을 명시한다.

```bash
sudo DOCKER_ADDRESS_POOL_BASE="172.20.0.0/16" DOCKER_ADDRESS_POOL_SIZE="24" bash /tmp/coolify-install.sh 4.7.10
rm -f /tmp/coolify-install.sh
```

### 1.2 설치 직후 필수 재검증 체크리스트 (CRITICAL)
Coolify 공식 설치 스크립트가 Docker CE와 SSH 설정을 건드릴 수 있으므로, **설치 직후 아래 5가지를 반드시 검증**한다.

```bash
# 1. Docker 로그 로테이션(/etc/docker/daemon.json) 유지 여부 확인
cat /etc/docker/daemon.json
# 기대값: "log-driver": "json-file", "max-size": "10m", "max-file": "3"
# 만약 덮어쓰였거나 누락됐다면 복구 후 `sudo systemctl reload docker` 또는 `restart docker`

# 2. Docker 설치 방식(공식 CE, Snap 금지) 및 컨테이너 기동 확인
docker --version && docker compose version
sudo docker ps
(command -v snap >/dev/null && snap list docker 2>/dev/null) || echo "Snap Docker 없음 OK"

# 3. OpenSSH 강화 설정 유지 확인 (Coolify localhost:22 연동 포함)
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin) '
# 기대값:
#   passwordauthentication no
#   permitrootlogin without-password

# 4. 방화벽: UFW 비활성화 + iptables ts-input/ts-forward 활성 + icmp-host-prohibited 미재발
(command -v ufw >/dev/null && sudo ufw status) || echo "UFW 미설치 OK"
sudo iptables -S INPUT | grep -E 'ts-input|icmp-host-prohibited'
sudo iptables -S FORWARD | grep -E 'ts-forward|icmp-host-prohibited'
# icmp-host-prohibited 가 출력되면 안 된다.

# 5. Coolify 8000/6001/6002 포트 리스닝 확인 (OCI Security List에서 0.0.0.0/0 차단 상태 유지)
sudo ss -tulpn | grep -E ':(80|443|8000|6001|6002)\b'
```

### 1.3 Coolify 초기 접속 및 기본 설정 (비공개 경로 전용)
1. **접속 경로 (둘 중 하나 사용):**
   * Tailscale 내부망: `http://100.80.50.100:8000`
   * 또는 SSH 터널: `ssh -L 8000:localhost:8000 ubuntu@129.225.177.43` → 브라우저 `http://localhost:8000`
2. 관리자 계정을 즉시 생성한다. (공인 `129.225.177.43:8000` 접속 시 타임아웃으로 차단되는지 함께 확인)
3. **Settings → Instance's Domain:** 비워 두거나 Tailscale 전용으로 유지(공인 도메인 미연결).
4. **Servers → localhost → Proxy (Traefik):**
   * Let's Encrypt 이메일을 입력해 HTTP-01 자동 HTTPS 발급 준비.
   * `80`/`443` 프록시가 정상(`running`)인지 확인.
5. **백업 핵심 파일 확인:** `/data/coolify/source/.env`의 `APP_KEY`는 복구 시 필수이므로 Phase 4 암호화 백업 대상에 포함하고, 키를 오프라인으로 별도 보관한다.

---

## 2. [2단계] `node-ops-amd1` Uptime Kuma 배포 (`stacks/ops-amd1/`)

`node-main-arm`이 다운되어도 경보를 받을 수 있도록 **별도 노드(`node-ops-amd1`)**에서 외부 감시를 운영한다.

### 2.1 재부팅 시 Tailscale IP 바인딩 경합 방지 설정
`stacks/ops-amd1/docker-compose.yml`은 `100.113.162.108:3001:3001`에만 바인딩하므로, 재부팅 시 `docker`가 `tailscale0`보다 먼저 떠도 바인딩이 실패하지 않도록 `net.ipv4.ip_nonlocal_bind = 1`을 영구 반영한다.

```bash
# node-ops-amd1 (129.225.221.137 또는 100.113.162.108)
printf 'net.ipv4.ip_nonlocal_bind = 1\n' | sudo tee /etc/sysctl.d/99-nonlocal-bind.conf >/dev/null
sudo sysctl --system
sysctl net.ipv4.ip_nonlocal_bind
```

### 2.2 스택 배포 및 검증
```bash
# 로컬에서 스택 파일 복사
ssh ubuntu@129.225.221.137 "sudo mkdir -p /opt/stacks/ops-amd1 && sudo chown ubuntu:ubuntu /opt/stacks/ops-amd1"
scp stacks/ops-amd1/docker-compose.yml stacks/ops-amd1/.env.example ubuntu@129.225.221.137:/opt/stacks/ops-amd1/

# node-ops-amd1 에서 .env 준비 및 기동
ssh ubuntu@129.225.221.137 "cd /opt/stacks/ops-amd1 && cp -n .env.example .env && docker compose config -q && docker compose up -d"
```

### 2.3 Uptime Kuma 검증 체크리스트
```bash
# 1. 컨테이너 상태 및 healthcheck(healthy) 확인
docker ps --filter name=uptime-kuma
docker inspect --format '{{.State.Health.Status}}' uptime-kuma

# 2. 메모리 제한 및 사용량 확인 (mem_limit 384m 준수)
docker stats --no-stream uptime-kuma

# 3. Tailscale IP(100.113.162.108:3001) 전용 바인딩 확인 (0.0.0.0:3001 이 아니어야 함)
sudo ss -tulpn | grep ':3001'
```
* 브라우저에서 `http://100.113.162.108:3001` 접속 → `/setup-database`에서 **Embedded SQLite** 선택 → 관리자 계정을 생성하고, `http://129.225.221.137:3001`이 차단되는지 확인한다.
* **초기 모니터 등록:**
  1. `node-main-arm` Tailscale Ping (`100.80.50.100`)
  2. `node-worker-amd2` Tailscale Ping (`100.75.250.37`)
  3. (Stage 3 완료 후) HTTPS 모니터: `https://n8n.j1hoon.store/healthz`, `https://vault.j1hoon.store/alive`
  4. 알림 채널(Discord/Telegram) 연결 (Phase 4 백업 하트비트·디스크 80% 경보와 공용)

---

## 3. [3단계] 핵심 서비스 순차 배포 (`n8n` → `Vaultwarden`)

### 3.1 `n8n.j1hoon.store` 먼저 배포
상세 환경변수·MCP Bearer Token 보안·검증 절차는 [`docs/runbooks/n8n-mcp.md`](n8n-mcp.md)를 따른다. `https://n8n.j1hoon.store/healthz`의 `200 OK` 및 TLS 인증서 정상 발급을 확인한 뒤 Vaultwarden으로 넘어간다.

### 3.2 `vault.j1hoon.store` (Vaultwarden) 배포
실제 배포용 템플릿은 [`stacks/main-arm/vaultwarden/docker-compose.yml`](../../stacks/main-arm/vaultwarden/docker-compose.yml)과 [`stacks/main-arm/vaultwarden/.env.example`](../../stacks/main-arm/vaultwarden/.env.example)에서 SSOT로 관리한다(`vaultwarden/server:1.37.5` 멀티아키 `arm64`/`amd64` 고정, `:latest` 금지, `mem_limit: 512m`, 호스트 포트 미노출).

* Coolify UI에서 **Docker Compose Empty** 리소스 생성 후 `stacks/main-arm/vaultwarden/docker-compose.yml` 내용을 그대로 붙여넣는다.
* 서비스 설정의 **Domains**에 `https://vault.j1hoon.store:80`을 지정해 Traefik HTTP-01 자동 HTTPS를 활성화한다.
* 기본값은 `SIGNUPS_ALLOWED=false`(fail-closed)이므로, 최초 배포 시에만 **Environment Variables** 탭에 `SIGNUPS_ALLOWED=true`를 일시 추가해 본인 계정을 생성한다.

### 3.3 Vaultwarden 최초 계정 생성 후 잠금 절차 (필수)
1. `https://vault.j1hoon.store` 접속 → Let's Encrypt TLS 인증서 확인.
2. 본인 마스터 계정을 생성하고, **2단계 인증(2FA/TOTP 또는 Passkey)**을 즉시 활성화한다.
3. Coolify 환경변수에서 아래 값을 변경한 뒤 **재배포(Redeploy)** 한다:
   ```text
   SIGNUPS_ALLOWED=false
   INVITATIONS_ALLOWED=false
   ```
   *(관리자 페이지 `/admin`은 평시 비활성화(`ADMIN_TOKEN` 미설정)를 권장하며, 필요 시에만 Argon2id 해시로 일시 활성화한다.)*
4. 시크릿 창에서 `https://vault.j1hoon.store/#/register`로 신규 가입 시도가 **차단(400/Disabled)** 되는지 검증한다.
5. `https://vault.j1hoon.store/alive` 응답(`200 OK`) 및 Uptime Kuma 모니터 등록을 확인한다.

### 3.4 Vaultwarden · Coolify · n8n OCI 백업 연계 계획 (Phase 4 `oci-osaka-encrypted-backups`)
Phase 1에서 생성한 OCI Object Storage 버킷 `oci-osaka-encrypted-backups` (`Standard` 10GB 보수적 상한, 30일 자동 만료 Lifecycle Policy 활성)에 Phase 4 `scripts/backup_to_oci.sh`를 연동한다.

| 백업 대상 | 경로 / 방식 | 주의사항 |
|---|---|---|
| **Vaultwarden 데이터** | `sqlite3 /data/db.sqlite3 ".backup /tmp/vw-db.sqlite3"` + `attachments/`, `sends/`, `rsa_key*`, `config.json` | SQLite 파일 단순 복사 금지(WAL 정합성 깨짐) → `.backup` 온라인 스냅샷 사용 |
| **Coolify 상태·키** | `/data/coolify` (DB 포함) + `/data/coolify/source/.env` (`APP_KEY`) | `APP_KEY` 분실 시 Coolify 설정 복구 불가 |
| **n8n 워크플로·자격증명** | `/home/node/.n8n` (SQLite `.backup` + 설정) + `N8N_ENCRYPTION_KEY` | 암호화 키 분실 시 저장된 Credential 복호화 불가 |
| **Uptime Kuma (`node-ops-amd1`)** | `uptime-kuma-data` (`kuma.db` SQLite `.backup`) | 모니터·알림 설정 보존 |
| **Terraform 상태** | 로컬 `infra/terraform.tfstate` (클라이언트 암호화) | 시크릿 포함 → 평문 업로드 절대 금지 |

* **암호화 & 한도:** `restic`으로 클라이언트 측 암호화 후 일 1회 업로드하며, **restic 비밀번호 + `APP_KEY` + `N8N_ENCRYPTION_KEY` + Bitwarden 비상 복구 코드**는 서버 외부(오프라인 비밀번호 금고/종이 백업)에 보관한다.
* **API 요청 관리:** 월 50,000건 한도 준수를 위해 일 1회 스냅샷 + 주 1회 `restic forget --prune`으로 제어하고, Phase 4 Exit Criteria로 **복원 리허설 1회**를 수행한다.

---

## 4. Phase 3 완료 기준 (Exit Criteria)

- [ ] `node-main-arm` Coolify 설치 완료 + `/etc/docker/daemon.json` (`10m×3`), `sshd -T` (`without-password` / `passwordauthentication no`), `iptables` (`ts-input`/`ts-forward`, `icmp-host-prohibited` 없음) 재검증 통과
- [ ] Coolify `8000`/`6001`/`6002` 공인 IP(`129.225.177.43`) 차단 확인, Tailscale(`100.80.50.100:8000`) 접속 확인
- [ ] `node-ops-amd1` Uptime Kuma `healthy`, `100.113.162.108:3001` 전용 바인딩 및 `node-main-arm` 외부 감시 동작 확인
- [ ] `https://n8n.j1hoon.store` HTTPS 정상 + MCP Bearer Token 인증 검증 통과
- [ ] `https://vault.j1hoon.store` HTTPS 정상 + 본인 계정 생성·2FA 후 `SIGNUPS_ALLOWED=false` 적용 및 가입 차단 확인
- [ ] `docs/STATUS.md` 서비스 표 및 `make verify` `FAIL 0` 통과
