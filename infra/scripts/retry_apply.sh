#!/usr/bin/env bash
# retry_apply.sh — OCI 오사카 ARM Out of Capacity 대응 재시도 스크립트
#
# 규칙 (AGENTS.md 2.4, docs/knowledge/oci-gotchas.md 3장):
# - 이 스크립트의 실행 자체가 terraform apply 로 간주되므로,
#   실행 전 반드시 `make plan` 결과를 확인하고 사용자 명시적 승인을 받은 뒤 실행한다.
# - 시작 시 `make verify`를 실행하고, 매 시도 전 plan + verify(한도/파괴 0건)를 통과해야 apply 한다.
# - `Out of host capacity` / `Out of capacity` 오류일 때만 60~120초 지터 후 재시도한다.
# - 인증·문법·할당량 초과(LimitExceeded) 등 그 외 오류는 즉시 중단한다.
# - 기본 상한: 최대 60회, 총 6시간(21600초). 로그는 infra/scripts/retry_apply.log 에 기록한다.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

MAX_ATTEMPTS="${MAX_ATTEMPTS:-60}"
MAX_DURATION_SEC="${MAX_DURATION_SEC:-21600}" # 6시간
MIN_SLEEP_SEC="${MIN_SLEEP_SEC:-60}"
MAX_SLEEP_SEC="${MAX_SLEEP_SEC:-120}"

LOG_FILE="${ROOT}/infra/scripts/retry_apply.log"
PLAN_BIN="tfplan.binary"
PLAN_JSON="${ROOT}/infra/tfplan.json"
TMP_OUT="$(mktemp)"

cleanup() {
  rm -f "$TMP_OUT"
}
trap cleanup EXIT

log() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  printf '[%s] %s\n' "$ts" "$*" | tee -a "$LOG_FILE"
}

if [ ! -f "${ROOT}/infra/terraform.tfvars" ]; then
  echo "오류: infra/terraform.tfvars 가 없습니다. terraform.tfvars.example 을 복사해 값을 채운 뒤 실행하세요." >&2
  exit 1
fi

log "=== retry_apply.sh 시작 (MAX_ATTEMPTS=${MAX_ATTEMPTS}, MAX_DURATION_SEC=${MAX_DURATION_SEC}s, JITTER=${MIN_SLEEP_SEC}-${MAX_SLEEP_SEC}s) ==="

# 1. 시작 시 정적 가드레일 검사 필수
log "사전 검사 실행: make verify"
if ! make verify 2>&1 | tee -a "$LOG_FILE"; then
  log "FATAL: make verify 실패 — 중단합니다."
  exit 1
fi

START_EPOCH="$(date +%s)"
ATTEMPT=0

while [ "$ATTEMPT" -lt "$MAX_ATTEMPTS" ]; do
  NOW_EPOCH="$(date +%s)"
  ELAPSED=$((NOW_EPOCH - START_EPOCH))
  if [ "$ELAPSED" -ge "$MAX_DURATION_SEC" ]; then
    log "STOP: 총 실행 시간 상한(${MAX_DURATION_SEC}초)에 도달해 중단합니다."
    exit 1
  fi

  ATTEMPT=$((ATTEMPT + 1))
  log "--- 시도 ${ATTEMPT}/${MAX_ATTEMPTS} (경과 ${ELAPSED}s / ${MAX_DURATION_SEC}s) ---"

  # 2. Plan 생성 및 Plan 기반 한도/파괴(destroy/replace) 게이트 검사
  : > "$TMP_OUT"
  set +e
  terraform -chdir=infra plan -no-color -out="$PLAN_BIN" >"$TMP_OUT" 2>&1
  PLAN_RC=$?
  set -e
  cat "$TMP_OUT" | tee -a "$LOG_FILE"
  if [ "$PLAN_RC" -ne 0 ]; then
    log "FATAL: terraform plan 실패 (exit=${PLAN_RC}) — 재시도하지 않고 중단합니다."
    exit "$PLAN_RC"
  fi

  terraform -chdir=infra show -json "$PLAN_BIN" > "$PLAN_JSON"
  if ! bash scripts/verify.sh --strict --no-docker --plan "$PLAN_JSON" 2>&1 | tee -a "$LOG_FILE"; then
    log "FATAL: Plan 가드레일(한도 또는 destroy/replace) 검사 실패 — 즉시 중단합니다."
    exit 1
  fi

  # 3. 검증 통과한 Plan 적용
  : > "$TMP_OUT"
  set +e
  terraform -chdir=infra apply -no-color "$PLAN_BIN" >"$TMP_OUT" 2>&1
  APPLY_RC=$?
  set -e
  cat "$TMP_OUT" | tee -a "$LOG_FILE"

  if [ "$APPLY_RC" -eq 0 ]; then
    log "SUCCESS: terraform apply 가 시도 ${ATTEMPT}회 만에 완료되었습니다."
    exit 0
  fi

  # 4. 오류 분류: 할당량/인증/문법 오류는 즉시 중단, Capacity 부족만 재시도
  if grep -Eiq 'LimitExceeded|ServiceLimitExceeded|NotAuthorizedOrNotFound|NotAuthenticated|InvalidParameter|Quota' "$TMP_OUT"; then
    log "FATAL: 할당량 초과/권한/파라미터 오류 감지 (exit=${APPLY_RC}) — 즉시 중단합니다."
    exit "$APPLY_RC"
  fi

  if grep -Eiq 'Out of host capacity|Out of capacity' "$TMP_OUT"; then
    if [ "$ATTEMPT" -ge "$MAX_ATTEMPTS" ]; then
      log "STOP: 최대 시도 횟수(${MAX_ATTEMPTS}회)에 도달해 중단합니다."
      exit 1
    fi

    # 60~120초 무작위 지터 계산
    RANGE=$((MAX_SLEEP_SEC - MIN_SLEEP_SEC + 1))
    SLEEP_SEC=$((MIN_SLEEP_SEC + (RANDOM % RANGE)))

    NOW_EPOCH="$(date +%s)"
    REMAINING=$((MAX_DURATION_SEC - (NOW_EPOCH - START_EPOCH)))
    if [ "$REMAINING" -le 0 ]; then
      log "STOP: 총 실행 시간 상한(${MAX_DURATION_SEC}초)에 도달해 중단합니다."
      exit 1
    fi
    if [ "$SLEEP_SEC" -gt "$REMAINING" ]; then
      SLEEP_SEC="$REMAINING"
    fi

    log "CAPACITY: OCI 가용 용량 부족 감지 — ${SLEEP_SEC}초 후 재시도합니다."
    sleep "$SLEEP_SEC"
    continue
  fi

  log "FATAL: Capacity 부족 외의 오류 발생 (exit=${APPLY_RC}) — 재시도하지 않고 중단합니다."
  exit "$APPLY_RC"
done

log "STOP: 최대 시도 횟수(${MAX_ATTEMPTS}회)를 초과해 중단합니다."
exit 1
