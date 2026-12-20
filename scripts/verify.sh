#!/usr/bin/env bash
# verify.sh — OCI Free Tier 가드레일 정적 검사기 (AGENTS.md 5장)
#
# 사용법:
#   scripts/verify.sh                 # 정적 검사 (+ tfplan.json 있으면 수치/파괴 검사)
#   scripts/verify.sh --strict        # 도구(terraform/jq/docker) 누락·plan 없음도 실패 처리
#   scripts/verify.sh --plan FILE     # 지정한 `terraform show -json` 결과로 수치/파괴 검사
#   scripts/verify.sh --no-docker     # docker compose config 검사 생략 (로컬에 Docker가 없을 때)
#
# 종료 코드: 0 = FAIL 없음, 1 = FAIL 존재, 2 = 사용법 오류
# 한도는 환경변수로 덮어쓸 수 있으나(테스트용), 기본값이 프로젝트 상한이다.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MAX_ARM_OCPU="${MAX_ARM_OCPU:-2}"
MAX_ARM_RAM="${MAX_ARM_RAM:-12}"
MAX_AMD_COUNT="${MAX_AMD_COUNT:-2}"
MAX_STORAGE_GB="${MAX_STORAGE_GB:-200}"
MAX_VPU="${MAX_VPU:-10}"
ARM_SHAPE="VM.Standard.A1.Flex"
AMD_SHAPE="VM.Standard.E2.1.Micro"

STRICT=0
PLAN_JSON=""
FAILS=0
WARNS=0
PASSES=0

NO_DOCKER=0

usage() { sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1 ;;
    --no-docker) NO_DOCKER=1 ;;
    --plan)
      shift
      PLAN_JSON="${1:-}"
      [ -n "$PLAN_JSON" ] || { echo "--plan 에 파일 경로가 필요합니다" >&2; exit 2; }
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "알 수 없는 옵션: $1" >&2; usage; exit 2 ;;
  esac
  shift
done

pass() { printf '  PASS  %s\n' "$*"; PASSES=$((PASSES + 1)); }
warn() { printf '  WARN  %s\n' "$*"; WARNS=$((WARNS + 1)); }
fail() { printf '  FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
section() { printf '\n[%s]\n' "$*"; }
has_cmd() { command -v "$1" >/dev/null 2>&1; }
over() { awk -v a="$1" -v m="$2" 'BEGIN { exit !(a + 0 > m + 0) }'; }   # a > m ?

# 도구 누락: strict면 FAIL, 아니면 WARN(건너뜀)
skip_or_fail() {
  if [ "$STRICT" -eq 1 ]; then fail "$1 (strict 모드: 필수)"; else warn "$1 — 건너뜀"; fi
}

# awk가 출력한 "FAIL: ..." / "WARN: ..." / "PASS: ..." 줄을 카운터에 반영
consume() {
  local line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      FAIL:*) fail "${line#FAIL: }" ;;
      WARN:*) warn "${line#WARN: }" ;;
      PASS:*) pass "${line#PASS: }" ;;
      *) printf '%s\n' "$line" | sed 's/^/        /' ;;
    esac
  done <<< "$1"
}

# 검사 대상 파일 목록
TF_FILES="$(find infra -type f -name '*.tf' -not -path '*/.terraform/*' 2>/dev/null | sort || true)"
COMPOSE_FILES="$(find stacks -type f \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null | sort || true)"
SH_FILES="$(find scripts infra/scripts -type f -name '*.sh' 2>/dev/null | sort || true)"

# 기본 plan 파일 자동 탐지
if [ -z "$PLAN_JSON" ] && [ -f infra/tfplan.json ]; then PLAN_JSON="infra/tfplan.json"; fi

# ---------------------------------------------------------------------------
section "1. 금지 리소스 / Shape / VPU / create_before_destroy"
# ---------------------------------------------------------------------------
if [ -z "$TF_FILES" ]; then
  warn "infra/*.tf 가 없습니다 (Phase 0 단계라면 정상)"
else
  FORBIDDEN='oci_core_nat_gateway|oci_core_service_gateway|oci_bastion_bastion|oci_load_balancer[a-z_]*|oci_network_load_balancer[a-z_]*|oci_core_volume|oci_core_volume_attachment|oci_core_volume_backup|oci_core_boot_volume_backup|oci_core_volume_backup_policy_assignment|oci_core_drg|oci_core_cross_connect'
  hits="$(grep -nE "resource[[:space:]]+\"(${FORBIDDEN})\"" $TF_FILES 2>/dev/null || true)"
  if [ -n "$hits" ]; then
    fail "금지 리소스 사용 발견 (AGENTS.md 2.2):"; printf '%s\n' "$hits" | sed 's/^/        /'
  else
    pass "금지 리소스 없음"
  fi

  # 리터럴 shape 값만 검사 (var 참조는 plan 단계에서 검사)
  shapes="$(grep -hoE 'shape[[:space:]]*=[[:space:]]*"[^"]+"' $TF_FILES 2>/dev/null | sed -E 's/.*"([^"]+)"/\1/' | sort -u || true)"
  bad_shapes=""
  for s in $shapes; do
    if [ "$s" != "$ARM_SHAPE" ] && [ "$s" != "$AMD_SHAPE" ]; then bad_shapes="$bad_shapes $s"; fi
  done
  if [ -n "$bad_shapes" ]; then fail "허용되지 않은 Shape:${bad_shapes}"; else pass "Shape 리터럴이 허용 목록 내"; fi

  cbd="$(grep -nE 'create_before_destroy[[:space:]]*=[[:space:]]*true' $TF_FILES 2>/dev/null || true)"
  if [ -n "$cbd" ]; then fail "create_before_destroy = true 금지 (Zero-Headroom):"; printf '%s\n' "$cbd" | sed 's/^/        /'; else pass "create_before_destroy 없음"; fi

  vpu_bad="$(grep -nE '(boot_volume_)?vpus_per_gb[[:space:]]*=[[:space:]]*"?[0-9]+' $TF_FILES 2>/dev/null \
    | awk -v max="$MAX_VPU" '{ if (match($0, /=[ \t]*"?[0-9]+/)) { v=substr($0,RSTART,RLENGTH); gsub(/[^0-9]/,"",v); if (v+0 > max+0) print $0 } }' || true)"
  if [ -n "$vpu_bad" ]; then fail "VPU > ${MAX_VPU} 금지:"; printf '%s\n' "$vpu_bad" | sed 's/^/        /'; else pass "VPU <= ${MAX_VPU}"; fi
fi

# ---------------------------------------------------------------------------
section "2. 인스턴스 lifecycle 보호 (AGENTS.md 4장 CRITICAL 1)"
# ---------------------------------------------------------------------------
if [ -n "$TF_FILES" ]; then
  out="$(awk '
    function finish(   name_ok) {
      if (!inblk) return
      if (blk !~ /ignore_changes/ || blk !~ /source_details\[0\]\.source_id/)
        print "FAIL: " fname ": " rname " 에 ignore_changes(source_details[0].source_id) 없음"
      else
        print "PASS: " rname " ignore_changes(source_id) 존재"
      if (blk !~ /prevent_destroy[ \t]*=[ \t]*true/)
        print "WARN: " fname ": " rname " 에 prevent_destroy = true 권장"
      inblk = 0; blk = ""; depth = 0; count++
    }
    FNR == 1 { finish() }
    {
      if (!inblk && $0 ~ /^[ \t]*resource[ \t]+"oci_core_instance"/) {
        inblk = 1; blk = ""; depth = 0; fname = FILENAME
        rname = $0; sub(/^[ \t]*resource[ \t]+"oci_core_instance"[ \t]+/, "", rname); sub(/[ \t]*\{.*/, "", rname)
        gsub(/"/, "", rname)
        rname = "oci_core_instance." rname
      }
      if (inblk) {
        line = $0
        sub(/(^|[ \t]+)#.*/, "", line); sub(/(^|[ \t]+)\/\/.*/, "", line)     # 주석 제거: 주석 속 문구가 검사에 영향을 주지 않게
        o = gsub(/\{/, "{", line); c = gsub(/\}/, "}", line)
        blk = blk "\n" line
        depth += o - c
        if (depth <= 0 && blk ~ /\{/) finish()
      }
    }
    END { finish(); if (count == 0) print "WARN: oci_core_instance 리소스가 아직 없습니다" }
  ' $TF_FILES)"
  consume "$out"
fi

# ---------------------------------------------------------------------------
section "3. 네트워크 노출 (22 / 8000 / 6001 / 6002 → 0.0.0.0/0)"
# ---------------------------------------------------------------------------
if [ -n "$TF_FILES" ]; then
  # 범위(min~max), protocol "all"/"-1", tcp_options 누락(= 전체 TCP 포트)까지 검사한다.
  out="$(awk '
    function num(s, key,   t) {            # s 안에서 "key = 숫자" 추출 (없으면 -1)
      if (match(s, key "[ \t]*=[ \t]*[0-9]+")) { t = substr(s, RSTART, RLENGTH); gsub(/[^0-9]/, "", t); return t + 0 }
      return -1
    }
    function flush(   tcp, lo, hi, p, n, ports, i, hit) {
      if (!inblk) return
      if (blk ~ /0\.0\.0\.0\/0|::\/0/) {
        if (blk ~ /protocol[ \t]*=[ \t]*"(all|-1)"/) {
          print "FAIL: " fname ": protocol=all 인그레스가 0.0.0.0/0 에 열려 있음 (전체 포트 노출)"
        } else if (blk ~ /protocol[ \t]*=[ \t]*"(6|tcp)"/) {
          if (match(blk, /tcp_options[ \t]*\{[^}]*\}/)) {
            tcp = substr(blk, RSTART, RLENGTH)
            lo = num(tcp, "min"); hi = num(tcp, "max")
            if (lo < 0 && hi < 0) { print "FAIL: " fname ": tcp_options 에 포트 범위가 없음 (전체 TCP 포트 노출)"; }
            else {
              if (lo < 0) lo = hi; if (hi < 0) hi = lo
              n = split("22 8000 6001 6002", ports, " ")
              for (i = 1; i <= n; i++) {
                p = ports[i] + 0
                if (lo <= p && p <= hi) {
                  if (p == 22) print "FAIL: " fname ": SSH(22)가 0.0.0.0/0 에 노출됨 (범위 " lo "-" hi ") — var.admin_cidr 사용"
                  else         print "FAIL: " fname ": Coolify 관리 포트 " p " 가 0.0.0.0/0 에 노출됨 (범위 " lo "-" hi ")"
                }
              }
            }
          } else {
            print "FAIL: " fname ": TCP 인그레스에 tcp_options 가 없음 (전체 TCP 포트 노출)"
          }
        }
      }
      inblk = 0; blk = ""; depth = 0
    }
    FNR == 1 { flush() }
    {
      line = $0
      sub(/(^|[ \t]+)#.*/, "", line); sub(/(^|[ \t]+)\/\/.*/, "", line)       # 주석 제거: "source = var.admin_cidr # 0.0.0.0/0 금지" 같은 방어 주석 오탐 방지
      if (!inblk && line ~ /ingress_security_rules[ \t]*\{/) { inblk = 1; blk = ""; depth = 0; fname = FILENAME }
      if (inblk) {
        o = gsub(/\{/, "{", line); c = gsub(/\}/, "}", line)
        blk = blk "\n" line
        depth += o - c
        if (depth <= 0) flush()
      }
    }
    END { flush() }
  ' $TF_FILES)"
  if [ -z "$out" ]; then pass "관리 포트/SSH 전체 공개 없음 (정적 검사)"; else consume "$out"; fi
else
  warn "검사할 .tf 없음"
fi

# ---------------------------------------------------------------------------
section "4. 시크릿 / 커밋 금지 파일"
# ---------------------------------------------------------------------------
PEM_PAT='-----BEGIN [A-Z ]*PRIV''ATE KEY-----'
# image OCID 는 공개 값(플랫폼 이미지)이라 제외한다. tfplan* / *.log 는 .gitignore 대상 로컬 생성물이라 제외한다.
SECRET_PAT="ocid1\\.(tenancy|user|compartment|instance)\\.oc1\\.[a-z0-9-]*\\.[a-z0-9]{20,}|${PEM_PAT}|tskey-(auth|api)-[A-Za-z0-9]{10,}"
sec_hits="$(grep -rInE "$SECRET_PAT" . \
  --exclude-dir=.git --exclude-dir=.terraform --exclude-dir=node_modules --exclude-dir=dist --exclude-dir=__pycache__ \
  --exclude='*.example' --exclude='verify.sh' \
  --exclude='*.tfstate*' --exclude='*.tfvars' --exclude='.env' \
  --exclude='tfplan*' --exclude='*.tfplan' --exclude='*.log' 2>/dev/null | sed -E 's/(.{0,120}).*/\1/' || true)"
if [ -n "$sec_hits" ]; then
  fail "하드코딩 시크릿/OCID 의심 패턴 (값은 출력하지 않음, 위치만 확인):"
  printf '%s\n' "$sec_hits" | cut -d: -f1,2 | sed 's/^/        /'
else
  pass "시크릿 패턴 없음"
fi

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git ls-files | grep -E '(\.tfstate(\.backup)?$|\.tfvars$|\.pem$|\.key$|(^|/)\.env$|(^|/)tfplan)' || true)"
  if [ -n "$tracked" ]; then fail "추적 중인 시크릿/상태 파일:"; printf '%s\n' "$tracked" | sed 's/^/        /'; else pass "추적 중인 시크릿/상태 파일 없음"; fi
else
  warn "git 저장소가 아니라 추적 파일 검사를 건너뜀"
fi

# ---------------------------------------------------------------------------
section "5. .gitignore / .gitattributes / 버전 고정"
# ---------------------------------------------------------------------------
if [ -f .gitignore ]; then
  missing=""
  for p in '*.tfvars' '*.tfstate*' '.terraform/' '*.pem' '*.key' '.env' '*.tfplan' 'tfplan*' 'crash.log' 'override.tf'; do
    grep -qxF -- "$p" .gitignore || missing="$missing $p"
  done
  if [ -n "$missing" ]; then fail ".gitignore 누락 항목:${missing}"; else pass ".gitignore 필수 항목 충족"; fi
else
  fail ".gitignore 없음"
fi

if [ -f .gitattributes ]; then
  missing=""
  for p in '*.sh' '*.tf' '*.yml' '*.yaml' '*.json' '*.md' 'Dockerfile'; do
    grep -E "^$(printf '%s' "$p" | sed 's/[*.]/\\&/g')[[:space:]].*eol=lf" .gitattributes >/dev/null 2>&1 || missing="$missing $p"
  done
  if [ -n "$missing" ]; then fail ".gitattributes 에 eol=lf 누락:${missing}"; else pass ".gitattributes LF 강제 충족"; fi
else
  fail ".gitattributes 없음"
fi

if [ -n "$TF_FILES" ]; then
  if grep -qE 'required_version' $TF_FILES 2>/dev/null; then pass "terraform required_version 지정"; else warn "required_version 미지정"; fi
  if grep -qE 'oracle/oci' $TF_FILES 2>/dev/null && grep -A3 'oracle/oci' $TF_FILES 2>/dev/null | grep -q 'version'; then
    pass "oci provider 버전 지정"
  else
    warn "oci provider 버전 고정 확인 불가 (providers.tf 의 required_providers 확인)"
  fi
  [ -f infra/.terraform.lock.hcl ] && pass ".terraform.lock.hcl 존재" || warn "infra/.terraform.lock.hcl 없음 (init 후 커밋 권장)"
fi

# ---------------------------------------------------------------------------
section "6. 줄바꿈(LF) / 셸 스크립트"
# ---------------------------------------------------------------------------
# 주의: GNU grep 은 --include/--exclude 가 충돌하면 "나중에 온 것"이 이긴다 → --exclude 를 --include 뒤에 둔다.
crlf="$(find . -name '.git' -prune -o -name '.terraform' -prune -o -name 'node_modules' -prune -o -name 'dist' -prune -o \
  -type f \( -name '*.sh' -o -name '*.tf' -o -name '*.yml' -o -name '*.yaml' -o -name 'Dockerfile' -o -name '*.json' -o -name '*.md' \) \
  ! -name 'tfplan*' ! -name '*.tfplan' -print 2>/dev/null \
  | while IFS= read -r f; do
      if awk -v BINMODE=3 '/\r/ { found=1; exit } END { exit !found }' "$f" 2>/dev/null; then
        printf '%s\n' "$f"
      fi
    done || true)"
if [ -n "$crlf" ]; then fail "CRLF 줄바꿈 발견 (LF 필요):"; printf '%s\n' "$crlf" | sed 's/^/        /'; else pass "대상 파일 모두 LF"; fi

if [ -z "$SH_FILES" ]; then
  warn "셸 스크립트 없음"
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if bash -n "$f" 2>/dev/null; then pass "bash -n $f"; else fail "bash -n 실패: $f"; fi
    if head -n 20 "$f" | grep -qE '^set -euo pipefail'; then :; else fail "$f 상단에 'set -euo pipefail' 없음"; fi
  done <<< "$SH_FILES"
fi

# ---------------------------------------------------------------------------
section "7. Docker Compose 규칙"
# ---------------------------------------------------------------------------
if [ -z "$COMPOSE_FILES" ]; then
  warn "stacks/ 에 compose 파일 없음"
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    images="$(grep -cE '^[[:space:]]+image:' "$f" || true)"
    mems="$(grep -cE '^[[:space:]]+mem_limit:' "$f" || true)"
    hcs="$(grep -cE '^[[:space:]]+healthcheck:' "$f" || true)"
    rst="$(grep -cE '^[[:space:]]+restart:' "$f" || true)"
    if [ "$mems" -lt "$images" ]; then fail "$f: 서비스 ${images}개 중 mem_limit ${mems}개 (모든 컨테이너에 필요)"; else pass "$f: mem_limit OK"; fi
    [ "$rst" -ge "$images" ] && pass "$f: restart OK" || warn "$f: restart 정책 누락 (${rst}/${images})"
    [ "$hcs" -ge "$images" ] && pass "$f: healthcheck OK" || warn "$f: healthcheck 누락 (${hcs}/${images})"
    # 따옴표·인라인 주석을 제거한 뒤 태그 검사 (다이제스트 고정은 통과)
    bad_imgs="$(awk '
      /^[ \t]+image:[ \t]*/ {
        val = $0
        sub(/^[ \t]+image:[ \t]*/, "", val)
        sub(/[ \t]+#.*$/, "", val)
        gsub(/^["'\'']|["'\'']$/, "", val)
        if (val ~ /@sha256:/) next
        if (val ~ /:latest$/ || val !~ /:[^\/]+$/) print "line " NR ": " val
      }
    ' "$f")"
    if [ -n "$bad_imgs" ]; then
      fail "$f: 이미지 태그가 latest 이거나 없음 (버전 고정 필요)"; printf '%s\n' "$bad_imgs" | sed 's/^/        /'
    else
      pass "$f: 이미지 태그 고정 OK"
    fi
    if [ "$NO_DOCKER" -eq 1 ]; then
      warn "docker compose config 생략 (--no-docker): $f"
    elif has_cmd docker && docker compose version >/dev/null 2>&1; then
      if docker compose -f "$f" config -q >/dev/null 2>&1; then pass "docker compose config: $f"; else fail "docker compose config 실패: $f"; fi
    else
      skip_or_fail "docker compose 없음 ($f 문법 검사)"
    fi
  done <<< "$COMPOSE_FILES"
fi

# ---------------------------------------------------------------------------
section "8. Terraform fmt / validate / (선택) tflint"
# ---------------------------------------------------------------------------
if [ -n "$TF_FILES" ]; then
  if has_cmd terraform; then
    if terraform -chdir=infra fmt -check -recursive >/dev/null 2>&1; then pass "terraform fmt -check"; else fail "terraform fmt -check 실패 (make fmt 실행)"; fi
    if [ -d infra/.terraform ]; then
      if terraform -chdir=infra validate -no-color >/dev/null 2>&1; then pass "terraform validate"; else fail "terraform validate 실패"; fi
    else
      skip_or_fail "infra/.terraform 없음 — terraform init 후 validate 가능"
    fi
  else
    skip_or_fail "terraform 미설치 (fmt/validate)"
  fi
  if has_cmd tflint; then
    if (cd infra && tflint >/dev/null 2>&1); then pass "tflint"; else warn "tflint 경고/오류 — 'cd infra && tflint' 로 확인"; fi
  fi
else
  warn "검사할 .tf 없음"
fi

# ---------------------------------------------------------------------------
section "9. Plan 기반 수치 검사 + 파괴(destroy/replace) 검사"
# ---------------------------------------------------------------------------
if [ -z "$PLAN_JSON" ] || [ ! -f "$PLAN_JSON" ]; then
  skip_or_fail "plan JSON 없음 — 'make plan' 으로 생성하면 한도 합계/파괴 검사가 수행됩니다"
elif ! has_cmd jq; then
  skip_or_fail "jq 미설치 (plan JSON 검사)"
else
  echo "        plan: $PLAN_JSON"
  # 인스턴스/볼륨 합산: arm_ocpu, arm_ram, amd_count, other_shapes, boot_total, vol_total, unknown_count
  # 참고: oracle/oci 프로바이더는 boot_volume_size_in_gbs/size_in_gbs 를 문자열로 직렬화하므로 tonumber 로 합산한다.
  row="$(jq -r --arg arm "$ARM_SHAPE" --arg amd "$AMD_SHAPE" '
    [.planned_values | .. | objects | select(.type? == "oci_core_instance" and .mode? == "managed") | .values] as $inst
    | [.planned_values | .. | objects | select(.type? == "oci_core_volume" and .mode? == "managed") | ((.values.size_in_gbs // 0) | tonumber? // 0)] as $vols
    | [
        ([$inst[] | select(.shape == $arm) | ((.shape_config[0].ocpus // 0) | tonumber? // 0)] | add // 0),
        ([$inst[] | select(.shape == $arm) | ((.shape_config[0].memory_in_gbs // 0) | tonumber? // 0)] | add // 0),
        ([$inst[] | select(.shape == $amd)] | length),
        ([$inst[] | select(.shape != $arm and .shape != $amd) | (.shape // "unknown")] | join(",") | if . == "" then "-" else . end),
        ([$inst[] | ((.source_details[0].boot_volume_size_in_gbs // 0) | tonumber? // 0)] | add // 0),
        ($vols | add // 0),
        ([$inst[] | select((.source_details[0].boot_volume_size_in_gbs // null) == null
                     or (.shape == $arm and ((.shape_config[0].ocpus // null) == null or (.shape_config[0].memory_in_gbs // null) == null)))] | length)
      ] | @tsv
  ' "$PLAN_JSON" 2>/dev/null || true)"

  if [ -z "$row" ]; then
    fail "plan JSON 파싱 실패 (terraform show -json 결과인지 확인)"
  else
    IFS=$'\t' read -r arm_ocpu arm_ram amd_cnt other_shapes boot_total vol_total unknown <<< "$row"
    echo "        ARM ${arm_ocpu} OCPU / ${arm_ram} GB | AMD ${amd_cnt}대 | 스토리지 boot ${boot_total} + block ${vol_total} GB"

    if over "$arm_ocpu" "$MAX_ARM_OCPU"; then fail "ARM OCPU ${arm_ocpu} > ${MAX_ARM_OCPU}"; else pass "ARM OCPU <= ${MAX_ARM_OCPU}"; fi
    if over "$arm_ram" "$MAX_ARM_RAM"; then fail "ARM RAM ${arm_ram}GB > ${MAX_ARM_RAM}GB"; else pass "ARM RAM <= ${MAX_ARM_RAM}GB"; fi
    if over "$amd_cnt" "$MAX_AMD_COUNT"; then fail "AMD Micro ${amd_cnt}대 > ${MAX_AMD_COUNT}대"; else pass "AMD Micro <= ${MAX_AMD_COUNT}대"; fi
    total=$(awk -v a="$boot_total" -v b="$vol_total" 'BEGIN { printf "%d", a + b }')
    if over "$total" "$MAX_STORAGE_GB"; then fail "스토리지 합계 ${total}GB > ${MAX_STORAGE_GB}GB"; else pass "스토리지 합계 ${total}GB <= ${MAX_STORAGE_GB}GB"; fi
    if [ "$other_shapes" != "-" ]; then fail "허용되지 않은 Shape (plan): ${other_shapes}"; else pass "plan 내 Shape 모두 허용 목록"; fi
    if [ "${unknown:-0}" -gt 0 ]; then fail "부트볼륨 크기/ARM OCPU·메모리가 명시되지 않은 인스턴스 ${unknown}개 — 한도 계산 불가"; fi
  fi

  # VPU 검사 (변수로 우회해도 plan 값으로 잡는다): vpus_per_gb / boot_volume_vpus_per_gb / source_details[0].boot_volume_vpus_per_gb
  max_vpu="$(jq -r '
    [.planned_values | .. | objects | select(.mode? == "managed") | .values? | objects
     | (.vpus_per_gb?, .boot_volume_vpus_per_gb?, (.source_details? | arrays | .[0]? | objects | .boot_volume_vpus_per_gb?))
     | select(. != null) | (tonumber? // 0)] | max // 0
  ' "$PLAN_JSON" 2>/dev/null || echo 0)"
  if over "${max_vpu:-0}" "$MAX_VPU"; then fail "plan 의 VPU ${max_vpu} > ${MAX_VPU} (Higher Performance 금지)"; else pass "plan 의 VPU <= ${MAX_VPU}"; fi

  # 파괴/교체 검사: delete 액션이 있으면(= replace 포함) 실패
  destroys="$(jq -r '.resource_changes[]? | select(.change.actions | index("delete")) | "\(.address)  [\(.change.actions | join("+"))]"' "$PLAN_JSON" 2>/dev/null || true)"
  if [ -n "$destroys" ]; then
    fail "plan 에 destroy/replace 항목 존재 — 중단하고 사용자에게 보고 (AGENTS.md 1.1-2):"
    printf '%s\n' "$destroys" | sed 's/^/        /'
  else
    pass "plan 에 destroy/replace 없음"
  fi

  # 블랙리스트 리소스 (plan 기준)
  bl="$(jq -r '.resource_changes[]? | select(.type | test("^(oci_core_nat_gateway|oci_core_service_gateway|oci_bastion_bastion|oci_load_balancer|oci_network_load_balancer|oci_core_volume|oci_core_volume_backup|oci_core_boot_volume_backup|oci_core_volume_backup_policy_assignment|oci_core_drg|oci_core_cross_connect)")) | .address' "$PLAN_JSON" 2>/dev/null || true)"
    if [ -n "$bl" ]; then fail "plan 에 금지 리소스:"; printf '%s\n' "$bl" | sed 's/^/        /'; else pass "plan 에 금지 리소스 없음"; fi
fi

# ---------------------------------------------------------------------------
section "10. 문서 동기화"
# ---------------------------------------------------------------------------
if [ -f docs/STATUS.md ]; then pass "docs/STATUS.md 존재"; else warn "docs/STATUS.md 없음 (AGENTS.md 7장 템플릿으로 생성)"; fi
[ -f docs/architecture.md ] && pass "docs/architecture.md 존재" || warn "docs/architecture.md 없음"
[ -f docs/knowledge/free-tier-limits.md ] && pass "한도 문서 존재" || warn "docs/knowledge/free-tier-limits.md 없음"

# ---------------------------------------------------------------------------
printf '\n=== 결과: PASS %d / WARN %d / FAIL %d ===\n' "$PASSES" "$WARNS" "$FAILS"
if [ "$FAILS" -gt 0 ]; then
  echo "완료 보고 불가 — FAIL 항목을 해결하거나 사용자에게 보고하세요."
  exit 1
fi
exit 0
