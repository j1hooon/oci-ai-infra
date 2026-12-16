#!/usr/bin/env bash
# setup_tailscale_exit.sh — 3노드 Tailscale 메시 연결 및 node-ops-amd1 Exit Node 구성
#
# 설계 기준 (AGENTS.md, docs/knowledge/oci-gotchas.md 7장):
# - curl | sh 파이프 대신 공식 Tailscale apt 저장소로 설치한다.
# - 인증 기본값: TS_AUTHKEY 미설정 시 `tailscale up` 대화형 로그인 URL 출력.
# - 자동 인증: TS_AUTHKEY 환경변수가 있으면 `--auth-key`로 자동 연결(코드/로그 출력 금지).
# - `--exit-node` 지정 시(node-ops-amd1 전용) IPv4/IPv6 포워딩 sysctl 및 --advertise-exit-node 적용.
#
# 사용법:
#   sudo bash setup_tailscale_exit.sh [--exit-node] [--hostname NAME]
#   sudo TS_AUTHKEY="$TS_AUTHKEY" bash setup_tailscale_exit.sh --exit-node --hostname node-ops-amd1
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

EXIT_NODE=0
TS_HOSTNAME="$(hostname -s)"

while [ $# -gt 0 ]; do
  case "$1" in
    --exit-node)
      EXIT_NODE=1
      ;;
    --hostname)
      shift
      TS_HOSTNAME="${1:-}"
      [ -n "$TS_HOSTNAME" ] || { echo "오류: --hostname 값이 필요합니다." >&2; exit 2; }
      ;;
    -h|--help)
      sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "알 수 없는 옵션: $1" >&2
      exit 2
      ;;
  esac
  shift
done

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "오류: root 권한(sudo)으로 실행하세요." >&2
  exit 1
fi

log() { printf '[setup_tailscale] %s\n' "$*"; }

# 1. 공식 Tailscale apt 저장소 등록 및 설치 (Ubuntu LTS)
# shellcheck source=/dev/null
. /etc/os-release
codename="${VERSION_CODENAME:-noble}"

log "공식 Tailscale apt 저장소 설정 중 (Ubuntu ${codename})..."
install -m 0755 -d /usr/share/keyrings
curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.noarmor.gpg" \
  -o /usr/share/keyrings/tailscale-archive-keyring.gpg
curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${codename}.tailscale-keyring.list" \
  -o /etc/apt/sources.list.d/tailscale.list

apt-get update -qq
apt-get install "${APT_OPTS[@]}" tailscale
systemctl enable --now tailscaled

# 2. Exit Node 전용 커널 IP 포워딩 설정 (node-ops-amd1)
UP_ARGS=(--hostname="${TS_HOSTNAME}")
if [ "$EXIT_NODE" -eq 1 ]; then
  log "Exit Node IP 포워딩 설정(/etc/sysctl.d/99-tailscale.conf) 적용 중..."
  cat <<'EOF' > /etc/sysctl.d/99-tailscale.conf
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
  sysctl -p /etc/sysctl.d/99-tailscale.conf >/dev/null

  # Linux Exit Node 성능 최적화 (UDP GRO forwarding — ethtool 존재 시 선택 적용)
  if command -v ethtool >/dev/null 2>&1; then
    netdev="$(ip -o route get 8.8.8.8 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [ -n "$netdev" ]; then
      ethtool -K "$netdev" rx-udp-gro-forwarding on rx-gro-list off 2>/dev/null || true
    fi
  fi

  UP_ARGS+=(--advertise-exit-node)
fi

# 3. Tailscale 연결 (TS_AUTHKEY 있으면 자동, 없으면 대화형 로그인 URL 출력)
if [ -n "${TS_AUTHKEY:-}" ]; then
  log "TS_AUTHKEY 환경변수를 사용해 비대화형 연결을 시작합니다 (키는 로그에 남기지 않음)."
  set +x
  tailscale up "${UP_ARGS[@]}" --auth-key="${TS_AUTHKEY}"
else
  log "TS_AUTHKEY 미설정 — 대화형 로그인 URL 방식으로 연결합니다."
  log "아래에 표시되는 로그인 URL을 브라우저에서 열어 인증하세요."
  tailscale up "${UP_ARGS[@]}"
fi

log "현재 Tailscale 상태:"
tailscale status || true

if [ "$EXIT_NODE" -eq 1 ]; then
  cat <<'EOF'

[다음 작업 — Tailscale Admin Console (oci-gotchas.md 7장)]
1. Tailscale Admin Console (https://login.tailscale.com/admin/machines) 접속
2. 대상 머신(node-ops-amd1) 메뉴 > Edit route settings > "Use as exit node" 승인
3. (권장) 서버 노드 3대 모두 "Disable key expiry" 설정
4. Exit Node 트래픽은 OCI 월 10TB 아웃바운드 한도에 합산되므로 docs/STATUS.md 에서 추적하세요.
EOF
fi

log "Tailscale 설정 완료."
