#!/usr/bin/env bash
# backup_to_oci.sh — OCI Object Storage(S3 호환) restic 암호화 백업 및 디스크/하트비트 감시
#
# 설계 기준 (AGENTS.md 2.1·2.3, oci-gotchas.md 9장, ADR-0001 PAYG):
# - 클라이언트 측 AES-256 암호화 + 중복 제거(restic)로 Standard 10GB / 월 API 50,000건 한도를 준수한다.
# - SQLite DB(Vaultwarden, n8n, Uptime Kuma)는 단순 복사 금지 → `sqlite3 ... ".backup ..."` 온라인 스냅샷 사용.
# - Coolify Postgres는 `coolify`·`knowledge` DB를 `pg_dump`로 논리 백업하고 `/data/coolify/source/.env`·SSH 키·Traefik 동적 라우트(`/data/coolify/proxy/dynamic/`)를 함께 백업한다.
# - 백업은 일 1회, `restic forget --prune`은 주 1회(--prune)만 실행해 S3 API 요청 수를 최소화한다.
# - 성공 시 Uptime Kuma Push 하트비트 전송, 실패 또는 루트 디스크 >=80% 시 Discord Webhook 경보 발송.
# - 모든 인증 정보는 /etc/oci-backup/backup.env(600) 및 /etc/oci-backup/restic-password(600)에서만 읽는다.
#
# 사용법:
#   sudo bash backup_to_oci.sh --profile main-arm [--init] [--prune] [--dry-run]
#   sudo bash backup_to_oci.sh --profile ops-amd1 [--init] [--prune] [--dry-run]
#   sudo bash backup_to_oci.sh --check-disk-only
set -euo pipefail

ENV_FILE="${BACKUP_ENV_FILE:-/etc/oci-backup/backup.env}"
PROFILE=""
DO_INIT=0
DO_PRUNE=0
DRY_RUN=0
DISK_ONLY=0
LOCK_FILE="/var/lock/oci-backup.lock"
STAGE_DIR=""
CURRENT_STEP="초기화"
START_MS=""

usage() {
  sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)
      shift
      PROFILE="${1:-}"
      [ -n "$PROFILE" ] || { echo "오류: --profile 값(main-arm|ops-amd1)이 필요합니다." >&2; exit 2; }
      ;;
    --init) DO_INIT=1 ;;
    --prune) DO_PRUNE=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --check-disk-only) DISK_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; usage; exit 2 ;;
  esac
  shift
done

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "오류: root 권한(sudo)으로 실행하세요." >&2
  exit 1
fi

log() { printf '[%s] [oci-backup] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

# 환경 파일 로드 (권한 600 검사)
if [ ! -f "$ENV_FILE" ]; then
  echo "오류: 설정 파일이 없습니다: ${ENV_FILE} (scripts/backup.env.example 참고)" >&2
  exit 1
fi

env_perm="$(stat -c '%a' "$ENV_FILE" 2>/dev/null || echo '')"
if [ -n "$env_perm" ] && [ "$env_perm" != "600" ] && [ "$env_perm" != "400" ]; then
  echo "오류: ${ENV_FILE} 권한이 너무 넓습니다(${env_perm}). 'chmod 600 ${ENV_FILE}' 후 다시 실행하세요." >&2
  exit 1
fi

# shellcheck source=/dev/null
set -a
. "$ENV_FILE"
set +a

DISK_WARN_PCT="${DISK_WARN_PCT:-80}"
NODE_HOST="$(hostname -s)"

send_discord() {
  local level="$1"
  local msg="$2"
  [ -n "${DISCORD_WEBHOOK_URL:-}" ] || return 0
  [ "$DRY_RUN" -eq 0 ] || { log "[DRY-RUN] Discord(${level}): ${msg}"; return 0; }

  local payload
  payload="$(jq -nc --arg content "[${level}] (${NODE_HOST}) ${msg}" '{content: $content}')"
  curl -fsS --max-time 10 -H "Content-Type: application/json" -d "$payload" "$DISCORD_WEBHOOK_URL" >/dev/null || true
}

send_kuma_push() {
  local status="$1"
  local msg="$2"
  local ping_ms="${3:-0}"
  [ -n "${UPTIME_KUMA_PUSH_URL:-}" ] || return 0
  [ "$DRY_RUN" -eq 0 ] || { log "[DRY-RUN] Kuma Push(${status}): ${msg}"; return 0; }

  # 사용자가 ?status=up... 쿼리가 붙은 전체 URL을 넣더라도 중복 쿼리가 생기지 않게 ? 앞부분만 사용한다.
  local base_url="${UPTIME_KUMA_PUSH_URL%%\?*}"
  curl -fsS --max-time 10 -G "$base_url" \
    --data-urlencode "status=${status}" \
    --data-urlencode "msg=${msg}" \
    --data-urlencode "ping=${ping_ms}" >/dev/null || log "경고: Uptime Kuma Push 전송 실패"
}

check_disk_usage() {
  local pct avail
  pct="$(df --output=pcent / | tail -n 1 | tr -dc '0-9')"
  avail="$(df -h --output=avail / | tail -n 1 | xargs)"
  log "루트(/) 디스크 사용률: ${pct}% (여유 ${avail}, 경보 기준 ${DISK_WARN_PCT}%)"
  if [ "${pct:-0}" -ge "$DISK_WARN_PCT" ]; then
    send_discord "DISK-WARN" "루트(/) 디스크 사용률이 ${pct}%에 도달했습니다 (기준 ${DISK_WARN_PCT}%, 여유 ${avail}). Docker 로그·이미지 및 백업 용량을 점검하세요."
  fi
}

cleanup() {
  if [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR"
  fi
}

on_error() {
  local rc=$?
  local line_no="${1:-?}"
  log "ERROR: 단계 '${CURRENT_STEP}' (line ${line_no}) 실패 (exit=${rc})"
  send_discord "BACKUP-FAIL" "프로필 '${PROFILE:-disk-check}' 백업 실패 — 단계: ${CURRENT_STEP} (exit=${rc}). 로그를 확인하세요."
  cleanup
  exit "$rc"
}

trap cleanup EXIT
trap 'on_error $LINENO' ERR

# 디스크 감시 단독 실행 모드 (node-worker-amd2 포함 전 노드 공용)
if [ "$DISK_ONLY" -eq 1 ]; then
  CURRENT_STEP="디스크 사용률 점검"
  check_disk_usage
  exit 0
fi

case "$PROFILE" in
  main-arm|ops-amd1) ;;
  *)
    echo "오류: --profile 은 main-arm 또는 ops-amd1 이어야 합니다." >&2
    exit 2
    ;;
esac

# 필수 도구 및 환경변수 검사
CURRENT_STEP="사전 요건 확인"
for cmd in restic sqlite3 docker jq curl flock; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "오류: 필수 명령어 없음: ${cmd}" >&2; exit 1; }
done

for var_name in OCI_NAMESPACE OCI_REGION OCI_BUCKET AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY RESTIC_PASSWORD_FILE; do
  [ -n "${!var_name:-}" ] || { echo "오류: ${ENV_FILE} 에 ${var_name} 이(가) 비어 있습니다." >&2; exit 1; }
done

[ -f "$RESTIC_PASSWORD_FILE" ] || { echo "오류: RESTIC_PASSWORD_FILE 없음: ${RESTIC_PASSWORD_FILE}" >&2; exit 1; }
pw_perm="$(stat -c '%a' "$RESTIC_PASSWORD_FILE" 2>/dev/null || echo '')"
if [ -n "$pw_perm" ] && [ "$pw_perm" != "600" ] && [ "$pw_perm" != "400" ]; then
  echo "오류: ${RESTIC_PASSWORD_FILE} 권한이 너무 넓습니다(${pw_perm}). 'chmod 600'을 적용하세요." >&2
  exit 1
fi

export AWS_DEFAULT_REGION="$OCI_REGION"
export RESTIC_REPOSITORY="s3:https://${OCI_NAMESPACE}.compat.objectstorage.${OCI_REGION}.oraclecloud.com/${OCI_BUCKET}/restic/${PROFILE}"
export RESTIC_PASSWORD_FILE

# 중복 실행 방지
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "이미 다른 백업 프로세스가 실행 중입니다. 종료합니다."
  exit 0
fi

# 저장소 초기화 모드 (--init)
# OCI Object Storage S3 호환 API는 기존 버킷에 대한 MakeBucket 호출에 BucketAlreadyExists(409)를 반환해
# restic 0.16.x 의 `restic init` 이 실패하는 특성이 있다. 따라서 로컬 임시 저장소에서 암호화된
# config / keys/* 만 생성한 뒤 SigV4 PutObject 로 업로드하고 `restic check` 로 검증한다.
if [ "$DO_INIT" -eq 1 ]; then
  CURRENT_STEP="restic 저장소 초기화"
  if restic cat config >/dev/null 2>&1; then
    log "restic 저장소가 이미 초기화되어 있습니다: ${RESTIC_REPOSITORY}"
  else
    log "restic 저장소를 초기화합니다(OCI S3 호환 PutObject 방식): ${RESTIC_REPOSITORY}"
    TMP_INIT_REPO="$(mktemp -d /var/tmp/oci-restic-init.XXXXXX)"
    chmod 700 "$TMP_INIT_REPO"
    STAGE_DIR="$TMP_INIT_REPO"
    restic -r "$TMP_INIT_REPO" init >/dev/null
    s3_base="https://${OCI_NAMESPACE}.compat.objectstorage.${OCI_REGION}.oraclecloud.com/${OCI_BUCKET}/restic/${PROFILE}"
    upload_init_obj() {
      local rel="$1"
      local sha
      sha="$(sha256sum "${TMP_INIT_REPO}/${rel}" | awk '{print $1}')"
      printf 'user = "%s:%s"\n' "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" | \
        curl -fsS --aws-sigv4 "aws:amz:${OCI_REGION}:s3" -K - \
          -H "x-amz-content-sha256: ${sha}" \
          -T "${TMP_INIT_REPO}/${rel}" "${s3_base}/${rel}" >/dev/null
    }
    upload_init_obj "config"
    for kf in "${TMP_INIT_REPO}"/keys/*; do
      upload_init_obj "keys/$(basename "$kf")"
    done
    rm -rf "$TMP_INIT_REPO"
    STAGE_DIR=""
    log "초기화 파일 업로드 완료 — restic check 검증 중..."
    restic check
  fi
  exit 0
fi

START_MS="$(date +%s%3N 2>/dev/null || echo 0)"
STAGE_DIR="$(mktemp -d /var/tmp/oci-backup-stage.XXXXXX)"
chmod 700 "$STAGE_DIR"

sqlite_online_backup() {
  local src="$1"
  local dst="$2"
  mkdir -p "$(dirname "$dst")"
  # WAL 모드의 SQLite DB도 손상 없이 일관된 스냅샷을 뜨기 위해 .backup 사용
  sqlite3 "$src" ".timeout 10000" ".backup '${dst}'"
}

resolve_volume_mountpoint() {
  local img_pat="$1"
  local dest="$2"
  local vol_suffix="$3"
  local cid mp vol

  # 1순위: 실행 중인 컨테이너의 실제 마운트 경로 조회 (Coolify UUID 접두사 대응)
  cid="$(docker ps --format '{{.ID}} {{.Image}}' | awk -v p="$img_pat" '$2 ~ p {print $1; exit}')"
  if [ -n "$cid" ]; then
    mp="$(docker inspect "$cid" --format "{{range .Mounts}}{{if eq .Destination \"${dest}\"}}{{.Source}}{{end}}{{end}}")"
    if [ -n "$mp" ] && [ -d "$mp" ]; then
      printf '%s\n' "$mp"
      return 0
    fi
  fi

  # 2순위: 정확한 이름 또는 `*_suffix` 패턴의 Docker 볼륨 조회
  vol="$(docker volume ls --format '{{.Name}}' | awk -v s="$vol_suffix" '$0 == s || $0 ~ ("_" s "$") {print; exit}')"
  if [ -n "$vol" ]; then
    docker volume inspect "$vol" --format '{{.Mountpoint}}'
    return 0
  fi

  echo "오류: ${vol_suffix} 볼륨/마운트 경로를 찾을 수 없습니다." >&2
  exit 1
}

stage_main_arm() {
  # 1. Coolify Postgres 덤프(coolify + knowledge DB) 및 핵심 설정·SSH 키·Traefik 동적 라우트
  CURRENT_STEP="Coolify/Knowledge DB 덤프 및 설정 스테이징"
  mkdir -p "${STAGE_DIR}/coolify"
  log "Coolify Postgres DB 논리 덤프 중..."
  docker exec coolify-db sh -c 'pg_dump -U "${POSTGRES_USER:-coolify}" "${POSTGRES_DB:-coolify}"' \
    > "${STAGE_DIR}/coolify/coolify-db.sql"
  [ -s "${STAGE_DIR}/coolify/coolify-db.sql" ] || { echo "오류: coolify-db.sql 이 비어 있습니다." >&2; exit 1; }

  # Step C-2.5 개인 RAG 지식 DB(`knowledge`)가 존재하면 함께 논리 덤프
  if [ "$(docker exec coolify-db sh -c 'psql -U "${POSTGRES_USER:-coolify}" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='\''knowledge'\''"')" = "1" ]; then
    log "Knowledge Postgres DB 논리 덤프 중..."
    docker exec coolify-db sh -c 'pg_dump -U "${POSTGRES_USER:-coolify}" knowledge' \
      > "${STAGE_DIR}/coolify/knowledge-db.sql"
    [ -s "${STAGE_DIR}/coolify/knowledge-db.sql" ] || { echo "오류: knowledge-db.sql 이 비어 있습니다." >&2; exit 1; }
  fi

  for p in /data/coolify/source/.env /data/coolify/source/docker-compose.yml /data/coolify/source/docker-compose.prod.yml; do
    [ -f "$p" ] && cp -a "$p" "${STAGE_DIR}/coolify/"
  done
  if [ -d /data/coolify/ssh ]; then
    cp -a /data/coolify/ssh "${STAGE_DIR}/coolify/ssh"
  fi
  if [ -d /data/coolify/proxy/dynamic ]; then
    cp -a /data/coolify/proxy/dynamic "${STAGE_DIR}/coolify/proxy-dynamic"
  fi

  # 2. Vaultwarden SQLite 온라인 백업 + 첨부·키 파일
  CURRENT_STEP="Vaultwarden 데이터 스테이징"
  local vw_mp
  vw_mp="$(resolve_volume_mountpoint '^vaultwarden/server' '/data' 'vaultwarden-data')"
  mkdir -p "${STAGE_DIR}/vaultwarden"
  log "Vaultwarden SQLite 온라인 스냅샷 생성 중 (${vw_mp})..."
  sqlite_online_backup "${vw_mp}/db.sqlite3" "${STAGE_DIR}/vaultwarden/db.sqlite3"
  for item in attachments sends config.json rsa_key.pem rsa_key.pub.pem rsa_key.der rsa_key.pub.der; do
    if [ -e "${vw_mp}/${item}" ]; then
      cp -a "${vw_mp}/${item}" "${STAGE_DIR}/vaultwarden/"
    fi
  done

  # 3. n8n SQLite 온라인 백업 + 설정 파일
  CURRENT_STEP="n8n 데이터 스테이징"
  local n8n_mp
  n8n_mp="$(resolve_volume_mountpoint '^n8nio/n8n' '/home/node/.n8n' 'n8n-data')"
  mkdir -p "${STAGE_DIR}/n8n"
  log "n8n SQLite 온라인 스냅샷 생성 중 (${n8n_mp})..."
  sqlite_online_backup "${n8n_mp}/database.sqlite" "${STAGE_DIR}/n8n/database.sqlite"
  for item in config .n8n; do
    if [ -e "${n8n_mp}/${item}" ]; then
      cp -a "${n8n_mp}/${item}" "${STAGE_DIR}/n8n/"
    fi
  done
}

stage_ops_amd1() {
  # 1. Uptime Kuma SQLite 온라인 백업 + Compose 파일
  CURRENT_STEP="Uptime Kuma 데이터 스테이징"
  local kuma_mp
  kuma_mp="$(resolve_volume_mountpoint '^louislam/uptime-kuma' '/app/data' 'uptime-kuma-data')"
  mkdir -p "${STAGE_DIR}/uptime-kuma"
  log "Uptime Kuma SQLite 온라인 스냅샷 생성 중 (${kuma_mp})..."
  sqlite_online_backup "${kuma_mp}/kuma.db" "${STAGE_DIR}/uptime-kuma/kuma.db"
  for f in /opt/stacks/ops-amd1/docker-compose.yml /opt/stacks/ops-amd1/.env; do
    [ -f "$f" ] && cp -a "$f" "${STAGE_DIR}/uptime-kuma/"
  done

  # 2. Beszel Hub SQLite 온라인 백업 및 SSH 키 (호스트 sqlite3 .backup 사용, 컨테이너 내부 실행 금지)
  if docker volume ls --format '{{.Name}}' | grep -qE '(^|_)beszel-data$'; then
    CURRENT_STEP="Beszel Hub 데이터 스테이징"
    local beszel_mp
    beszel_mp="$(resolve_volume_mountpoint '^henrygd/beszel:' '/beszel_data' 'beszel-data')"
    if [ -f "${beszel_mp}/data.db" ]; then
      mkdir -p "${STAGE_DIR}/beszel"
      log "Beszel Hub SQLite 온라인 스냅샷 생성 중 (${beszel_mp})..."
      sqlite_online_backup "${beszel_mp}/data.db" "${STAGE_DIR}/beszel/data.db"
      for keyf in id_ed25519 id_ed25519.pub; do
        if [ -f "${beszel_mp}/${keyf}" ]; then
          cp -a "${beszel_mp}/${keyf}" "${STAGE_DIR}/beszel/"
        fi
      done
    else
      log "참고: ${beszel_mp}/data.db 가 아직 없어 Beszel DB 백업을 건너뜁니다."
    fi
  fi
}

log "=== 백업 시작 (profile=${PROFILE}, prune=${DO_PRUNE}, dry_run=${DRY_RUN}) ==="

if [ "$PROFILE" = "main-arm" ]; then
  stage_main_arm
else
  stage_ops_amd1
fi

stage_size="$(du -sh "$STAGE_DIR" | awk '{print $1}')"
log "스테이징 완료 (원본 크기: ${stage_size})"

# restic 암호화 업로드 (pack-size 16MiB 기본값으로 S3 API 요청 최소화)
CURRENT_STEP="restic 암호화 백업 업로드"
BACKUP_ARGS=(
  backup "$STAGE_DIR"
  --tag "$PROFILE"
  --tag "daily"
  --host "$PROFILE"
  --pack-size 16
)
if [ "$DRY_RUN" -eq 1 ]; then
  BACKUP_ARGS+=(--dry-run)
fi
restic "${BACKUP_ARGS[@]}"

# 주 1회 정리(--prune 플래그 지정 시에만 실행해 월 API 50,000건 한도 보호)
if [ "$DO_PRUNE" -eq 1 ]; then
  CURRENT_STEP="restic forget --prune (주간 정리)"
  log "주간 스냅샷 보존 정책 적용 중 (일간 7개 / 주간 4개 유지)..."
  # 매 실행마다 mktemp 스테이징 경로가 달라지므로 --group-by host,tags 를 명시해야 보존 정책이 정상 작동한다.
  PRUNE_ARGS=(
    forget
    --group-by "host,tags"
    --host "$PROFILE"
    --tag "$PROFILE"
    --keep-daily 7
    --keep-weekly 4
    --prune
    --max-repack-size 128M
  )
  if [ "$DRY_RUN" -eq 1 ]; then
    PRUNE_ARGS+=(--dry-run)
  fi
  restic "${PRUNE_ARGS[@]}"
fi

# 백업 완료 후 루트 디스크 사용률 점검 및 하트비트 전송
CURRENT_STEP="디스크 점검 및 하트비트 전송"
check_disk_usage

END_MS="$(date +%s%3N 2>/dev/null || echo 0)"
DURATION_MS=0
if [ "$START_MS" -gt 0 ] && [ "$END_MS" -ge "$START_MS" ]; then
  DURATION_MS=$((END_MS - START_MS))
fi

send_kuma_push "up" "OK (${PROFILE}, staged=${stage_size})" "$DURATION_MS"
log "=== 백업 성공 (profile=${PROFILE}, duration=${DURATION_MS}ms) ==="
