# Runbook — Phase 4 암호화 자동 백업 · 알림 · 복원 리허설

OCI Object Storage 버킷(`oci-osaka-encrypted-backups`)에 `restic`으로 일일 암호화 백업을 구성하고, Uptime Kuma 하트비트·Discord 알림 연동 및 재해 복구(DR) / 복원 리허설을 수행하는 절차서이다.

> 근거 문서: [`AGENTS.md`](../../AGENTS.md) 2.1·2.3장, [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 9·11장, [`docs/decisions/0001-account-tier.md`](../decisions/0001-account-tier.md)

---

## 0. [CRITICAL 사전 조치] OCI 버킷 Lifecycle Policy 범위 조정

현재 `infra/storage_backup.tf`의 `delete-expired-backups` 규칙은 버킷 전체 객체에 30일 자동 삭제를 적용하고 있다.
**`restic` 저장소는 `config`·`keys/*`·중복 제거된 초기 `data/*` 팩 파일이 영구 보존되어야 하므로, 버킷 전체에 30일 자동 삭제가 걸려 있으면 31일째에 `restic` 저장소 전체가 영구 손상된다.**

따라서 `restic init` 실행 전에 반드시 `infra/storage_backup.tf`를 아래와 같이 조정한다(`make plan`으로 destroy 0건 확인 후 사용자 승인·적용):
* `delete-expired-backups`: `object_name_filter { inclusion_prefixes = ["archives/"] }`를 추가해 독립 암호화 아카이브(`archives/tfstate/` 등)에만 30일 자동 삭제 적용
* `restic/` 접두사 보존 관리: `scripts/backup_to_oci.sh --prune`의 주 1회 `restic forget --group-by host,tags --keep-daily 7 --keep-weekly 4 --prune`에 위임 *(매 실행마다 `mktemp` 스테이징 경로가 달라지므로 `--group-by host,tags` 필수)*
* `abort-incomplete-multipart-uploads` (1일): 버킷 전체 유지

---

## 1. OCI 콘솔 최소 권한 IAM 및 Customer Secret Key 발급 절차

관리자 계정의 키를 서버에 두지 않고, **`oci-osaka-encrypted-backups` 버킷의 객체만 읽고 쓸 수 있는 전용 IAM 사용자**를 생성한다.

### 1.1 IAM 그룹 & 전용 사용자 생성
1. OCI 콘솔 → **Identity & Security** → **Domains** → 사용 중인 도메인(보통 `Default`) 클릭
2. 좌측 **Groups** → **Create group**
   * Name: `oci-backup-writers`
   * Description: `Least-privilege group for encrypted restic backups to oci-osaka-encrypted-backups`
3. 좌측 **Users** → **Create user**
   * First name / Last name: `Backup` / `Bot`
   * Username: `oci-backup-bot`
   * Groups 체크: `oci-backup-writers` 선택 후 생성

### 1.2 최소 권한 IAM Policy 작성
1. OCI 콘솔 → **Identity & Security** → **Policies** (반드시 **루트 컴파트먼트** 선택)
2. **Create Policy** → Name: `oci-backup-bucket-only-policy` → **Show manual editor** 활성화 후 아래 2줄 정확히 입력:
   ```text
   Allow group oci-backup-writers to read buckets in tenancy
   Allow group oci-backup-writers to manage objects in tenancy where target.bucket.name='oci-osaka-encrypted-backups'
   ```
   *(주의: OCI IAM에서 `target.bucket.name` 조건 변수는 `objects` 리소스에서만 평가되며 `buckets` 문장에 붙이면 `404 NoSuchBucket` 권한 오류가 발생한다. `read buckets`는 버킷 메타데이터 조회 전용이고 실제 객체 읽기·쓰기·삭제는 `oci-osaka-encrypted-backups` 단일 버킷으로만 엄격히 제한된다. Identity Domain 접두사가 필요할 때는 따옴표 없이 `Default/oci-backup-writers` 또는 가장 확실한 `group id <GROUP_OCID>` 형식을 사용한다.)*
3. **Create** 클릭 (이 정책은 다른 버킷·컴퓨트·네트워크·IAM에 대한 접근 권한이 전혀 없다.)

### 1.3 Customer Secret Key (S3 호환 API 키) 발급
1. **Domains → Default → Users → `oci-backup-bot`** 클릭
2. 좌측 **Customer secret keys** → **Generate secret key**
   * Name: `restic-osaka-backup-key`
3. **Generated Secret Key** 값을 즉시 복사해 오프라인 비밀번호 금고(Vaultwarden + 별도 오프라인 매체)에 저장한다(창을 닫으면 다시 조회 불가).
4. 목록에 표시되는 **Access Key** 값도 함께 복사한다.
5. **S3 호환 엔드포인트 확인:**
   ```text
   https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com
   ```
   * `restic` 저장소 경로:
     * `node-main-arm`: `s3:https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com/oci-osaka-encrypted-backups/restic/main-arm`
     * `node-ops-amd1`: `s3:https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com/oci-osaka-encrypted-backups/restic/ops-amd1`
     * 로컬 `tfstate`: `s3:https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com/oci-osaka-encrypted-backups/restic/tfstate`

---

## 2. Uptime Kuma Push 하트비트 & Discord Webhook 준비

1. **Discord Webhook 생성:**
   * 알림 전용 Discord 채널 → 채널 설정 → **연동(Integrations) → 웹후크(Webhooks) → 새 웹후크** → URL 복사 (`DISCORD_WEBHOOK_URL`)
2. **Uptime Kuma (`http://100.113.162.108:3001`) 설정:**
   * **Settings → Notifications → Setup Notification:** Discord Webhook 등록 후 **Default enabled** 체크 및 테스트 알림 수신 확인
   * **Push 모니터 2개 생성 (`+ Add New Monitor` → Type: `Push`):**
     1. `Backup: node-main-arm (Daily)` — Heartbeat Interval: `90000`초(25시간, 일 1회 백업 기준 1시간 여유) → 생성된 Push URL 복사 (`http://100.113.162.108:3001/api/push/<TOKEN>`)
     2. `Backup: node-ops-amd1 (Daily)` — Heartbeat Interval: `90000`초(25시간) → Push URL 복사
   * *(서비스 다운 감시 모니터도 함께 유지: `https://n8n.j1hoon.store/healthz`, `https://vault.j1hoon.store/alive`, `http://100.80.50.100:8000/api/health`, `100.80.50.100` Ping, `100.75.250.37` Ping)*

---

## 3. 노드 설치, `restic` 초기화 및 크론 스케줄

### 3.1 필수 패키지 설치 (`node-main-arm`, `node-ops-amd1`)
```bash
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y restic sqlite3 jq curl
restic version && sqlite3 --version
```

### 3.2 스크립트 및 시크릿 설정 (`/etc/oci-backup/`, `600` 권한 필수)
```bash
sudo install -d -m 700 /etc/oci-backup
sudo install -m 750 /home/ubuntu/backup_to_oci.sh /usr/local/sbin/backup_to_oci.sh

# restic 암호화 비밀번호 생성 (서버 밖 오프라인 금고에도 반드시 동일 값 보관!)
# 기존에 생성해 둔 강력한 비밀번호가 있다면 그 값을 그대로 기록한다.
sudo install -m 600 /dev/null /etc/oci-backup/restic-password
# sudo nano /etc/oci-backup/restic-password  (줄바꿈 없이 비밀번호 1줄 저장)

sudo install -m 600 /dev/null /etc/oci-backup/backup.env
# scripts/backup.env.example 참고해 실제 값 입력 (권한 600 유지)
```

### 3.3 최초 저장소 초기화 및 테스트 백업
```bash
# node-main-arm
sudo /usr/local/sbin/backup_to_oci.sh --profile main-arm --init
sudo /usr/local/sbin/backup_to_oci.sh --profile main-arm

# node-ops-amd1
sudo /usr/local/sbin/backup_to_oci.sh --profile ops-amd1 --init
sudo /usr/local/sbin/backup_to_oci.sh --profile ops-amd1
```

### 3.4 크론 스케줄 (주간 재부팅 윈도우 일요일 04:00 KST 이전 배치)
* **`node-main-arm` (`/etc/cron.d/oci-backup`):**
  ```cron
  SHELL=/bin/bash
  PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
  # 월~토 02:30 KST: 일일 백업 (prune 미실행 → API 요청 최소화)
  30 2 * * 1-6 root /usr/local/sbin/backup_to_oci.sh --profile main-arm >> /var/log/oci-backup.log 2>&1
  # 일요일 02:30 KST: 주간 백업 + forget --prune (일간 7개 / 주간 4개 유지)
  30 2 * * 0   root /usr/local/sbin/backup_to_oci.sh --profile main-arm --prune >> /var/log/oci-backup.log 2>&1
  # 6시간마다 루트 디스크 >= 80% 감시
  0 */6 * * *  root /usr/local/sbin/backup_to_oci.sh --check-disk-only >> /var/log/oci-backup.log 2>&1
  ```
* **`node-ops-amd1` (`/etc/cron.d/oci-backup`):**
  ```cron
  SHELL=/bin/bash
  PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
  45 2 * * 1-6 root /usr/local/sbin/backup_to_oci.sh --profile ops-amd1 >> /var/log/oci-backup.log 2>&1
  45 2 * * 0   root /usr/local/sbin/backup_to_oci.sh --profile ops-amd1 --prune >> /var/log/oci-backup.log 2>&1
  0 */6 * * *  root /usr/local/sbin/backup_to_oci.sh --check-disk-only >> /var/log/oci-backup.log 2>&1
  ```
* **`node-worker-amd2` (디스크 감시 전용 `/etc/cron.d/oci-disk-watch`):**
  * `/etc/oci-backup/backup.env`에 `DISCORD_WEBHOOK_URL`과 `DISK_WARN_PCT=80`만 넣고 `0 */6 * * * root /usr/local/sbin/backup_to_oci.sh --check-disk-only` 등록.
  * **의도적 OCI 백업 제외 사유:** 외부 RSS/웹 피드를 수집하는 워커 노드(`node-worker-amd2`)에는 OCI Customer Secret Key 및 `RESTIC_PASSWORD`를 배치하지 않아 백업 저장소 자격증명 노출 면적을 최소화한다. (`cloud_news.db`는 재수집 가능한 캐시·아카이브 성격)
* **로그 로테이션 (`/etc/logrotate.d/oci-backup`):** `/var/log/oci-backup.log` 주간 로테이션, 4주 보관, `compress`.

---

## 4. 로컬 `infra/terraform.tfstate` 암호화 백업 절차

`infra/terraform.tfstate`에는 민감 정보가 포함되므로 **절대 평문으로 업로드하거나 git에 커밋하지 않는다.** 인프라 변경(`make apply`) 직후 로컬에서 클라이언트 암호화 후 OCI 버킷에 백업한다.

### 방법 A (권장): 로컬 `restic`으로 `restic/tfstate` 백업
Windows에 `restic` 설치(`winget install restic.restic`) 후 PowerShell 세션 환경변수에만 키를 주입해 실행한다:
```powershell
$env:AWS_ACCESS_KEY_ID = "<CUSTOMER_SECRET_ACCESS_KEY>"
$env:AWS_SECRET_ACCESS_KEY = "<CUSTOMER_SECRET_KEY>"
$env:AWS_DEFAULT_REGION = "ap-osaka-1"
$env:RESTIC_REPOSITORY = "s3:https://ax221rb5w1ow.compat.objectstorage.ap-osaka-1.oraclecloud.com/oci-osaka-encrypted-backups/restic/tfstate"
$env:RESTIC_PASSWORD = "<OFFLINE_RESTIC_PASSWORD>"

# 최초 1회 초기화
restic init

# terraform apply 직후 암호화 스냅샷 업로드
restic backup d:\work\oci-infra\infra\terraform.tfstate --tag tfstate --host local-win
restic forget --tag tfstate --keep-last 10 --prune
```
*(작업 후 PowerShell 창을 닫아 세션 환경변수를 즉시 소거한다.)*

---

## 5. Phase 4 Exit Criteria — 복원 리허설 (Restore Drill) 절차

백업은 **실제로 복원해 보기 전까지 검증된 것이 아니다.** Phase 4 완료 전 반드시 1회(이후 분기 1회 권장) 운영 서비스를 건드리지 않는 **격리 디렉터리(`/tmp/restore-drill`)**에서 복원 리허설을 수행한다.

```bash
# node-main-arm 에서 격리 복원 리허설
sudo bash -c '
set -euo pipefail
set -a; . /etc/oci-backup/backup.env; set +a
export AWS_DEFAULT_REGION="$OCI_REGION"
export RESTIC_REPOSITORY="s3:https://${OCI_NAMESPACE}.compat.objectstorage.${OCI_REGION}.oraclecloud.com/${OCI_BUCKET}/restic/main-arm"
export RESTIC_PASSWORD_FILE

DRILL_DIR="$(mktemp -d /tmp/restore-drill.XXXXXX)"
trap "rm -rf \"$DRILL_DIR\"" EXIT

restic snapshots --latest 3
restic restore latest --target "$DRILL_DIR"

# 1. Vaultwarden SQLite 무결성 검사
VW_DB="$(find "$DRILL_DIR" -name db.sqlite3 | head -n 1)"
test -n "$VW_DB"
echo "Vaultwarden integrity: $(sqlite3 "$VW_DB" "PRAGMA integrity_check;")"

# 2. n8n SQLite 무결성 검사
N8N_DB="$(find "$DRILL_DIR" -name database.sqlite | head -n 1)"
test -n "$N8N_DB"
echo "n8n integrity: $(sqlite3 "$N8N_DB" "PRAGMA integrity_check;")"

# 3. Coolify / Knowledge SQL 덤프, Traefik 동적 라우트 및 .env(APP_KEY 존재 여부만 확인, 값은 출력 금지!)
COOLIFY_SQL="$(find "$DRILL_DIR" -name coolify-db.sql | head -n 1)"
KNOWLEDGE_SQL="$(find "$DRILL_DIR" -name knowledge-db.sql | head -n 1)"
NEWS_ROUTE="$(find "$DRILL_DIR" -path "*/proxy-dynamic/cloud-news.yaml" | head -n 1)"
COOLIFY_ENV="$(find "$DRILL_DIR" -path "*/coolify/.env" | head -n 1)"
test -s "$COOLIFY_SQL"
test -s "$KNOWLEDGE_SQL"
test -s "$NEWS_ROUTE"
grep -q "^APP_KEY=" "$COOLIFY_ENV"
echo "Coolify SQL: $(wc -c < "$COOLIFY_SQL")B, Knowledge SQL: $(wc -c < "$KNOWLEDGE_SQL")B, cloud-news.yaml: OK, APP_KEY present: YES"
'
```
* `node-ops-amd1`도 동일하게 격리 복원 후 `sqlite3 ... "PRAGMA integrity_check;"`가 `ok`인지 확인한다.
* 리허설 성공 일자와 오프라인 키 보관 확인(`Y`)을 `docs/STATUS.md`의 `## Backups` 섹션에 기록한다.

---

## 6. 전체 재해 복구 (Disaster Recovery) 절차

노드 장애 또는 전면 재구축 시 아래 순서로 복구한다:
1. **인프라 재생성:** `docs/runbooks/tfstate-recovery.md`로 상태 확인 후 `make plan` → 승인 → `make apply`
2. **Phase 2 부트스트랩:** `scripts/bootstrap_arm.sh`, `scripts/bootstrap_amd.sh`, `scripts/setup_tailscale_exit.sh` 적용 및 재부팅 검증
3. **Coolify 복구 (`node-main-arm`):**
   * `restic restore latest --target /tmp/dr-restore`
   * Coolify 공식 설치(`DOCKER_ADDRESS_POOL_BASE="172.20.0.0/16"`, 동일 버전) → 컨테이너 중지(`docker compose -f /data/coolify/source/docker-compose.yml -f /data/coolify/source/docker-compose.prod.yml down`)
   * `/data/coolify/source/.env`(원본 `APP_KEY` 포함), `/data/coolify/ssh`, `/data/coolify/proxy/dynamic/`(`proxy-dynamic/*` → `cloud-news.yaml` 등) 복원
   * `coolify-db`만 먼저 기동 후 `coolify-db.sql` 복원(`psql -U coolify -d coolify < coolify-db.sql`), 이어서 `knowledge_app` 역할/`knowledge` DB 생성 후 `knowledge-db.sql` 복원(`psql -U coolify -d knowledge < knowledge-db.sql`) → 전체 스택 기동
4. **Vaultwarden · n8n · Uptime Kuma 복구:**
   * 각 서비스 컨테이너 중지 → `restic`으로 복원한 `db.sqlite3`/`attachments/`/`rsa_key*`, `database.sqlite`, `kuma.db`를 대상 Docker 볼륨 마운트 경로에 복사(기존 `-wal`/`-shm` 잔여 파일 삭제 필수!) → 소유권 확인 후 컨테이너 기동 및 `/alive`·`/healthz` 확인
5. **정리:** `/tmp/dr-restore` 완전 삭제(`rm -rf`).
